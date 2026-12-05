# Minimal reproductions of what the fuzzer found in build-support. Each
# attribute fails to build while its bug is present.
#
#   nix-build fuzz/build-repro.nix --arg nixpkgs ~/nixpkgs -A <name>
{
  # The nixpkgs tree to check.
  nixpkgs,
}:
with import nixpkgs { };
{
  # Nix writes a top-level string-valued attrset of a structured-attrs
  # derivation into .attrs.sh as a bash associative array: ['']='a' is a
  # "bad array subscript".
  formats-json-empty-key = (formats.json { }).generate "x.json" { "" = "a"; };

  # The shell wrapper writes `exec -a "<argv0>"` unescaped: unexpected EOF.
  makeWrapper-argv0-quote = runCommand "argv0" { nativeBuildInputs = [ makeWrapper ]; } ''
    makeWrapper ${coreutils}/bin/true $out --argv0 'a"b'
    $out
  '';

  # -Werror makes gcc's -Wbidi-chars fatal for U+202E in a C string literal.
  makeBinaryWrapper-bidi = runCommandCC "bidi" { nativeBuildInputs = [ makeBinaryWrapper ]; } ''
    makeBinaryWrapper ${coreutils}/bin/true $out --set X $'‮'
  '';
}
