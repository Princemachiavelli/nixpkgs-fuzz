{
  description = "Mutation testing and property fuzzing of nixpkgs lib and build-support";

  inputs = {
    # The toolchain and the harness's own tools. The nixpkgs tree under test is
    # separate: NIXPKGS, or the current directory.
    nixpkgs.url = "https://channels.nixos.org/nixpkgs-unstable/nixexprs.tar.zst";
    # Rust builds with their dependencies built once per Cargo.lock (nix/package.nix).
    crane.url = "github:ipetkov/crane";
  };

  outputs =
    {
      self,
      nixpkgs,
      crane,
    }:
    let
      inherit (nixpkgs) lib;
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      perSystem = lib.genAttrs systems (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
        in
        {
          inherit pkgs;
          local = pkgs.callPackage ./nix/package.nix { craneLib = crane.mkLib pkgs; };
        }
      );
      forAll = f: lib.mapAttrs (_: f) perSystem;
    in
    {
      packages = forAll (s: {
        default = s.local.harness;
        inherit (s.local) tools harness;
      });

      apps = forAll (s: {
        default = self.apps.${s.pkgs.stdenv.hostPlatform.system}.fuzz;
        fuzz = {
          type = "app";
          program = "${s.local.harness}/bin/nixpkgs-fuzz";
          meta.description = "Property fuzzing of the nixpkgs tree at NIXPKGS or the current directory";
        };
        mutate = {
          type = "app";
          program = "${s.local.harness}/bin/nixpkgs-mutate";
          meta.description = "Mutation testing of the nixpkgs tree at NIXPKGS or the current directory";
        };
        mutate-misc = {
          type = "app";
          program = "${s.local.harness}/bin/nixpkgs-mutate-misc";
          meta.description = "Mutation testing against lib/tests/misc.nix alone, with the tests that kill each mutant";
        };
        mutate-cover = {
          type = "app";
          program = "${s.local.harness}/bin/nixpkgs-mutate-cover";
          meta.description = "The tests needed to keep every kill, from nixpkgs-mutate-misc -a";
        };
      });

      checks = forAll (s: s.local.checks // { inherit (s.local) harness; });

      devShells = forAll (s: {
        default = s.pkgs.mkShell {
          inputsFrom = [ s.local.tools ];
          packages = with s.pkgs; [
            cargo
            rustc
            clippy
            rustfmt
            (python3.withPackages (p: [ p.pyyaml ]))
            jq
            ripgrep
            lua5_4
          ];
        };
      });

      formatter = forAll (s: s.pkgs.nixfmt);
    };
}
