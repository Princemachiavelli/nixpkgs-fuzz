# Pure-Nix properties of lib, checked on generated cases (src/bin/lib-fuzz.rs).
#
#   nix-instantiate --eval --strict --json --read-write-mode props.nix --arg cases ./cases.json --arg lib ~/nixpkgs/lib
#
# Evaluates to the list of violations, `[ ]` when every property holds. Each
# property is checked against another implementation where there is one: Nix's
# own parser (import), builtins.match, builtins.fromJSON.
{
  # The lib/ of the nixpkgs tree under test.
  lib,
  cases,
  # Name of the one property to check; all of them when null; their names
  # when "list".
  only ? null,
}:
let
  l = import lib;
  inherit (l) strings lists attrsets generators;
  data = builtins.fromJSON (builtins.readFile cases);

  # Evaluate Nix source text.
  eval = name: src: import (builtins.toFile name src);
  tryEq = a: b: (builtins.tryEval (a == b)).value or false;
  # Prefix not containing `p`, for laws that need the separator absent.
  noSep = sep: s: sep == "" || !(strings.hasInfix sep s);

  props = {
    escapeNixString-roundtrip = c: eval "s.nix" (strings.escapeNixString c.s) == c.s;

    escapeNixIdentifier-roundtrip =
      c:
      builtins.attrNames (eval "a.nix" "{ ${strings.escapeNixIdentifier c.ident} = null; }") == [
        c.ident
      ];

    toPretty-roundtrip =
      c:
      let
        v = c.v;
      in
      eval "v.nix" (generators.toPretty { } v) == v
      && eval "v1.nix" (generators.toPretty { multiline = false; } v) == v;

    # Without negative numbers, which toPretty cannot render in a list (repro.nix).
    toPretty-roundtrip-nonneg =
      c:
      let
        nonneg =
          v:
          if builtins.isInt v && v < 0 then
            -(v + 1)
          else if builtins.isList v then
            map nonneg v
          else if builtins.isAttrs v then
            builtins.mapAttrs (_: nonneg) v
          else
            v;
        v = nonneg c.v;
      in
      eval "v.nix" (generators.toPretty { } v) == v
      && eval "v1.nix" (generators.toPretty { multiline = false; } v) == v;

    toJSON-roundtrip = c: builtins.fromJSON (generators.toJSON { } c.v) == c.v;

    escapeRegex-matches-literal =
      c:
      builtins.match (strings.escapeRegex c.s) c.s != null
      && (c.s == c.t || builtins.match (strings.escapeRegex c.s) c.t == null);

    split-concat-roundtrip =
      c:
      c.sep == "" || strings.concatStringsSep c.sep (strings.splitString c.sep c.s) == c.s;

    concat-split-roundtrip =
      c:
      c.sep == ""
      || c.strs == [ ]
      || !(lists.all (noSep c.sep) c.strs)
      || strings.splitString c.sep (strings.concatStringsSep c.sep c.strs) == c.strs;

    prefix-laws =
      c:
      strings.hasPrefix c.s (c.s + c.t)
      && strings.removePrefix c.s (c.s + c.t) == c.t
      && strings.hasSuffix c.t (c.s + c.t)
      && strings.removeSuffix c.t (c.s + c.t) == c.s
      && strings.hasInfix c.t (c.s + c.t + c.s);

    replaceString-identity = c: c.s == "" || strings.replaceString c.s c.s c.t == c.t;

    toInt-roundtrip = c: strings.toInt (toString c.i) == c.i && strings.toIntBase10 (toString c.i) == c.i;

    toInt-rejects-garbage =
      c:
      let
        r = builtins.tryEval (strings.toInt c.s);
        # what the docs promise: optional whitespace around an optionally
        # signed decimal (or a float-looking value, which must be rejected).
        intLike = builtins.match "[[:space:]]*-?[0-9]+[[:space:]]*" c.s != null;
      in
      intLike || !r.success;

    compareVersions-antisymmetric =
      c: builtins.compareVersions c.va c.vb == -(builtins.compareVersions c.vb c.va);

    versions-splitVersion-components =
      c: strings.concatStrings (l.versions.splitVersion c.va) == strings.concatStrings (builtins.splitVersion c.va);

    versions-pad-length =
      c:
      let
        r = builtins.tryEval (l.versions.pad 4 c.va);
      in
      !r.success || lists.length (builtins.splitVersion r.value) >= 4;

    sort-sorted-permutation =
      c:
      let
        s = lists.sort (a: b: a < b) c.ints;
      in
      lists.length s == lists.length c.ints
      && lists.all (x: lists.count (y: y == x) s == lists.count (y: y == x) c.ints) c.ints
      && lists.all (i: lists.elemAt s i <= lists.elemAt s (i + 1)) (
        lists.range 0 (lists.length s - 2)
      );

    sortOn-matches-sort =
      c:
      lists.sortOn (x: -x) c.ints == lists.sort (a: b: -a < -b) c.ints;

    sort-stable =
      c:
      let
        tagged = lists.imap0 (i: x: { inherit i x; }) c.ints;
        s = lists.sort (a: b: a.x < b.x) tagged;
      in
      lists.all (
        i:
        let
          a = lists.elemAt s i;
          b = lists.elemAt s (i + 1);
        in
        a.x < b.x || (a.x == b.x && a.i < b.i)
      ) (lists.range 0 (lists.length s - 2));

    unique-laws =
      c:
      let
        u = lists.unique c.ints;
      in
      lists.unique u == u && lists.all (x: lists.elem x u) c.ints && lists.allUnique u;

    take-drop = c: lists.take 3 c.ints ++ lists.drop 3 c.ints == c.ints;

    reverse-involution = c: lists.reverseList (lists.reverseList c.ints) == c.ints;

    sublist-matches-take-drop = c: lists.sublist 2 3 c.ints == lists.take 3 (lists.drop 2 c.ints);

    commonPrefix-is-prefix =
      c:
      let
        p = lists.commonPrefix c.ints (lists.reverseList c.ints);
      in
      lists.take (lists.length p) c.ints == p;

    partition-complete =
      c:
      let
        p = lists.partition (x: x > 0) c.ints;
      in
      lists.length p.right + lists.length p.wrong == lists.length c.ints
      && lists.all (x: x > 0) p.right
      && lists.all (x: x <= 0) p.wrong;

    attrByPath-laws =
      c:
      let
        path = [
          c.ident
          c.s
        ];
      in
      attrsets.getAttrFromPath path (attrsets.setAttrByPath path c.v) == c.v
      && attrsets.hasAttrByPath path (attrsets.setAttrByPath path c.v)
      && attrsets.attrByPath path c.i { } == c.i;

    recursiveUpdate-identity =
      c:
      !(builtins.isAttrs c.v)
      || (attrsets.recursiveUpdate c.v { } == c.v && attrsets.recursiveUpdate { } c.v == c.v);

    escapeXML-no-metachars =
      c: builtins.match ".*[<>\"'].*" (strings.escapeXML c.s) == null;

    escapeURL-safe-set =
      c: builtins.match "[A-Za-z0-9._~%-]*" (strings.escapeURL c.s) != null;

    sanitizeDerivationName-valid =
      c:
      let
        n = strings.sanitizeDerivationName c.s;
      in
      # builtins.derivation rejects invalid names when the path is computed.
      (builtins.tryEval (builtins.derivation {
        name = n;
        system = "x";
        builder = "x";
      }).drvPath).success;

    normalizePath-idempotent = c: strings.normalizePath (strings.normalizePath c.s) == strings.normalizePath c.s;

    toCamelCase-idempotent = c: strings.toCamelCase (strings.toCamelCase c.s) == strings.toCamelCase c.s;

    isValidPosixName-matches-regex =
      c:
      strings.isValidPosixName c.ident == (builtins.match "[a-zA-Z_][a-zA-Z0-9_]*" c.ident != null);
  };

  # One record per violated property: how many cases broke it, and the first.
  check =
    name: f:
    let
      failing = lists.filter (
        i:
        let
          r = builtins.tryEval (f (lists.elemAt data.cases i));
        in
        !(r.success && r.value == true)
      ) (lists.range 0 (lists.length data.cases - 1));
      first = lists.head failing;
    in
    lists.optional (failing != [ ]) {
      property = name;
      seed = data.seed;
      failures = lists.length failing;
      inherit first;
      input = lists.elemAt data.cases first;
    };
in
if only == "list" then
  builtins.attrNames props
else
  lists.concatLists (
    attrsets.mapAttrsToList check (if only == null then props else { ${only} = props.${only}; })
  )
