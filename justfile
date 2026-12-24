# Neutrino-2 on AMD GPUs. Run `just` to list the recipes.

models  := env("FERMION_MODEL_DIR", home_directory() / ".fermion/models")
weights := models / "neutrino-2-server.weights"
port    := env("PORT", "8090")
ctx     := env("CTX", "32768")
dev     := "nix develop " + justfile_directory() + " -c"

# list the recipes
default:
    @just --list --unsorted

# run the web UI and OpenAI-compatible API, with the packed or dense model (extra arguments go to llama-server)
serve mode="packed" *args:
    {{dev}} llama-server -m {{models}}/neutrino-2-{{mode}}.gguf -ngl 99 -c {{ctx}} --host 127.0.0.1 --port {{port}} {{args}}

# chat in the terminal
chat mode="packed" *args:
    {{dev}} llama-cli -m {{models}}/neutrino-2-{{mode}}.gguf -ngl 99 -c {{ctx}} {{args}}

# measure prompt and generation speed
bench mode="packed" *args:
    {{dev}} llama-bench -m {{models}}/neutrino-2-{{mode}}.gguf -ngl 99 -p 512 -n 64 {{args}}

# download Fermion's weights (4.8 GB) and check them
download:
    mkdir -p {{models}}
    test -f {{weights}} || curl -L --fail -C - -o {{weights}}.part https://huggingface.co/FermionResearch/Neutrino-2/resolve/main/neutrino-2-server.weights
    test -f {{weights}} || mv {{weights}}.part {{weights}}
    echo "6829da9862772172c0b299a882e1529d4fbdf615f32700a428912c63bdeac7be  {{weights}}" | sha256sum -c

# convert the weights to GGUF: packed (5.2 GB, needs our patches) or dense (18.6 GB, any llama.cpp)
convert mode="packed" *args:
    {{dev}} python convert_neutrino2_to_gguf.py {{weights}} --mode {{mode}} --out {{models}}/neutrino-2-{{mode}}.gguf {{args}}

# check the converter's decoders against Fermion's
verify:
    {{dev}} python convert_neutrino2_to_gguf.py {{weights}} --verify

# open a shell with llama.cpp and the converter's Python
shell:
    nix develop {{justfile_directory()}}
