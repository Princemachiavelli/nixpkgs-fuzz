#!/usr/bin/env bash
# Mutation testing against lib/tests/misc.nix alone, and which tests kill what.
#
#   NIXPKGS=~/nixpkgs misc.sh [-j JOBS] [-o OUT.jsonl] [-a] [-t TESTS] lib/lists.nix ...
#
# Every mutant of every named file of the nixpkgs tree at $NIXPKGS (default: the
# current directory) is applied to a private copy of lib/ and misc.nix is
# evaluated on it: the mutant is killed unless it still prints `[ ]`. This is
# the fast part of run.sh, without the shell suites (modules.sh takes ~45 s a
# mutant), so it suits checking a change to misc.nix itself.
#
# With -a, each killed mutant also gets the names of the tests that fail on it
# ("tests"). misc.nix's runTests is limited to the tests of TESTS (a file with
# one name per line; default: every test of misc.nix), and when the mutant
# aborts that evaluation instead of failing tests, each test is run alone.
# cover.sh reads the result.

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")"; pwd)"
nixpkgs="$(cd "${NIXPKGS:-.}"; pwd)"
if [[ ! -f $nixpkgs/lib/tests/misc.nix ]]; then
  echo "$nixpkgs is not a nixpkgs tree; run from one or set NIXPKGS" >&2
  exit 1
fi
jobs=$(nproc)
out=lib-mutants-misc.jsonl
attribute=
tests=
while getopts "j:o:at:" opt; do
  case $opt in
    j) jobs=$OPTARG ;;
    o) out=$OPTARG ;;
    a) attribute=1 ;;
    t) tests=$OPTARG ;;
    *) exit 1 ;;
  esac
done
shift $((OPTIND - 1))

# A cargo build in this checkout if there is one, else the one on PATH.
bin="$here/target/release/lib-mutants"
if [[ ! -x $bin ]]; then
  bin="$(command -v lib-mutants)"
fi

# Nothing here is read-only, unlike run.sh's private stores.
workdir=$(mktemp -d)
trap 'rm -rf "$workdir"' EXIT
if [[ -n $tests ]]; then
  cp "$tests" "$workdir/tests"
else
  rg -o '^  (test[A-Za-z0-9_'"'"'-]+) =' -r '$1' "$nixpkgs/lib/tests/misc.nix" > "$workdir/tests"
fi

# misc.nix with runTests limited to the tests named by $TESTS (JSON).
limit_tests() {
  sed -i 's/^runTests {$/runTests ({ tests = builtins.fromJSON (builtins.getEnv "TESTS"); } \/\/ {/; $s/^}$/})/' "$1"
  rg -q 'builtins.getEnv "TESTS"' "$1"
}

# Run one mutant: $1 = file relative to nixpkgs, $2 = mutant id, or "baseline".
run_one() {
  local file=$1 id=$2 tmp r status=survived failing=null
  tmp=$(mktemp -d -p "$workdir")
  cp -r "$nixpkgs/lib" "$tmp/lib"
  if [[ $id != baseline ]]; then
    "$bin" apply "$nixpkgs/$file" "$id" > "$tmp/$file"
  fi
  r=$(cd "$tmp/lib/tests" && timeout -k 5 "${MUTANT_TIMEOUT:-60}" nix-instantiate --eval --strict misc.nix 2>/dev/null) || r=
  [[ $r == '[ ]' ]] || status=killed
  if [[ $status == killed && -n $attribute ]]; then
    limit_tests "$tmp/lib/tests/misc.nix"
    if r=$(cd "$tmp/lib/tests" && TESTS=$(jq -Rsc 'split("\n") | map(select(. != ""))' "$workdir/tests") \
      timeout -k 5 "${MUTANT_TIMEOUT:-60}" nix-instantiate --eval --strict --json misc.nix 2>/dev/null); then
      failing=$(jq -c 'map(.name)' <<< "$r")
    else
      local t hits=()
      while read -r t; do
        r=$(cd "$tmp/lib/tests" && TESTS=$(jq -nc --arg t "$t" '[$t]') \
          timeout -k 5 "${MUTANT_TIMEOUT:-60}" nix-instantiate --eval --strict --json misc.nix 2>/dev/null) || r=abort
        [[ $r == '[]' ]] || hits+=("$t")
      done < "$workdir/tests"
      failing=$(printf '%s\n' "${hits[@]}" | jq -Rsc 'split("\n") | map(select(. != ""))')
    fi
  fi
  rm -rf "$tmp"
  jq -nc --arg file "$file" --arg id "$id" --arg status "$status" --argjson tests "$failing" \
    '{$file, id: ($id | tonumber? // $id), $status} + if $tests == null then {} else {$tests} end'
}
export -f run_one limit_tests
export bin nixpkgs workdir attribute

for file in "$@"; do
  r=$(run_one "$file" baseline)
  if [[ $r != *'"survived"'* ]]; then
    echo "misc.nix fails on the unedited tree: $r" >&2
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
  ($r | map({key: "\(.file):\(.id)", value: .}) | from_entries) as $s
  | .[] | . + ($s["\(.file):\(.id)"] | del(.file, .id))' > "$out"
rm "$out.tmp"

jq -s -r 'group_by(.file)[] | "\(.[0].file): \(length) mutants, \(map(select(.status == "survived")) | length) survived"' "$out"
