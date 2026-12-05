#!/usr/bin/env bash
# Which of some tests are needed to keep every kill, from `misc.sh -a`.
#
#   cover.sh CANDIDATES OUT.jsonl
#
# CANDIDATES has one test name per line: the tests that may go, such as the
# ones a change adds. Every other test of misc.nix stays, so a mutant that one
# of them kills needs no candidate. For the rest, a greedy set cover picks
# candidates until each killed mutant is still killed by one, and prints them
# as {keep, drop}. Tests to keep regardless (a fix's regression test) can be
# left out of CANDIDATES.

set -euo pipefail

if [[ $# -ne 2 ]]; then
  echo "usage: cover.sh CANDIDATES OUT.jsonl" >&2
  exit 1
fi

jq -n --rawfile candidates "$1" --slurpfile mutants "$2" '
  ($candidates | split("\n") | map(select(. != ""))) as $cand
  # The candidates that kill each mutant no other test kills.
  | [ $mutants[] | select(.status == "killed") | .tests // []
      | select(length > 0 and all(.[]; . as $t | $cand | index($t)))
      | map(select(. as $t | $cand | index($t))) ] as $need
  | def cover($chosen; $left):
      if ($left | length) == 0 then $chosen
      else ($left | map(.[]) | group_by(.) | max_by(length) | .[0]) as $best
        | cover($chosen + [$best]; $left | map(select(index($best) | not)))
      end;
  cover([]; $need) as $keep
  | {keep: $keep, drop: ($cand - $keep)}'
