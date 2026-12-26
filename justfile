# Neutrino-2 on AMD GPUs. Run `just` to list the recipes.
set dotenv-load

models  := env("FERMION_MODEL_DIR", home_directory() / ".fermion/models")
weights := models / "neutrino-2-server.weights"
draft_weights := models / "neutrino-2-draft-server.weights"
draft_model   := models / "neutrino-2-draft.gguf"
port    := env("PORT", "8090")
# Fermion defaults to 32K, but a coding agent fills that quickly. 64K takes 1.2 GB more GPU memory and is as fast.
# The model supports up to 131072.
ctx     := env("CTX", "65536")
# Fermion's defaults (`fermion serve`), llama.cpp would use temperature 0.8 and no limit on thinking.
# The budget ends thinking that goes in circles. It is for medium effort, the model's default. For high effort Fermion
# uses 12288: just serve packed --reasoning-effort high --reasoning-budget 12288
sampling := "--temp 0.6 --top-p 0.95 --reasoning-budget 4096"
# Speculative decoding: Fermion's draft head guesses this many tokens, the model then checks them in one go. The text is
# still the model's own. 3 was the fastest here, 4 is as fast for code, 2 is better for prose. DRAFT=0 turns it off.
draft   := env("DRAFT", "3")
# ngram-mod: when the text repeats something from the context, such as code, guess that it goes on the same way
# n-ubatch: the draft head reads the prompt in smaller pieces than the model does, which saves 0.6 GB and no time
drafting := if draft == "0" { "" } else if path_exists(draft_model) == "false" { "" } else { "-md " + draft_model + " -ngld 99 --spec-type ngram-mod,draft-dspark --spec-draft-n-max " + draft + " --spec-draft-n-ubatch 128" }
dev     := "nix develop " + justfile_directory() + " -c"

# list the recipes
default:
    @just --list --unsorted

# run the web UI and OpenAI-compatible API, with the packed or dense model (extra arguments go to llama-server)
serve mode="packed" *args:
    {{dev}} llama-server -m {{models}}/neutrino-2-{{mode}}.gguf -ngl 99 -c {{ctx}} {{sampling}} {{drafting}} --host 127.0.0.1 --port {{port}} {{args}}

# chat in the terminal
chat mode="packed" *args:
    {{dev}} llama-cli -m {{models}}/neutrino-2-{{mode}}.gguf -ngl 99 -c {{ctx}} {{sampling}} {{drafting}} {{args}}

# let mini-swe-agent work on a project, with a running `just serve`: [folder] [-t "task"] [-y to run commands without asking]
[positional-arguments]
agent *args:
    #!/usr/bin/env bash
    set -euo pipefail
    cd "{{invocation_directory()}}"
    # the folder is optional, without it the agent works in the current one
    if [[ $# -gt 0 && $1 != -* ]]; then
        cd "$1"
        shift
    fi
    url=http://127.0.0.1:{{port}}
    if ! props=$(curl -sf "$url/props"); then
        echo "No server on $url, start it with: just serve" >&2
        exit 1
    fi
    # the size of the context, so that the agent knows when to summarize
    window=$(grep -oE '"n_ctx": *[0-9]+' <<< "$props" | grep -oE '[0-9]+$' | head -1)
    exec nix run "{{justfile_directory()}}#mini-swe-agent" -- \
        -c mini.yaml -c "{{justfile_directory()}}/mini-swe-agent.yaml" \
        -c "model.model_kwargs.api_base=$url/v1" -c "model.context_window=$window" "$@"

# measure prompt and generation speed
bench mode="packed" *args:
    {{dev}} llama-bench -m {{models}}/neutrino-2-{{mode}}.gguf -ngl 99 -p 512 -n 64 {{args}}

# measure what the draft head gains, in 2 minutes: [--seeds 8 for a steadier average] [--long to add a long prompt]
bench-draft *args:
    {{dev}} python bench_draft.py --drafting "{{drafting}}" {{args}} -- -m {{models}}/neutrino-2-packed.gguf -ngl 99 -c {{ctx}} {{sampling}}

# download Fermion's weights (4.8 GB) and draft head (0.1 GB) and check them
download: (fetch "Neutrino-2" weights "6829da9862772172c0b299a882e1529d4fbdf615f32700a428912c63bdeac7be") (fetch "Neutrino-2-Draft" draft_weights "944a3108b1f71405c511f8b38433926332d243b5d76780ad9b2b55e0db810718")

[private]
fetch repo file sha256:
    mkdir -p {{models}}
    test -f {{file}} || curl -L --fail -C - -o {{file}}.part https://huggingface.co/FermionResearch/{{repo}}/resolve/main/{{file_name(file)}}
    test -f {{file}} || mv {{file}}.part {{file}}
    echo "{{sha256}}  {{file}}" | sha256sum -c

# convert the weights to GGUF: packed (5.2 GB, needs our patches) or dense (18.6 GB, any llama.cpp), and the draft head
convert mode="packed" *args: && convert-draft
    {{dev}} python convert_neutrino2_to_gguf.py {{weights}} --mode {{mode}} --out {{models}}/neutrino-2-{{mode}}.gguf {{args}}

# convert only the draft head (0.2 GB)
convert-draft *args:
    test -f {{draft_model}} -a -z "{{args}}" || {{dev}} python convert_neutrino2_to_gguf.py {{weights}} --draft {{draft_weights}} --out {{draft_model}} {{args}}

# check the converter's decoders against Fermion's
verify:
    {{dev}} python convert_neutrino2_to_gguf.py {{weights}} --verify

# open a shell with llama.cpp and the converter's Python
shell:
    nix develop {{justfile_directory()}}
