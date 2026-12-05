#!/usr/bin/env bash
# Shell suite of run.sh: shell.nix renders, check.py reads back with python3,
# bash, git and lua from PATH.
#   shell.sh NIXPKGS CASES SEED
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")"; pwd)"
nix-instantiate --eval --strict --json "$here/shell.nix" --arg lib "$1/lib" --arg cases "$2" |
  python3 -I "$here/check.py" "$3"
