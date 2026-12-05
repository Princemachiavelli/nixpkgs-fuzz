# Minimal reproductions of what the fuzzer found in lib, one attribute each.
# Every attribute is true while the bug is present.
#
#   nix-instantiate --eval --strict --read-write-mode fuzz/repro.nix --arg nixpkgs ~/nixpkgs
{
  # The nixpkgs tree to check.
  nixpkgs,
}:
let
  lib = import (nixpkgs + "/lib");
  # U+0001, which a Nix string literal can only hold as a raw byte.
  ctrl = builtins.fromJSON ''"a\u0001b"'';
  eval = src: import (builtins.toFile "repro.nix" src);
in
{
  # toJSON writes \u0001, which Nix reads as the two characters "u0001".
  escapeNixString-control-chars = eval (lib.strings.escapeNixString ctrl) == "au0001b";
  escapeNixIdentifier-control-chars =
    builtins.attrNames (eval "{ ${lib.strings.escapeNixIdentifier ctrl} = 1; }") == [ "au0001b" ];

  # A negative number cannot start a list element: `[ -1 ]` is a syntax
  # error (a parse error, so it cannot be caught here; compare the text).
  toPretty-negative-in-list = lib.generators.toPretty { } [ (-1) ] == "[\n  -1\n]";
  renderOptionValue-negative-in-list = (lib.options.renderOptionValue [ (-1) ]).text == "[\n  -1\n]";

  # A raw CR in a Nix string literal is read as LF.
  toPretty-carriage-return = eval (lib.generators.toPretty { } "a\r") == "a\n";
  # ''-strings strip the common indentation, which here is the string's own.
  toPretty-leading-whitespace = eval (lib.generators.toPretty { } "  b\n") == "b\n";

  # Lua has \u{XXXX} but not \uXXXX: this is a Lua syntax error.
  toLua-control-chars = lib.generators.toLua { } ctrl == ''"a\u0001b"'';

  # XML parsers normalise a raw CR to LF; it must be written as &#13;.
  escapeXML-carriage-return = lib.strings.escapeXML "a\rb" == "a\rb";

  # bash rejects `['']=...`: "bad array subscript", and the array is not set.
  toShellVar-empty-key = lib.strings.toShellVar "a" { "" = "x"; } == "declare -A a=(['']=x)";

  # A part after a digit loses its capital, so camelCase input is not kept.
  toCamelCase-after-digit = lib.strings.toCamelCase "foo1Bar" == "foo1bar";

  # Only ASCII is percent-encoded; UTF-8 passes through raw.
  escapeURL-non-ascii = lib.strings.escapeURL "é" == "é";
}
