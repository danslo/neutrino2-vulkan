# neutrino2-vulkan

Run [Neutrino-2](https://www.fermionresearch.com/research/neutrino-2/) on an AMD GPU. Fermion's own engine supports
only Apple silicon and NVIDIA. This repository has patches that teach llama.cpp to read the compressed weights, with
Vulkan shaders, and a script that converts the weights to GGUF.

This is an unofficial port, not affiliated with Fermion Research.

## Get started

You need Linux on x86_64, [Nix](https://nixos.org/download/) with flakes enabled, a Vulkan driver, and 11 GB of disk
space for the models. With the default settings, the model takes about 10 GB of GPU memory.

```sh
nix develop      # the first time, this compiles llama.cpp and runs its tests
just download    # Fermion's weights and draft head, 4.9 GB
just convert     # writes two GGUF files, 5.2 and 0.2 GB
just serve       # web UI and OpenAI-compatible API on http://127.0.0.1:8090
```

`just` lists the other commands. Set `PORT`, `CTX` (context size, 64K), `DRAFT` (see [below](#speculative-decoding)) or
`FERMION_MODEL_DIR` (default `~/.fermion/models`) to change the defaults.

To try the model as a coding agent, keep `just serve` running and start
[mini-swe-agent](https://github.com/SWE-agent/mini-swe-agent) in another terminal (a 136 MB download the first time):

```sh
just agent ~/some/project                          # asks for a task, and before every command
just agent ~/some/project -t "fix the failing test"
```

The agent runs commands as you, without a sandbox. With `-y` it no longer asks first.

Without Nix, apply the [patches](#patches) to llama.cpp v1.1.1, in order, and build it with `-DGGML_VULKAN=ON`. The
converter also needs the `fermion-research` wheel, see the top of the script.

## Two versions of the model

| | packed (default) | dense |
|---|---|---|
| Experts | Fermion's 1.34 bits per weight, unchanged | unpacked to 5 bits |
| Attention, output table | Fermion's 2 to 5 bits per weight | unpacked to 8 bits |
| Runs on | the patched llama.cpp | any llama.cpp with `inkling2_loop` support |
| File size | 5.2 GB | 18.6 GB |
| Generation | 77 tok/s | 42 tok/s |
| Prompt processing | 1770 tok/s | 1100 tok/s |

Measured on a Radeon 8060S (Strix Halo), with all patches and without speculative decoding. For the dense version, add
`dense`: `just convert dense`, `just serve dense`.

## Speculative decoding

Fermion's [draft head](https://huggingface.co/FermionResearch/Neutrino-2-Draft) is a small network that guesses the next
three tokens. The model checks them together, which takes less time than writing them one by one, and keeps those that it
would have written itself. `just serve` and `just chat` use it if it is there (`just download`, then `just convert-draft`).

| Generation in tok/s, packed model | without | with |
|---|---|---|
| Chat settings (temperature 0.6) | 74 | 95 |
| Agent settings (temperature 0.4) | 74 | 98 |
| After a prompt of 33,000 tokens | 51 | 90 |

Measured with `just bench-draft --seeds 8 --long`, which uses the settings of `just serve`. The first two rows are averages
over prose, reasoning, writing code, editing code and code review. Prose gains least (73 to 75). Editing code varies most:
answers that repeat code from the prompt can be several times faster. Several requests at once gain nothing. The draft head
takes 1.1 GB of GPU memory and makes reading a prompt about 5% slower. `DRAFT=0 just serve` turns it off, other numbers set
how many tokens it guesses.

## Patches

The first patch makes the packed model work, and `emulated-dot-product.patch` makes it work on more GPUs. The `opt` patches
only make it faster. Speeds are for the packed model, in tok/s, without the draft head.

| Patch in `patches/` | What it does | Generation | Prompt |
|---|---|---|---|
| `llama.cpp-neutrino2.patch` | reads and multiplies the compressed experts | 38 | 710 |
| `opt-1-merged-ops.patch` | merges chains of small operations into one shader each | 42 | 1030 |
| `opt-2-expert-shader.patch` | cheaper decoding of the experts, two threads per row for a single token | 45 | 1150 |
| `opt-3-native-bits.patch` | reads attention and the output table in their original 2 to 5 bits; needs a new `just convert` | 53 | 1170 |
| `opt-4-merged-bias.patch` | merges the position bias and the clipping of queries and keys | 54 | 1250 |
| `opt-5-decoder.patch` | leaner expert decoder that prefetches, and handles 32 tokens per decoded row | 62 | 1490 |
| `opt-6-control-gates.patch` | merges the gates between loop passes into two shaders | 63 | 1550 |
| `opt-7-parallel-attention.patch` | runs the attention matrices side by side; leaner block mixing and convolutions | 68 | 1610 |
| `opt-8-cache-lines.patch` | reads the vectors of a batch a full cache line at a time | 69 | 1690 |
| `opt-9-submissions.patch` | sends work to the GPU in chunks that grow, so that it idles less | 71 | 1700 |
| `opt-10-small-batches.patch` | shaders for 2 to 8 tokens at a time, to check guesses 16% faster | 71 | 1700 |
| `opt-11-split-tiles.patch` | two threads share a tile of the experts, 16-bit arithmetic in the decoder; settings for AMD's Windows driver | 75 | 1730 |
| `opt-12-fewer-waits.patch` | fewer dependencies between operations, so that more of them run side by side | 77 | 1770 |
| `emulated-dot-product.patch` | for GPUs without fast integer dot products, such as Vega: runs the experts and attention there, not on the CPU | 77 | 1770 |
| `draft-head.patch` | adds the draft head, see [above](#speculative-decoding) | 77 | 1770 |

`opt-11` and `opt-12` are based on patches by [Mahmoud (@mziada)](https://github.com/mziada), who wrote them for a Radeon RX 7900 XT
on Windows. [Issue #4](https://github.com/danslo/neutrino2-vulkan/issues/4) has the measurements there, and how to build on
Windows without Nix. `emulated-dot-product.patch` is based on a workaround by [@UffDimon](https://github.com/UffDimon) in
[issue #3](https://github.com/danslo/neutrino2-vulkan/issues/3).

## Status

- Tested on a Radeon 8060S, a Radeon AI Pro R9700, a Radeon 780M and a Radeon Vega 7 (Linux, Mesa), and a Radeon RX 7900 XT
  (Windows, AMD's driver). Other GPUs need Vulkan with integer dot product support and 16-bit and 64-bit integers in shaders,
  and are untested.
- On a 126-token prompt, the packed model picks the same top token as Fermion's PyTorch code at 119 of 124 positions.
  Fermion's code on CPU and on GPU also agree at 119.
- Over 6,600 tokens of text, the perplexity of packed and dense is the same within 0.2%.
- The draft head makes the same guesses as Fermion's PyTorch code in 94% of cases for the first token, and 84% for four in
  a row. It is stored in 4 bits like the original, but in llama.cpp's format, which rounds differently.
- The CPU version is correct but slow, about 0.6 tok/s.

[FORMAT.md](FORMAT.md) describes the weight format and the GGUF layout.

## Licence

The code is under the [MIT licence](LICENSE), like llama.cpp.

This repository contains no weights. They fall under the Fermion Community License 1.1, and so do the converted files.
Read it before commercial use or before sharing a converted file.
