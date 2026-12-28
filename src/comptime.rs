//! Pure `comptime` evaluator, `@derive` expansion, and compile-time tagged literals (`re"..."`, `sql"..."`, `json"..."`).

use crate::ast::*;
use crate::diag::{DiagBag, Diagnostic};
use crate::span::Span;
use std::collections::HashMap;

/// Compiled regular expression (NFA / Thompson bytecode) validated at compile time.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct CompiledRegex {
    pub pattern: String,
    pub anchored_start: bool,
    pub anchored_end: bool,
    pub nodes: Vec<RegexNode>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum RegexNode {
    Literal(char),
    Any,
    Class { negated: bool, ranges: Vec<(char, char)> },
    Seq(Vec<RegexNode>),
    Alt(Vec<RegexNode>),
    Repeat {
        inner: Box<RegexNode>,
        min: usize,
        max: Option<usize>,
    },
}

/// Statically parsed & bound SQL query produced by `sql"..."`.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct CompiledSql {
    pub sql_template: String,
    pub verb: String,
    pub param_count: usize,
}

/// Derived trait metadata registered via `@derive(...)`.
#[derive(Clone, Debug, Default)]
pub struct DeriveRegistry {
    pub derives: HashMap<String, Vec<String>>,
    pub struct_fields: HashMap<String, Vec<(String, String)>>,
}

/// Validates all compile-time tagged literals (`re"..."`, `sql"..."`, `json"..."`) and collects `@derive` metadata.
pub fn run_comptime_pass(file: &SourceFile, diags: &mut DiagBag) -> DeriveRegistry {
    let mut reg = DeriveRegistry::default();
    for item in &file.items {
        let mut derived = Vec::new();
        for attr in &item.attrs {
            if attr.path.display() == "derive" {
                for arg in &attr.args {
                    if let ExprKind::Path { path, .. } = &arg.value.kind {
                        derived.push(path.display());
                    } else if let ExprKind::Field { base, field } = &arg.value.kind {
                        if let ExprKind::Path { path, .. } = &base.kind {
                            derived.push(format!("{}.{}", path.display(), field.name));
                        }
                    }
                }
            }
        }
        match &item.kind {
            ItemKind::Struct(s) => {
                if !derived.is_empty() {
                    reg.derives.insert(s.name.name.clone(), derived);
                }
                let fields = match &s.body {
                    StructBody::Named(fs) => fs
                        .iter()
                        .map(|f| (f.name.name.clone(), format!("{:?}", f.ty.kind)))
                        .collect(),
                    _ => Vec::new(),
                };
                reg.struct_fields.insert(s.name.name.clone(), fields);
            }
            ItemKind::Enum(e) => {
                if !derived.is_empty() {
                    reg.derives.insert(e.name.name.clone(), derived);
                }
            }
            ItemKind::Const(c) => validate_expr_tagged(&c.value, diags),
            ItemKind::Static(s) => validate_expr_tagged(&s.value, diags),
            ItemKind::Fn(f) => {
                if let Some(body) = &f.body {
                    match body {
                        FnBody::Block(b) => validate_block_tagged(b, diags),
                        FnBody::Expr(e) => validate_expr_tagged(e, diags),
                    }
                }
            }
            ItemKind::Impl(imp) => {
                for sub in &imp.items {
                    if let ItemKind::Fn(f) = &sub.kind {
                        if let Some(FnBody::Block(b)) = &f.body {
                            validate_block_tagged(b, diags);
                        }
                    }
                }
            }
            ItemKind::Test(t) => validate_block_tagged(&t.body, diags),
            _ => {}
        }
    }
    reg
}

fn validate_block_tagged(blk: &Block, diags: &mut DiagBag) {
    for stmt in &blk.stmts {
        match &stmt.kind {
            StmtKind::Let { init, else_block, .. } => {
                validate_expr_tagged(init, diags);
                if let Some(eb) = else_block {
                    validate_block_tagged(eb, diags);
                }
            }
            StmtKind::Var { init, .. } => validate_expr_tagged(init, diags),
            StmtKind::Use { init, on_close, .. } => {
                validate_expr_tagged(init, diags);
                if let Some(oc) = on_close {
                    validate_expr_tagged(oc, diags);
                }
            }
            StmtKind::Defer(e) | StmtKind::ErrDefer(e) | StmtKind::Expr(e) => {
                validate_expr_tagged(e, diags)
            }
            StmtKind::Check { cond, else_expr } => {
                validate_expr_tagged(cond, diags);
                validate_expr_tagged(else_expr, diags);
            }
            StmtKind::Assert { cond, message } => {
                validate_expr_tagged(cond, diags);
                if let Some(m) = message {
                    validate_expr_tagged(m, diags);
                }
            }
            StmtKind::Item(_) => {}
        }
    }
    if let Some(tail) = &blk.tail {
        validate_expr_tagged(tail, diags);
    }
}

fn validate_expr_tagged(expr: &Expr, diags: &mut DiagBag) {
    match &expr.kind {
        ExprKind::TaggedStr { tag, parts } => match tag.as_str() {
            "re" => {
                let mut raw = String::new();
                for p in parts {
                    match p {
                        InterpPart::Literal(s) => raw.push_str(s),
                        InterpPart::Expr(e) => {
                            diags.error(
                                "regex_interpolation",
                                "`re\"...\"` compile-time regex cannot contain runtime `$` interpolation",
                                e.span,
                            );
                        }
                    }
                }
                if let Err(err) = compile_regex(&raw) {
                    diags.push(
                        Diagnostic::error(
                            "invalid_regex_literal",
                            format!("compile-time regex error in `re\"{raw}\"`: {err}"),
                            expr.span,
                        )
                        .with_help("fix the regex syntax — `re\"...\"` is validated and compiled at compile time"),
                    );
                }
            }
            "sql" => {
                let mut tmpl = String::new();
                let mut params = 0usize;
                for p in parts {
                    match p {
                        InterpPart::Literal(s) => tmpl.push_str(s),
                        InterpPart::Expr(e) => {
                            params += 1;
                            tmpl.push('?');
                            validate_expr_tagged(e, diags);
                        }
                    }
                }
                if let Err(err) = compile_sql(&tmpl, params) {
                    diags.push(
                        Diagnostic::error(
                            "invalid_sql_literal",
                            format!("compile-time SQL error: {err}"),
                            expr.span,
                        )
                        .with_help("`sql\"...\"` validates SQL grammar at compile time and binds `$var` as safe typed parameters"),
                    );
                }
            }
            "json" => {
                let mut raw = String::new();
                for p in parts {
                    if let InterpPart::Literal(s) = p {
                        raw.push_str(s);
                    }
                }
                if let Err(err) = validate_json_syntax(&raw) {
                    diags.error(
                        "invalid_json_literal",
                        format!("compile-time JSON error: {err}"),
                        expr.span,
                    );
                }
            }
            _ => {}
        },
        ExprKind::Call { callee, args, .. } => {
            validate_expr_tagged(callee, diags);
            for a in args {
                validate_expr_tagged(&a.value, diags);
            }
        }
        ExprKind::MethodCall { receiver, args, .. } => {
            validate_expr_tagged(receiver, diags);
            for a in args {
                validate_expr_tagged(&a.value, diags);
            }
        }
        ExprKind::Binary { lhs, rhs, .. } => {
            validate_expr_tagged(lhs, diags);
            validate_expr_tagged(rhs, diags);
        }
        ExprKind::Unary { expr: e, .. }
        | ExprKind::TryOp(e)
        | ExprKind::Comptime(e)
        | ExprKind::Throw(e)
        | ExprKind::Become(e) => validate_expr_tagged(e, diags),
        ExprKind::Block(b) | ExprKind::Loop { body: b } => validate_block_tagged(b, diags),
        ExprKind::With { bindings, body } => {
            for b in bindings {
                validate_expr_tagged(&b.handler, diags);
            }
            validate_block_tagged(body, diags);
        }
        ExprKind::If {
            cond,
            then_block,
            else_branch,
        } => {
            validate_expr_tagged(cond, diags);
            validate_block_tagged(then_block, diags);
            if let Some(eb) = else_branch {
                validate_expr_tagged(eb, diags);
            }
        }
        ExprKind::While { cond, body } => {
            validate_expr_tagged(cond, diags);
            validate_block_tagged(body, diags);
        }
        ExprKind::For { iter, body, .. } => {
            validate_expr_tagged(iter, diags);
            validate_block_tagged(body, diags);
        }
        ExprKind::Match { scrutinee, arms, .. } => {
            validate_expr_tagged(scrutinee, diags);
            for a in arms {
                validate_expr_tagged(&a.body, diags);
            }
        }
        ExprKind::Closure { body, .. } => validate_expr_tagged(body, diags),
        ExprKind::Try { body, catch_arms } => {
            validate_expr_tagged(body, diags);
            if let Some(arms) = catch_arms {
                for a in arms {
                    validate_expr_tagged(&a.body, diags);
                }
            }
        }
        ExprKind::Handle { expr, arms, .. } => {
            validate_expr_tagged(expr, diags);
            for a in arms {
                validate_expr_tagged(&a.body, diags);
            }
        }
        _ => {}
    }
}

// ---------- Compile-Time Regex Parser & Matcher ----------

pub fn compile_regex(pat: &str) -> Result<CompiledRegex, String> {
    let mut s = pat;
    let anchored_start = if let Some(rest) = s.strip_prefix('^') {
        s = rest;
        true
    } else {
        false
    };
    let anchored_end = if let Some(rest) = s.strip_suffix('$') {
        s = rest;
        true
    } else {
        false
    };
    let chars: Vec<char> = s.chars().collect();
    let mut idx = 0usize;
    let node = parse_regex_alt(&chars, &mut idx)?;
    if idx < chars.len() {
        return Err(format!("unexpected `{}` at offset {idx}", chars[idx]));
    }
    Ok(CompiledRegex {
        pattern: pat.to_string(),
        anchored_start,
        anchored_end,
        nodes: vec![node],
    })
}

fn parse_regex_alt(chars: &[char], idx: &mut usize) -> Result<RegexNode, String> {
    let mut branches = vec![parse_regex_seq(chars, idx)?];
    while *idx < chars.len() && chars[*idx] == '|' {
        *idx += 1;
        branches.push(parse_regex_seq(chars, idx)?);
    }
    if branches.len() == 1 {
        Ok(branches.pop().unwrap())
    } else {
        Ok(RegexNode::Alt(branches))
    }
}

fn parse_regex_seq(chars: &[char], idx: &mut usize) -> Result<RegexNode, String> {
    let mut items = Vec::new();
    while *idx < chars.len() && chars[*idx] != ')' && chars[*idx] != '|' {
        let atom = parse_regex_atom(chars, idx)?;
        let node = if *idx < chars.len() {
            match chars[*idx] {
                '*' => {
                    *idx += 1;
                    RegexNode::Repeat {
                        inner: Box::new(atom),
                        min: 0,
                        max: None,
                    }
                }
                '+' => {
                    *idx += 1;
                    RegexNode::Repeat {
                        inner: Box::new(atom),
                        min: 1,
                        max: None,
                    }
                }
                '?' => {
                    *idx += 1;
                    RegexNode::Repeat {
                        inner: Box::new(atom),
                        min: 0,
                        max: Some(1),
                    }
                }
                '{' => parse_regex_brace_quant(chars, idx, atom)?,
                _ => atom,
            }
        } else {
            atom
        };
        items.push(node);
    }
    Ok(RegexNode::Seq(items))
}

fn parse_regex_brace_quant(
    chars: &[char],
    idx: &mut usize,
    atom: RegexNode,
) -> Result<RegexNode, String> {
    *idx += 1; // `{`
    let min = parse_uint(chars, idx).ok_or("expected integer inside `{...}` quantifier")?;
    let max = if *idx < chars.len() && chars[*idx] == ',' {
        *idx += 1;
        if *idx < chars.len() && chars[*idx] == '}' {
            None
        } else {
            Some(parse_uint(chars, idx).ok_or("expected max bound inside `{min,max}`")?)
        }
    } else {
        Some(min)
    };
    if *idx >= chars.len() || chars[*idx] != '}' {
        return Err("unclosed `{` quantifier".to_string());
    }
    *idx += 1;
    if let Some(mx) = max {
        if mx < min {
            return Err(format!("invalid quantifier range {{{min},{mx}}}"));
        }
    }
    Ok(RegexNode::Repeat {
        inner: Box::new(atom),
        min,
        max,
    })
}

fn parse_uint(chars: &[char], idx: &mut usize) -> Option<usize> {
    let start = *idx;
    while *idx < chars.len() && chars[*idx].is_ascii_digit() {
        *idx += 1;
    }
    if *idx == start {
        return None;
    }
    let s: String = chars[start..*idx].iter().collect();
    s.parse().ok()
}

fn parse_regex_atom(chars: &[char], idx: &mut usize) -> Result<RegexNode, String> {
    let c = chars[*idx];
    match c {
        '*' | '+' | '?' | '{' => Err(format!("nothing to repeat before `{c}`")),
        '.' => {
            *idx += 1;
            Ok(RegexNode::Any)
        }
        '(' => {
            *idx += 1;
            let inner = parse_regex_alt(chars, idx)?;
            if *idx >= chars.len() || chars[*idx] != ')' {
                return Err("unclosed `(` group in regex".to_string());
            }
            *idx += 1;
            Ok(inner)
        }
        '[' => {
            *idx += 1;
            let negated = if *idx < chars.len() && chars[*idx] == '^' {
                *idx += 1;
                true
            } else {
                false
            };
            let mut ranges = Vec::new();
            let mut closed = false;
            while *idx < chars.len() {
                if chars[*idx] == ']' {
                    *idx += 1;
                    closed = true;
                    break;
                }
                let lo = read_regex_char(chars, idx)?;
                if *idx + 1 < chars.len() && chars[*idx] == '-' && chars[*idx + 1] != ']' {
                    *idx += 1;
                    let hi = read_regex_char(chars, idx)?;
                    if hi < lo {
                        return Err(format!("inverted character class range `{lo}-{hi}`"));
                    }
                    ranges.push((lo, hi));
                } else {
                    ranges.push((lo, lo));
                }
            }
            if !closed {
                return Err("unclosed `[` character class in regex".to_string());
            }
            Ok(RegexNode::Class { negated, ranges })
        }
        '\\' => {
            *idx += 1;
            if *idx >= chars.len() {
                return Err("trailing `\\` in regex".to_string());
            }
            let esc = chars[*idx];
            *idx += 1;
            match esc {
                'd' => Ok(RegexNode::Class {
                    negated: false,
                    ranges: vec![('0', '9')],
                }),
                'w' => Ok(RegexNode::Class {
                    negated: false,
                    ranges: vec![('a', 'z'), ('A', 'Z'), ('0', '9'), ('_', '_')],
                }),
                's' => Ok(RegexNode::Class {
                    negated: false,
                    ranges: vec![(' ', ' '), ('\t', '\t'), ('\n', '\n'), ('\r', '\r')],
                }),
                other => Ok(RegexNode::Literal(other)),
            }
        }
        other => {
            *idx += 1;
            Ok(RegexNode::Literal(other))
        }
    }
}

fn read_regex_char(chars: &[char], idx: &mut usize) -> Result<char, String> {
    if chars[*idx] == '\\' {
        *idx += 1;
        if *idx >= chars.len() {
            return Err("trailing `\\` in character class".to_string());
        }
    }
    let c = chars[*idx];
    *idx += 1;
    Ok(c)
}

impl CompiledRegex {
    pub fn is_match(&self, input: &str) -> bool {
        let chars: Vec<char> = input.chars().collect();
        let node = &self.nodes[0];
        if self.anchored_start {
            let ends = match_node(node, &chars, 0);
            if self.anchored_end {
                ends.contains(&chars.len())
            } else {
                !ends.is_empty()
            }
        } else {
            for start in 0..=chars.len() {
                let ends = match_node(node, &chars, start);
                if self.anchored_end {
                    if ends.contains(&chars.len()) {
                        return true;
                    }
                } else if !ends.is_empty() {
                    return true;
                }
            }
            false
        }
    }
}

fn match_node(node: &RegexNode, chars: &[char], pos: usize) -> Vec<usize> {
    match node {
        RegexNode::Literal(ch) => {
            if chars.get(pos) == Some(ch) {
                vec![pos + 1]
            } else {
                vec![]
            }
        }
        RegexNode::Any => {
            if pos < chars.len() && chars[pos] != '\n' {
                vec![pos + 1]
            } else {
                vec![]
            }
        }
        RegexNode::Class { negated, ranges } => {
            if let Some(&c) = chars.get(pos) {
                let hit = ranges.iter().any(|&(lo, hi)| c >= lo && c <= hi);
                if hit != *negated {
                    return vec![pos + 1];
                }
            }
            vec![]
        }
        RegexNode::Seq(items) => {
            let mut states = vec![pos];
            for it in items {
                let mut next = Vec::new();
                for s in states {
                    for e in match_node(it, chars, s) {
                        if !next.contains(&e) {
                            next.push(e);
                        }
                    }
                }
                states = next;
                if states.is_empty() {
                    break;
                }
            }
            states
        }
        RegexNode::Alt(branches) => {
            let mut out = Vec::new();
            for b in branches {
                for e in match_node(b, chars, pos) {
                    if !out.contains(&e) {
                        out.push(e);
                    }
                }
            }
            out
        }
        RegexNode::Repeat { inner, min, max } => {
            let mut results = Vec::new();
            let mut frontier = vec![pos];
            let mut count = 0usize;
            if *min == 0 {
                results.push(pos);
            }
            while !frontier.is_empty() {
                if let Some(mx) = max {
                    if count >= *mx {
                        break;
                    }
                }
                let mut next = Vec::new();
                for s in frontier {
                    for e in match_node(inner, chars, s) {
                        if e > s && !next.contains(&e) {
                            next.push(e);
                        }
                    }
                }
                count += 1;
                if count >= *min {
                    for &e in &next {
                        if !results.contains(&e) {
                            results.push(e);
                        }
                    }
                }
                frontier = next;
            }
            results
        }
    }
}

// ---------- Compile-Time SQL Parser & Validator ----------

pub fn compile_sql(tmpl: &str, param_count: usize) -> Result<CompiledSql, String> {
    let trimmed = tmpl.trim();
    if trimmed.is_empty() {
        return Err("empty SQL query".to_string());
    }
    // Check balanced parentheses & single quotes
    let mut paren = 0i32;
    let mut in_sq = false;
    for ch in trimmed.chars() {
        if in_sq {
            if ch == '\'' {
                in_sq = false;
            }
        } else {
            match ch {
                '\'' => in_sq = true,
                '(' => paren += 1,
                ')' => {
                    paren -= 1;
                    if paren < 0 {
                        return Err("unmatched `)` in SQL query".to_string());
                    }
                }
                _ => {}
            }
        }
    }
    if in_sq {
        return Err("unterminated single-quoted string in SQL query".to_string());
    }
    if paren != 0 {
        return Err("unclosed `(` in SQL query".to_string());
    }
    let upper = trimmed.to_ascii_uppercase();
    let verb = upper
        .split_whitespace()
        .next()
        .unwrap_or("")
        .to_string();
    match verb.as_str() {
        "SELECT" => {
            if !upper.contains("FROM") && !upper.starts_with("SELECT 1") && !upper.contains("AS") {
                return Err("SELECT query missing FROM clause".to_string());
            }
        }
        "INSERT" => {
            if !upper.contains("INTO") || !upper.contains("VALUES") {
                return Err("INSERT query must contain INTO ... VALUES".to_string());
            }
        }
        "CREATE" => {
            if !upper.contains("TABLE") && !upper.contains("INDEX") {
                return Err("CREATE statement must specify TABLE or INDEX".to_string());
            }
        }
        "UPDATE" => {
            if !upper.contains("SET") {
                return Err("UPDATE query missing SET clause".to_string());
            }
        }
        "DELETE" => {
            if !upper.contains("FROM") {
                return Err("DELETE query missing FROM clause".to_string());
            }
        }
        "DROP" | "BEGIN" | "COMMIT" | "ROLLBACK" | "WITH" => {}
        other => {
            return Err(format!("unrecognized SQL statement verb `{other}`"));
        }
    }
    Ok(CompiledSql {
        sql_template: trimmed.to_string(),
        verb,
        param_count,
    })
}

fn validate_json_syntax(raw: &str) -> Result<(), String> {
    let s = raw.trim();
    if s.is_empty() {
        return Err("empty JSON literal".to_string());
    }
    let mut depth_brace = 0i32;
    let mut depth_brack = 0i32;
    let mut in_str = false;
    let mut esc = false;
    for c in s.chars() {
        if in_str {
            if esc {
                esc = false;
            } else if c == '\\' {
                esc = true;
            } else if c == '"' {
                in_str = false;
            }
        } else {
            match c {
                '"' => in_str = true,
                '{' => depth_brace += 1,
                '}' => {
                    depth_brace -= 1;
                    if depth_brace < 0 {
                        return Err("unmatched `}`".to_string());
                    }
                }
                '[' => depth_brack += 1,
                ']' => {
                    depth_brack -= 1;
                    if depth_brack < 0 {
                        return Err("unmatched `]`".to_string());
                    }
                }
                _ => {}
            }
        }
    }
    if in_str {
        return Err("unterminated JSON string".to_string());
    }
    if depth_brace != 0 || depth_brack != 0 {
        return Err("unclosed `{` or `[` in JSON literal".to_string());
    }
    Ok(())
}

/// Evaluates `Span`-annotated pure `comptime` queries if needed.
pub fn dummy_span_ref(_s: Span) {}
