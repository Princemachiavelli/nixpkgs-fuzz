# nixpkgs-fuzz

Mutation testing and property fuzzing of nixpkgs `lib` and build-support,
against a nixpkgs checkout of your choice. [`REPORT.md`](REPORT.md) has the
results of the first run and what each tool does.

- `nixpkgs-mutate` (`run.sh`, `lib-mutants`): makes single edits to a lib file
  with [rnix](https://github.com/nix-community/rnix-parser), runs lib's own
  tests on each, and lists the edits no test notices.
- `nixpkgs-fuzz` (`fuzz/run.sh`, `lib-fuzz`): checks properties of lib and
  build-support on seeded hostile inputs, reading outputs back with Nix, bash,
  git, Lua and Python.

## Running

Both take the nixpkgs tree from `NIXPKGS`, or the current directory.

```sh
cd ~/nixpkgs
nix run github:Princemachiavelli/nixpkgs-fuzz#mutate -- -o out.jsonl lib/lists.nix lib/strings.nix
nix run github:Princemachiavelli/nixpkgs-fuzz#fuzz -- -n 300 -s 1 -r 5 props shell build
```

`nixpkgs-mutate [-j JOBS] [-o OUT.jsonl] FILE...` writes one JSON line per
mutant with its status (`survived` or `killed:<test>`). Every file's tests
must first pass on the unedited tree. Scratch copies of `lib/` go in a temporary
directory, or in `MUTANT_WORKDIR` if set. Keep that outside the nixpkgs tree: it
holds private Nix stores, whose files are read-only, while mutants run (each is
made writable and removed after its mutant). On the same file system as the
tree, copies are hard links and faster. Set
`MUTANT_TIMEOUT` (seconds, default 60) for the module-system files, whose
`modules.sh` takes about 45 s. Compare against [`survivors.jsonl`](survivors.jsonl),
the survivors of the last full run.

`nixpkgs-mutate-misc [-j JOBS] [-o OUT.jsonl] [-a] [-t TESTS] FILE...` does the
same against `lib/tests/misc.nix` alone, in minutes rather than the hours
`modules.sh` takes, which suits checking a change to `misc.nix`. With `-a`, each
killed mutant also lists the tests that fail on it, from those named in the file
`TESTS` (default: all of `misc.nix`); a mutant that aborts the evaluation has
each test run on its own. `nixpkgs-mutate-cover CANDIDATES OUT.jsonl` then reads
that output: given the tests that may go, one per line (such as those a change
adds), it picks the ones needed for every mutant to stay killed and lists the
rest as `drop`. Run `-a` with the default `TESTS` for this, so that kills by
tests outside the candidates are seen.

```sh
nix run github:Princemachiavelli/nixpkgs-fuzz#mutate-misc -- -a -o misc.jsonl lib/lists.nix
nix run github:Princemachiavelli/nixpkgs-fuzz#mutate-cover -- added-tests.txt misc.jsonl
```

`nixpkgs-fuzz [-n CASES] [-s FIRST_SEED] [-r ROUNDS] [SUITE...]` prints one
JSON line per violated property, with its seed, failure count and first
failing input. `FUZZ_BUILD_LIMIT` caps the cases of the `build` suite (default 40).

The reproductions of what was found:

```sh
nix-instantiate --eval --strict --read-write-mode fuzz/repro.nix --arg nixpkgs ~/nixpkgs
nix-build fuzz/build-repro.nix --arg nixpkgs ~/nixpkgs -A makeWrapper-argv0-quote
```

## Developing

`nix develop` has cargo and the tools the scripts call. A `cargo build
--release` here is used by `run.sh` and `fuzz/run.sh` in place of the ones on
`PATH`. `nix flake check` runs clippy, rustfmt and builds the harness.
