//! Source-level mutation operators for Nix files, built on rnix.
//!
//!   lib-mutants list FILE          one JSON object per mutant on stdout
//!   lib-mutants apply FILE ID      the mutated source of mutant ID on stdout
//!
//! Each mutant is a single splice of the original text. Mutants whose result
//! does not reparse cleanly are dropped, so every mutant is valid Nix syntax.

use rnix::{NodeOrToken, SyntaxKind::*, SyntaxNode, TextRange};
use serde::Serialize;
use std::{env, fs, process::exit};

#[derive(Serialize)]
struct Mutant {
    id: usize,
    line: usize,
    col: usize,
    op: &'static str,
    orig: String,
    repl: String,
    /// Attribute path of the enclosing bindings, outermost first.
    scope: String,
    #[serde(skip)]
    range: TextRange,
}

fn trunc(s: &str) -> String {
    let s = s.split_whitespace().collect::<Vec<_>>().join(" ");
    if s.chars().count() > 60 {
        s.chars().take(57).collect::<String>() + "..."
    } else {
        s
    }
}

fn scope_of(node: &SyntaxNode) -> String {
    let mut parts: Vec<String> = node
        .ancestors()
        .filter(|n| n.kind() == NODE_ATTRPATH_VALUE)
        .filter_map(|n| n.children().find(|c| c.kind() == NODE_ATTRPATH))
        .map(|p| p.text().to_string())
        .collect();
    parts.reverse();
    parts.join("/")
}

/// Whether the node sits in an attribute name, where a literal is not a value.
fn in_attrpath(node: &SyntaxNode) -> bool {
    node.ancestors()
        .any(|n| matches!(n.kind(), NODE_ATTRPATH | NODE_INHERIT))
}

fn candidates(src: &str, root: &SyntaxNode) -> Vec<(TextRange, &'static str, String, SyntaxNode)> {
    let mut out = Vec::new();
    let mut push =
        |r: TextRange, op, repl: String, n: &SyntaxNode| out.push((r, op, repl, n.clone()));
    for el in root.descendants_with_tokens() {
        match el {
            NodeOrToken::Token(t) => {
                let parent = t.parent().unwrap();
                let binop = parent.kind() == NODE_BIN_OP;
                let swap = match t.kind() {
                    TOKEN_EQUAL => Some(("eq", "!=")),
                    TOKEN_NOT_EQUAL => Some(("neq", "==")),
                    TOKEN_LESS => Some(("lt", "<=")),
                    TOKEN_LESS_OR_EQ => Some(("le", "<")),
                    TOKEN_MORE => Some(("gt", ">=")),
                    TOKEN_MORE_OR_EQ => Some(("ge", ">")),
                    TOKEN_AND_AND => Some(("and", "||")),
                    TOKEN_OR_OR => Some(("or", "&&")),
                    TOKEN_IMPLICATION => Some(("impl", "&&")),
                    TOKEN_ADD if binop => Some(("add", "-")),
                    TOKEN_SUB if binop => Some(("sub", "+")),
                    TOKEN_MUL => Some(("mul", "/")),
                    TOKEN_DIV => Some(("div", "*")),
                    _ => None,
                };
                if let Some((op, repl)) = swap {
                    push(t.text_range(), op, repl.into(), &parent);
                }
                if t.kind() == TOKEN_INTEGER && !in_attrpath(&parent) {
                    if let Ok(n) = t.text().parse::<i64>() {
                        push(t.text_range(), "int+1", (n + 1).to_string(), &parent);
                        if n != 0 {
                            push(t.text_range(), "int0", "0".into(), &parent);
                        }
                    }
                }
            }
            NodeOrToken::Node(n) => {
                let r = n.text_range();
                let kids: Vec<SyntaxNode> = n.children().collect();
                match n.kind() {
                    NODE_IDENT if !in_attrpath(&n) => match n.text().to_string().as_str() {
                        "true" => push(r, "true", "false".into(), &n),
                        "false" => push(r, "false", "true".into(), &n),
                        _ => {}
                    },
                    NODE_BIN_OP if kids.len() == 2 => {
                        let op = n
                            .children_with_tokens()
                            .filter_map(|e| e.into_token())
                            .find(|t| !matches!(t.kind(), TOKEN_WHITESPACE | TOKEN_COMMENT));
                        let (a, b) = (kids[0].text().to_string(), kids[1].text().to_string());
                        match op.map(|t| t.kind()) {
                            Some(TOKEN_UPDATE) => {
                                push(r, "update-swap", format!("{b} // {a}"), &n);
                                push(r, "update-lhs", format!("({a})"), &n);
                                push(r, "update-rhs", format!("({b})"), &n);
                            }
                            Some(TOKEN_CONCAT) => {
                                push(r, "concat-swap", format!("{b} ++ {a}"), &n);
                                push(r, "concat-lhs", format!("({a})"), &n);
                                push(r, "concat-rhs", format!("({b})"), &n);
                            }
                            Some(TOKEN_ADD) if a.starts_with('"') || b.starts_with('"') => {
                                push(r, "strcat-lhs", format!("({a})"), &n);
                                push(r, "strcat-rhs", format!("({b})"), &n);
                            }
                            _ => {}
                        }
                    }
                    NODE_IF_ELSE if !kids.is_empty() => {
                        let c = &kids[0];
                        push(c.text_range(), "if-negate", format!("!({})", c.text()), &n);
                    }
                    NODE_UNARY_OP if kids.len() == 1 => {
                        push(r, "unary-drop", format!("({})", kids[0].text()), &n);
                    }
                    NODE_HAS_ATTR => push(r, "has-negate", format!("(!({}))", n.text()), &n),
                    NODE_ASSERT if kids.len() == 2 => {
                        push(r, "assert-drop", kids[1].text().to_string(), &n);
                    }
                    NODE_SELECT if n.children_with_tokens().any(|e| e.kind() == TOKEN_OR) => {
                        if let Some(d) = kids.last() {
                            push(r, "or-default", format!("({})", d.text()), &n);
                            let start = kids[0].text_range().start();
                            let path_end = kids[1].text_range().end();
                            let sel = &src[usize::from(start)..usize::from(path_end)];
                            push(r, "or-drop", format!("({sel})"), &n);
                        }
                    }
                    NODE_STRING if !in_attrpath(&n) && u32::from(n.text().len()) > 2 => {
                        push(r, "str-empty", "\"\"".into(), &n);
                    }
                    NODE_LIST if !kids.is_empty() => push(r, "list-empty", "[ ]".into(), &n),
                    _ => {}
                }
            }
        }
    }
    out
}

fn splice(src: &str, r: TextRange, repl: &str) -> String {
    let (s, e) = (usize::from(r.start()), usize::from(r.end()));
    format!("{}{}{}", &src[..s], repl, &src[e..])
}

fn mutants(src: &str) -> Vec<Mutant> {
    let parse = rnix::Root::parse(src);
    if !parse.errors().is_empty() {
        eprintln!("input does not parse: {:?}", parse.errors());
        exit(2);
    }
    let root = parse.syntax();
    let line_starts: Vec<usize> = std::iter::once(0)
        .chain(src.match_indices('\n').map(|(i, _)| i + 1))
        .collect();
    let mut out = Vec::new();
    for (range, op, repl, node) in candidates(src, &root) {
        if !rnix::Root::parse(&splice(src, range, &repl))
            .errors()
            .is_empty()
        {
            continue;
        }
        let off = usize::from(range.start());
        let line = line_starts.partition_point(|&s| s <= off);
        out.push(Mutant {
            id: out.len(),
            line,
            col: off - line_starts[line - 1] + 1,
            op,
            orig: trunc(&src[off..usize::from(range.end())]),
            repl: trunc(&repl),
            scope: scope_of(&node),
            range,
        });
    }
    out
}

fn usage() -> ! {
    eprintln!("usage: lib-mutants list FILE | apply FILE ID");
    exit(1)
}

fn main() {
    let args: Vec<String> = env::args().collect();
    if args.len() < 3 {
        usage();
    }
    let src = fs::read_to_string(&args[2]).unwrap_or_else(|e| {
        eprintln!("{}: {e}", args[2]);
        exit(1)
    });
    let ms = mutants(&src);
    match (args[1].as_str(), args.get(3)) {
        ("list", None) => {
            for m in &ms {
                println!("{}", serde_json::to_string(m).unwrap());
            }
        }
        ("apply", Some(id)) => {
            let m = id
                .parse::<usize>()
                .ok()
                .and_then(|i| ms.get(i))
                .unwrap_or_else(|| usage());
            print!("{}", splice(&src, m.range, &m.repl));
        }
        _ => usage(),
    }
}
