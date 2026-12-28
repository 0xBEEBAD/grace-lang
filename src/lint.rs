//! Static Linter for Grace (`grace lint`): enforces Zero-Silent-Clone, clean mutability,
//! non-silent error handling, and idiomatic naming.

use crate::ast::*;
use crate::diag::{DiagBag, Diagnostic};
use std::collections::{HashMap, HashSet};

pub fn lint_file(file: &SourceFile, diags: &mut DiagBag) {
    for item in &file.items {
        match &item.kind {
            ItemKind::Fn(f) => {
                // Naming check: functions must be snake_case
                if f.name.name.chars().any(|c| c.is_uppercase()) {
                    diags.warning(
                        "naming_fn_case",
                        format!("function `{}` should use `snake_case`", f.name.name),
                        f.name.span,
                    );
                }
                if let Some(FnBody::Block(b)) = &f.body {
                    lint_block(b, diags);
                }
            }
            ItemKind::Struct(s) => {
                if s.name.name.chars().next().is_some_and(|c| c.is_lowercase()) {
                    diags.warning(
                        "naming_type_case",
                        format!("struct `{}` should use `UpperCamelCase`", s.name.name),
                        s.name.span,
                    );
                }
            }
            ItemKind::Enum(e) => {
                if e.name.name.chars().next().is_some_and(|c| c.is_lowercase()) {
                    diags.warning(
                        "naming_type_case",
                        format!("enum `{}` should use `UpperCamelCase`", e.name.name),
                        e.name.span,
                    );
                }
            }
            ItemKind::Test(t) => lint_block(&t.body, diags),
            _ => {}
        }
    }
}

fn lint_block(b: &Block, diags: &mut DiagBag) {
    let mut declared_vars: HashMap<String, crate::span::Span> = HashMap::new();
    let mut mutated_vars: HashSet<String> = HashSet::new();

    for stmt in &b.stmts {
        match &stmt.kind {
            StmtKind::Var { pat, init, .. } => {
                lint_expr(init, &mut mutated_vars, diags);
                if let PatternKind::Ident { name, .. } = &pat.kind {
                    if !name.name.starts_with('_') {
                        declared_vars.insert(name.name.clone(), name.span);
                    }
                }
            }
            StmtKind::Let { init, .. }
            | StmtKind::Use { init, .. }
            | StmtKind::Defer(init)
            | StmtKind::ErrDefer(init)
            | StmtKind::Expr(init) => {
                lint_expr(init, &mut mutated_vars, diags);
            }
            StmtKind::Check { cond, else_expr } => {
                lint_expr(cond, &mut mutated_vars, diags);
                lint_expr(else_expr, &mut mutated_vars, diags);
            }
            StmtKind::Assert { cond, .. } => lint_expr(cond, &mut mutated_vars, diags),
            StmtKind::Item(_) => {}
        }
    }
    if let Some(tail) = &b.tail {
        lint_expr(tail, &mut mutated_vars, diags);
    }

    for (name, span) in declared_vars {
        if !mutated_vars.contains(&name) {
            diags.push(
                Diagnostic::warning(
                    "unnecessary_var",
                    format!("mutable variable `{name}` is never mutated"),
                    span,
                )
                .with_help(format!("change `var {name}` to `let {name}`")),
            );
        }
    }
}

fn lint_expr(e: &Expr, mutated: &mut HashSet<String>, diags: &mut DiagBag) {
    match &e.kind {
        ExprKind::Assign { target, value, .. } => {
            mark_mutated(target, mutated);
            lint_expr(value, mutated, diags);
        }
        ExprKind::Call { callee, args, .. } => {
            lint_expr(callee, mutated, diags);
            for a in args {
                if a.mode == ParamMode::Mut {
                    mark_mutated(&a.value, mutated);
                }
                lint_expr(&a.value, mutated, diags);
            }
        }
        ExprKind::MethodCall {
            receiver,
            method,
            args,
            ..
        } => {
            // Mutating receiver counts as mutation for `var` lint
            mark_mutated(receiver, mutated);
            lint_expr(receiver, mutated, diags);
            for a in args {
                if a.mode == ParamMode::Mut {
                    mark_mutated(&a.value, mutated);
                }
                lint_expr(&a.value, mutated, diags);
            }
            if method.name == "clone" {
                if let ExprKind::MethodCall { method: inner, .. } = &receiver.kind {
                    if inner.name == "to_owned" || inner.name == "clone" {
                        diags.warning(
                            "redundant_clone",
                            "redundant `.clone()` on an already-owned value",
                            e.span,
                        );
                    }
                }
            }
        }
        ExprKind::Try { body, catch_arms } => {
            lint_expr(body, mutated, diags);
            if let Some(arms) = catch_arms {
                for arm in arms {
                    if matches!(arm.pat.kind, PatternKind::Wildcard)
                        && matches!(arm.body.kind, ExprKind::Unit)
                    {
                        diags.warning(
                            "silent_catch",
                            "wildcard `catch` arm silently swallows errors and returns `()`",
                            arm.span,
                        );
                    }
                    lint_expr(&arm.body, mutated, diags);
                }
            }
        }
        ExprKind::Block(b) | ExprKind::Loop { body: b } => lint_block(b, diags),
        ExprKind::If {
            cond,
            then_block,
            else_branch,
        } => {
            lint_expr(cond, mutated, diags);
            lint_block(then_block, diags);
            if let Some(eb) = else_branch {
                lint_expr(eb, mutated, diags);
            }
        }
        ExprKind::While { cond, body } => {
            lint_expr(cond, mutated, diags);
            lint_block(body, diags);
        }
        ExprKind::For { iter, body, .. } => {
            lint_expr(iter, mutated, diags);
            lint_block(body, diags);
        }
        ExprKind::With { bindings, body } => {
            for b in bindings {
                lint_expr(&b.handler, mutated, diags);
            }
            lint_block(body, diags);
        }
        ExprKind::Handle { expr, arms, .. } => {
            lint_expr(expr, mutated, diags);
            for a in arms {
                lint_expr(&a.body, mutated, diags);
            }
        }
        ExprKind::Binary { lhs, rhs, .. } => {
            lint_expr(lhs, mutated, diags);
            lint_expr(rhs, mutated, diags);
        }
        ExprKind::Unary { expr: inner, .. } | ExprKind::TryOp(inner) => {
            lint_expr(inner, mutated, diags);
        }
        _ => {}
    }
}

fn mark_mutated(expr: &Expr, mutated: &mut HashSet<String>) {
    match &expr.kind {
        ExprKind::Path { path, .. } => {
            mutated.insert(path.display());
        }
        ExprKind::Field { base, .. } | ExprKind::Index { base, .. } => mark_mutated(base, mutated),
        ExprKind::Unary { expr: inner, .. } => mark_mutated(inner, mutated),
        _ => {}
    }
}
