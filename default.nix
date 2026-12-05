# The mutator and the case generator of run.sh and fuzz/run.sh.
#   nix-build maintainers/scripts/lib-mutants
{
  pkgs ? import ../../.. { },
}:
pkgs.rustPlatform.buildRustPackage {
  pname = "lib-mutants";
  version = "0.1.0";
  src = pkgs.lib.fileset.toSource {
    root = ./.;
    fileset = pkgs.lib.fileset.unions [
      ./Cargo.toml
      ./Cargo.lock
      ./src
    ];
  };
  cargoLock.lockFile = ./Cargo.lock;
  meta.mainProgram = "lib-mutants";
}
