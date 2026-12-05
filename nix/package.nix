# lib-mutants and lib-fuzz built with crane, the dependencies once per
# Cargo.lock, and nixpkgs-fuzz: the harness scripts with what they run on PATH.
{
  lib,
  craneLib,
  runCommand,
  makeWrapper,
  python3,
  jq,
  ripgrep,
  git,
  lua5_4,
  bash,
  coreutils,
  findutils,
}:
let
  src = craneLib.cleanCargoSource ../.;
  args = {
    inherit src;
    strictDeps = true;
  };
  cargoArtifacts = craneLib.buildDepsOnly args;
  tools = craneLib.buildPackage (args // { inherit cargoArtifacts; });

  scripts = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions [
      ../run.sh
      ../misc.sh
      ../cover.sh
      ../fuzz
    ];
  };
  # What run.sh and the fuzz suites call. Nix itself is the user's: the
  # harness evaluates and builds with whatever nix is already on PATH.
  path = lib.makeBinPath [
    tools
    (python3.withPackages (p: [ p.pyyaml ]))
    jq
    ripgrep
    git
    lua5_4
    bash
    coreutils
    findutils
  ];
in
{
  inherit tools;

  harness =
    runCommand "nixpkgs-fuzz"
      {
        nativeBuildInputs = [ makeWrapper ];
        meta.mainProgram = "nixpkgs-fuzz";
      }
      ''
        mkdir -p $out/share $out/bin
        cp -r ${scripts} $out/share/nixpkgs-fuzz
        makeWrapper $out/share/nixpkgs-fuzz/run.sh $out/bin/nixpkgs-mutate --suffix PATH : ${path}
        makeWrapper $out/share/nixpkgs-fuzz/misc.sh $out/bin/nixpkgs-mutate-misc --suffix PATH : ${path}
        makeWrapper $out/share/nixpkgs-fuzz/cover.sh $out/bin/nixpkgs-mutate-cover --suffix PATH : ${path}
        makeWrapper $out/share/nixpkgs-fuzz/fuzz/run.sh $out/bin/nixpkgs-fuzz --suffix PATH : ${path}
      '';

  checks = {
    clippy = craneLib.cargoClippy (
      args
      // {
        inherit cargoArtifacts;
        cargoClippyExtraArgs = "--all-targets -- --deny warnings";
      }
    );
    fmt = craneLib.cargoFmt { inherit src; };
  };
}
