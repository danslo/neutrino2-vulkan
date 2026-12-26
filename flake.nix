{
  description = "Neutrino-2 on AMD GPUs: GGUF converter and llama.cpp (Vulkan)";

  # nixos-unstable with llama.cpp 1.1.1, the first version tested with this model
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/23bf3288d87fd6d46b0f2ef6e7050b770839f5d6";

  outputs = { self, nixpkgs }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      # the first patch adds Neutrino-2's trellis-coded experts, see FORMAT.md, the opt ones make it faster, the last two
      # add support for GPUs without fast integer dot products, and Fermion's draft head
      llama = pkgs.llama-cpp-vulkan.overrideAttrs (old: {
        patches = (old.patches or [ ]) ++ [
          ./patches/llama.cpp-neutrino2.patch
          ./patches/opt-1-merged-ops.patch
          ./patches/opt-2-expert-shader.patch
          ./patches/opt-3-native-bits.patch
          ./patches/opt-4-merged-bias.patch
          ./patches/opt-5-decoder.patch
          ./patches/opt-6-control-gates.patch
          ./patches/opt-7-parallel-attention.patch
          ./patches/opt-8-cache-lines.patch
          ./patches/opt-9-submissions.patch
          ./patches/opt-10-small-batches.patch
          ./patches/opt-11-split-tiles.patch
          ./patches/opt-12-fewer-waits.patch
          ./patches/emulated-dot-product.patch
          ./patches/draft-head.patch
        ];
      });

      # Fermion's package supplies the tokenizer and format constants, and is the reference to test against.
      # Its compiled modules are per Python version: this is the one for 3.13.
      fermion = pkgs.runCommand "fermion-research-0.3.26" {
        src = pkgs.fetchurl {
          url = "https://files.pythonhosted.org/packages/2e/b5/0819cbea77478c73eac7ba3083abcb86300893ee05aad3036e4a527657f8/fermion_research-0.3.26-cp313-cp313-manylinux_2_28_x86_64.whl";
          sha256 = "d7fad66fca7fb8f76525b760c6cd58ed5a4ed6d4188a8a9a18ced49741092f5c";
        };
        nativeBuildInputs = [ pkgs.unzip ];
      } "mkdir $out && cd $out && unzip -q $src";

      python = torch: pkgs.python313.withPackages (p: [ p.${torch} p.numpy p.pyyaml p.tqdm p.tokenizers p.jinja2 ]);
      # a coding agent to try the model with, see `just agent`
      mini-swe-agent =
        let
          package = pkgs.python313Packages.buildPythonPackage rec {
            pname = "mini-swe-agent";
            version = "3.1.0";
            pyproject = true;
            src = pkgs.fetchPypi {
              pname = "mini_swe_agent";
              inherit version;
              hash = "sha256-gZyyFBxPpItjM7qNE/2vtr2D/+KWuIkB0JXuhyE3ySQ=";
            };
            build-system = [ pkgs.python313Packages.setuptools ];
            dependencies = with pkgs.python313Packages; [
              pyyaml requests jinja2 pydantic litellm tenacity rich python-dotenv
              typer platformdirs textual prompt-toolkit datasets openai
            ];
            doCheck = false; # needs network and containers
          };
          env = pkgs.python313.withPackages (_: [ package ]);
        in
        # not the packaged script: that puts its own Python first in the PATH of the commands the agent runs
        pkgs.writeShellScriptBin "mini" ''
          export MSWEA_CONFIGURED=true LITELLM_LOCAL_MODEL_COST_MAP=True
          # litellm prints a message at every step for a model that it does not know
          exec ${env}/bin/python -I -c 'import litellm; litellm.suppress_debug_info = True
          from minisweagent.run.mini import app; app(prog_name="mini")' "$@"
        '';

      shell = torch: pkgs.mkShell {
        packages = [ llama (python torch) pkgs.just ];
        PYTHONPATH = "${llama.src}/gguf-py:${fermion}";
      };
    in {
      packages.${system} = { inherit fermion mini-swe-agent; default = llama; };
      devShells.${system} = {
        default = shell "torch";
        # PyTorch for AMD GPUs, 15 GB: runs Fermion's own model code as the reference
        rocm = shell "torchWithRocm";
      };
    };
}
