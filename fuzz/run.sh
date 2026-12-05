#!/usr/bin/env bash
# Property fuzzing of the lib and build-support of the nixpkgs tree at $NIXPKGS
# (default: the current directory).
#
#   NIXPKGS=~/nixpkgs fuzz/run.sh [-n CASES] [-s FIRST_SEED] [-r ROUNDS] [SUITE...]
#
# Suites: props (pure Nix, props.nix), shell (shell.sh), build (build.nix).
# Each round generates CASES inputs from one seed (src/bin/lib-fuzz.rs) and
# checks every property of every suite on them; each property runs in its own
# evaluation, so one that aborts evaluation does not hide the others.
# Violations are printed as JSON lines with the seed that reproduces them.

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")"; pwd)"
nixpkgs="$(cd "${NIXPKGS:-.}"; pwd)"
if [[ ! -f $nixpkgs/lib/default.nix ]]; then
  echo "$nixpkgs is not a nixpkgs tree; run from one or set NIXPKGS" >&2
  exit 1
fi
n=200 seed=1 rounds=1
while getopts "n:s:r:" opt; do
  case $opt in
    n) n=$OPTARG ;;
    s) seed=$OPTARG ;;
    r) rounds=$OPTARG ;;
    *) exit 1 ;;
  esac
done
shift $((OPTIND - 1))
suites=("${@:-props shell build}")
read -ra suites <<< "${suites[*]}"

# A cargo build in this checkout if there is one, else the one on PATH.
gen="$here/../target/release/lib-fuzz"
if [[ ! -x $gen ]]; then
  gen="$(command -v lib-fuzz)"
fi
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

props() {
  nix-instantiate --eval --strict --json "$1" --arg lib "$nixpkgs/lib" --arg cases null --argstr only list | jq -r ".[]"
}

for ((round = 0; round < rounds; round++)); do
  s=$((seed + round))
  cases="$work/cases-$s.json"
  "$gen" "$s" "$n" > "$cases"
  for suite in "${suites[@]}"; do
    case $suite in
      props)
        for p in $(props "$here/props.nix"); do
          if ! r=$(nix-instantiate --eval --strict --json --read-write-mode "$here/props.nix" \
            --arg lib "$nixpkgs/lib" --arg cases "$cases" --argstr only "$p" 2>"$work/err"); then
            r=$(jq -nc --arg p "$p" --argjson s "$s" --rawfile e "$work/err" \
              '[{property: $p, seed: $s, error: ($e | split("\n") | map(select(test("error:"))) | last)}]')
          fi
          jq -c '.[]' <<< "$r"
        done
        ;;
      shell) "$here/shell.sh" "$nixpkgs" "$cases" "$s" ;;
      build) "$here/build.sh" "$nixpkgs" "$cases" "$s" ;;
      *) echo "unknown suite $suite" >&2; exit 1 ;;
    esac
  done
done
