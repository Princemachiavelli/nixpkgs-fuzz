#!/usr/bin/env bash
# Build suite of run.sh: build.nix builds, buildcheck.py compares.
#   build.sh NIXPKGS CASES SEED
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")"; pwd)"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
b="import $here/build.nix { nixpkgs = $1; cases = $2; limit = ${FUZZ_BUILD_LIMIT:-40}; }"

for attr in out sh bin; do
  nix-build -E "($b).$attr" -o "$work/$attr" > /dev/null 2> "$work/$attr.log" ||
    { tail -20 "$work/$attr.log" >&2; exit 1; }
done
nix-instantiate --eval --strict --json -E "($b).expect" > "$work/expect.json"
# One derivation per case for the builders that are allowed to fail: realise
# them all, keep going past failures, and see which outputs exist.
for attr in replaced app formats; do
  nix-instantiate --eval --strict --json --read-write-mode \
    -E "builtins.mapAttrs (_: d: { drv = d.drvPath; out = d.outPath; }) ($b).$attr" > "$work/$attr.json"
  jq -r '.[].drv' "$work/$attr.json" | xargs nix-store -r --keep-going > /dev/null 2> "$work/$attr.log" || true
done
nix shell --impure --expr "(import <nixpkgs> { }).python3.withPackages (p: [ p.pyyaml ])" -c \
  python3 -I "$here/buildcheck.py" "$3" "$work"
