{
  description = "actrun – Run GitHub Actions locally";

  inputs = {
    self.submodules = true;
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    flake-parts.url = "github:hercules-ci/flake-parts";
    moonbit-overlay.url = "github:moonbit-community/moonbit-overlay";
    moon-registry = {
      url = "git+https://mooncakes.io/git/index";
      flake = false;
    };
  };

  outputs =
    inputs:
    let
      toolchainFor = pkgs: inputs.moonbit-overlay.packages.${pkgs.stdenv.hostPlatform.system}.latest;
      buildActrun = pkgs: import ./package.nix {
        inherit pkgs;
        toolchain = toolchainFor pkgs;
        moonRegistryIndex = inputs.moon-registry;
      };
    in
    inputs.flake-parts.lib.mkFlake { inherit inputs; } {
      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "x86_64-darwin"
        "aarch64-darwin"
      ];

      flake = {
        overlays.default = final: _prev: {
          actrun = buildActrun final;
        };
      };

      perSystem =
        { system, ... }:
        let
          pkgs = inputs.nixpkgs.legacyPackages.${system};
          actrun = buildActrun pkgs;
        in
        {
          packages = {
            default = actrun;
            inherit actrun;
          };

          apps = {
            default = {
              type = "app";
              program = "${actrun}/bin/actrun";
            };
            actrun = {
              type = "app";
              program = "${actrun}/bin/actrun";
            };
          };

          devShells.default = pkgs.mkShellNoCC {
            packages = [
              (toolchainFor pkgs)
              pkgs.git
              pkgs.just
              pkgs.pnpm
              pkgs.nodejs
            ];
          };
        };
    };
}
