# Mutation testing and fuzzing of nixpkgs lib and build-support

Run on 2026-12-05 against upstream `e063f3d5f2e7` with Nix 2.35.3.

## Tools

| Path | What it does |
| --- | --- |
| `src/main.rs` (`lib-mutants`) | rnix-based mutator: lists and applies single-splice mutants of a Nix file (operator swaps, boolean/int flips, negated `if`/`?`, dropped `assert`/`or` defaults, `//`/`++` operand swaps and drops, emptied strings/lists). Mutants that do not reparse are dropped. |
| `run.sh` | Applies each mutant to a copy of `lib/` and runs lib's own tests, as `lib/tests/test-with-nix.nix` does. Each file's tests must first pass on the unmutated tree. |
| `src/bin/lib-fuzz.rs` (`lib-fuzz`) | Seeded generator of hostile inputs (control and bidi characters, shell/Nix/regex/INI syntax, int bounds), emitted as JSON so no Nix escaper under test is involved. |
| `fuzz/props.nix` | Pure-Nix properties checked against Nix itself (`import`, `builtins.match`, `fromJSON`, `derivation`). |
| `fuzz/shell.nix`, `fuzz/check.py` | lib's renderers read back by their real consumer: bash, git, Lua, Python's configparser, plistlib, xml, urllib. |
| `fuzz/build.nix`, `fuzz/buildcheck.py` | build-support: `makeWrapper` against `makeBinaryWrapper` (and both against the expected argv/env), `writeText`, `replaceVars`, `writeShellApplication` `runtimeEnv`, `formats.{json,yaml,toml}`. |
| `fuzz/repro.nix` | Minimal reproductions of the lib findings; every attribute is `true` while its bug is present. |
| `fuzz/build-repro.nix` | Minimal reproductions of the build-support findings; every attribute fails to build while its bug is present. |
| `survivors.jsonl` | Surviving mutants of this run, the baseline for the next. |

See README.md for how to run them.

## Bugs found by fuzzing

Reproduced on seeds 1–7 (props, shell) and 1–5 (build).

| # | Where | What | Severity |
| --- | --- | --- | --- |
| 1 | `lib.strings.escapeNixString`, `escapeNixIdentifier` | Built on `toJSON`, which writes U+0001–U+001F (other than `\t\n\r`) as `\u00XX`. Nix has no `\u` escape, so `"\u0001"` reads back as `u0001`. The result is valid Nix that means something else. | medium |
| 2 | `lib.generators.toLua` | Same `toJSON` path; `\u0001` is a Lua syntax error (Lua wants `\u{1}`). | medium |
| 3 | `lib.generators.toPretty`, hence `lib.options.renderOptionValue` | A negative number in a list renders as `[ -1 ]`, a Nix syntax error, since a list element cannot start with unary minus. `-9223372036854775808` is unparseable anywhere. Option defaults like `[ (-1) ]` render as invalid Nix in the manual. | medium |
| 3b | `lib.generators.toPretty` | A lone CR is written raw inside `"…"`, and Nix's lexer reads a raw CR as LF: `"a\r"` → `"a\n"`. A multi-line string whose lines all start with whitespace is written as a `''…''` string, which strips that common indentation: `"  b\n"` → `"b\n"`. Found only once the negative-number case was steered around (`toPretty-roundtrip-nonneg`). | medium |
| 4 | `pkgs.formats.json`/`yaml` `.generate` | A value with a top-level `""` attribute fails to build: `.attrs.sh: ['']='a': bad array subscript`. `formats/json/default.nix` passes `value` as a `__structuredAttrs` attribute. Nix also writes a string-valued attrset like that into `.attrs.sh` as a bash associative array, which the builder sources, and bash has no empty subscript. The root cause is in Nix's `.attrs.sh` writer; nixpkgs could avoid it by passing the value as JSON text (e.g. `builtins.toJSON` into a file) rather than as a structured attribute. | medium |
| 5 | `makeWrapper --argv0` (shell) | `argv0` is written as `exec -a "$argv0"` through an unquoted `echo`. `$`, `` ` ``, `"` and `\` are interpreted, and tabs and repeated spaces collapse. `makeBinaryWrapper` takes it literally, so the two disagree. The unquoting exists so that `--argv0 '$0'` works (now `--inherit-argv0`). | medium |
| 6 | `makeBinaryWrapper` | Any value containing an unpaired bidi control (e.g. U+202E) fails to compile: `-Werror` turns gcc's `-Wbidi-chars` into an error. `escapeStringLiteral` should escape non-ASCII, or the hook should pass `-Wno-bidi-chars`. | low |
| 7 | `lib.strings.toShellVar` | An attrset with a `""` key renders `declare -A x=(['']=…)`, which bash rejects, leaving the array unset. It should throw, as it does for invalid variable names. | low |
| 8 | `lib.strings.escapeXML`, `generators.toPlist { escape = true; }` | A raw CR is left as is; XML parsers normalise it to LF, so `"a\rb"` reads back as `"a\nb"`. It needs `&#13;`. | low |
| 9 | `lib.strings.toCamelCase` | Splits on lower→upper only, so a capital after a digit or a non-separator is lowercased: `"foo1Bar"` → `"foo1bar"`. Its output is not a fixed point either: `"x/-y"` → `"x/Y"` → `"x/y"`. | low |
| 10 | `lib.strings.escapeURL` | Only ASCII is percent-encoded; UTF-8 passes through raw. The output is an IRI, not an RFC 3986 URL. | low / doc |
| 11 | `lib.generators.toINI` (default `mkKeyValue`) | Newlines in values are not escaped, so a value can inject keys or sections. INI has no standard escape; this should at least be documented. | low / doc |
| 12 | `lib.options.mergeDefaultOption` (the merge of `types.unspecified` and untyped options) | Found while writing tests for its surviving mutants. Two or more function definitions merge into a function that hands its results back as if they were definitions; `catAttrs "value"` drops them. `f = x: { a = x; }` defined twice gives `config.f 1` = a function, and list results throw. Broken since 2013 (800f9c203728). Fixed with a test on the nixpkgs branch [`lib-test-gaps`](https://github.com/Princemachiavelli/nixpkgs/tree/lib-test-gaps). | medium |
| 13 | `lib.stringsWithDeps.textClosureList` | The docs say a value "can be a simple string if it has no dependencies", but a string value was treated as the name of another entry: `{ a = "hello"; }` failed with `attribute 'hello' missing`. No caller relied on that; the activation scripts converted strings with `noDepEntry` first. Fixed to match the docs on [`lib-test-gaps`](https://github.com/Princemachiavelli/nixpkgs/tree/lib-test-gaps), which also drops that conversion from `activation-script.nix` (generated scripts byte-identical). | low |

Properties that held on every seed: `escapeShellArg(s)`, `toShellVars` (but #7),
`cli.toCommandLineShellGNU` against `toCommandLineGNU`, `toGitINI` through `git
config`, `toJSON` round trip, `escapeRegex`, `splitString`/`concatStringsSep`,
prefix/suffix laws, `toInt`/`toIntBase10`, `compareVersions`, `sort` (sorted,
permutation, stable), `sortOn`, `unique`, `take`/`drop`/`sublist`,
`partition`, `commonPrefix`, attr-path laws, `recursiveUpdate`,
`sanitizeDerivationName`, `normalizePath`, `isValidPosixName`, `writeText`,
`replaceVars` (including values that contain `@name@`), `writeShellApplication`
`runtimeEnv`, `formats.toml`.

Not covered by the fuzzer: `pkgs.writers.*` (`writeBash`, `writeJSON`/`writeTOML`/`writeYAML`
in `pkgs/build-support/writers/`), `makeWrapper --prefix`/`--suffix` with values
that contain the separator, `--add-flags` word splitting, `formats.ini`, and
`formats.yaml` beyond what `pyyaml` reads back.

## Mutation testing

The oracles are `lib/tests/misc.nix`, `systems.nix` and `fetchers.nix` for every
file, plus the shell suite named after the file, `network.sh` for
`lib/network/`, `lib/path/tests/unit.nix` for `lib/path/`, and `modules.sh`
for the module system. A surviving mutant changes the code and every test
still passes.

| File | Mutants | Survived | Killed |
| --- | --- | --- | --- |
| `lib/asserts.nix` | 10 | 10 | 0% |
| `lib/attrsets.nix` | 217 | 101 | 53% |
| `lib/cli.nix` | 52 | 9 | 82% |
| `lib/customisation.nix` | 173 | 116 | 32% |
| `lib/debug.nix` | 53 | 34 | 35% |
| `lib/derivations.nix` | 50 | 28 | 44% |
| `lib/fetchers.nix` | 57 | 18 | 68% |
| `lib/filesystem.nix` | 83 | 41 | 50% |
| `lib/fixed-points.nix` | 20 | 6 | 70% |
| `lib/generators.nix` | 386 | 71 | 81% |
| `lib/lists.nix` | 218 | 116 | 46% |
| `lib/meta.nix` | 93 | 62 | 33% |
| `lib/network/internal.nix` | 78 | 1 | 98% |
| `lib/path/default.nix` | 137 | 26 | 81% |
| `lib/sources.nix` | 240 | 170 | 29% |
| `lib/strings-with-deps.nix` | 23 | 23 | 0% |
| `lib/strings.nix` | 595 | 196 | 67% |
| `lib/systems/default.nix` | 514 | 425 | 17% |
| `lib/systems/inspect.nix` | 131 | 73 | 44% |
| `lib/systems/parse.nix` | 470 | 240 | 48% |
| `lib/trivial.nix` | 143 | 84 | 41% |
| `lib/versions.nix` | 15 | 8 | 46% |

The tests of
[`lib-test-gaps`](https://github.com/Princemachiavelli/nixpkgs/tree/lib-test-gaps)
(PR [#778](https://github.com/Princemachiavelli/nixpkgs/pull/778) in the fork)
cover the files they target as follows, in a rerun with all oracles on that
branch:

| File | Mutants | Survived, first run | Survived, `lib-test-gaps` |
| --- | --- | --- | --- |
| `lib/asserts.nix` | 10 | 10 | 5 |
| `lib/attrsets.nix` | 217 | 101 | 82 |
| `lib/lists.nix` | 218 | 116 | 57 |
| `lib/modules.nix` | 822 | 182 | 128 |
| `lib/options.nix` | 212 (215 after the fix) | 77 | 55 |
| `lib/strings-with-deps.nix` | 23 (24 after the fix) | 23 | 3 |
| `lib/strings.nix` | 595 | 196 | 181 |
| `lib/types.nix` | 906 | 292 | 212 |
| `lib/versions.nix` | 15 | 8 | 0 |

### Triage

**Test gaps: functions no file in `lib/tests` names, where behaviour-changing
mutants survive.**

- `lib.asserts`: nothing tests it. Turning `assertMsg`'s `pred || throw msg`
  into `pred && throw msg` survives, as do inverted `checkAssertWarn`
  conditions.
- `lib.stringsWithDeps` (`textClosureList`, `textClosureMap`, ...): all 23 survive.
- `lib.lists.toposort` and `listDfs`: swapping `visited ++ rest`, dropping
  the cycle report and inverting `? cycle` all survive.
- `lib.lists.compareLists` and `naturalSort`: inverting the empty-list cases
  and the result sign survive.
- `lib.strings.intersperse`: `length list == 1` → `!= 1`, or emptying
  `[ separator x ]`, survive.
- `lib.strings.makeSearchPath`: dropping the `":"` separator or the `"/"` join survives.
- `lib.attrsets.attrByPath`: inverting `s ? ${attr}` survives. It is only
  exercised through paths that always exist.
- `lib.versions.major`/`minor`/`patch`/`majorMinor`: the element index
  can be changed (0 → 1, ...).
- `lib.strings.escapeNixIdentifier`: emptying any keyword but `assert` in its keyword list
  survives; no test escapes a keyword.
- `lib.strings.levenshteinAtMost`: the `k <= 1`/`k <= 2` fast paths can be
  disabled or changed.
- `lib.attrsets.updateManyAttrsByPath`, `getAttrFromPath`: error messages are
  never checked (low value).

**Equivalent or low-signal mutants:**

- `lib.systems.elaborate` (424) and `systems.parse.cpuTypes`/`abis`/... are
  platform data. Most fields are never read by the tests, and many mutants
  change derived data that nothing compares. A golden test of
  `elaborate` for a few systems, against a committed JSON, would kill most.
- `lib.strings.escapeURL` (57): emptying entries of its literal list of
  unreserved characters. Tests cover a few characters, not the table.
- `lib.lists.groupBy`, and others of the form `builtins.X or (fallback)`: the
  fallback is dead on every Nix that nixpkgs supports.
- `lib.sources` (170), `customisation` (116), `filesystem`, `meta`: mostly
  `trace`/warning text, path-based functions tested elsewhere (`sources.sh`
  is coarse), and `callPackageWith`'s error-message construction.

### Module system

Mutants that `misc.nix` does not kill also run `modules.sh` (~45 s each), with
`MUTANT_TIMEOUT=180`. A timeout counts as killed, so these kill rates are an
upper bound.

| File | Mutants | Survived | After `lib-test-gaps` |
| --- | --- | --- | --- |
| `lib/modules.nix` | 822 | 182 | 128 |
| `lib/options.nix` | 212 (215 after the `mergeDefaultOption` fix) | 77 | 55 |
| `lib/types.nix` | 906 | 292 | 212 |

The last column is a rerun with the tests of
[`lib-test-gaps`](https://github.com/Princemachiavelli/nixpkgs/tree/lib-test-gaps),
which address the gaps below. [`survivors.jsonl`](survivors.jsonl) has that
rerun's survivors for the nine files in the table above, and the first run's
for the others. What survives in the module system is mostly error and warning
text, which `misc.nix` cannot see, assertions on paths that throw anyway,
deprecated types (`loaOf`) and `submoduleWith`'s type-merge internals.

**`types.nix`: `.check` is tested only through `evalModules`.** Types with a
v2 merge (`nullOr`, `either`, `listOf`, `coercedTo`, ...) check their
definitions inside `merge.v2`, so the module tests never call `.check`. It is
still public API: modules call `types.X.check v` directly. `nullOr.check`'s
`x == null || …` → `&&`, `either.check`'s `||` → `&&`, `nonEmptyStr`,
`strMatching` and `passwdEntry` with inverted checks all survive. A test that
calls `.check` on accepted and rejected values for each type would kill them.

**`types.ints` and `types.numbers` bounds are not tested at the edges.**
`between`'s `<=` → `<` and `>=` → `>` survive, as do changed widths and
ranges of `u8`, `u16`, `s8`, `s16`, `s32` (`256` → `257`, `8` → `9`),
`unsigned`/`positive` (`0` → `1`), and `numbers.between`/`nonnegative`/`positive`.
No test puts 255 and 256 into a `u8`.

**`options.nix`: the documentation path.**
- `optionAttrSetToDocList'`: the choice of `defaultText` over `default` can be
  inverted or dropped (lines 608/610), so the manual could show the wrong
  default.
- `renderOptionValue`'s detection of `literalExpression`/`literalMD`
  (`v ? _type && v ? text`) can be negated.
- `scrubOptionValue`: every type test can be negated.
- `mergeEqualOption` can return `[ ]` for two equal definitions (line 514).
  `mergeDefaultOption`'s single-definition branch is not tested either.
- `mkSinkUndeclaredOptions` is not tested.

**`modules.nix`:**
- `extendModules`: `evalModulesArgs.specialArgs // specialArgs` can be swapped,
  so which `specialArgs` wins is not tested. The order of `regularModules ++ modules`
  is not tested either.
- `unifyModuleSyntax`: the legacy `require` attribute can be dropped, and `meta`
  can be ignored (`m ? meta` negated, `addMeta` emptied).
- `mergeOptionDecls`: the conflict check for two declarations that both set
  `example` can be inverted.
- `collectModules`: `isDisabled`'s `!=` → `==` survives.
- `evalModules`'s unmatched-definition message (cut-offs of 100/3/2) and
  `throwDeclarationTypeError` are only partly checked (message text).

### Not run

`lib/gvariant.nix` (131 mutants, tested only by `modules.sh`) and
`lib/fileset/` (tested by `lib/fileset/tests.sh`, which `run.sh` does not
know yet).
