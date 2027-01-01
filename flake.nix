{
  description = "System level configuration flake";

  inputs = {
    # nixpkgs.url = "github:nixos/nixpkgs/nixos-25.11";
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
    unstable.url = "github:nixos/nixpkgs/nixos-unstable";
    home-manager.url = "github:nix-community/home-manager";
    home-manager.inputs.nixpkgs.follows = "nixpkgs";
    nix-darwin.url = "github:nix-darwin/nix-darwin/nix-darwin-25.11";
    nix-darwin.inputs.nixpkgs.follows = "nixpkgs";
    vpn-confinement.url = "github:Maroka-chan/VPN-Confinement";
    disko.url = "github:nix-community/disko";
    disko.inputs.nixpkgs.follows = "nixpkgs";
    llm-agents.url = "github:numtide/llm-agents.nix";
    agenix.url = "github:ryantm/agenix";
    # Basalt-Ampere (sm_86 fork of Basalt) for the llama-swap entry: the
    # pigsinablanket fork (public, default branch ampere-sm86), pinned by
    # flake.lock to a rev. To pick up new Basalt work: commit + push it, then
    # `nix flake update basalt` and rebuild (~45 min unless pre-built with
    # nix-store --realise on the input's drvPath). Local iteration stays
    # `nix build .#qwen4exp` in the repo — a different source filter, so it
    # never shares a store path with this input.
    basalt.url = "github:pigsinablanket/Basalt-Ampere/ampere-sm86";
  };

  outputs =
    {
      self,
      nixpkgs,
      unstable,
      home-manager,
      nix-darwin,
      vpn-confinement,
      llm-agents,
      agenix,
      ...
    }@inputs:
    let
      inherit (self) outputs;
      system = "x86_64-linux";
      unstablePkgs = import unstable {
        inherit system;
        config.allowUnfree = true;
      };
      llmAgentPkgs = llm-agents.packages.${system};
    in
    {
      # Run with `nix fmt` to format all git-tracked Nix files.
      # NOTE: `nix fmt` only resolves `formatter.<system>` (no fallback to a
      # bare derivation), so this must stay a per-system attribute set.
      # `nixfmt-tree` (not bare `nixfmt`) is the wrapper nixfmt's README
      # recommends for `nix fmt`: it formats all git-tracked files in place.
      formatter = nixpkgs.lib.genAttrs [ "x86_64-linux" "aarch64-darwin" ] (
        s: nixpkgs.legacyPackages.${s}.nixfmt-tree
      );

      nixosConfigurations = {
        # Available through 'nixos-rebuild switch --flake ~/nixos#laptop'
        laptop = nixpkgs.lib.nixosSystem {
          specialArgs = {
            inherit inputs outputs;
          };
          modules = [
            agenix.nixosModules.default
            ./hosts/laptop/settings.nix
          ];
        };

        desktop = nixpkgs.lib.nixosSystem {
          specialArgs = {
            inherit inputs outputs;
            unstable = unstablePkgs;
            llmAgent = llmAgentPkgs;
          };
          modules = [
            agenix.nixosModules.default
            inputs.disko.nixosModules.disko
            ./hosts/desktop/settings.nix
            # ./hosts/desktop/disko-storage.nix
            ./hosts/desktop/disko-media.nix
            #          ./hosts/desktop/disko-fast.nix
            vpn-confinement.nixosModules.default
          ];
        };
      };

      darwinConfigurations = {
        "Daniels-MacBook-Pro" = nix-darwin.lib.darwinSystem {
          system = "aarch64-darwin";
          modules = [
            ./hosts/macbook/darwin.nix
            home-manager.darwinModules.home-manager
            {
              home-manager = {
                # include the home-manager module
                users.dreimer = import ./home-manager/home.nix;
              };
              system.primaryUser = "dreimer";
              users.users.dreimer.home = "/Users/dreimer";
            }
          ];
          specialArgs = { inherit inputs; };
        };
      };

      # Available through 'home-manager switch --flake .#pigs'
      homeConfigurations = {
        "pigs" = home-manager.lib.homeManagerConfiguration {
          pkgs = nixpkgs.legacyPackages.x86_64-linux;
          extraSpecialArgs = { inherit inputs outputs; };
          modules = [ ./home-manager/home.nix ];
        };
      };

    };

  nixConfig = {
    extra-substituters = [
      "https://nix-community.cachix.org"
      "https://cache.nixos.org/"
      "https://cache.numtide.com"
    ];
    extra-trusted-public-keys = [
      "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
      "niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g="
    ];
  };
}
