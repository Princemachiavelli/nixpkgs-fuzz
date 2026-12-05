"""Compare what build.nix built with what it was given.

    python3 buildcheck.py SEED WORKDIR

WORKDIR holds out (the batch), sh and bin (the wrappers), expect.json, and replaced.json/app.json (the
per-case derivations, built or not). Prints one JSON line per violated
property, as check.py does.
"""

import json
import os
import subprocess
import sys
import tomllib

import yaml

seed, work = int(sys.argv[1]), sys.argv[2]
failed = {}


def report(prop, case, **detail):
    f = failed.setdefault(
        prop, {"property": prop, "seed": seed, "failures": 0, "first": case, **detail}
    )
    f["failures"] += 1


def read(path):
    try:
        with open(path, "rb") as f:
            return f.read().decode("utf-8", errors="surrogateescape")
    except FileNotFoundError:
        return None


def parse_printer(out):
    if out is None:
        return None
    parts = out.split("\0")[:-1]
    if "--env--" not in parts:
        return {"raw": out}
    i = parts.index("--env--")
    env = dict(p.split("=", 1) for p in parts[i + 1 :])
    return {"argv0": parts[0], "args": parts[1:i], "env": env}


expect = json.load(open(f"{work}/expect.json"))
derivs = {a: json.load(open(f"{work}/{a}.json")) for a in ("replaced", "app", "formats")}

for e in expect:
    i = e["case"]
    d = f"{work}/out/{i}"
    sh = parse_printer(read(f"{work}/sh/{i}/run.out"))
    bn = parse_printer(read(f"{work}/bin/{i}/run.out"))
    # An empty --argv0 leaves argv[0] alone in both wrappers.
    want = {"argv0": e["ident"], "args": e["args"], "env": e["env"]}
    if e["ident"] == "":
        want["argv0"] = (sh or {}).get("argv0")

    if sh != want:
        report("makeWrapper", i, input=e, got=sh,
               stderr=(read(f"{work}/sh/{i}/wrap.err") or "") + (read(f"{work}/sh/{i}/run.err") or ""))
    if bn != {**want, "argv0": want["argv0"] if e["ident"] else (bn or {}).get("argv0")}:
        report("makeBinaryWrapper", i, input=e, got=bn,
               stderr=(read(f"{work}/bin/{i}/wrap.err") or "") + (read(f"{work}/bin/{i}/run.err") or ""))
    if sh != bn:
        report("makeWrapper-vs-binary", i, input=e, sh=sh, bin=bn)

    if read(f"{d}/text.out") != e["s"]:
        report("writeText", i, expect=e["s"], got=read(f"{d}/text.out"))

    for fmt, v in e["formats"].items():
        text = read(derivs["formats"][f"{i}.{fmt}"]["out"])
        if text is None:
            report(f"formats.{fmt}", i, value=v, got="build failed")
            continue
        try:
            got = {"json": json.loads, "yaml": yaml.safe_load, "toml": tomllib.loads}[fmt](text)
        except Exception as ex:
            got = f"{type(ex).__name__}: {ex}"
        if got != v:
            report(f"formats.{fmt}", i, value=v, text=text, got=got)

    r = derivs["replaced"][str(i)]["out"]
    got = read(r)
    if got != e["replaced"]:
        report("replaceVars", i, s=e["s"], t=e["t"], got=got if got is not None else "build failed")

    a = derivs["app"][str(i)]["out"]
    if os.path.exists(a):
        p = subprocess.run([f"{a}/bin/fuzz-app"], capture_output=True, env={})
        got = p.stdout.decode("utf-8", errors="surrogateescape").split("\0")[:-1]
    else:
        got = "build failed"
    if got != e["app"]:
        report("writeShellApplication-runtimeEnv", i, expect=e["app"], got=got)

for f in failed.values():
    print(json.dumps(f, ensure_ascii=False, default=str))
