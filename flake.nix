{
  description = "Neutrino-2 on AMD GPUs: GGUF converter and llama.cpp (Vulkan)";

  # nixos-unstable with llama.cpp 1.1.1, the first version tested with this model
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/23bf3288d87fd6d46b0f2ef6e7050b770839f5d6";

  outputs = { self, nixpkgs }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      # the first patch adds Neutrino-2's trellis-coded experts, see FORMAT.md, the others only make it faster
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
      shell = torch: pkgs.mkShell {
        packages = [ llama (python torch) pkgs.just ];
        PYTHONPATH = "${llama.src}/gguf-py:${fermion}";
      };
    in {
      packages.${system} = { inherit fermion; default = llama; };
      devShells.${system} = {
        default = shell "torch";
        # PyTorch for AMD GPUs, 15 GB: runs Fermion's own model code as the reference
        rocm = shell "torchWithRocm";
      };
    };
}
