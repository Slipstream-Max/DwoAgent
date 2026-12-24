//! Bounded structural validation at the write boundary. The Flutter
//! renderer owns expression evaluation, form rules and live data sources.
//! The arity catalog is generated from the actual Flutter registries.
use super::openui::OpenUiState;
use anyhow::{Context, Result, bail, ensure};
use regex::Regex;
use serde_json::Value;
use std::collections::{HashMap, HashSet};
use std::sync::LazyLock;

type Catalog = HashMap<String, HashMap<String, [usize; 2]>>;
static LIBRARIES: LazyLock<Catalog> = LazyLock::new(|| {
    serde_json::from_str(include_str!("genui_components.json")).expect("generated Genui catalog")
});
static TOKENS: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r#""(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*'|//|[$@]?[a-zA-Z_][a-zA-Z_0-9]*|(?:\d*\.)?\d+(?:[eE][+-]?\d+)?|==|!=|>=|<=|&&|\|\||\S"#).unwrap()
});
fn name(s: &str) -> bool {
    s.starts_with(|c: char| c.is_ascii_alphabetic() || c == '_')
}

fn arity(root: &str, call: &str) -> Option<[usize; 2]> {
    if root == "Stack" {
        match call {
            "Heading" => return Some([1, 2]),
            "Notice" => return Some([2, 2]),
            "Grid" | "Panel" => return Some([1, 1]),
            "Metric" => return Some([3, 4]),
            "Stepper" => return Some([5, 5]),
            "Switch" => return Some([3, 3]),
            "Table" => return Some([1, 4]),
            _ => {}
        }
    }
    LIBRARIES.get(root)?.get(call).copied()
}

fn walk<'a>(
    key: &'a str,
    refs: &HashMap<&'a str, Vec<&'a str>>,
    path: &mut HashSet<&'a str>,
    seen: &mut HashSet<&'a str>,
) -> Result<()> {
    if seen.contains(key) {
        return Ok(());
    }
    ensure!(
        path.len() < 64 && path.insert(key),
        "Cyclic or too deep Genui reference: {key}"
    );
    let list = refs
        .get(key)
        .with_context(|| format!("Unknown Genui reference: {key}"))?;
    for next in list {
        walk(next, refs, path, seen)?;
    }
    path.remove(key);
    seen.insert(key);
    Ok(())
}

// Only check structure. No values are evaluated, no data source is opened.
// A statement occupies one physical line, as in the Flutter streaming parser.
fn line_tokens(line: &str) -> Vec<&str> {
    TOKENS
        .find_iter(line)
        .map(|m| m.as_str())
        .take_while(|&s| !matches!(s, "#" | "//"))
        .collect()
}

struct Statement<'a, 's> {
    kit: &'a str,
    rest: &'s [&'a str],
    refs: Vec<&'a str>,
    locals: Vec<&'a str>,
    ops: usize,
}

fn quoted(s: &str) -> bool {
    s.len() >= 2 && s.starts_with(['"', '\''])
}

impl<'a> Statement<'a, '_> {
    fn peek(&self) -> &'a str {
        self.rest.first().copied().unwrap_or_default()
    }
    fn take(&mut self) -> Result<&'a str> {
        let (first, rest) = self.rest.split_first().context("Incomplete expression")?;
        self.rest = rest;
        Ok(first)
    }
    fn eat(&mut self, token: &str) -> bool {
        if self.peek() != token {
            return false;
        }
        self.rest = &self.rest[1..];
        true
    }
    fn expect(&mut self, token: &str) -> Result<()> {
        ensure!(self.eat(token), "Expected {token}, got {}", self.peek());
        Ok(())
    }

    fn args(&mut self, depth: usize, end: &str, call: &str) -> Result<usize> {
        if self.eat(end) {
            return Ok(0);
        }
        let mut n = 0;
        let local_count = self.locals.len();
        loop {
            if end == "}" {
                let key = self.take()?;
                ensure!(name(key) || quoted(key), "Missing object key");
                self.expect(":")?;
            }
            if call == "@Each" && n == 1 && quoted(self.peek()) {
                let token = self.peek();
                self.locals.push(&token[1..token.len() - 1]);
            }
            self.expr(depth + 1)?;
            n += 1;
            if self.eat(end) {
                break;
            }
            self.expect(",")?;
        }
        self.locals.truncate(local_count);
        Ok(n)
    }

    fn value(&mut self, depth: usize) -> Result<()> {
        ensure!(depth <= 32, "Genui nesting limit exceeded");
        while matches!(self.peek(), "-" | "!") {
            self.take()?;
            self.ops += 1;
        }
        let token = self.take()?;
        match token {
            "(" => {
                self.expr(depth + 1)?;
                self.expect(")")?;
            }
            "[" => {
                self.args(depth, "]", "")?;
            }
            "{" => {
                self.args(depth, "}", "")?;
            }
            "true" | "false" | "null" => {}
            t if quoted(t) || t.starts_with('$') || t.parse::<f64>().is_ok() => {}
            t if (name(t) || t.starts_with('@')) && self.eat("(") => {
                if t == "Action" {
                    ensure!(self.peek() == "[", "Action requires a list");
                }
                let count = self.args(depth, ")", t)?;
                let expected = match t {
                    "Query" => Some([1, 4]),
                    "Mutation" => Some([1, 3]),
                    "Action" => Some([1, 1]),
                    "@Each" => Some([3, 3]),
                    t if t.starts_with('@') => None,
                    _ => Some(
                        arity(self.kit, t)
                            .with_context(|| format!("Unknown component {t} for {}", self.kit))?,
                    ),
                };
                if let Some([min, max]) = expected {
                    ensure!(
                        (min..=max).contains(&count),
                        "{t} expects {min}–{max} arguments, got {count}"
                    );
                }
            }
            t if name(t) => {
                if !self.locals.contains(&t) {
                    self.refs.push(t);
                }
            }
            _ => bail!("Unexpected Genui token {token}"),
        }
        loop {
            if self.eat(".") {
                ensure!(name(self.take()?), "Invalid field name");
            } else if self.eat("[") {
                self.expr(depth + 1)?;
                self.expect("]")?;
            } else {
                break;
            }
        }
        Ok(())
    }

    fn expr(&mut self, depth: usize) -> Result<()> {
        self.value(depth)?;
        // No operator precedence needed here. Only the client computes values.
        while matches!(
            self.peek(),
            "+" | "-" | "*" | "/" | "%" | "==" | "!=" | "<" | "<=" | ">" | ">=" | "&&" | "||"
        ) {
            if matches!(self.take()?, "+" | "-" | "*" | "/") {
                self.ops += 1;
            }
            self.value(depth)?;
        }
        if self.eat("?") {
            self.ops += 1;
            self.expr(depth + 1)?;
            self.expect(":")?;
            self.expr(depth + 1)?;
        }
        Ok(())
    }
}

pub(super) fn validate(source: &str) -> Result<()> {
    ensure!(
        source.encode_utf16().count() <= 32768 && !source.contains('\0'),
        "Genui program too large or invalid"
    );
    let mut kit = None;
    let mut refs = HashMap::new();
    let (mut budget, mut ops) = (0, 0);
    for (i, line) in source.lines().enumerate() {
        let tokens = line_tokens(line);
        if tokens.is_empty() {
            continue;
        }
        let [id, "=", body @ ..] = tokens.as_slice() else {
            bail!("Expected one assignment per line at line {}", i + 1)
        };
        ensure!(
            (name(id) || id.starts_with('$')) && !refs.contains_key(id),
            "Invalid or duplicate assignment: {id}"
        );
        if kit.is_none() {
            let ["root", "=", root, "(", rest @ ..] = tokens.as_slice() else {
                bail!("Start with root = Stack([...]), Dashboard([...]) or Col([...])")
            };
            ensure!(
                LIBRARIES.contains_key(*root),
                "Unsupported Genui root: {root}"
            );
            ensure!(
                !matches!(rest, [")", ..] | ["[", "]", ..] | ["null", ..])
                    && rest
                        .first()
                        .is_some_and(|t| *t == "[" || t.starts_with('@') || name(t)),
                "Genui root needs children"
            );
            kit = Some(*root);
        }
        budget += tokens
            .iter()
            .filter(|&&t| !matches!(t, "," | ":" | "=" | "."))
            .count();
        let mut check = Statement {
            kit: kit.unwrap(),
            rest: body,
            refs: vec![],
            locals: vec![],
            ops: 0,
        };
        check
            .expr(0)
            .with_context(|| format!("Invalid expression for {id} on line {}", i + 1))?;
        ensure!(
            check.rest.is_empty(),
            "Trailing tokens for {id} on line {}",
            i + 1
        );
        ops += check.ops;
        ensure!(ops <= 128 && budget <= 4096, "Oversized Genui program");
        refs.insert(*id, check.refs);
    }
    ensure!(kit.is_some(), "Missing root");
    let (mut path, mut seen) = (HashSet::new(), HashSet::new());
    for key in refs.keys() {
        walk(key, &refs, &mut path, &mut seen)?;
    }
    Ok(())
}

// Keep overrides, not old defaults. Actual choice sets can be computed from a
// Query, so the client validates available options once the data is present.
fn fields(source: &str) -> HashMap<String, Option<Value>> {
    let ts = source.lines().flat_map(line_tokens).collect::<Vec<_>>();
    let mut ret = HashMap::new();
    for (i, &t) in ts.iter().enumerate() {
        if let Some(var) = t.strip_prefix('$') {
            let default = if ts.get(i + 1) == Some(&"=") {
                match ts.get(i + 2).copied() {
                    Some("[") => Some(Value::Array(vec![])),
                    Some("{") => Some(Value::Object(Default::default())),
                    Some("-") => Some(Value::from(0)),
                    Some(raw) => serde_json::from_str::<Value>(raw).ok(),
                    _ => None,
                }
            } else {
                None
            };
            if default.is_some() {
                ret.insert(var.to_owned(), default);
            } else {
                ret.entry(var.to_owned()).or_insert(None);
            }
        } else if matches!(
            t,
            "Input"
                | "TextArea"
                | "DatePicker"
                | "Slider"
                | "Select"
                | "RadioGroup"
                | "EditableTable"
                | "CheckBoxGroup"
                | "SwitchGroup"
                | "OptionCards"
                | "Chips"
                | "Stepper"
                | "Switch"
        ) && ts.get(i + 1) == Some(&"(")
            && let Some(first) = ts.get(i + 2)
            && quoted(first)
        {
            ret.entry(first.trim_matches(['"', '\'']).to_owned())
                .or_insert(None);
            if ts.get(i + 3) == Some(&",")
                && let Some(second) = ts.get(i + 4)
                && quoted(second)
            {
                ret.entry(second.trim_matches(['"', '\'']).to_owned())
                    .or_insert(None);
            }
        }
    }
    ret
}
pub(super) fn retain_fields(old: &str, new: &str, state: &mut OpenUiState) {
    let old = fields(old);
    let new = fields(new);
    for map in [&mut state.overrides, &mut state.baseline] {
        map.retain(|key, value| {
            let Some(default) = new.get(key) else {
                return false;
            };
            if !old.contains_key(key) {
                return false;
            }
            default.as_ref().is_none_or(|next| {
                next.is_null()
                    || value.is_null()
                    || std::mem::discriminant(next) == std::mem::discriminant(value)
            })
        });
    }
    state.submitted = None;
    state.submitted_values = None;
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn genui_accepts_every_shipped_skill_example() {
        let dir = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../../resources/skills/dwo-openui");
        let mut count = 0;
        for doc in [
            "SKILL.md",
            "references/intelligent.md",
            "references/dashboard.md",
        ] {
            let docs = std::fs::read_to_string(dir.join(doc)).unwrap();
            for block in docs.split("~~~openui").skip(1) {
                let src = block.split_once("~~~").unwrap().0;
                validate(src).unwrap_or_else(|e| panic!("{doc} {src}: {e:#}"));
                count += 1;
            }
        }
        assert!(count >= 5);
    }

    #[test]
    fn genui_scopes_iteration_variables_and_validates_whole_statements() {
        let src = r#"root=Col([Title("示例"),@Each(rows,"row",Text(row.name)),other])
rows=Query("http_json",{url:"https://example.test/items"},[])
other=$ok ? Text('yes') : Text("no") // visible when idle
$ok=false"#;
        validate(src).unwrap();
        assert!(validate(&format!("{src}\ninvalid=row.name")).is_err());
        for src in [
            r#"root=Col([Title("a") Text("b")])"#,
            r#"root=Col([Text("ok")]) x=2"#,
            r#"root=Col([Text("ok"),])"#,
            "root=Col([\nText(1)])",
            r#"root=Col([Text($a ? 1)])"#,
            r#"root=Col([Text("ok")]) garbage"#,
            "root=Col([Text(@Each())])",
        ] {
            assert!(validate(src).is_err(), "{src}");
        }
    }
}
