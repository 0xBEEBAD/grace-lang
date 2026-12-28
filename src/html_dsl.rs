//! Compile-time HTML View DSL lowering, static chunk coalescing, and XSS escaping.
//!
//! Lowers `html { ... }` AST trees into a flat, coalesced stream of `HtmlOp`s:
//! - Adjacent static tags, attributes, and escaped text literals fold into a single
//!   constant byte slice (zero runtime escaping, zero intermediate allocations).
//! - Pure-static `html { ... }` blocks compile to a single `.rodata` string pointer.
//! - Dynamic text `{ expr }` and dynamic attribute values are ALWAYS auto-XSS-escaped.
//! - `island.cls(name: "...", wasm: "...", trigger: "...", props: "...") { ... }`
//!   desugars cleanly to `<grace-island data-island=... data-wasm=... ...>`.

use crate::ast::{
    Expr, ExprKind, Literal, Pattern, Stmt, UnaryOp, ViewAttrValue, ViewElement, ViewNode,
};

/// Returns true for HTML5 void elements that cannot have children or closing tags.
pub fn is_void_tag(tag: &str) -> bool {
    matches!(
        tag,
        "area"
            | "base"
            | "br"
            | "col"
            | "embed"
            | "hr"
            | "img"
            | "input"
            | "link"
            | "meta"
            | "param"
            | "source"
            | "track"
            | "wbr"
    )
}

/// HTML/attribute XSS escaper matching `grace_sb_push_escaped_html`.
pub fn escape_html_str(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for ch in s.chars() {
        match ch {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&#39;"),
            c => out.push(c),
        }
    }
    out
}

/// Coalesced low-level operation for emitting an `html { ... }` tree in VM or LLVM.
#[derive(Debug)]
pub enum HtmlOp<'a> {
    /// Pre-escaped, coalesced static HTML chunk.
    Static(String),
    /// Dynamic expression to be evaluated and auto-XSS-escaped.
    DynamicText(&'a Expr),
    /// Dynamic attribute value (` name="prefix escaped"` or boolean omit when false).
    DynamicAttr {
        name: String,
        value: &'a Expr,
        static_prefix: Option<String>,
    },
    /// Explicitly trusted raw HTML or embedded component (`@raw(e)` / `@comp(...)`).
    Raw(&'a Expr),
    /// Grace syntax-highlighted code block (`@code(e)`).
    CodeGrace(&'a Expr),
    /// Conditional HTML branch.
    If {
        cond: &'a Expr,
        then_ops: Vec<HtmlOp<'a>>,
        else_ops: Vec<HtmlOp<'a>>,
    },
    /// Loop HTML block.
    For {
        pat: &'a Pattern,
        iter: &'a Expr,
        body_ops: Vec<HtmlOp<'a>>,
    },
    /// Local statement (`let` / `var`) inside an `html { ... }` block.
    Stmt(&'a Stmt),
}

enum StaticAttrVal {
    Text(String),
    Bool(bool),
}

fn try_static_attr_val(expr: &Expr) -> Option<StaticAttrVal> {
    match &expr.kind {
        ExprKind::Literal(Literal::Str(s) | Literal::CStr(s)) => {
            Some(StaticAttrVal::Text(s.clone()))
        }
        ExprKind::Literal(Literal::Int(v, _)) => Some(StaticAttrVal::Text(v.to_string())),
        ExprKind::Literal(Literal::Float(v, _)) => Some(StaticAttrVal::Text(v.to_string())),
        ExprKind::Literal(Literal::Char(c)) => Some(StaticAttrVal::Text(c.to_string())),
        ExprKind::Literal(Literal::Bool(b)) => Some(StaticAttrVal::Bool(*b)),
        ExprKind::Unary {
            op: UnaryOp::Neg,
            expr: inner,
        } => match &inner.kind {
            ExprKind::Literal(Literal::Int(v, _)) => Some(StaticAttrVal::Text((-v).to_string())),
            ExprKind::Literal(Literal::Float(v, _)) => Some(StaticAttrVal::Text((-v).to_string())),
            _ => None,
        },
        _ => None,
    }
}

fn try_static_text(expr: &Expr) -> Option<String> {
    match &expr.kind {
        ExprKind::Literal(Literal::Str(s) | Literal::CStr(s)) => Some(escape_html_str(s)),
        ExprKind::Literal(Literal::Int(v, _)) => Some(v.to_string()),
        ExprKind::Literal(Literal::Float(v, _)) => Some(v.to_string()),
        ExprKind::Literal(Literal::Char(c)) => Some(escape_html_str(&c.to_string())),
        ExprKind::Literal(Literal::Bool(b)) => Some(if *b { "true" } else { "false" }.to_string()),
        ExprKind::Unary {
            op: UnaryOp::Neg,
            expr: inner,
        } => match &inner.kind {
            ExprKind::Literal(Literal::Int(v, _)) => Some((-v).to_string()),
            ExprKind::Literal(Literal::Float(v, _)) => Some((-v).to_string()),
            _ => None,
        },
        _ => None,
    }
}

fn flush_static<'a>(buf: &mut String, out: &mut Vec<HtmlOp<'a>>) {
    if !buf.is_empty() {
        out.push(HtmlOp::Static(std::mem::take(buf)));
    }
}

fn map_island_attr_name(name: &str) -> &str {
    match name {
        "name" => "data-island",
        "wasm" => "data-wasm",
        "trigger" => "data-trigger",
        "props" => "data-props",
        other => other,
    }
}

fn lower_element<'a>(el: &'a ViewElement, buf: &mut String, out: &mut Vec<HtmlOp<'a>>) {
    let tag = if el.is_island {
        "grace-island"
    } else {
        el.tag.as_str()
    };

    buf.push('<');
    buf.push_str(tag);

    if let Some(id) = &el.id {
        buf.push_str(" id=\"");
        buf.push_str(&escape_html_str(id));
        buf.push('"');
    }

    // Merge shorthand `.a.b` classes with any explicit `class:` attribute.
    let mut static_classes: Vec<String> = el.classes.clone();
    let mut dynamic_class_expr: Option<&'a Expr> = None;
    let mut has_trigger = false;

    for attr in &el.attrs {
        let mapped = if el.is_island {
            map_island_attr_name(&attr.name)
        } else {
            attr.name.as_str()
        };
        if mapped == "data-trigger" {
            has_trigger = true;
        }
        if mapped == "class" {
            if let ViewAttrValue::Expr(e) = &attr.value {
                match try_static_attr_val(e) {
                    Some(StaticAttrVal::Text(t)) => {
                        if !t.is_empty() {
                            static_classes.push(t);
                        }
                    }
                    _ => dynamic_class_expr = Some(e),
                }
            }
        }
    }

    if let Some(dyn_cls) = dynamic_class_expr {
        let prefix = if static_classes.is_empty() {
            None
        } else {
            Some(static_classes.join(" "))
        };
        flush_static(buf, out);
        out.push(HtmlOp::DynamicAttr {
            name: "class".to_string(),
            value: dyn_cls,
            static_prefix: prefix,
        });
    } else if !static_classes.is_empty() {
        buf.push_str(" class=\"");
        buf.push_str(&escape_html_str(&static_classes.join(" ")));
        buf.push('"');
    }

    for attr in &el.attrs {
        let mapped = if el.is_island {
            map_island_attr_name(&attr.name)
        } else {
            attr.name.as_str()
        };
        if mapped == "class" {
            continue;
        }
        match &attr.value {
            ViewAttrValue::Flag => {
                buf.push(' ');
                buf.push_str(mapped);
            }
            ViewAttrValue::Expr(e) => match try_static_attr_val(e) {
                Some(StaticAttrVal::Text(t)) => {
                    // For island `props: ""` omit empty data-props to match `grace_html_island`
                    if el.is_island && mapped == "data-props" && t.is_empty() {
                        continue;
                    }
                    buf.push(' ');
                    buf.push_str(mapped);
                    buf.push_str("=\"");
                    buf.push_str(&escape_html_str(&t));
                    buf.push('"');
                }
                Some(StaticAttrVal::Bool(true)) => {
                    buf.push(' ');
                    buf.push_str(mapped);
                }
                Some(StaticAttrVal::Bool(false)) => {}
                None => {
                    flush_static(buf, out);
                    out.push(HtmlOp::DynamicAttr {
                        name: mapped.to_string(),
                        value: e,
                        static_prefix: None,
                    });
                }
            },
        }
    }

    if el.is_island && !has_trigger {
        buf.push_str(" data-trigger=\"visible\"");
    }

    buf.push('>');

    if is_void_tag(tag) {
        return;
    }

    lower_nodes_into(&el.children, buf, out);

    buf.push_str("</");
    buf.push_str(tag);
    buf.push('>');
}

fn lower_nodes_into<'a>(nodes: &'a [ViewNode], buf: &mut String, out: &mut Vec<HtmlOp<'a>>) {
    for node in nodes {
        match node {
            ViewNode::Element(el) => lower_element(el, buf, out),
            ViewNode::Text(e) | ViewNode::Expr(e) => {
                if let Some(st) = try_static_text(e) {
                    buf.push_str(&st);
                } else {
                    flush_static(buf, out);
                    out.push(HtmlOp::DynamicText(e));
                }
            }
            ViewNode::Raw(e) | ViewNode::Component(e) => {
                if let ExprKind::Literal(Literal::Str(s) | Literal::CStr(s)) = &e.kind {
                    buf.push_str(s);
                } else {
                    flush_static(buf, out);
                    out.push(HtmlOp::Raw(e));
                }
            }
            ViewNode::CodeGrace(e) => {
                flush_static(buf, out);
                out.push(HtmlOp::CodeGrace(e));
            }
            ViewNode::If {
                cond,
                then_nodes,
                else_nodes,
                ..
            } => {
                flush_static(buf, out);
                out.push(HtmlOp::If {
                    cond,
                    then_ops: lower_html_nodes(then_nodes),
                    else_ops: lower_html_nodes(else_nodes),
                });
            }
            ViewNode::For {
                pat, iter, body, ..
            } => {
                flush_static(buf, out);
                out.push(HtmlOp::For {
                    pat,
                    iter,
                    body_ops: lower_html_nodes(body),
                });
            }
            ViewNode::Stmt(stmt) => {
                flush_static(buf, out);
                out.push(HtmlOp::Stmt(stmt));
            }
        }
    }
}

/// Lowers an `html { ... }` AST node list into a coalesced sequence of `HtmlOp`s.
pub fn lower_html_nodes<'a>(nodes: &'a [ViewNode]) -> Vec<HtmlOp<'a>> {
    let mut out = Vec::new();
    let mut buf = String::new();
    lower_nodes_into(nodes, &mut buf, &mut out);
    flush_static(&mut buf, &mut out);
    out
}

/// If the entire `html { ... }` block folded to a single static string, returns it.
pub fn as_pure_static<'a>(ops: &'a [HtmlOp<'a>]) -> Option<&'a str> {
    match ops {
        [] => Some(""),
        [HtmlOp::Static(s)] => Some(s.as_str()),
        _ => None,
    }
}

/// Estimates an initial buffer capacity to avoid reallocations at runtime.
pub fn estimate_capacity(ops: &[HtmlOp<'_>]) -> usize {
    let mut cap = 64usize;
    for op in ops {
        match op {
            HtmlOp::Static(s) => cap += s.len(),
            HtmlOp::DynamicText(_) | HtmlOp::DynamicAttr { .. } => cap += 64,
            HtmlOp::Raw(_) => cap += 512,
            HtmlOp::CodeGrace(_) => cap += 512,
            HtmlOp::If {
                then_ops, else_ops, ..
            } => cap += estimate_capacity(then_ops).max(estimate_capacity(else_ops)),
            HtmlOp::For { body_ops, .. } => cap += estimate_capacity(body_ops) * 4,
            HtmlOp::Stmt(_) => {}
        }
    }
    cap
}
