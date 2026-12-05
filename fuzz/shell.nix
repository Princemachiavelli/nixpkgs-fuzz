# Renders lib's generators and escapers on generated cases, for check.py to
# read back with the program each output is meant for (bash, git, lua, Python's
# configparser, plistlib, xml and urllib).
#
# Evaluates to a list of { prop, case, out, expect }: `out` is what lib
# produced, `expect` what the consumer must read back from it.
{
  # The lib/ of the nixpkgs tree under test.
  lib,
  cases,
}:
let
  l = import lib;
  inherit (l) strings lists attrsets generators;
  data = builtins.fromJSON (builtins.readFile cases);

  # A section/key name git config accepts: alphanumerics and '-', starting with a letter.
  gitName = s: strings.toLower ("k" + strings.concatStrings (builtins.match "([A-Za-z0-9-]*).*" (strings.replaceStrings [ "_" "'" ] [ "-" "-" ] s)));
  isAscii = s: builtins.match "[\t\n\r -~]*" s != null;
  # Characters XML 1.0 can carry at all.
  xmlChars = s: builtins.match "[^\x01-\x08\x0b\x0c\x0e-\x1f]*" s != null;
  plistable =
    v:
    if builtins.isAttrs v then
      lists.all plistable (builtins.attrValues v)
    else if builtins.isList v then
      lists.all plistable v
    else
      v != null && (!builtins.isString v || xmlChars v);

  perCase =
    c:
    let
      gnuAttrs = attrsets.mapAttrs' (k: v: attrsets.nameValuePair (gitName k) v) c.attrs // {
        flag = true;
        off = false;
        n = c.i;
        many = c.strs;
      };
      plainINI = attrsets.filterAttrs (
        k: v:
        builtins.match "[A-Za-z0-9_.-]+" k != null
        && builtins.match "([^\n\r\t ]([^\n\r]*[^\n\r\t ])?)?" v != null
      ) c.attrs;
    in
    [
      {
        prop = "escapeShellArgs";
        out = "for a in ${strings.escapeShellArgs c.strs}; do printf '%s\\0' \"$a\"; done";
        expect = c.strs;
      }
      {
        prop = "escapeShellArg";
        out = "printf '%s\\0' ${strings.escapeShellArg c.s}";
        expect = [ c.s ];
      }
      {
        prop = "toShellVars";
        out = strings.toShellVars {
          v_s = c.s;
          v_l = c.strs;
          v_a = c.attrs;
        };
        expect = {
          v_s = c.s;
          v_l = c.strs;
          v_a = c.attrs;
        };
      }
      # bash has no empty associative array subscript; without that key.
      {
        prop = "toShellVars-nonempty-keys";
        out = strings.toShellVar "v_a" (removeAttrs c.attrs [ "" ]);
        expect = removeAttrs c.attrs [ "" ];
      }
      {
        prop = "toCommandLineShellGNU";
        out = "printf '%s\\0' ${l.cli.toCommandLineShellGNU { } gnuAttrs}";
        expect = l.cli.toCommandLineGNU { } gnuAttrs;
      }
      {
        prop = "toGitINI";
        out = generators.toGitINI {
          ${gitName c.ident} = attrsets.mapAttrs' (k: attrsets.nameValuePair (gitName k)) c.attrs;
        };
        expect = {
          ${gitName c.ident} = attrsets.mapAttrs' (k: attrsets.nameValuePair (gitName k)) c.attrs;
        };
      }
      {
        prop = "toINI";
        out = generators.toINI { } { ${gitName c.ident} = c.attrs; };
        expect = {
          ${gitName c.ident} = c.attrs;
        };
      }
      # INI has no escapes; keys and values that need none.
      {
        prop = "toINI-plain";
        out = generators.toINI { } { ${gitName c.ident} = plainINI; };
        expect = {
          ${gitName c.ident} = plainINI;
        };
      }
      {
        prop = "toLua";
        out = "return ${generators.toLua { } c.s}";
        expect = c.s;
      }
      {
        prop = "escapeURL";
        out = strings.escapeURL c.s;
        expect = c.s;
      }
    ]
    ++ lists.optional (xmlChars c.s) {
      prop = "escapeXML";
      out = "<a>${strings.escapeXML c.s}</a>";
      expect = c.s;
    }
    ++ lists.optional (plistable c.v) {
      prop = "toPlist";
      out = generators.toPlist { escape = true; } c.v;
      expect = c.v;
    };

  # Each check is evaluated on its own, so one that throws only loses itself.
  safe =
    i: x:
    let
      r = builtins.tryEval (builtins.deepSeq x x);
    in
    if r.success then x // { case = i; } else x // { case = i; out = null; threw = true; };
in
lists.concatLists (
  lists.imap0 (
    i: c: map (safe i) (perCase c)
  ) data.cases
)
