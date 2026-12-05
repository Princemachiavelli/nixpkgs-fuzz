//! Seeded generator of hostile inputs for the lib property suites (fuzz/).
//!
//!   lib-fuzz SEED COUNT      JSON on stdout
//!
//! The output is read by Nix with builtins.fromJSON, so it can carry any
//! string Nix can hold (everything but NUL) without depending on a Nix string
//! escaper, which is itself under test. The same SEED always gives the same
//! cases, so a failure is reproducible from its seed alone.

use serde_json::{json, Map, Value};
use std::env;

struct Rng(u64);

impl Rng {
    // splitmix64
    fn next(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9e3779b97f4a7c15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xbf58476d1ce4e5b9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94d049bb133111eb);
        z ^ (z >> 31)
    }
    fn below(&mut self, n: usize) -> usize {
        (self.next() % n as u64) as usize
    }
    fn pick<'a, T>(&mut self, xs: &'a [T]) -> &'a T {
        &xs[self.below(xs.len())]
    }
}

/// Fragments that have broken quoting somewhere before: shell, Nix string
/// syntax, regex, INI/TOML/YAML structure, plist/XML, substitute's @var@.
const NASTY: &[&str] = &[
    "'",
    "\"",
    "\\",
    "$",
    "`",
    "!",
    "*",
    "?",
    "[",
    "]",
    "{",
    "}",
    "(",
    ")",
    "<",
    ">",
    "|",
    "&",
    ";",
    "#",
    "~",
    "=",
    ":",
    ",",
    ".",
    "-",
    "--",
    "-x",
    " ",
    "  ",
    "\t",
    "\n",
    "\r",
    "\r\n",
    "${",
    "${x}",
    "$x",
    "$(id)",
    "''",
    "''$",
    "'''",
    "\\$",
    "''\\",
    "@",
    "@out@",
    "@x@",
    "%",
    "%s",
    "\\n",
    "\\0",
    "^",
    "+",
    "\u{1}",
    "\u{1b}[0m",
    "\u{7f}",
    "é",
    "ß",
    "İ",
    "日本",
    "\u{200b}",
    "\u{202e}",
    "\u{feff}",
    "🦀",
    "\u{10ffff}",
    "true",
    "null",
    "yes",
    "0x1",
    "1e3",
    "-1",
    "[a]",
    "[[a]]",
    "a.b",
    "\"a\"",
    "<!--",
    "]]>",
    "&amp;",
    "key = value",
];

fn string(r: &mut Rng) -> String {
    let len = r.below(8);
    let mut s = String::new();
    for _ in 0..len {
        match r.below(3) {
            0 => s.push_str(r.pick(NASTY)),
            1 => s.push(*r.pick(&['a', 'b', 'Z', '0', '9', '_', '-', '.', '/'])),
            _ => {
                // any scalar value but NUL
                let c = loop {
                    if let Some(c) = char::from_u32((r.next() % 0x11_0000) as u32) {
                        if c != '\0' && !(0xd800..0xe000).contains(&(c as u32)) {
                            break c;
                        }
                    }
                };
                s.push(c);
            }
        }
    }
    s
}

fn ident(r: &mut Rng) -> String {
    // Mostly valid shell/Nix identifiers, sometimes not.
    if r.below(4) == 0 {
        return string(r);
    }
    let first = ['a', 'b', 'x', '_', 'Z'];
    let rest = ['a', 'b', '0', '9', '_', 'Z', '\'', '-'];
    let mut s = r.pick(&first).to_string();
    for _ in 0..r.below(6) {
        s.push(*r.pick(&rest));
    }
    s
}

fn int(r: &mut Rng) -> i64 {
    match r.below(4) {
        0 => *r.pick(&[
            0,
            1,
            -1,
            i64::MAX,
            i64::MIN,
            i64::MAX - 1,
            i64::MIN + 1,
            255,
            256,
        ]),
        1 => r.next() as i64,
        _ => (r.below(2001) as i64) - 1000,
    }
}

fn value(r: &mut Rng, depth: u32) -> Value {
    match r.below(if depth == 0 { 4 } else { 6 }) {
        0 => json!(string(r)),
        1 => json!(int(r)),
        2 => json!(r.below(2) == 0),
        3 => Value::Null,
        4 => Value::Array((0..r.below(4)).map(|_| value(r, depth - 1)).collect()),
        _ => {
            let mut m = Map::new();
            for _ in 0..r.below(4) {
                m.insert(ident(r), value(r, depth - 1));
            }
            Value::Object(m)
        }
    }
}

fn version(r: &mut Rng) -> String {
    let parts = 1 + r.below(4);
    (0..parts)
        .map(|_| match r.below(5) {
            0 => r
                .pick(&["pre", "rc1", "alpha", "", "0", "00", "a1"])
                .to_string(),
            _ => r.below(20).to_string(),
        })
        .collect::<Vec<_>>()
        .join(*r.pick(&[".", ".", ".", "-", "_"]))
}

fn main() {
    let args: Vec<String> = env::args().collect();
    let (seed, n) = match (
        args.get(1).map(|s| s.parse()),
        args.get(2).map(|s| s.parse()),
    ) {
        (Some(Ok(s)), Some(Ok(n))) => (s, n),
        _ => {
            eprintln!("usage: lib-fuzz SEED COUNT");
            std::process::exit(1)
        }
    };
    let mut r = Rng(seed);
    let r = &mut r;
    let cases: Vec<Value> = (0..n)
        .map(|_| {
            json!({
                "s": string(r),
                "t": string(r),
                "sep": string(r),
                "strs": (0..r.below(5)).map(|_| string(r)).collect::<Vec<_>>(),
                "ident": ident(r),
                "i": int(r),
                "ints": (0..r.below(8)).map(|_| (r.below(21) as i64) - 10).collect::<Vec<_>>(),
                "v": value(r, 3),
                "attrs": (0..r.below(4)).map(|_| (ident(r), json!(string(r)))).collect::<Map<_, _>>(),
                "va": version(r),
                "vb": version(r),
                "vc": version(r),
            })
        })
        .collect();
    println!("{}", json!({ "seed": seed, "cases": cases }));
}
