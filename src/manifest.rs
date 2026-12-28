//! `package.grace` & `workspace.grace` manifest parser, capability policy, and `grace audit`.

use crate::ast::*;
use crate::diag::DiagBag;
use crate::parser::Parser;
use crate::span::{FileId, Span};
use std::collections::BTreeSet;
use std::fmt::Write as _;

#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum Capability {
    FsRead,
    FsWrite,
    Net,
    Process,
    Env,
    Stdio,
    Clock,
    Random,
    Db,
    Async,
    Ui,
}

impl Capability {
    pub fn from_variant(name: &str) -> Option<Self> {
        Some(match name {
            "FsRead" | "Fs" => Capability::FsRead,
            "FsWrite" => Capability::FsWrite,
            "Net" => Capability::Net,
            "Process" => Capability::Process,
            "Env" => Capability::Env,
            "Stdio" => Capability::Stdio,
            "Clock" => Capability::Clock,
            "Random" => Capability::Random,
            "Db" => Capability::Db,
            "Async" | "Scheduler" => Capability::Async,
            "Ui" => Capability::Ui,
            _ => return None,
        })
    }

    pub fn from_effect_path(path: &str) -> Option<Self> {
        let p = path.strip_prefix("std.").unwrap_or(path);
        match p {
            "fs.Read" | "Fs.Read" => Some(Capability::FsRead),
            "fs.Write" | "Fs.Write" | "fs.Fs" => Some(Capability::FsWrite),
            "net.Http" | "net.Net" | "Net" => Some(Capability::Net),
            "proc.Process" | "Process" => Some(Capability::Process),
            "env.Env" | "Env" => Some(Capability::Env),
            "io.Stdio" | "Stdio" => Some(Capability::Stdio),
            "time.Clock" | "Clock" => Some(Capability::Clock),
            "rand.Random" | "Random" => Some(Capability::Random),
            "sql.Db" | "Db" => Some(Capability::Db),
            "task.Async" | "Async" => Some(Capability::Async),
            "ui.Window" | "Ui" => Some(Capability::Ui),
            _ => None,
        }
    }

    pub fn as_str(&self) -> &'static str {
        match self {
            Capability::FsRead => "FsRead",
            Capability::FsWrite => "FsWrite",
            Capability::Net => "Net",
            Capability::Process => "Process",
            Capability::Env => "Env",
            Capability::Stdio => "Stdio",
            Capability::Clock => "Clock",
            Capability::Random => "Random",
            Capability::Db => "Db",
            Capability::Async => "Async",
            Capability::Ui => "Ui",
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum FfiGrant {
    Deny,
    SandboxWasm,
    TrustedNative(Vec<String>),
}

impl FfiGrant {
    pub fn summary(&self) -> String {
        match self {
            FfiGrant::Deny => "denied (pure Grace)".to_string(),
            FfiGrant::SandboxWasm => "sandbox:wasm (RLBox/Wasm isolated)".to_string(),
            FfiGrant::TrustedNative(syms) => {
                format!("TRUSTED NATIVE ({} symbols: {})", syms.len(), syms.join(", "))
            }
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct DepSpec {
    pub alias: String,
    pub source: String,
    pub caps: BTreeSet<Capability>,
    pub ffi: FfiGrant,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct GrantSpec {
    pub via: Vec<String>,
    pub caps: BTreeSet<Capability>,
    pub ffi: FfiGrant,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PackageManifest {
    pub name: String,
    pub version: String,
    pub entry: Option<String>,
    /// Least privilege by default: empty set = strictly pure!
    pub caps: BTreeSet<Capability>,
    pub test_caps: BTreeSet<Capability>,
    pub deps: Vec<DepSpec>,
    pub grants: Vec<GrantSpec>,
    pub ffi: FfiGrant,
}

impl Default for PackageManifest {
    fn default() -> Self {
        Self {
            name: "app".to_string(),
            version: "0.1.0".to_string(),
            entry: Some("main".to_string()),
            caps: BTreeSet::new(),
            test_caps: BTreeSet::new(),
            deps: Vec::new(),
            grants: Vec::new(),
            ffi: FfiGrant::Deny,
        }
    }
}

impl PackageManifest {
    /// Parses a `package.grace` manifest written as a `Package { ... }` expression.
    pub fn parse(file: FileId, src: &str, diags: &mut DiagBag) -> Self {
        let expr = Parser::parse_single_expr(file, src, 0, diags);
        let mut manifest = PackageManifest::default();
        let ExprKind::StructLit { path, fields, .. } = expr.kind else {
            diags.error(
                "invalid_manifest",
                "package.grace must contain a `Package { ... }` declaration",
                expr.span,
            );
            return manifest;
        };
        if path.display() != "Package" {
            diags.error(
                "invalid_manifest",
                format!("expected `Package {{ ... }}`, found `{}`", path.display()),
                expr.span,
            );
            return manifest;
        }

        for field in fields {
            match field.name.name.as_str() {
                "name" => {
                    if let ExprKind::Literal(Literal::Str(s)) = field.value.kind {
                        manifest.name = s;
                    }
                }
                "version" => {
                    if let ExprKind::Literal(Literal::Str(s)) = field.value.kind {
                        manifest.version = s;
                    }
                }
                "entry" => {
                    if let ExprKind::Literal(Literal::Str(s)) = field.value.kind {
                        manifest.entry = Some(s);
                    }
                }
                "caps" => {
                    manifest.caps = parse_cap_array(&field.value, diags);
                }
                "test_caps" => {
                    manifest.test_caps = parse_cap_array(&field.value, diags);
                }
                "ffi" => {
                    manifest.ffi = parse_ffi_grant(&field.value, diags);
                }
                "deps" => {
                    if let ExprKind::MapLit(entries) = field.value.kind {
                        for (k, v) in entries {
                            let alias = match k.kind {
                                ExprKind::Literal(Literal::Str(s)) => s,
                                ExprKind::Path { path, .. } => path.display(),
                                _ => continue,
                            };
                            if let Some(dep) = parse_dep_spec(alias, &v, diags) {
                                manifest.deps.push(dep);
                            }
                        }
                    }
                }
                "grants" => {
                    if let ExprKind::Array(items) = field.value.kind {
                        for it in items {
                            if let Some(g) = parse_grant_spec(&it, diags) {
                                manifest.grants.push(g);
                            }
                        }
                    }
                }
                _ => {}
            }
        }
        manifest
    }

    /// Checks whether a required capability is allowed for this package.
    pub fn check_capability(&self, cap: &Capability, in_test: bool, span: Span, diags: &mut DiagBag) {
        let allowed = self.caps.contains(cap) || (in_test && self.test_caps.contains(cap));
        if !allowed {
            diags.push(
                crate::diag::Diagnostic::error(
                    "capability_denied",
                    format!(
                        "package `{}` does not hold capability `.{}` (least-privilege default is pure `caps: []`)",
                        self.name,
                        cap.as_str()
                    ),
                    span,
                )
                .with_help(format!(
                    "add `.{}` to `{}` in `package.grace` or provide a pure/in-memory handler in `with ... {{ ... }}`",
                    cap.as_str(),
                    if in_test { "test_caps" } else { "caps" }
                )),
            );
        }
    }

    /// Renders a human-readable `grace audit` security report.
    pub fn render_audit(&self) -> String {
        let mut out = String::new();
        let _ = writeln!(out, "Grace Capability & FFI Audit — {} v{}", self.name, self.version);
        let _ = writeln!(out, "────────────────────────────────────────────────────────");
        let caps_list: Vec<&str> = self.caps.iter().map(|c| c.as_str()).collect();
        let _ = writeln!(
            out,
            "Root capabilities : {}",
            if caps_list.is_empty() {
                "NONE (strictly pure)".to_string()
            } else {
                caps_list.join(", ")
            }
        );
        let _ = writeln!(out, "Root FFI tier     : {}", self.ffi.summary());
        if self.deps.is_empty() {
            let _ = writeln!(out, "Dependencies      : none");
        } else {
            let _ = writeln!(out, "Dependencies:");
            for dep in &self.deps {
                let dc: Vec<&str> = dep.caps.iter().map(|c| c.as_str()).collect();
                let _ = writeln!(
                    out,
                    "  • {} ({}) — caps: [{}] | ffi: {}",
                    dep.alias,
                    dep.source,
                    dc.join(", "),
                    dep.ffi.summary()
                );
            }
        }
        if !self.grants.is_empty() {
            let _ = writeln!(out, "Transitive Grants:");
            for g in &self.grants {
                let gc: Vec<&str> = g.caps.iter().map(|c| c.as_str()).collect();
                let _ = writeln!(
                    out,
                    "  • via [{}] — caps: [{}] | ffi: {}",
                    g.via.join(" -> "),
                    gc.join(", "),
                    g.ffi.summary()
                );
            }
        }
        out
    }
}

fn parse_cap_array(expr: &Expr, diags: &mut DiagBag) -> BTreeSet<Capability> {
    let mut set = BTreeSet::new();
    if let ExprKind::Array(elems) = &expr.kind {
        for e in elems {
            let name = match &e.kind {
                ExprKind::LeadingDot { variant, .. } => Some(variant.name.as_str()),
                ExprKind::Path { path, .. } => Some(path.last_name()),
                _ => None,
            };
            if let Some(n) = name {
                if n == "Fs" {
                    set.insert(Capability::FsRead);
                    set.insert(Capability::FsWrite);
                } else if let Some(cap) = Capability::from_variant(n) {
                    set.insert(cap);
                } else {
                    diags.error(
                        "unknown_capability",
                        format!("unknown capability `.{n}`"),
                        e.span,
                    );
                }
            }
        }
    }
    set
}

fn parse_ffi_grant(expr: &Expr, _diags: &mut DiagBag) -> FfiGrant {
    match &expr.kind {
        ExprKind::LeadingDot { variant, args, .. } => match variant.name.as_str() {
            "Deny" => FfiGrant::Deny,
            "SandboxWasm" => FfiGrant::SandboxWasm,
            "TrustedNative" => {
                let mut syms = Vec::new();
                if let Some(args) = args {
                    for a in args {
                        if let ExprKind::Array(xs) = &a.value.kind {
                            for x in xs {
                                if let ExprKind::Literal(Literal::Str(s)) = &x.kind {
                                    syms.push(s.clone());
                                }
                            }
                        }
                    }
                }
                FfiGrant::TrustedNative(syms)
            }
            _ => FfiGrant::Deny,
        },
        _ => FfiGrant::Deny,
    }
}

fn parse_dep_spec(alias: String, expr: &Expr, diags: &mut DiagBag) -> Option<DepSpec> {
    let ExprKind::StructLit { fields, .. } = &expr.kind else {
        return None;
    };
    let mut source = "std".to_string();
    let mut caps = BTreeSet::new();
    let mut ffi = FfiGrant::Deny;
    for f in fields {
        match f.name.name.as_str() {
            "source" => source = format_dep_source(&f.value),
            "caps" => caps = parse_cap_array(&f.value, diags),
            "ffi" => ffi = parse_ffi_grant(&f.value, diags),
            _ => {}
        }
    }
    Some(DepSpec {
        alias,
        source,
        caps,
        ffi,
    })
}

fn format_dep_source(expr: &Expr) -> String {
    match &expr.kind {
        ExprKind::LeadingDot { variant, args, fields } => {
            if let Some(args) = args {
                let s: Vec<String> = args
                    .iter()
                    .map(|a| match &a.value.kind {
                        ExprKind::Literal(Literal::Str(st)) => format!("\"{st}\""),
                        _ => "...".to_string(),
                    })
                    .collect();
                format!(".{}({})", variant.name, s.join(", "))
            } else if let Some(fields) = fields {
                let s: Vec<String> = fields
                    .iter()
                    .map(|f| match &f.value.kind {
                        ExprKind::Literal(Literal::Str(st)) => format!("{}: \"{st}\"", f.name.name),
                        _ => format!("{}: ...", f.name.name),
                    })
                    .collect();
                format!(".{} {{ {} }}", variant.name, s.join(", "))
            } else {
                format!(".{}", variant.name)
            }
        }
        ExprKind::Literal(Literal::Str(s)) => format!("\"{s}\""),
        _ => "custom".to_string(),
    }
}

fn parse_grant_spec(expr: &Expr, diags: &mut DiagBag) -> Option<GrantSpec> {
    let ExprKind::StructLit { fields, .. } = &expr.kind else {
        return None;
    };
    let mut via = Vec::new();
    let mut caps = BTreeSet::new();
    let mut ffi = FfiGrant::Deny;
    for f in fields {
        match f.name.name.as_str() {
            "via" => {
                if let ExprKind::Array(xs) = &f.value.kind {
                    for x in xs {
                        if let ExprKind::Literal(Literal::Str(s)) = &x.kind {
                            via.push(s.clone());
                        }
                    }
                }
            }
            "caps" => caps = parse_cap_array(&f.value, diags),
            "ffi" => ffi = parse_ffi_grant(&f.value, diags),
            _ => {}
        }
    }
    Some(GrantSpec { via, caps, ffi })
}
