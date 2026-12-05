"""Read back what shell.nix rendered, with the program each output is for.

    python3 check.py SEED < rendered.json

Prints one JSON line per property that some case violated: how many cases,
and the first one's output, expectation and what was read back.
"""

import configparser
import json
import plistlib
import re
import subprocess
import sys
import tempfile
import urllib.parse
import xml.etree.ElementTree as ET


def bash(script):
    r = subprocess.run(["bash", "-c", script], capture_output=True, timeout=10)
    if r.returncode != 0:
        raise RuntimeError(r.stderr.decode(errors="replace").strip())
    return r.stdout.decode("utf-8", errors="surrogateescape")


def nul_list(script):
    out = bash(script)
    return out.split("\0")[:-1]


def shell_vars(script):
    # Print each variable as JSON from inside bash, through jq-free means:
    # NUL-separate everything and rebuild here.
    out = bash(
        script
        + """
printf '%s\\0' "$v_s"
printf '%s\\0' "${#v_l[@]}" "${v_l[@]}"
for k in "${!v_a[@]}"; do printf '%s\\0%s\\0' "$k" "${v_a[$k]}"; done
"""
    ).split("\0")[:-1]
    n = int(out[1])
    rest = out[2 + n :]
    return {
        "v_s": out[0],
        "v_l": out[2 : 2 + n],
        "v_a": dict(zip(rest[::2], rest[1::2])),
    }


def shell_assoc(script):
    out = bash(
        script
        + """
for k in "${!v_a[@]}"; do printf '%s\\0%s\\0' "$k" "${v_a[$k]}"; done
"""
    ).split("\0")[:-1]
    return dict(zip(out[::2], out[1::2]))


def git_ini(text):
    with tempfile.NamedTemporaryFile("w", suffix=".ini", encoding="utf-8") as f:
        f.write(text)
        f.flush()
        r = subprocess.run(
            ["git", "config", "--file", f.name, "--list", "--null"],
            capture_output=True,
            timeout=10,
        )
    if r.returncode != 0:
        raise RuntimeError(r.stderr.decode(errors="replace").strip())
    result = {}
    for entry in r.stdout.decode("utf-8", errors="surrogateescape").split("\0")[:-1]:
        key, _, value = entry.partition("\n")
        section, _, name = key.rpartition(".")
        result.setdefault(section, {})[name] = value
    return result


def ini(text):
    p = configparser.RawConfigParser(strict=False)
    p.optionxform = str
    p.read_string(text)
    return {s: dict(p[s]) for s in p.sections()}


def lua(src):
    r = subprocess.run(
        ["lua", "-e", "io.write((dofile(...)))", "/dev/stdin"],
        input=src.encode(),
        capture_output=True,
        timeout=10,
    )
    if r.returncode != 0:
        raise RuntimeError(r.stderr.decode(errors="replace").strip())
    return r.stdout.decode("utf-8", errors="surrogateescape")


def url(out):
    if not re.fullmatch(r"[A-Za-z0-9._~%-]*", out):
        raise RuntimeError("unescaped characters outside the unreserved set")
    return urllib.parse.unquote(out, errors="strict")


def xml(out):
    return ET.fromstring(out.encode()).text or ""


def plist(out):
    return plistlib.loads(out.encode())


def git_expect(e):
    # An empty section has no entries to list.
    return {k: v for k, v in e.items() if v}


READERS = {
    "escapeShellArgs": nul_list,
    "escapeShellArg": nul_list,
    "toShellVars": shell_vars,
    "toShellVars-nonempty-keys": shell_assoc,
    "toCommandLineShellGNU": nul_list,
    "toGitINI": git_ini,
    "toINI": ini,
    "toINI-plain": ini,
    "toLua": lua,
    "escapeURL": url,
    "escapeXML": xml,
    "toPlist": plist,
}
EXPECT = {"toGitINI": git_expect}


def main():
    seed = int(sys.argv[1])
    failed = {}
    for c in json.load(sys.stdin):
        prop = c["prop"]
        expect = EXPECT.get(prop, lambda e: e)(c["expect"])
        if c.get("threw"):
            got = "lib threw"
        else:
            try:
                got = READERS[prop](c["out"])
            except Exception as e:
                got = f"{type(e).__name__}: {e}"
        if got != expect:
            f = failed.setdefault(
                prop,
                {"property": prop, "seed": seed, "failures": 0, "first": c["case"],
                 "out": c["out"], "expect": expect, "got": got},
            )
            f["failures"] += 1
    for f in failed.values():
        print(json.dumps(f, ensure_ascii=False, default=str))


main()
