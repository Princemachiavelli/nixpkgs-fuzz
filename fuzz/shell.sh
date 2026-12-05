#!/usr/bin/env bash
# Shell suite of run.sh: shell.nix renders, check.py reads back.
#   shell.sh NIXPKGS CASES SEED
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")"; pwd)"
nix-instantiate --eval --strict --json "$here/shell.nix" --arg lib "$1/lib" --arg cases "$2" |
  nix shell nixpkgs#python3 nixpkgs#git nixpkgs#lua5_4 nixpkgs#bash -c python3 -I "$here/check.py" "$3"
