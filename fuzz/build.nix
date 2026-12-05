# build-support under generated inputs: each case builds, in one derivation,
# the outputs of makeWrapper, makeBinaryWrapper, writeText, replaceVars,
# writeShellApplication and pkgs.formats, for check.py to compare with what
# they were given.
#
#   nix-build build.nix --arg nixpkgs ~/nixpkgs --arg cases ./cases.json -A out
#   nix-instantiate --eval --strict --json build.nix --arg nixpkgs ~/nixpkgs --arg cases ./cases.json -A expect
{
  # The nixpkgs tree under test.
  nixpkgs,
  cases,
  # Builds are slower than evaluations; only the first `limit` cases.
  limit ? 40,
}:
let
  pkgs = import nixpkgs { config = { }; overlays = [ ]; };
  inherit (pkgs) lib;
  data = builtins.fromJSON (builtins.readFile cases);
  all = lib.take limit data.cases;

  # Prints its argv, then the FUZZ_ variables of its environment, each
  # NUL-terminated.
  printer = pkgs.runCommandCC "fuzz-printer" { } ''
    cat > p.c <<'EOF'
    #include <stdio.h>
    #include <string.h>
    extern char **environ;
    int main(int argc, char **argv) {
      for (int i = 0; i < argc; i++) { fputs(argv[i], stdout); putchar(0); }
      fputs("--env--", stdout); putchar(0);
      for (char **e = environ; *e; e++)
        if (!strncmp(*e, "FUZZ_", 5)) { fputs(*e, stdout); putchar(0); }
      return 0;
    }
    EOF
    $CC -O1 -o $out p.c
  '';

  isEnvSafe = s: builtins.match "[^=]*" s != null;
  # Values formats.* can represent: no nulls for TOML/INI.
  noNull =
    v:
    if builtins.isAttrs v then
      lib.all noNull (builtins.attrValues v)
    else if builtins.isList v then
      lib.all noNull v
    else
      v != null;

  perCase =
    i: c:
    let
      wrapArgs = [
        "--set"
        "FUZZ_S"
        c.s
        "--set-default"
        "FUZZ_D"
        c.t
        "--add-flag"
        c.s
        "--append-flag"
        c.t
        "--argv0"
        c.ident
      ];
      runArgs = c.strs;
      template = pkgs.writeText "template" "<@fuzz_a@|@fuzz_b@>";
      formats = lib.filterAttrs (_: f: f.ok) {
        json = {
          ok = builtins.isAttrs c.v;
          gen = (pkgs.formats.json { }).generate "v.json" c.v;
        };
        yaml = {
          ok = builtins.isAttrs c.v;
          gen = (pkgs.formats.yaml { }).generate "v.yaml" c.v;
        };
        toml = {
          ok = builtins.isAttrs c.v && noNull c.v;
          gen = (pkgs.formats.toml { }).generate "v.toml" c.v;
        };
      };
    in
    {
      # Run in a derivation whose only wrapper hook is the one under test:
      # makeBinaryWrapper's hook also defines makeWrapper.
      wrap = ''
        mkdir -p $out/${toString i}
        cd $out/${toString i}
        (makeWrapper ${printer} wrapped ${lib.escapeShellArgs wrapArgs}) 2> wrap.err || true
        if [ -x wrapped ]; then env -i ./wrapped ${lib.escapeShellArgs runArgs} > run.out 2> run.err || true; fi
      '';
      script = ''
        mkdir -p $out/${toString i}
        cd $out/${toString i}
        cp ${pkgs.writeText "fuzz-text" c.s} text.out
      '';
      # Built separately, since they are expected to fail on some inputs.
      formats = lib.mapAttrs (_: f: f.gen) formats;
      replaced = pkgs.replaceVars template {
        fuzz_a = c.s;
        fuzz_b = c.t;
      };
      app = pkgs.writeShellApplication {
        name = "fuzz-app";
        runtimeEnv = {
          FUZZ_S = c.s;
          FUZZ_L = c.strs;
        };
        text = ''
          printf '%s\0' "$FUZZ_S" "''${FUZZ_L[@]}"
        '';
      };
      expect = {
        case = i;
        inherit (c) s t ident;
        args = [ c.s ] ++ runArgs ++ [ c.t ];
        env = {
          FUZZ_S = c.s;
          FUZZ_D = c.t;
        };
        envSafe = isEnvSafe c.s && isEnvSafe c.t;
        replaced = "<${c.s}|${c.t}>";
        app = [ c.s ] ++ c.strs;
        formats = lib.mapAttrs (_: _: c.v) formats;
      };
    };

  results = lib.imap0 perCase all;
in
{
  out = pkgs.runCommand "fuzz-build-${toString data.seed}" { } (
    lib.concatMapStrings (r: r.script) results
  );
  sh = pkgs.runCommand "fuzz-makeWrapper-${toString data.seed}" {
    nativeBuildInputs = [ pkgs.makeWrapper ];
  } (lib.concatMapStrings (r: r.wrap) results);
  bin = pkgs.runCommandCC "fuzz-makeBinaryWrapper-${toString data.seed}" {
    nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
  } (lib.concatMapStrings (r: r.wrap) results);

  # Each its own derivation, so one failing build only loses itself.
  replaced = lib.listToAttrs (lib.imap0 (i: r: lib.nameValuePair (toString i) r.replaced) results);
  app = lib.listToAttrs (lib.imap0 (i: r: lib.nameValuePair (toString i) r.app) results);
  formats = lib.listToAttrs (
    lib.concatLists (
      lib.imap0 (
        i: r: lib.mapAttrsToList (n: lib.nameValuePair "${toString i}.${n}") r.formats
      ) results
    )
  );

  expect = map (r: r.expect) results;
}
