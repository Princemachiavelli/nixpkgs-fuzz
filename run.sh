#!/usr/bin/env bash
# Mutation testing of nixpkgs lib against its own test suites.
#
#   NIXPKGS=~/nixpkgs run.sh [-j JOBS] [-o OUT.jsonl] lib/strings.nix ...
#
# Every mutant of every named file of the nixpkgs tree at $NIXPKGS (default:
# the current directory) is made by lib-mutants (src/main.rs) and applied to a
# private copy of lib/ (hard-linked when it can be), and the oracle for that file
# is run on it. A mutant is killed when the oracle fails, errors, or times out;
# it survives when every test still passes, which points at behaviour the tests
# do not pin down.
#
# Oracles: lib/tests/misc.nix and lib/tests/systems.nix (must print `[ ]`) for
# every file (and lib/tests/fetchers.nix), plus the shell suite named after the file when there is one
# (lib/tests/strings.sh for strings.nix, ...; network.sh for lib/network/,
# lib/path/tests/unit.nix for lib/path/), plus lib/tests/modules.sh for
# modules.nix, types.nix, options.nix and gvariant.nix. Each file's oracles
# must first pass on the unmutated tree.

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")"; pwd)"
nixpkgs="$(cd "${NIXPKGS:-.}"; pwd)"
if [[ ! -f $nixpkgs/lib/default.nix ]]; then
  echo "$nixpkgs is not a nixpkgs tree; run from one or set NIXPKGS" >&2
  exit 1
fi
jobs=$(nproc)
out=lib-mutants.jsonl
while getopts "j:o:" opt; do
  case $opt in
    j) jobs=$OPTARG ;;
    o) out=$OPTARG ;;
    *) exit 1 ;;
  esac
done
shift $((OPTIND - 1))

# A cargo build in this checkout if there is one, else the one on PATH.
bin="$here/target/release/lib-mutants"
if [[ ! -x $bin ]]; then
  bin="$(command -v lib-mutants)"
fi

# Run one mutant: $1 = file relative to nixpkgs, $2 = mutant id, or
# "baseline" to run the file's oracles on the unmutated tree.
run_one() {
  local file=$1 id=$2 tmp status=survived
  tmp=$(mktemp -d -p "$workdir")
  # The private store of check_sh is read-only.
  trap 'chmod -R u+w "$tmp"; rm -rf "$tmp"' RETURN
  cp -al "$nixpkgs/lib" "$tmp/lib" 2>/dev/null || { rm -rf "$tmp/lib"; cp -a "$nixpkgs/lib" "$tmp/lib"; }
  if [[ $id != baseline ]]; then
    rm "$tmp/$file"
    "$bin" apply "$nixpkgs/$file" "$id" > "$tmp/$file"
  fi

  local lib="$tmp/lib" t="timeout -k 5 ${MUTANT_TIMEOUT:-60}"
  local base
  base=$(basename "$file" .nix)
  check_nix() {
    local r
    r=$(cd "$lib/tests" && $t nix-instantiate --eval --strict "$1" 2>/dev/null) && [[ $r == '[ ]' ]]
  }
  # The shell suites get a private local store, as in lib/tests/test-with-nix.nix:
  # strings.sh moves NIX_STORE_DIR, which a daemon-backed store refuses.
  check_sh() {
    (
      cd "$tmp" &&
        TEST_LIB=$lib NIX_REMOTE=local NIX_STORE_DIR=$tmp/store NIX_STATE_DIR=$tmp/var/nix \
          NIX_LOG_DIR=$tmp/var/log NIX_CONF_DIR=$tmp/etc HOME=$tmp \
          $t bash "$lib/tests/$1" >/dev/null 2>&1
    )
  }
  ulimit -v 4000000
  if ! check_nix misc.nix; then
    status=killed:misc
  elif ! check_nix systems.nix; then
    status=killed:systems
  elif ! check_nix fetchers.nix; then
    status=killed:fetchers
  elif [[ -e $lib/tests/$base.sh ]] && ! check_sh "$base.sh"; then
    status=killed:$base.sh
  elif [[ $file == lib/network/* ]] && ! check_sh network.sh; then
    status=killed:network.sh
  elif [[ $file == lib/path/* ]] &&
    ! $t nix-instantiate --eval --strict "$lib/path/tests/unit.nix" --arg libpath "$lib" >/dev/null 2>&1; then
    status=killed:path-unit
  elif [[ $base =~ ^(modules|types|options|gvariant)$ ]] && ! check_sh modules.sh; then
    status=killed:modules.sh
  fi
  printf '{"file":"%s","id":"%s","status":"%s"}\n' "$file" "$id" "$status"
}
export -f run_one
# Copies are hard links when the work directory shares the tree's file system.
# Keep MUTANT_WORKDIR outside the tree: it holds private, read-only stores.
if [[ -n ${MUTANT_WORKDIR:-} ]]; then
  workdir=$MUTANT_WORKDIR
else
  workdir=$(mktemp -d)
  trap 'chmod -R u+w "$workdir"; rm -rf "$workdir"' EXIT
fi
mkdir -p "$workdir"
export bin nixpkgs workdir

# Every oracle must pass on the unmutated tree, or its kills mean nothing.
for file in "$@"; do
  r=$(run_one "$file" baseline)
  if [[ $r != *'"survived"'* ]]; then
    echo "baseline fails for $file: $r" >&2
    exit 1
  fi
done

: > "$out.tmp"
for file in "$@"; do
  "$bin" list "$nixpkgs/$file" | jq -r --arg f "$file" '"\($f) \(.id)"'
done | xargs -P "$jobs" -L 1 bash -c 'run_one "$@"' _ >> "$out.tmp"

# Join each result with its mutant's description.
for file in "$@"; do
  "$bin" list "$nixpkgs/$file" | jq -c --arg f "$file" '. + {file: $f}'
done | jq -s -c --slurpfile r "$out.tmp" '
  ($r | map({key: "\(.file):\(.id)", value: .status}) | from_entries) as $s
  | .[] | . + {status: $s["\(.file):\(.id)"]}' > "$out"
rm "$out.tmp"

jq -s -r 'group_by(.file)[] | "\(.[0].file): \(length) mutants, \(map(select(.status == "survived")) | length) survived"' "$out"
