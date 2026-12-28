//! Modular Type, Provenance, Split-Borrow, `must` Obligation & Algebraic Effect Checker.
//!
//! Enforces Grace's core static invariants (GRACE.md §5–8):
//! - Strictly modular signature checking (body edits never alter caller provenance!)
//! - Immutability (`let` vs `var`, no mutating `ref T`, `pub(read)` field sealing)
//! - Provenance lattice (`ref T of(...)`, elision, caller vs local `Arena` escape checking)
//! - Modular split-borrow projections (`self.{mut score, level}`) with Polonius last-use release
//! - `must` resource linearity + conditional-`Drop` generic containers (`Vec[File]` is `must`!)
//! - Algebraic effect checking (`abort`/`sync`/`ctl`), one-shot `resume` linearity, capability limits
//! - Guaranteed tail-call position checking (`become`)

use crate::ast::*;
use crate::diag::{DiagBag, Diagnostic};
use crate::manifest::{Capability, PackageManifest};
use crate::span::Span;
use crate::types::*;
use std::collections::{HashMap, HashSet};

#[derive(Clone, Debug)]
struct LocalVar {
    ty: Ty,
    mutable: bool,
    is_ref_alias: bool,
    /// True if value has been moved/consumed (`take` or terminal method).
    moved: bool,
    moved_span: Option<Span>,
    /// True if variable is a `must` obligation that MUST be consumed before scope exit.
    must_consume: bool,
    /// True if managed by `use [mut] x = ...` (automatically discharged on exit).
    auto_close: bool,
    /// Active provenance origins this local borrows from.
    borrows_from: Vec<ActiveBorrow>,
    decl_span: Span,
    /// For parameters: optional split-borrow projection restricting which fields may be read/mutated.
    param_proj: Option<ParamProjection>,
    /// True if this local is a parameter (and thus an allowed provenance target for return values).
    is_param: bool,
}

#[derive(Clone, Debug)]
struct ActiveBorrow {
    root: String,
    /// Empty string = whole root; otherwise field path e.g. `"name"` or `"stats.score"`.
    field_path: String,
    _mutable: bool,
    span: Span,
}

/// Output of checking a module/file, including inferred metadata for LSP & codegen.
#[derive(Clone, Debug, Default)]
pub struct CheckOutput {
    pub env: TypeEnv,
    pub inferred_types: HashMap<(u32, u32), Ty>,
}

pub struct Checker<'a> {
    pub env: TypeEnv,
    pub diags: &'a mut DiagBag,
    pub manifest: Option<&'a PackageManifest>,
    current_module: String,
    scopes: Vec<HashMap<String, LocalVar>>,
    /// Function context
    fn_ret_ty: Ty,
    fn_allowed_return_prov: ProvenanceSet,
    fn_effects: EffectSet,
    fn_throws: Vec<Ty>,
    fn_in_test: bool,
    fn_has_defer_or_use: bool,
    /// Track active `ctl` handler resume counts (enforces one-shot linearity!)
    ctl_resume_count: Option<usize>,
    /// Variables used AFTER the current statement (for Polonius last-use loan release!)
    live_after_stmt: HashSet<String>,
    /// Record all locals declared in the current function for accurate escape diagnostics
    /// even after inner block scopes pop.
    fn_locals_history: HashMap<String, (Ty, Span)>,
    /// Hover type table
    pub inferred_types: HashMap<(u32, u32), Ty>,
}

impl<'a> Checker<'a> {
    pub fn new(diags: &'a mut DiagBag) -> Self {
        Self {
            env: TypeEnv::with_builtins(),
            diags,
            manifest: None,
            current_module: "root".to_string(),
            scopes: Vec::new(),
            fn_ret_ty: Ty::Unit,
            fn_allowed_return_prov: ProvenanceSet::empty(),
            fn_effects: EffectSet::pure(),
            fn_throws: Vec::new(),
            fn_in_test: false,
            fn_has_defer_or_use: false,
            ctl_resume_count: None,
            live_after_stmt: HashSet::new(),
            fn_locals_history: HashMap::new(),
            inferred_types: HashMap::new(),
        }
    }

    pub fn with_manifest(mut self, manifest: &'a PackageManifest) -> Self {
        self.manifest = Some(manifest);
        self
    }

    pub fn check_file(mut self, file: &SourceFile, module_name: &str) -> CheckOutput {
        self.current_module = module_name.to_string();
        // Pass 1: Collect all type, effect, handler, trait, and function signatures (strictly modular!)
        self.collect_signatures(file);
        // Pass 2: Check copy-struct soundness, impls, functions, handlers, tests, consts
        self.check_items(file);
        CheckOutput {
            env: self.env,
            inferred_types: self.inferred_types,
        }
    }

    /// Checks a multi-module project enforcing cross-module `pub(read)` and signature boundaries!
    pub fn check_modules(mut self, modules: &[(String, &SourceFile)]) -> CheckOutput {
        for (mod_name, file) in modules {
            self.current_module = mod_name.clone();
            self.collect_signatures(file);
        }
        for (mod_name, file) in modules {
            self.current_module = mod_name.clone();
            self.check_items(file);
        }
        CheckOutput {
            env: self.env,
            inferred_types: self.inferred_types,
        }
    }

    // ---------- Pass 1: Signature Collection ----------

    fn collect_signatures(&mut self, file: &SourceFile) {
        for item in &file.items {
            match &item.kind {
                ItemKind::Struct(s) => {
                    let fields = match &s.body {
                        StructBody::Named(fs) => fs
                            .iter()
                            .map(|f| FieldInfo {
                                name: f.name.name.clone(),
                                ty: self.resolve_type(&f.ty),
                                vis: f.vis,
                                has_default: f.default.is_some(),
                            })
                            .collect(),
                        StructBody::Tuple(ts) => ts
                            .iter()
                            .enumerate()
                            .map(|(i, f)| FieldInfo {
                                name: i.to_string(),
                                ty: self.resolve_type(&f.ty),
                                vis: f.vis,
                                has_default: f.default.is_some(),
                            })
                            .collect(),
                        StructBody::Unit => Vec::new(),
                    };
                    self.env.structs.insert(
                        s.name.name.clone(),
                        StructInfo {
                            name: s.name.name.clone(),
                            qual: s.qual,
                            fields,
                            defining_module: self.current_module.clone(),
                            has_close_method: false,
                        },
                    );
                }
                ItemKind::Enum(e) => {
                    let mut variants = std::collections::BTreeMap::new();
                    for v in &e.variants {
                        let tys = match &v.body {
                            StructBody::Unit => vec![],
                            StructBody::Tuple(fs) => {
                                fs.iter().map(|f| self.resolve_type(&f.ty)).collect()
                            }
                            StructBody::Named(fs) => {
                                fs.iter().map(|f| self.resolve_type(&f.ty)).collect()
                            }
                        };
                        variants.insert(v.name.name.clone(), tys);
                    }
                    self.env.enums.insert(
                        e.name.name.clone(),
                        EnumInfo {
                            name: e.name.name.clone(),
                            qual: e.qual,
                            variants,
                        },
                    );
                }
                ItemKind::TypeAlias(ta) => {
                    if let Some(ref pred) = ta.refinement {
                        let base = self.resolve_type(&ta.target);
                        self.env.refined_types.insert(
                            ta.name.name.clone(),
                            RefinedTypeInfo {
                                name: ta.name.name.clone(),
                                base,
                                pred: pred.clone(),
                            },
                        );
                    }
                }
                ItemKind::Trait(t) => {
                    self.env.traits.insert(t.name.name.clone());
                }
                ItemKind::Effect(eff) => {
                    let mut ops = HashMap::new();
                    for op in &eff.ops {
                        let sig = self.build_fn_sig(&op.sig, None);
                        ops.insert(op.sig.name.name.clone(), (op.discipline, sig));
                    }
                    self.env.effects.insert(
                        eff.name.name.clone(),
                        EffectInfo {
                            name: eff.name.name.clone(),
                            ops,
                        },
                    );
                }
                ItemKind::Handler(h) => {
                    let handled: Vec<String> =
                        h.handles.items.iter().map(|i| i.path.display()).collect();
                    self.env.handlers.insert(h.path.display(), handled);
                }
                ItemKind::Fn(f) => {
                    let sig = self.build_fn_sig(f, None);
                    self.env.functions.insert(f.name.name.clone(), sig);
                }
                ItemKind::Impl(imp) => {
                    let owner_name = match &imp.target.kind {
                        TypeKind::Path { path, .. } => path.last_name().to_string(),
                        _ => format!("{}", self.resolve_type(&imp.target)),
                    };
                    if let Some(tr) = &imp.trait_ref {
                        if let TypeKind::Path { path, .. } = &tr.kind {
                            self.env
                                .trait_impls
                                .insert((path.last_name().to_string(), owner_name.clone()));
                        }
                    }
                    for sub in &imp.items {
                        if let ItemKind::Fn(f) = &sub.kind {
                            let sig = self.build_fn_sig(f, Some(&owner_name));
                            if f.name.name == "close" {
                                if let Some(si) = self.env.structs.get_mut(&owner_name) {
                                    si.has_close_method = true;
                                }
                            }
                            self.env
                                .methods
                                .insert((owner_name.clone(), f.name.name.clone()), sig);
                        }
                    }
                }
                _ => {}
            }
        }
    }

    fn build_fn_sig(&self, f: &FnDecl, owner: Option<&str>) -> FnSig {
        let mut params = Vec::new();
        for p in &f.params {
            let mut mode = p.mode;
            let ty = if p.is_self {
                match owner {
                    Some(o) => Ty::Named {
                        name: o.to_string(),
                        args: vec![],
                        prov: ProvenanceSet::empty(),
                    },
                    None => Ty::Unknown,
                }
            } else {
                p.ty.as_ref()
                    .map(|t| self.resolve_type(t))
                    .unwrap_or(Ty::Unknown)
            };
            let mut proj = ParamProjection::default();
            if let Some(fp) = &p.proj {
                for item in &fp.items {
                    let path = item
                        .path
                        .iter()
                        .map(|i| i.name.as_str())
                        .collect::<Vec<_>>()
                        .join(".");
                    if item.mutable {
                        mode = ParamMode::Mut;
                    }
                    proj.fields.push((path, item.mutable));
                }
            }
            params.push((p.name.name.clone(), mode, ty, proj));
        }

        let mut ret = f
            .ret
            .as_ref()
            .map(|r| self.resolve_type(r))
            .unwrap_or(Ty::Unit);

        // Apply modular provenance elision on return type (GRACE.md §6.2)
        if (ret.is_ref() || matches!(ret, Ty::Named { .. })) && ret.provenance().is_empty() {
            let borrowing_params: Vec<&str> = params
                .iter()
                .filter(|(_, m, _, _)| *m != ParamMode::Take)
                .map(|(n, _, _, _)| n.as_str())
                .collect();
            if ret.is_ref() {
                if params.first().is_some_and(|(n, m, _, _)| n == "self" && *m != ParamMode::Take) {
                    ret = ret.with_provenance(ProvenanceSet::single("self"));
                } else if borrowing_params.len() == 1 {
                    ret = ret.with_provenance(ProvenanceSet::single(borrowing_params[0]));
                }
            }
        }

        let mut effects = EffectSet::pure();
        let effect_vars: HashSet<&str> = f
            .generics
            .iter()
            .filter_map(|g| match &g.kind {
                GenericParamKind::Effect(id) => Some(id.name.as_str()),
                _ => None,
            })
            .collect();
        if let Some(row) = &f.effects {
            for it in &row.items {
                let name = it.path.display();
                if effect_vars.contains(name.as_str()) {
                    effects.insert_var(name);
                } else {
                    effects.insert_effect(name);
                }
            }
        }

        let throws = match &f.throws {
            Some(t) => self.flatten_error_union(t),
            None => Vec::new(),
        };

        FnSig {
            name: f.name.name.clone(),
            owner_type: owner.map(|s| s.to_string()),
            params,
            ret,
            effects,
            throws,
            is_comptime: f.is_comptime,
            has_requires: !f.requires.is_empty(),
        }
    }

    fn flatten_error_union(&self, t: &TypeExpr) -> Vec<Ty> {
        match &t.kind {
            TypeKind::Union(ms) => ms.iter().flat_map(|m| self.flatten_error_union(m)).collect(),
            _ => vec![self.resolve_type(t)],
        }
    }

    pub fn resolve_type(&self, t: &TypeExpr) -> Ty {
        let prov = match &t.provenance {
            Some(p) => {
                let mut set = ProvenanceSet::empty();
                for id in &p.items {
                    set.origins.insert(id.name.clone());
                }
                set
            }
            None => ProvenanceSet::empty(),
        };

        let base = match &t.kind {
            TypeKind::Unit => Ty::Unit,
            TypeKind::Never => Ty::Never,
            TypeKind::SelfType => Ty::TypeVar("Self".to_string()),
            TypeKind::Infer => Ty::Unknown,
            TypeKind::Tuple(ts) => Ty::Tuple(ts.iter().map(|x| self.resolve_type(x)).collect()),
            TypeKind::Slice(elem) => Ty::Slice {
                elem: Box::new(self.resolve_type(elem)),
                prov: prov.clone(),
            },
            TypeKind::Array { elem, len } => {
                let n = match &len.kind {
                    ExprKind::Literal(Literal::Int(v, _)) if *v >= 0 => *v as usize,
                    _ => 0,
                };
                Ty::Array {
                    elem: Box::new(self.resolve_type(elem)),
                    len: n,
                }
            }
            TypeKind::Ref { mutable, inner } => Ty::Ref {
                mutable: *mutable,
                inner: Box::new(self.resolve_type(inner)),
                prov: prov.clone(),
            },
            TypeKind::Union(ms) => Ty::Union(ms.iter().map(|m| self.resolve_type(m)).collect()),
            TypeKind::Dyn(bs) => Ty::Dyn(
                bs.iter()
                    .map(|b| match b {
                        TypeBound::Trait { path, .. } => path.display(),
                        TypeBound::Callable(_) => "Fn".to_string(),
                    })
                    .collect(),
            ),
            TypeKind::Callable {
                storage,
                kind,
                params,
                ret,
                effects,
                throws,
            } => {
                let ps = params
                    .iter()
                    .map(|p| (p.mode, self.resolve_type(&p.ty)))
                    .collect();
                let r = ret
                    .as_ref()
                    .map(|x| self.resolve_type(x))
                    .unwrap_or(Ty::Unit);
                let mut eff = EffectSet::pure();
                if let Some(er) = effects {
                    for it in &er.items {
                        let name = it.path.display();
                        if name.len() == 1 && name.chars().next().is_some_and(|c| c.is_lowercase()) {
                            eff.insert_var(name);
                        } else {
                            eff.insert_effect(name);
                        }
                    }
                }
                let th = throws
                    .as_ref()
                    .map(|th| self.flatten_error_union(th))
                    .unwrap_or_default();
                Ty::Callable {
                    storage: *storage,
                    kind: *kind,
                    params: ps,
                    ret: Box::new(r),
                    effects: eff,
                    throws: th,
                    prov: prov.clone(),
                }
            }
            TypeKind::Path { path, args } => {
                let full = path.display();
                match full.as_str() {
                    "bool" => Ty::Bool,
                    "char" => Ty::Char,
                    "str" => Ty::Str,
                    "Bytes" | "std.bytes.Bytes" => Ty::Bytes,
                    "i8" => Ty::I8,
                    "i16" => Ty::I16,
                    "i32" => Ty::I32,
                    "i64" => Ty::I64,
                    "i128" => Ty::I128,
                    "isize" => Ty::Isize,
                    "u8" => Ty::U8,
                    "u16" => Ty::U16,
                    "u32" => Ty::U32,
                    "u64" => Ty::U64,
                    "u128" => Ty::U128,
                    "usize" => Ty::Usize,
                    "f16" => Ty::F16,
                    "f32" => Ty::F32,
                    "f64" => Ty::F64,
                    "Arena" | "std.mem.Arena" => Ty::Arena,
                    _ => {
                        let mut ty_args = Vec::new();
                        let mut p = prov.clone();
                        for a in args {
                            match a {
                                GenericArg::Type(t) => ty_args.push(self.resolve_type(t)),
                                GenericArg::Provenance(pc) => {
                                    for id in &pc.items {
                                        p.origins.insert(id.name.clone());
                                    }
                                }
                                GenericArg::Expr(_) => {}
                            }
                        }
                        if full.len() == 1 && full.chars().next().is_some_and(|c| c.is_uppercase()) {
                            Ty::TypeVar(full)
                        } else {
                            Ty::Named {
                                name: full,
                                args: ty_args,
                                prov: p,
                            }
                        }
                    }
                }
            }
        };

        if !prov.is_empty() {
            base.with_provenance(prov)
        } else {
            base
        }
    }

    // ---------- Pass 2: Checking Items ----------

    fn check_items(&mut self, file: &SourceFile) {
        for item in &file.items {
            match &item.kind {
                ItemKind::Struct(s) => {
                    if s.qual == ResourceQual::Copy {
                        if let StructBody::Named(fs) = &s.body {
                            for f in fs {
                                let fty = self.resolve_type(&f.ty);
                                if !self.env.is_copy(&fty) {
                                    self.diags.push(
                                        Diagnostic::error(
                                            "invalid_copy_type",
                                            format!(
                                                "`copy struct {}` field `{}` has non-Copy type `{}`",
                                                s.name.name, f.name.name, fty
                                            ),
                                            f.span,
                                        )
                                        .with_help(
                                            "remove `copy` from the struct or replace the field with a `copy` type",
                                        ),
                                    );
                                }
                            }
                        }
                    }
                }
                ItemKind::Enum(e) => {
                    if e.qual == ResourceQual::Copy {
                        for v in &e.variants {
                            let fields_tys: Vec<(Span, Ty)> = match &v.body {
                                StructBody::Unit => vec![],
                                StructBody::Tuple(fs) => {
                                    fs.iter().map(|f| (f.span, self.resolve_type(&f.ty))).collect()
                                }
                                StructBody::Named(fs) => {
                                    fs.iter().map(|f| (f.span, self.resolve_type(&f.ty))).collect()
                                }
                            };
                            for (sp, ty) in fields_tys {
                                if !self.env.is_copy(&ty) {
                                    self.diags.push(
                                        Diagnostic::error(
                                            "invalid_copy_type",
                                            format!(
                                                "`copy enum {}` variant `{}` carries non-Copy type `{}`",
                                                e.name.name, v.name.name, ty
                                            ),
                                            sp,
                                        )
                                        .with_help(
                                            "drop `copy` from the enum declaration (non-Copy payloads like `str` or `Vec` make the enum affine)",
                                        ),
                                    );
                                }
                            }
                        }
                    }
                }
                ItemKind::Fn(f) => {
                    self.check_fn(f, None);
                }
                ItemKind::Impl(imp) => {
                    let owner = match &imp.target.kind {
                        TypeKind::Path { path, .. } => path.last_name().to_string(),
                        _ => format!("{}", self.resolve_type(&imp.target)),
                    };
                    for sub in &imp.items {
                        if let ItemKind::Fn(f) = &sub.kind {
                            self.check_fn(f, Some(&owner));
                        }
                    }
                }
                ItemKind::Test(t) => {
                    self.check_test(t);
                }
                ItemKind::Handler(h) => {
                    self.check_handler_decl(h);
                }
                _ => {}
            }
        }
    }

    fn check_fn(&mut self, f: &FnDecl, owner: Option<&str>) {
        let sig = self.build_fn_sig(f, owner);

        // Modular provenance check on signature: returning a ref with >1 borrowing param and no `of(...)`
        if let Some(ret_ast) = &f.ret {
            let ret_ty = self.resolve_type(ret_ast);
            let borrow_params = sig
                .params
                .iter()
                .filter(|(_, m, _, _)| *m != ParamMode::Take)
                .count();
            let has_self = sig.params.first().is_some_and(|(n, _, _, _)| n == "self");
            if ret_ty.is_ref()
                && ret_ty.provenance().is_empty()
                && !has_self
                && borrow_params != 1
            {
                self.diags.push(
                    Diagnostic::error(
                        "ambiguous_return_provenance",
                        format!(
                            "function `{}` returns borrowed type `{}` with {} borrowing parameters and no `of(...)` provenance clause",
                            f.name.name, ret_ty, borrow_params
                        ),
                        ret_ast.span,
                    )
                    .with_help(
                        "specify which parameter(s) the returned borrow comes from, e.g. `-> ref str of(a, b)` or `of(static)`",
                    ),
                );
            }
        }

        // Check root capability policy on `main`
        if f.name.name == "main" {
            if let Some(manifest) = self.manifest {
                for eff in &sig.effects.effects {
                    if let Some(cap) = Capability::from_effect_path(eff) {
                        manifest.check_capability(&cap, false, f.span, self.diags);
                    }
                }
            }
        }

        let Some(body) = &f.body else {
            return;
        };

        self.scopes.clear();
        self.fn_locals_history.clear();
        self.push_scope();
        self.fn_ret_ty = sig.ret.clone();
        self.fn_allowed_return_prov = sig.ret.provenance();
        self.fn_effects = sig.effects.clone();
        self.fn_throws = sig.throws.clone();
        self.fn_in_test = false;
        self.fn_has_defer_or_use = false;

        for (i, (pname, mode, pty, proj)) in sig.params.iter().enumerate() {
            let is_must = *mode == ParamMode::Take && self.env.is_must(pty);
            let decl_span = f.params.get(i).map(|p| p.span).unwrap_or(f.span);
            let param_proj = if proj.fields.is_empty() {
                None
            } else {
                Some(proj.clone())
            };
            self.define_var(
                pname.clone(),
                LocalVar {
                    ty: pty.clone(),
                    mutable: *mode == ParamMode::Mut || *mode == ParamMode::Take,
                    is_ref_alias: false,
                    moved: false,
                    moved_span: None,
                    must_consume: is_must,
                    auto_close: false,
                    borrows_from: Vec::new(),
                    decl_span,
                    param_proj,
                    is_param: true,
                },
            );
        }

        let body_ty = match body {
            FnBody::Block(blk) => self.check_block(blk, true),
            FnBody::Expr(expr) => self.check_expr(expr, true),
        };

        // Check return type & return provenance
        if !body_ty.compatible_with(&sig.ret) && sig.ret != Ty::Unit {
            self.diags.error(
                "type_mismatch",
                format!(
                    "function `{}` returns `{}` but declared `{}`",
                    f.name.name, body_ty, sig.ret
                ),
                f.span,
            );
        }
        self.verify_return_provenance(&body_ty, f.span);

        self.pop_scope_check_must(f.span);
    }

    fn check_test(&mut self, t: &TestDecl) {
        self.scopes.clear();
        self.fn_locals_history.clear();
        self.push_scope();
        self.fn_ret_ty = Ty::Unit;
        self.fn_allowed_return_prov = ProvenanceSet::empty();
        // Tests infer `throws` freely; effects still require `with` handlers unless in `test_caps`
        self.fn_effects = EffectSet::pure();
        self.fn_throws = vec![Ty::Unknown];
        self.fn_in_test = true;
        self.fn_has_defer_or_use = false;

        for p in &t.params {
            let ty = p
                .ty
                .as_ref()
                .map(|x| self.resolve_type(x))
                .unwrap_or(Ty::Unknown);
            self.define_var(
                p.name.name.clone(),
                LocalVar {
                    ty,
                    mutable: p.mode == ParamMode::Mut,
                    is_ref_alias: false,
                    moved: false,
                    moved_span: None,
                    must_consume: false,
                    auto_close: false,
                    borrows_from: Vec::new(),
                    decl_span: p.span,
                    param_proj: None,
                    is_param: true,
                },
            );
        }

        let _ = self.check_block(&t.body, true);
        self.pop_scope_check_must(t.span);
    }

    fn check_handler_decl(&mut self, h: &HandlerDecl) {
        self.scopes.clear();
        self.fn_locals_history.clear();
        self.push_scope();
        self.fn_effects = EffectSet::pure();
        if let Some(effs) = &h.effects {
            for e in &effs.items {
                self.fn_effects.insert_effect(e.path.display());
            }
        }
        self.fn_throws = h
            .throws
            .as_ref()
            .map(|t| self.flatten_error_union(t))
            .unwrap_or_default();

        for p in &h.params {
            let ty = p
                .ty
                .as_ref()
                .map(|t| self.resolve_type(t))
                .unwrap_or(Ty::Unknown);
            self.define_var(
                p.name.name.clone(),
                LocalVar {
                    ty,
                    mutable: p.mode != ParamMode::Borrow,
                    is_ref_alias: false,
                    moved: false,
                    moved_span: None,
                    must_consume: false,
                    auto_close: false,
                    borrows_from: Vec::new(),
                    decl_span: p.span,
                    param_proj: None,
                    is_param: true,
                },
            );
        }

        for member in &h.members {
            match member {
                HandlerMember::Stmt(s) => self.check_stmt(s),
                HandlerMember::Arm(arm) => self.check_handler_arm(arm),
            }
        }
        self.pop_scope_check_must(h.span);
    }

    fn check_handler_arm(&mut self, arm: &HandlerArm) {
        self.push_scope();
        for p in &arm.params {
            self.bind_pattern(p, Ty::Unknown, false, false);
        }
        let saved_resume = self.ctl_resume_count;
        if arm.discipline == Some(OpDiscipline::Ctl) {
            self.ctl_resume_count = Some(0);
        }
        let _ = self.check_expr(&arm.body, false);
        self.ctl_resume_count = saved_resume;
        self.pop_scope_check_must(arm.span);
    }

    // ---------- Scopes, Loans & Must Checking ----------

    fn push_scope(&mut self) {
        self.scopes.push(HashMap::new());
    }

    fn define_var(&mut self, name: String, var: LocalVar) {
        if !var.is_param {
            self.fn_locals_history
                .insert(name.clone(), (var.ty.clone(), var.decl_span));
        }
        if let Some(top) = self.scopes.last_mut() {
            top.insert(name, var);
        }
    }

    fn lookup_var(&self, name: &str) -> Option<&LocalVar> {
        for scope in self.scopes.iter().rev() {
            if let Some(v) = scope.get(name) {
                return Some(v);
            }
        }
        None
    }

    fn lookup_var_mut(&mut self, name: &str) -> Option<&mut LocalVar> {
        for scope in self.scopes.iter_mut().rev() {
            if let Some(v) = scope.get_mut(name) {
                return Some(v);
            }
        }
        None
    }

    fn pop_scope_check_must(&mut self, scope_span: Span) {
        if let Some(scope) = self.scopes.pop() {
            for (name, var) in scope {
                if var.must_consume && !var.moved && !var.auto_close {
                    self.diags.push(
                        Diagnostic::error(
                            "must_not_consumed",
                            format!(
                                "`must` obligation `{name}` of type `{}` is dropped without being consumed",
                                var.ty
                            ),
                            var.decl_span,
                        )
                        .with_label(scope_span, "scope ends here while obligation is still live")
                        .with_help(format!(
                            "consume `{name}` explicitly (e.g. `{name}.close()?`, `{name}.join()`, or bind with `use mut {name} = ...`)"
                        )),
                    );
                }
            }
        }
    }

    fn verify_return_provenance(&mut self, ret_ty: &Ty, span: Span) {
        let prov = ret_ty.provenance();
        if prov.is_empty() {
            return;
        }
        for origin in &prov.origins {
            if origin == "static" {
                continue;
            }
            if let Some((lty, lspan)) = self.fn_locals_history.get(origin).cloned() {
                let code = if lty == Ty::Arena {
                    "arena_escape"
                } else {
                    "provenance_escape"
                };
                self.diags.push(
                    Diagnostic::error(
                        code,
                        format!(
                            "returned value borrows from local `{origin}` which does not live past this function"
                        ),
                        span,
                    )
                    .with_label(lspan, format!("`{origin}` is owned locally here"))
                    .with_help(if lty == Ty::Arena {
                        "accept `mut arena: Arena` as a parameter and return `... of(arena)` instead"
                    } else {
                        "return an owned value (e.g. `.to_owned()` or `.clone()`) instead of a borrow"
                    }),
                );
                continue;
            }
            if !self.fn_allowed_return_prov.is_empty()
                && !self.fn_allowed_return_prov.origins.contains(origin)
            {
                self.diags.push(
                    Diagnostic::error(
                        "provenance_mismatch",
                        format!(
                            "returned borrow depends on `{origin}`, which is not declared in signature provenance `{}`",
                            self.fn_allowed_return_prov.display()
                        ),
                        span,
                    )
                    .with_help(format!(
                        "add `{origin}` to the function's return provenance `of(...)` so callers can check it modularly"
                    )),
                );
            }
        }
    }

    /// Checks whether mutating `(root, mutated_field)` conflicts with any currently live borrow
    /// whose holder is still used in subsequent statements (Polonius last-use rule!).
    fn check_borrow_conflict(&mut self, root: &str, mutated_field: &str, span: Span) {
        let mut conflicts = Vec::new();
        for scope in &self.scopes {
            for (holder, var) in scope {
                if var.moved || !self.live_after_stmt.contains(holder) {
                    continue;
                }
                for b in &var.borrows_from {
                    if b.root == root && field_paths_overlap(&b.field_path, mutated_field) {
                        conflicts.push((holder.clone(), b.field_path.clone(), b.span));
                    }
                }
            }
        }
        for (holder, borrowed_field, borrow_span) in conflicts {
            let borrowed_desc = if borrowed_field.is_empty() {
                root.to_string()
            } else {
                format!("{root}.{borrowed_field}")
            };
            let mutated_desc = if mutated_field.is_empty() {
                root.to_string()
            } else {
                format!("{root}.{mutated_field}")
            };
            self.diags.push(
                Diagnostic::error(
                    "live_borrow_conflict",
                    format!(
                        "cannot mutate `{mutated_desc}` while `{holder}` holds a live borrow of `{borrowed_desc}`"
                    ),
                    span,
                )
                .with_label(borrow_span, format!("borrow of `{borrowed_desc}` created here"))
                .with_help("use a modular split-borrow projection `self.{mut other_field}` or end the borrow before mutating"),
            );
        }
    }

    // ---------- Blocks & Statements ----------

    fn check_block(&mut self, blk: &Block, tail_pos: bool) -> Ty {
        self.push_scope();
        let saved_live = self.live_after_stmt.clone();

        for (i, stmt) in blk.stmts.iter().enumerate() {
            // Compute variables referenced in remaining statements + tail expression (Polonius liveness!)
            let mut live = saved_live.clone();
            for rest in &blk.stmts[i + 1..] {
                collect_stmt_uses(rest, &mut live);
            }
            if let Some(tail) = &blk.tail {
                collect_expr_uses(tail, &mut live);
            }
            self.live_after_stmt = live;
            self.check_stmt(stmt);
        }

        self.live_after_stmt = saved_live;
        let ty = if let Some(tail) = &blk.tail {
            self.check_expr(tail, tail_pos)
        } else {
            Ty::Unit
        };

        self.pop_scope_check_must(blk.span);
        ty
    }

    fn check_stmt(&mut self, stmt: &Stmt) {
        match &stmt.kind {
            StmtKind::Let {
                pat,
                ty,
                init,
                else_block,
            } => {
                let mut init_ty = self.check_expr(init, false);
                // Destructuring a struct/enum moves/unpacks the scrutinee (discharging `must` inside `close(take self)`!)
                if matches!(pat.kind, PatternKind::Struct { .. } | PatternKind::Variant { .. }) {
                    self.mark_moved_if_place(init, init.span);
                }
                let borrows = extract_expr_borrows(init, &init_ty, init.span);
                if let Some(ann) = ty {
                    let expected = self.resolve_type(ann);
                    if !init_ty.compatible_with(&expected) {
                        self.diags.error(
                            "type_mismatch",
                            format!("cannot initialize `{expected}` with `{init_ty}`"),
                            init.span,
                        );
                    }
                    // Preserve inferred provenance if annotation didn't specify one
                    let p = init_ty.provenance();
                    init_ty = if expected.provenance().is_empty() && !p.is_empty() {
                        expected.with_provenance(p)
                    } else {
                        expected
                    };
                }
                if let Some(eb) = else_block {
                    let _ = self.check_block(eb, false);
                }
                self.bind_pattern_with_borrows(pat, init_ty, false, false, false, borrows);
            }
            StmtKind::Var {
                pat,
                ty,
                init,
                is_ref_alias,
            } => {
                let mut init_ty = self.check_expr(init, false);
                let borrows = extract_expr_borrows(init, &init_ty, init.span);
                if let Some(ann) = ty {
                    let expected = self.resolve_type(ann);
                    if !init_ty.compatible_with(&expected) {
                        self.diags.error(
                            "type_mismatch",
                            format!("cannot initialize `{expected}` with `{init_ty}`"),
                            init.span,
                        );
                    }
                    init_ty = expected;
                }
                self.bind_pattern_with_borrows(pat, init_ty, true, *is_ref_alias, false, borrows);
            }
            StmtKind::Use {
                mutable,
                pat,
                ty,
                init,
                on_close,
            } => {
                self.fn_has_defer_or_use = true;
                let mut init_ty = self.check_expr(init, false);
                if let Some(ann) = ty {
                    init_ty = self.resolve_type(ann);
                }
                if let Some(oc) = on_close {
                    let _ = self.check_expr(oc, false);
                }
                self.bind_pattern_with_borrows(pat, init_ty, *mutable, false, true, Vec::new());
            }
            StmtKind::Defer(e) | StmtKind::ErrDefer(e) => {
                self.fn_has_defer_or_use = true;
                if expr_contains_jump(e) {
                    self.diags.error(
                        "jump_out_of_defer",
                        "cannot `return`, `break`, or `continue` out of a `defer`/`errdefer` block",
                        e.span,
                    );
                }
                let _ = self.check_expr(e, false);
            }
            StmtKind::Check { cond, else_expr } => {
                let cty = self.check_expr(cond, false);
                if !cty.compatible_with(&Ty::Bool) {
                    self.diags.error(
                        "type_mismatch",
                        format!("`check` condition must be `bool`, found `{cty}`"),
                        cond.span,
                    );
                }
                let _ = self.check_expr(else_expr, false);
            }
            StmtKind::Assert { cond, message } => {
                let cty = self.check_expr(cond, false);
                if !cty.compatible_with(&Ty::Bool) {
                    self.diags.error(
                        "type_mismatch",
                        format!("`assert` condition must be `bool`, found `{cty}`"),
                        cond.span,
                    );
                }
                if let Some(m) = message {
                    let _ = self.check_expr(m, false);
                }
            }
            StmtKind::Item(_) => {}
            StmtKind::Expr(e) => {
                let _ = self.check_expr(e, false);
            }
        }
    }

    fn bind_pattern(&mut self, pat: &Pattern, ty: Ty, mutable: bool, auto_close: bool) {
        self.bind_pattern_with_borrows(pat, ty, mutable, false, auto_close, Vec::new());
    }

    fn bind_pattern_with_borrows(
        &mut self,
        pat: &Pattern,
        ty: Ty,
        mutable: bool,
        is_ref_alias: bool,
        auto_close: bool,
        borrows: Vec<ActiveBorrow>,
    ) {
        match &pat.kind {
            PatternKind::Wildcard | PatternKind::Rest | PatternKind::Literal(_) | PatternKind::Range { .. } => {}
            PatternKind::Ident { mode, name, subpat } => {
                let is_mut = mutable || *mode == ParamMode::Mut;
                let must_consume = !auto_close && !ty.is_ref() && self.env.is_must(&ty);
                self.define_var(
                    name.name.clone(),
                    LocalVar {
                        ty: ty.clone(),
                        mutable: is_mut,
                        is_ref_alias,
                        moved: false,
                        moved_span: None,
                        must_consume,
                        auto_close,
                        borrows_from: borrows,
                        decl_span: name.span,
                        param_proj: None,
                        is_param: false,
                    },
                );
                if let Some(sp) = subpat {
                    self.bind_pattern(sp, ty, is_mut, auto_close);
                }
            }
            PatternKind::Tuple(ps) => {
                let elem_tys = match ty {
                    Ty::Tuple(ts) => ts,
                    _ => vec![Ty::Unknown; ps.len()],
                };
                for (i, p) in ps.iter().enumerate() {
                    let et = elem_tys.get(i).cloned().unwrap_or(Ty::Unknown);
                    self.bind_pattern(p, et, mutable, auto_close);
                }
            }
            PatternKind::Variant { args, .. } => match args {
                VariantPatArgs::Unit => {}
                VariantPatArgs::Tuple(ps) => {
                    for p in ps {
                        self.bind_pattern(p, Ty::Unknown, mutable, auto_close);
                    }
                }
                VariantPatArgs::Struct { fields, .. } => {
                    for f in fields {
                        if let Some(fp) = &f.pat {
                            self.bind_pattern(fp, Ty::Unknown, mutable, auto_close);
                        } else {
                            self.define_var(
                                f.name.name.clone(),
                                LocalVar {
                                    ty: Ty::Unknown,
                                    mutable: mutable || f.mode == ParamMode::Mut,
                                    is_ref_alias: false,
                                    moved: false,
                                    moved_span: None,
                                    must_consume: false,
                                    auto_close,
                                    borrows_from: Vec::new(),
                                    decl_span: f.name.span,
                                    param_proj: None,
                                    is_param: false,
                                },
                            );
                        }
                    }
                }
            },
            PatternKind::Struct { fields, .. } => {
                for f in fields {
                    if let Some(fp) = &f.pat {
                        self.bind_pattern(fp, Ty::Unknown, mutable, auto_close);
                    } else {
                        self.define_var(
                            f.name.name.clone(),
                            LocalVar {
                                ty: Ty::Unknown,
                                mutable: mutable || f.mode == ParamMode::Mut,
                                is_ref_alias: false,
                                moved: false,
                                moved_span: None,
                                must_consume: false,
                                auto_close,
                                borrows_from: Vec::new(),
                                decl_span: f.name.span,
                                param_proj: None,
                                is_param: false,
                            },
                        );
                    }
                }
            }
            PatternKind::Slice(items) => {
                let elem_ty = match ty {
                    Ty::Slice { elem, .. } | Ty::Array { elem, .. } => *elem,
                    _ => Ty::Unknown,
                };
                for it in items {
                    match it {
                        SlicePatItem::Pat(p) => self.bind_pattern(p, elem_ty.clone(), mutable, auto_close),
                        SlicePatItem::Rest(Some(id)) => {
                            self.define_var(
                                id.name.clone(),
                                LocalVar {
                                    ty: Ty::Slice {
                                        elem: Box::new(elem_ty.clone()),
                                        prov: ProvenanceSet::empty(),
                                    },
                                    mutable,
                                    is_ref_alias: false,
                                    moved: false,
                                    moved_span: None,
                                    must_consume: false,
                                    auto_close,
                                    borrows_from: Vec::new(),
                                    decl_span: id.span,
                                    param_proj: None,
                                    is_param: false,
                                },
                            );
                        }
                        SlicePatItem::Rest(None) => {}
                    }
                }
            }
            PatternKind::Or(ps) => {
                if let Some(first) = ps.first() {
                    self.bind_pattern(first, ty, mutable, auto_close);
                }
            }
        }
    }

    // ---------- Expressions ----------

    fn check_expr(&mut self, expr: &Expr, tail_pos: bool) -> Ty {
        let ty = self.check_expr_inner(expr, tail_pos);
        self.inferred_types
            .insert((expr.span.start, expr.span.end), ty.clone());
        ty
    }

    fn check_expr_inner(&mut self, expr: &Expr, tail_pos: bool) -> Ty {
        match &expr.kind {
            ExprKind::Literal(lit) => match lit {
                Literal::Int(_, suf) => match suf.as_deref() {
                    Some("i8") => Ty::I8,
                    Some("i16") => Ty::I16,
                    Some("i32") => Ty::I32,
                    Some("i64") => Ty::I64,
                    Some("i128") => Ty::I128,
                    Some("isize") => Ty::Isize,
                    Some("u8") => Ty::U8,
                    Some("u16") => Ty::U16,
                    Some("u32") => Ty::U32,
                    Some("u64") => Ty::U64,
                    Some("u128") => Ty::U128,
                    Some("usize") => Ty::Usize,
                    _ => Ty::I64,
                },
                Literal::Float(_, suf) => match suf.as_deref() {
                    Some("f16") => Ty::F16,
                    Some("f32") => Ty::F32,
                    _ => Ty::F64,
                },
                Literal::Char(_) => Ty::Char,
                Literal::Byte(_) => Ty::U8,
                Literal::Str(_) | Literal::CStr(_) => Ty::Ref {
                    mutable: false,
                    inner: Box::new(Ty::Str),
                    prov: ProvenanceSet::static_prov(),
                },
                Literal::ByteStr(b) => Ty::Array {
                    elem: Box::new(Ty::U8),
                    len: b.len(),
                },
                Literal::Bool(_) => Ty::Bool,
            },
            ExprKind::InterpStr(parts) => {
                for p in parts {
                    if let InterpPart::Expr(e) = p {
                        let _ = self.check_expr(e, false);
                    }
                }
                Ty::Str
            }
            ExprKind::TaggedStr { tag, parts } => {
                for p in parts {
                    if let InterpPart::Expr(e) = p {
                        let _ = self.check_expr(e, false);
                    }
                }
                match tag.as_str() {
                    "re" => Ty::Named {
                        name: "Regex".into(),
                        args: vec![],
                        prov: ProvenanceSet::static_prov(),
                    },
                    "sql" => Ty::Named {
                        name: "sql.Query".into(),
                        args: vec![],
                        prov: ProvenanceSet::empty(),
                    },
                    _ => Ty::Str,
                }
            }
            ExprKind::View { kind, nodes } => {
                self.push_scope();
                self.check_view_nodes(*kind, nodes);
                self.pop_scope_check_must(expr.span);
                match kind {
                    ViewKind::Html => Ty::Str,
                    ViewKind::Ui => Ty::Named {
                        name: "UiNode".into(),
                        args: vec![],
                        prov: ProvenanceSet::empty(),
                    },
                }
            }
            ExprKind::Unit => Ty::Unit,
            ExprKind::SelfVal => {
                if let Some(v) = self.lookup_var("self") {
                    v.ty.clone()
                } else {
                    Ty::Unknown
                }
            }
            ExprKind::Path { path, .. } => {
                let full = path.display();
                if let Some(var) = self.lookup_var(&full).cloned() {
                    if var.moved {
                        self.diags.push(
                            Diagnostic::error(
                                "use_after_move",
                                format!("use of moved value `{full}`"),
                                expr.span,
                            )
                            .with_label(
                                var.moved_span.unwrap_or(var.decl_span),
                                "value moved here",
                            ),
                        );
                    }
                    return var.ty;
                }
                if let Some(sig) = self.env.functions.get(&full) {
                    return Ty::Callable {
                        storage: CallableStorage::Scoped,
                        kind: CallableKind::Shared,
                        params: sig
                            .params
                            .iter()
                            .map(|(_, m, t, _)| (*m, t.clone()))
                            .collect(),
                        ret: Box::new(sig.ret.clone()),
                        effects: sig.effects.clone(),
                        throws: sig.throws.clone(),
                        prov: ProvenanceSet::empty(),
                    };
                }
                Ty::Unknown
            }
            ExprKind::LeadingDot { args, fields, .. } => {
                if let Some(args) = args {
                    for a in args {
                        let _ = self.check_expr(&a.value, false);
                    }
                }
                if let Some(fields) = fields {
                    for f in fields {
                        let _ = self.check_expr(&f.value, false);
                    }
                }
                Ty::Unknown
            }
            ExprKind::Tuple(xs) => {
                Ty::Tuple(xs.iter().map(|x| self.check_expr(x, false)).collect())
            }
            ExprKind::Array(xs) => {
                let mut elem = Ty::Unknown;
                for x in xs {
                    let t = self.check_expr(x, false);
                    if elem == Ty::Unknown {
                        elem = t;
                    }
                }
                Ty::Array {
                    elem: Box::new(elem),
                    len: xs.len(),
                }
            }
            ExprKind::RepeatArray { val, count } => {
                let elem = self.check_expr(val, false);
                let _ = self.check_expr(count, false);
                if !self.env.is_copy(&elem) && elem != Ty::Unknown {
                    self.diags.error(
                        "not_copyable",
                        format!("repeat array element type `{elem}` does not implement `Copy`"),
                        val.span,
                    );
                }
                let n = match &count.kind {
                    ExprKind::Literal(Literal::Int(v, _)) if *v >= 0 => *v as usize,
                    _ => 0,
                };
                Ty::Array {
                    elem: Box::new(elem),
                    len: n,
                }
            }
            ExprKind::Comprehension {
                elem,
                pat,
                iter,
                cond,
            } => {
                let it_ty = self.check_expr(iter, false);
                let item_ty = iterable_elem_ty(&it_ty);
                self.push_scope();
                self.bind_pattern(pat, item_ty, false, false);
                if let Some(c) = cond {
                    let _ = self.check_expr(c, false);
                }
                let out_elem = self.check_expr(elem, false);
                self.pop_scope_check_must(expr.span);
                Ty::Named {
                    name: "Vec".into(),
                    args: vec![out_elem],
                    prov: ProvenanceSet::empty(),
                }
            }
            ExprKind::MapLit(entries) => {
                let mut kt = Ty::Unknown;
                let mut vt = Ty::Unknown;
                for (k, v) in entries {
                    let a = self.check_expr(k, false);
                    let b = self.check_expr(v, false);
                    if kt == Ty::Unknown {
                        kt = a;
                    }
                    if vt == Ty::Unknown {
                        vt = b;
                    }
                }
                Ty::Named {
                    name: "Map".into(),
                    args: vec![kt, vt],
                    prov: ProvenanceSet::empty(),
                }
            }
            ExprKind::StructLit {
                path,
                fields,
                spread,
                ..
            } => {
                for f in fields {
                    let _ = self.check_expr(&f.value, false);
                }
                if let Some(sp) = spread {
                    let _ = self.check_expr(sp, false);
                }
                Ty::Named {
                    name: path.display(),
                    args: vec![],
                    prov: ProvenanceSet::empty(),
                }
            }
            ExprKind::Unary { op, expr: inner } => {
                let inner_ty = self.check_expr(inner, false);
                match op {
                    UnaryOp::Take => {
                        self.mark_moved_if_place(inner, expr.span);
                        inner_ty
                    }
                    UnaryOp::Mut => {
                        self.check_place_mutable(inner, expr.span);
                        inner_ty
                    }
                    UnaryOp::Not => Ty::Bool,
                    UnaryOp::Neg | UnaryOp::BitNot => inner_ty,
                }
            }
            ExprKind::Binary { op, lhs, rhs } => {
                let lt = self.check_expr(lhs, false);
                let rt = self.check_expr(rhs, false);
                match op {
                    BinaryOp::Eq
                    | BinaryOp::Ne
                    | BinaryOp::Lt
                    | BinaryOp::Le
                    | BinaryOp::Gt
                    | BinaryOp::Ge
                    | BinaryOp::And
                    | BinaryOp::Or => Ty::Bool,
                    BinaryOp::Coalesce => {
                        if rt != Ty::Never && rt != Ty::Unknown {
                            rt
                        } else {
                            lt
                        }
                    }
                    _ => {
                        if lt != Ty::Unknown {
                            lt
                        } else {
                            rt
                        }
                    }
                }
            }
            ExprKind::Assign {
                op: _,
                target,
                value,
            } => {
                let val_ty = self.check_expr(value, false);
                self.check_place_mutable(target, target.span);
                // If assigning to a previously moved local, it becomes live again!
                if let ExprKind::Path { path, .. } = &target.kind {
                    let expected_ty = if let Some(var) = self.lookup_var_mut(&path.display()) {
                        var.moved = false;
                        var.moved_span = None;
                        Some(var.ty.clone())
                    } else {
                        None
                    };
                    if let Some(expected) = expected_ty {
                        if !val_ty.compatible_with(&expected) {
                            self.diags.error(
                                "type_mismatch",
                                format!("cannot assign `{val_ty}` to `{expected}`"),
                                value.span,
                            );
                        }
                    }
                }
                Ty::Unit
            }
            ExprKind::Range { start, end, .. } => {
                if let Some(s) = start {
                    let _ = self.check_expr(s, false);
                }
                if let Some(e) = end {
                    let _ = self.check_expr(e, false);
                }
                Ty::Named {
                    name: "Range".into(),
                    args: vec![Ty::Usize],
                    prov: ProvenanceSet::empty(),
                }
            }
            ExprKind::Is { expr: inner, pat } => {
                let ty = self.check_expr(inner, false);
                self.bind_pattern(pat, ty, false, false);
                Ty::Bool
            }
            ExprKind::TryOp(inner) => {
                let ty = self.check_expr(inner, false);
                match ty {
                    Ty::Named { name, args, .. }
                        if (name == "Result" || name == "Option") && !args.is_empty() =>
                    {
                        args[0].clone()
                    }
                    other => other,
                }
            }
            ExprKind::Field { base, field } => {
                let base_ty = self.check_expr(base, false);
                let struct_name = match base_ty.strip_ref() {
                    Ty::Named { name, .. } => name.rsplit('.').next().unwrap_or(name).to_string(),
                    _ => String::new(),
                };
                // Check split-borrow parameter projection access
                if let Some((root, field_path)) = extract_place_path(expr) {
                    if let Some(var) = self.lookup_var(&root) {
                        if let Some(proj) = &var.param_proj {
                            let allowed = proj
                                .fields
                                .iter()
                                .any(|(f, _)| field_paths_overlap(f, &field_path));
                            if !allowed {
                                self.diags.error(
                                    "unprojected_field_access",
                                    format!(
                                        "cannot access `{root}.{field_path}` because parameter `{root}` only projected `.{{{}}}`",
                                        proj.fields
                                            .iter()
                                            .map(|(f, m)| if *m { format!("mut {f}") } else { f.clone() })
                                            .collect::<Vec<_>>()
                                            .join(", ")
                                    ),
                                    expr.span,
                                );
                            }
                        }
                    }
                }
                if let Some(si) = self.env.structs.get(&struct_name) {
                    if let Some(fi) = si.fields.iter().find(|f| f.name == field.name) {
                        let prov = place_root_name(base)
                            .map(ProvenanceSet::single)
                            .unwrap_or_else(|| base_ty.provenance());
                        return if self.env.is_copy(&fi.ty) {
                            fi.ty.clone()
                        } else {
                            Ty::Ref {
                                mutable: false,
                                inner: Box::new(fi.ty.clone()),
                                prov,
                            }
                        };
                    }
                }
                Ty::Unknown
            }
            ExprKind::TupleIndex { base, index } => {
                let bt = self.check_expr(base, false);
                match bt.strip_ref() {
                    Ty::Tuple(ts) => ts.get(*index).cloned().unwrap_or(Ty::Unknown),
                    _ => Ty::Unknown,
                }
            }
            ExprKind::ComptimeField { base, field_expr } => {
                let _ = self.check_expr(base, false);
                let _ = self.check_expr(field_expr, false);
                Ty::Unknown
            }
            ExprKind::Index { base, index } => {
                let bt = self.check_expr(base, false);
                let it = self.check_expr(index, false);
                let prov = place_root_name(base)
                    .map(ProvenanceSet::single)
                    .unwrap_or_else(|| bt.provenance());
                // Range indexing ALWAYS returns a borrowed slice (`ref [T]` / `ref str`) — NEVER allocates!
                if matches!(index.kind, ExprKind::Range { .. })
                    || matches!(&it, Ty::Named { name, .. } if name == "Range")
                {
                    return match bt.strip_ref() {
                        Ty::Str => Ty::Ref {
                            mutable: false,
                            inner: Box::new(Ty::Str),
                            prov,
                        },
                        Ty::Bytes => Ty::Slice {
                            elem: Box::new(Ty::U8),
                            prov,
                        },
                        Ty::Array { elem, .. } | Ty::Slice { elem, .. } => Ty::Slice {
                            elem: elem.clone(),
                            prov,
                        },
                        Ty::Named { name, args, .. } if name == "Vec" && args.len() == 1 => {
                            Ty::Slice {
                                elem: Box::new(args[0].clone()),
                                prov,
                            }
                        }
                        _ => Ty::Slice {
                            elem: Box::new(Ty::Unknown),
                            prov,
                        },
                    };
                }
                // Element indexing returns `ref T` (never silently mutable!)
                let elem = iterable_elem_ty(&bt);
                if self.env.is_copy(&elem) {
                    elem
                } else {
                    Ty::Ref {
                        mutable: false,
                        inner: Box::new(elem),
                        prov,
                    }
                }
            }
            ExprKind::Call {
                callee,
                type_args: _,
                args,
            } => {
                let callee_name = expr_path_name(callee);
                // Check effect op calls like `Yield.yield(...)`, `Log.info(...)`, `Clock.now()`, `fs.read_text(...)`
                if let Some(ref cname) = callee_name {
                    self.check_effect_call_by_name(cname, expr.span);
                }

                // Check `drop(take x)`
                if callee_name.as_deref() == Some("drop") {
                    for a in args {
                        let _ = self.check_expr(&a.value, false);
                        if a.mode == ParamMode::Take {
                            self.mark_moved_if_place(&a.value, a.span);
                        }
                    }
                    return Ty::Unit;
                }

                let sig = callee_name
                    .as_deref()
                    .and_then(|n| self.env.functions.get(n))
                    .cloned();

                let mut arg_tys = Vec::new();
                for (i, a) in args.iter().enumerate() {
                    let at = self.check_expr(&a.value, false);
                    let expected_mode = sig
                        .as_ref()
                        .and_then(|s| s.params.get(i))
                        .map(|(_, m, _, _)| *m)
                        .unwrap_or(a.mode);

                    if expected_mode == ParamMode::Mut || a.mode == ParamMode::Mut {
                        if let Some((root, _)) = extract_place_path(&a.value) {
                            let proj = sig.as_ref().and_then(|s| s.params.get(i)).map(|(_, _, _, p)| p);
                            if let Some(p) = proj {
                                if !p.fields.is_empty() {
                                    for (f, is_mut) in &p.fields {
                                        if *is_mut {
                                            self.check_borrow_conflict(&root, f, a.span);
                                        }
                                    }
                                } else {
                                    self.check_place_mutable(&a.value, a.span);
                                }
                            } else {
                                self.check_place_mutable(&a.value, a.span);
                            }
                        }
                    }
                    if expected_mode == ParamMode::Take || a.mode == ParamMode::Take {
                        self.mark_moved_if_place(&a.value, a.span);
                    }
                    arg_tys.push(at);
                }

                if let Some(sig) = sig {
                    // Check required effects against current function's `with` row!
                    for eff in &sig.effects.effects {
                        if !self.fn_effects.contains_effect(eff) && !self.fn_in_test {
                            self.diags.push(
                                Diagnostic::error(
                                    "unhandled_effect",
                                    format!(
                                        "calling `{}` requires effect `{eff}`, which is not in scope (current row: `with {}`)",
                                        sig.name,
                                        self.fn_effects.display()
                                    ),
                                    expr.span,
                                )
                                .with_help(format!("add `with {eff}` to this function or handle it in a `with ... {{ ... }}` block")),
                            );
                        }
                    }
                    // Substitute parameter names in returned provenance with caller's actual argument roots!
                    let mapped_prov = map_call_provenance(&sig, args, &arg_tys);
                    return sig.ret.clone().with_provenance(mapped_prov);
                }

                // Check callee expression if dynamic closure call
                let callee_ty = self.check_expr(callee, false);
                if let Ty::Callable { ret, .. } = callee_ty {
                    *ret
                } else {
                    Ty::Unknown
                }
            }
            ExprKind::MethodCall {
                receiver,
                method,
                args,
                ..
            } => {
                // Check static/namespace method call (`fs.read_text`, `Log.info`, `Yield.yield`, `TempFile.create`, `Vec.new`)
                if let Some(base_name) = expr_path_name(receiver) {
                    let full = format!("{base_name}.{}", method.name);
                    self.check_effect_call_by_name(&full, expr.span);
                    // Static constructor / associated method `Type.method(...)`
                    if let Some(sig) = self.env.methods.get(&(base_name.clone(), method.name.clone())).cloned() {
                        for (i, a) in args.iter().enumerate() {
                            let _ = self.check_expr(&a.value, false);
                            let mode = sig.params.get(i).map(|(_, m, _, _)| *m).unwrap_or(a.mode);
                            if mode == ParamMode::Take || a.mode == ParamMode::Take {
                                self.mark_moved_if_place(&a.value, a.span);
                            } else if mode == ParamMode::Mut || a.mode == ParamMode::Mut {
                                self.check_place_mutable(&a.value, a.span);
                            }
                        }
                        for eff in &sig.effects.effects {
                            if !self.fn_effects.contains_effect(eff) && !self.fn_in_test {
                                self.diags.error(
                                    "unhandled_effect",
                                    format!(
                                        "calling `{full}` requires effect `{eff}` (not in `with {}`)",
                                        self.fn_effects.display()
                                    ),
                                    expr.span,
                                );
                            }
                        }
                        return sig.ret;
                    }
                    // Builtin stdlib constructors
                    if base_name == "Arena"
                        && (method.name == "new" || method.name == "with_capacity")
                    {
                        return Ty::Arena;
                    }
                    if base_name == "Vec"
                        && (method.name == "new"
                            || method.name == "with_capacity"
                            || method.name == "zeroed")
                    {
                        return Ty::Named {
                            name: "Vec".into(),
                            args: vec![Ty::Unknown],
                            prov: ProvenanceSet::empty(),
                        };
                    }
                    if base_name == "Bytes"
                        && (method.name == "new"
                            || method.name == "with_capacity"
                            || method.name == "zeroed")
                    {
                        return Ty::Bytes;
                    }
                    if matches!(
                        base_name.as_str(),
                        "HashMap"
                            | "SecureMap"
                            | "HashSet"
                            | "StrMap"
                            | "BitSet"
                            | "Deque"
                            | "BinaryHeap"
                            | "StringBuilder"
                            | "Html"
                            | "HttpServer"
                            | "JsonDoc"
                            | "Rng"
                            | "AtomicI64"
                    ) && matches!(
                        method.name.as_str(),
                        "new" | "with_capacity" | "parse" | "seeded"
                    ) {
                        for a in args {
                            let _ = self.check_expr(&a.value, false);
                        }
                        return Ty::Named {
                            name: base_name,
                            args: vec![],
                            prov: ProvenanceSet::empty(),
                        };
                    }
                    // Built-in stdlib intrinsic modules (`math.*`, `bits.*`, `bytes.*`, `text.*`, `sort.*`,
                    // `hash.*`, `crypto.*`, `enc.*`, `json.*`, `io.*`, `fs.*`, `time.*`, `rand.*`)
                    if let Some(std_ret) = stdlib_static_return_type(&base_name, &method.name) {
                        for a in args {
                            let _ = self.check_expr(&a.value, false);
                        }
                        return std_ret;
                    }
                }

                let recv_ty = self.check_expr(receiver, false);
                let owner = match recv_ty.strip_ref() {
                    Ty::Named { name, .. } => name.rsplit('.').next().unwrap_or(name).to_string(),
                    Ty::Str => "str".to_string(),
                    Ty::Bytes => "Bytes".to_string(),
                    Ty::Arena => "Arena".to_string(),
                    _ => String::new(),
                };

                // Look up instance method signature (for modular split-borrow + take + provenance!)
                let sig = self.env.methods.get(&(owner.clone(), method.name.clone())).cloned();

                // Check receiver borrow/move rules!
                if let Some(ref sig) = sig {
                    if let Some((_, self_mode, _, self_proj)) = sig.params.first() {
                        match self_mode {
                            ParamMode::Take => {
                                self.mark_moved_if_place(receiver, expr.span);
                            }
                            ParamMode::Mut => {
                                if let Some((root, base_field)) = extract_place_path(receiver) {
                                    // Check mutability of root binding
                                    if let Some(var) = self.lookup_var(&root) {
                                        if !var.mutable {
                                            self.diags.error(
                                                "cannot_mutate_immutable",
                                                format!(
                                                    "cannot call mutating method `{}` on immutable binding `{root}`",
                                                    method.name
                                                ),
                                                receiver.span,
                                            );
                                        }
                                    }
                                    // Modular split-borrow check: ONLY lock the fields in `self_proj`!
                                    if !self_proj.fields.is_empty() {
                                        for (f, is_mut) in &self_proj.fields {
                                            if *is_mut {
                                                let full_f = if base_field.is_empty() {
                                                    f.clone()
                                                } else {
                                                    format!("{base_field}.{f}")
                                                };
                                                self.check_borrow_conflict(&root, &full_f, expr.span);
                                            }
                                        }
                                    } else {
                                        self.check_borrow_conflict(&root, &base_field, expr.span);
                                    }
                                }
                            }
                            ParamMode::Borrow => {}
                        }
                    }
                } else {
                    // Built-in consuming methods on `must` types (`close`, `join`, `cancel`, `wipe`, `into_iter`)
                    if owner != "Html"
                        && matches!(
                            method.name.as_str(),
                            "close" | "join" | "cancel" | "wipe" | "commit" | "rollback" | "into_iter"
                        )
                    {
                        self.mark_moved_if_place(receiver, expr.span);
                    }
                    // Built-in mutating methods
                    if owner != "UiNode"
                        && matches!(
                            method.name.as_str(),
                        "push"
                            | "pop"
                            | "clear"
                            | "insert"
                            | "remove"
                            | "push_byte"
                            | "push_str"
                            | "push_i64"
                            | "push_u32_le"
                            | "push_u32_be"
                            | "push_u64_le"
                            | "push_u64_be"
                            | "sort"
                            | "set"
                            | "toggle"
                            | "clear_all"
                            | "union_with"
                            | "intersect_with"
                            | "push_back"
                            | "push_front"
                            | "pop_back"
                            | "pop_front"
                            | "fill"
                            | "fill_bytes"
                            | "raw"
                            | "text"
                            | "i64"
                            | "open"
                            | "open_id"
                            | "open_attrs"
                            | "close"
                            | "elem"
                            | "link"
                            | "code_grace"
                            | "island"
                            | "get_html"
                            | "get_json"
                            | "get_text"
                            | "static_dir"
                    ) {
                        self.check_place_mutable(receiver, receiver.span);
                    }
                }

                for a in args {
                    let _ = self.check_expr(&a.value, false);
                    if a.mode == ParamMode::Take {
                        self.mark_moved_if_place(&a.value, a.span);
                    } else if a.mode == ParamMode::Mut {
                        self.check_place_mutable(&a.value, a.span);
                    }
                }

                // Built-in `collect_in(mut arena)` provenance tracking!
                if method.name == "collect_in" {
                    let arena_prov = args
                        .first()
                        .and_then(|a| place_root_name(&a.value))
                        .map(ProvenanceSet::single)
                        .unwrap_or_default();
                    return Ty::Slice {
                        elem: Box::new(Ty::Unknown),
                        prov: arena_prov,
                    };
                }
                // Built-in `trim()` returns borrowed `ref str` of receiver!
                if method.name == "trim" && matches!(recv_ty.strip_ref(), Ty::Str) {
                    let prov = place_root_name(receiver)
                        .map(ProvenanceSet::single)
                        .unwrap_or_else(|| recv_ty.provenance());
                    return Ty::Ref {
                        mutable: false,
                        inner: Box::new(Ty::Str),
                        prov,
                    };
                }
                if method.name == "to_owned" || method.name == "clone" {
                    return recv_ty.strip_ref().clone().with_provenance(ProvenanceSet::empty());
                }
                if method.name == "len" || method.name == "count" {
                    return Ty::Usize;
                }
                if matches!(
                    method.name.as_str(),
                    "is_empty"
                        | "starts_with"
                        | "ends_with"
                        | "is_match"
                        | "contains"
                        | "test"
                        | "is_valid"
                        | "get_bool"
                        | "cas"
                ) {
                    return Ty::Bool;
                }
                if matches!(
                    method.name.as_str(),
                    "get_or"
                        | "sum_values"
                        | "next_set"
                        | "pop"
                        | "pop_back"
                        | "pop_front"
                        | "peek"
                        | "peek_front"
                        | "peek_back"
                        | "root_kind"
                        | "count_nodes"
                        | "get_i64"
                        | "at_i64"
                        | "read_u32_le"
                        | "read_u32_be"
                        | "read_u64_le"
                        | "read_u64_be"
                        | "find_byte"
                        | "count_byte"
                        | "load"
                        | "fetch_add"
                        | "fetch_sub"
                        | "next_i64"
                        | "range"
                ) {
                    return Ty::I64;
                }
                if owner == "UiNode" {
                    return match method.name.as_str() {
                        "tag" | "id" | "class" | "text" | "prop" | "to_json" | "to_html" => Ty::Str,
                        "has_prop" => Ty::Bool,
                        "child_count" | "diff_count" => Ty::I64,
                        "child" | "find_id" => Ty::Named {
                            name: "UiNode".into(),
                            args: vec![],
                            prov: ProvenanceSet::empty(),
                        },
                        _ => Ty::Unknown,
                    };
                }
                if matches!(
                    method.name.as_str(),
                    "finish" | "get_str" | "at_str" | "to_str"
                ) {
                    return Ty::Str;
                }

                if let Some(sig) = sig {
                    let mut p = sig.ret.provenance();
                    if p.origins.remove("self") {
                        if let Some(r) = place_root_name(receiver) {
                            p.origins.insert(r);
                        } else {
                            p = p.union(&recv_ty.provenance());
                        }
                    }
                    return sig.ret.with_provenance(p);
                }

                Ty::Unknown
            }
            ExprKind::Block(blk) => self.check_block(blk, tail_pos),
            ExprKind::Closure { params, ret, body } => {
                self.push_scope();
                let mut p_tys = Vec::new();
                for p in params {
                    let ty = p
                        .ty
                        .as_ref()
                        .map(|t| self.resolve_type(t))
                        .unwrap_or(Ty::Unknown);
                    p_tys.push((p.mode, ty.clone()));
                    self.bind_pattern(&p.pat, ty, p.mode == ParamMode::Mut, false);
                }
                let body_ty = self.check_expr(body, false);
                self.pop_scope_check_must(expr.span);
                let ret_ty = ret
                    .as_ref()
                    .map(|r| self.resolve_type(r))
                    .unwrap_or(body_ty);
                Ty::Callable {
                    storage: CallableStorage::Scoped,
                    kind: CallableKind::Shared,
                    params: p_tys,
                    ret: Box::new(ret_ty),
                    effects: self.fn_effects.clone(),
                    throws: self.fn_throws.clone(),
                    prov: ProvenanceSet::empty(),
                }
            }
            ExprKind::If {
                cond,
                then_block,
                else_branch,
            } => {
                self.push_scope(); // holds any `if x is .Some(v)` bindings
                let ct = self.check_expr(cond, false);
                if !ct.compatible_with(&Ty::Bool) {
                    self.diags.error(
                        "type_mismatch",
                        format!("`if` condition must be `bool`, found `{ct}`"),
                        cond.span,
                    );
                }
                let t1 = self.check_block(then_block, tail_pos);
                self.pop_scope_check_must(expr.span);
                if let Some(eb) = else_branch {
                    let t2 = self.check_expr(eb, tail_pos);
                    if t1 == Ty::Never { t2 } else { t1 }
                } else {
                    Ty::Unit
                }
            }
            ExprKind::Match {
                take_scrutinee,
                scrutinee,
                arms,
            } => {
                let st = self.check_expr(scrutinee, false);
                if *take_scrutinee {
                    self.mark_moved_if_place(scrutinee, scrutinee.span);
                }
                let mut res = Ty::Unknown;
                for arm in arms {
                    self.push_scope();
                    self.bind_pattern(&arm.pat, st.clone(), false, false);
                    if let Some(g) = &arm.guard {
                        let _ = self.check_expr(g, false);
                    }
                    let bt = self.check_expr(&arm.body, tail_pos);
                    if res == Ty::Unknown && bt != Ty::Never {
                        res = bt;
                    }
                    self.pop_scope_check_must(arm.span);
                }
                res
            }
            ExprKind::For {
                mode,
                mutable,
                pat,
                iter,
                body,
                else_block,
            } => {
                let it = self.check_expr(iter, false);
                if *mode == ParamMode::Take {
                    self.mark_moved_if_place(iter, iter.span);
                }
                let elem = iterable_elem_ty(&it);
                self.push_scope();
                self.bind_pattern(pat, elem, *mutable, false);
                let _ = self.check_block(body, false);
                self.pop_scope_check_must(body.span);
                if let Some(eb) = else_block {
                    self.check_block(eb, tail_pos)
                } else {
                    Ty::Unit
                }
            }
            ExprKind::While { cond, body } => {
                self.push_scope();
                let _ = self.check_expr(cond, false);
                let _ = self.check_block(body, false);
                self.pop_scope_check_must(expr.span);
                Ty::Unit
            }
            ExprKind::Loop { body } => {
                let _ = self.check_block(body, false);
                Ty::Unit
            }
            ExprKind::Try { body, catch_arms } => {
                let saved_throws = self.fn_throws.clone();
                self.fn_throws = vec![Ty::Unknown];
                let ok_ty = self.check_expr(body, false);
                self.fn_throws = saved_throws;

                if let Some(arms) = catch_arms {
                    for arm in arms {
                        self.push_scope();
                        self.bind_pattern(&arm.pat, Ty::Unknown, false, false);
                        let _ = self.check_expr(&arm.body, tail_pos);
                        self.pop_scope_check_must(arm.span);
                    }
                    ok_ty
                } else {
                    Ty::Named {
                        name: "Result".into(),
                        args: vec![ok_ty, Ty::Unknown],
                        prov: ProvenanceSet::empty(),
                    }
                }
            }
            ExprKind::Handle {
                expr: inner,
                effects,
                arms,
            } => {
                let saved_eff = self.fn_effects.clone();
                for e in &effects.items {
                    self.fn_effects.insert_effect(e.path.display());
                }
                let out_ty = self.check_expr(inner, false);
                self.fn_effects = saved_eff;
                for arm in arms {
                    self.check_handler_arm(arm);
                }
                out_ty
            }
            ExprKind::With { bindings, body } => {
                let saved_eff = self.fn_effects.clone();
                for b in bindings {
                    let _ = self.check_expr(&b.handler, false);
                    if let Some(ep) = &b.effect_path {
                        self.fn_effects.insert_effect(ep.display());
                    }
                    // Recognize named handlers and stdlib handlers
                    if let Some(hname) = extract_handler_name(&b.handler) {
                        if let Some(handled) = self.env.handlers.get(&hname) {
                            for e in handled {
                                self.fn_effects.insert_effect(e.clone());
                            }
                        } else if let Some(prefix) = hname.split('.').next() {
                            self.fn_effects.insert_effect(prefix.to_string());
                        }
                    }
                }
                let res = self.check_block(body, tail_pos);
                self.fn_effects = saved_eff;
                res
            }
            ExprKind::Comptime(inner) => {
                // Comptime expressions MUST be pure (`with {}`) and yield static provenance!
                let saved_eff = self.fn_effects.clone();
                self.fn_effects = EffectSet::pure();
                let t = self.check_expr(inner, false);
                self.fn_effects = saved_eff;
                t.with_provenance(ProvenanceSet::static_prov())
            }
            ExprKind::Return(val) => {
                if let Some(v) = val {
                    let vt = self.check_expr(v, false);
                    self.verify_return_provenance(&vt, v.span);
                    if !vt.compatible_with(&self.fn_ret_ty) && self.fn_ret_ty != Ty::Unit {
                        self.diags.error(
                            "type_mismatch",
                            format!("`return` value `{vt}` does not match return type `{}`", self.fn_ret_ty),
                            v.span,
                        );
                    }
                }
                Ty::Never
            }
            ExprKind::Become(call) => {
                if !tail_pos {
                    self.diags.error(
                        "non_tail_become",
                        "`become` can only be used in guaranteed tail position",
                        expr.span,
                    );
                }
                if self.fn_has_defer_or_use {
                    self.diags.error(
                        "become_skips_cleanup",
                        "`become` cannot be used in a function with active `defer` or `use` cleanups",
                        expr.span,
                    );
                }
                if !matches!(call.kind, ExprKind::Call { .. } | ExprKind::MethodCall { .. }) {
                    self.diags.error(
                        "invalid_become_target",
                        "`become` requires a direct function or method call",
                        call.span,
                    );
                }
                let _ = self.check_expr(call, false);
                Ty::Never
            }
            ExprKind::Break(val) => {
                if let Some(v) = val {
                    let _ = self.check_expr(v, false);
                }
                Ty::Never
            }
            ExprKind::Continue => Ty::Never,
            ExprKind::Throw(val) => {
                let et = self.check_expr(val, false);
                if self.fn_throws.is_empty() {
                    self.diags.push(
                        Diagnostic::error(
                            "unhandled_error",
                            format!("`throw` of `{et}` inside a function without a `throws` clause"),
                            expr.span,
                        )
                        .with_help("add `throws <ErrorType>` to the function signature or wrap in `try { ... }`"),
                    );
                }
                Ty::Never
            }
            ExprKind::Resume(val) => {
                if let Some(v) = val {
                    let _ = self.check_expr(v, false);
                }
                match &mut self.ctl_resume_count {
                    Some(count) => {
                        *count += 1;
                        if *count > 1 {
                            self.diags.push(
                                Diagnostic::error(
                                    "resume_used_twice",
                                    "`resume(...)` called more than once in the same `ctl` handler arm (Grace enforces one-shot continuation linearity)",
                                    expr.span,
                                )
                                .with_help("one-shot continuations guarantee soundness with unique ownership and `must` resources"),
                            );
                        }
                    }
                    None => {
                        self.diags.error(
                            "resume_outside_ctl",
                            "`resume(...)` is only valid inside a `ctl` algebraic effect handler arm",
                            expr.span,
                        );
                    }
                }
                Ty::Unknown
            }
        }
    }

    fn check_effect_call_by_name(&mut self, full_name: &str, span: Span) {
        // Check user-defined effects `EffectName.op`
        if let Some((eff_name, op_name)) = full_name.rsplit_once('.') {
            if let Some(eff_info) = self.env.effects.get(eff_name) {
                if eff_info.ops.contains_key(op_name) {
                    if !self.fn_effects.contains_effect(eff_name) && !self.fn_in_test {
                        self.diags.push(
                            Diagnostic::error(
                                "unhandled_effect",
                                format!(
                                    "effect operation `{full_name}` requires `with {eff_name}` (current row: `with {}`)",
                                    self.fn_effects.display()
                                ),
                                span,
                            )
                            .with_help(format!("declare `with {eff_name}` on this function or handle `{eff_name}`")),
                        );
                    }
                }
            }
        }

        // Check built-in stdlib effectful calls (`fs.*`, `Clock.now`, `net.*`, `task.sleep/race/scope`)
        let required_eff = match full_name {
            "fs.read_text" | "fs.read_bytes" => Some("fs.Read"),
            "fs.write_text" | "fs.write_bytes" | "fs.File.create" | "fs.File.open_append" => {
                Some("fs.Write")
            }
            "Clock.now" => Some("Clock"),
            "net.get" | "net.post" => Some("net.Http"),
            "task.sleep" | "task.race" | "task.all" | "task.scope" => Some("task.Async"),
            _ => None,
        };
        if let Some(eff) = required_eff {
            if !self.fn_effects.contains_effect(eff) && !self.fn_in_test {
                self.diags.push(
                    Diagnostic::error(
                        "unhandled_effect",
                        format!(
                            "`{full_name}` performs effect `{eff}`, which is not declared in `with {}`",
                            self.fn_effects.display()
                        ),
                        span,
                    )
                    .with_help(format!("add `with {eff}` to the function signature or provide a handler via `with ... {{ ... }}`")),
                );
            }
        }
    }

    fn check_place_mutable(&mut self, place: &Expr, span: Span) {
        match &place.kind {
            ExprKind::Path { path, .. } => {
                let name = path.display();
                if let Some(var) = self.lookup_var(&name).cloned() {
                    if matches!(var.ty, Ty::Ref { mutable: false, .. }) && !var.is_ref_alias {
                        self.diags.push(
                            Diagnostic::error(
                                "cannot_mutate_ref",
                                format!("cannot mutate through immutable reference `{name}` of type `{}`", var.ty),
                                span,
                            )
                            .with_help("bind a mutable reference (`var &r = mut place`) or clone explicitly"),
                        );
                        return;
                    }
                    if !var.mutable {
                        self.diags.push(
                            Diagnostic::error(
                                "cannot_mutate_immutable",
                                format!("cannot mutate immutable binding `{name}` (declared with `let` or read-borrow parameter)"),
                                span,
                            )
                            .with_help(format!("declare `{name}` with `var {name} = ...` or take `mut {name}`")),
                        );
                        return;
                    }
                    self.check_borrow_conflict(&name, "", span);
                }
            }
            ExprKind::Field { base, field } => {
                // Check `pub(read)` field write sealing from another module
                let base_ty = self.peek_place_type(base);
                if let Ty::Named { name, .. } = base_ty.strip_ref() {
                    let leaf = name.rsplit('.').next().unwrap_or(name);
                    if let Some(si) = self.env.structs.get(leaf) {
                        if let Some(fi) = si.fields.iter().find(|f| f.name == field.name) {
                            if fi.vis == Visibility::PubRead && si.defining_module != self.current_module {
                                self.diags.error(
                                    "readonly_field_write",
                                    format!(
                                        "cannot write to `pub(read)` field `{}.{}` outside its defining module `{}`",
                                        si.name, fi.name, si.defining_module
                                    ),
                                    span,
                                );
                                return;
                            }
                        }
                    }
                }
                if let Some((root, field_path)) = extract_place_path(place) {
                    if let Some(var) = self.lookup_var(&root).cloned() {
                        // Fixes Blood Rule 6: `let r = rows[i]; r.n = 5` is a COMPILE ERROR!
                        if matches!(var.ty, Ty::Ref { mutable: false, .. }) && !var.is_ref_alias {
                            self.diags.push(
                                Diagnostic::error(
                                    "cannot_mutate_ref",
                                    format!(
                                        "cannot assign to field `{field_path}` through immutable borrow `{root}` (`{}`)",
                                        var.ty
                                    ),
                                    span,
                                )
                                .with_help(
                                    "Grace forbids silent copy-on-mutate of views; mutate the place directly or bind `var &r = mut ...`",
                                ),
                            );
                            return;
                        }
                        if let Some(proj) = &var.param_proj {
                            let can_mut = proj
                                .fields
                                .iter()
                                .any(|(f, is_mut)| *is_mut && field_paths_overlap(f, &field_path));
                            if !can_mut {
                                self.diags.error(
                                    "cannot_mutate_immutable",
                                    format!(
                                        "field `{root}.{field_path}` is not projected `mut` in parameter `{root}`"
                                    ),
                                    span,
                                );
                                return;
                            }
                        } else if !var.mutable {
                            self.diags.error(
                                "cannot_mutate_immutable",
                                format!("cannot mutate field `{field_path}` of immutable binding `{root}`"),
                                span,
                            );
                            return;
                        }
                        self.check_borrow_conflict(&root, &field_path, span);
                    }
                }
            }
            ExprKind::Index { base, .. } => {
                self.check_place_mutable(base, span);
            }
            _ => {}
        }
    }

    fn peek_place_type(&self, expr: &Expr) -> Ty {
        match &expr.kind {
            ExprKind::Path { path, .. } => self
                .lookup_var(&path.display())
                .map(|v| v.ty.clone())
                .unwrap_or(Ty::Unknown),
            ExprKind::SelfVal => self
                .lookup_var("self")
                .map(|v| v.ty.clone())
                .unwrap_or(Ty::Unknown),
            _ => Ty::Unknown,
        }
    }

    fn mark_moved_if_place(&mut self, expr: &Expr, move_span: Span) {
        if let ExprKind::Field { base, .. } = &expr.kind {
            // Consuming an inner `must` field of `take self` (e.g. `self.file.close()?` inside `close(take self)`)
            // discharges the enclosing `must` wrapper struct!
            if matches!(base.kind, ExprKind::SelfVal) {
                if let Some(v) = self.lookup_var_mut("self") {
                    if v.must_consume {
                        v.moved = true;
                        v.moved_span = Some(move_span);
                    }
                }
                return;
            }
        }
        if matches!(expr.kind, ExprKind::SelfVal) {
            if let Some(v) = self.lookup_var_mut("self") {
                v.moved = true;
                v.moved_span = Some(move_span);
            }
            return;
        }
        if let ExprKind::Path { path, .. } = &expr.kind {
            let name = path.display();
            if let Some(var) = self.lookup_var(&name).cloned() {
                if self.env.is_copy(&var.ty) {
                    return;
                }
                if var.moved {
                    self.diags.push(
                        Diagnostic::error(
                            "use_after_move",
                            format!("value `{name}` was already moved"),
                            move_span,
                        )
                        .with_label(var.moved_span.unwrap_or(var.decl_span), "previously moved here"),
                    );
                    return;
                }
                self.check_borrow_conflict(&name, "", move_span);
                if let Some(v) = self.lookup_var_mut(&name) {
                    v.moved = true;
                    v.moved_span = Some(move_span);
                }
            }
        }
    }

    fn check_view_nodes(&mut self, kind: ViewKind, nodes: &[ViewNode]) {
        for n in nodes {
            match n {
                ViewNode::Element(el) => {
                    if kind == ViewKind::Html
                        && !el.is_island
                        && crate::html_dsl::is_void_tag(&el.tag)
                        && !el.children.is_empty()
                    {
                        self.diags.error(
                            "void_html_children",
                            format!("void HTML element `<{}>` cannot have children", el.tag),
                            el.span,
                        );
                    }
                    for a in &el.attrs {
                        if let ViewAttrValue::Expr(e) = &a.value {
                            let _ = self.check_expr(e, false);
                        }
                    }
                    self.push_scope();
                    self.check_view_nodes(kind, &el.children);
                    self.pop_scope_check_must(el.span);
                }
                ViewNode::Text(e)
                | ViewNode::Expr(e)
                | ViewNode::Raw(e)
                | ViewNode::CodeGrace(e)
                | ViewNode::Component(e) => {
                    let _ = self.check_expr(e, false);
                }
                ViewNode::If {
                    cond,
                    then_nodes,
                    else_nodes,
                    span,
                } => {
                    let _ = self.check_expr(cond, false);
                    self.push_scope();
                    self.check_view_nodes(kind, then_nodes);
                    self.pop_scope_check_must(*span);
                    if !else_nodes.is_empty() {
                        self.push_scope();
                        self.check_view_nodes(kind, else_nodes);
                        self.pop_scope_check_must(*span);
                    }
                }
                ViewNode::For {
                    pat,
                    iter,
                    body,
                    span,
                } => {
                    let iter_ty = self.check_expr(iter, false);
                    let elem_ty = match iter_ty.strip_ref() {
                        Ty::Slice { elem, .. } | Ty::Array { elem, .. } => (**elem).clone(),
                        Ty::Named { name, args, .. } if name == "Vec" => {
                            args.first().cloned().unwrap_or(Ty::Unknown)
                        }
                        _ => Ty::I64,
                    };
                    self.push_scope();
                    self.bind_pattern(pat, elem_ty, false, false);
                    self.check_view_nodes(kind, body);
                    self.pop_scope_check_must(*span);
                }
                ViewNode::Stmt(stmt) => {
                    let _ = self.check_stmt(stmt);
                }
            }
        }
    }
}

// ---------- Helper Functions ----------

fn field_paths_overlap(a: &str, b: &str) -> bool {
    if a.is_empty() || b.is_empty() || a == b {
        return true;
    }
    a.starts_with(&format!("{b}.")) || b.starts_with(&format!("{a}."))
}

fn place_root_name(expr: &Expr) -> Option<String> {
    match &expr.kind {
        ExprKind::Path { path, .. } => Some(path.display()),
        ExprKind::SelfVal => Some("self".to_string()),
        ExprKind::Field { base, .. }
        | ExprKind::TupleIndex { base, .. }
        | ExprKind::Index { base, .. } => place_root_name(base),
        ExprKind::Unary {
            op: UnaryOp::Mut | UnaryOp::Take,
            expr,
        } => place_root_name(expr),
        _ => None,
    }
}

fn extract_place_path(expr: &Expr) -> Option<(String, String)> {
    match &expr.kind {
        ExprKind::Path { path, .. } => Some((path.display(), String::new())),
        ExprKind::SelfVal => Some(("self".to_string(), String::new())),
        ExprKind::Field { base, field } => {
            let (root, mut path) = extract_place_path(base)?;
            if !path.is_empty() {
                path.push('.');
            }
            path.push_str(&field.name);
            Some((root, path))
        }
        ExprKind::Unary {
            op: UnaryOp::Mut | UnaryOp::Take,
            expr,
        } => extract_place_path(expr),
        _ => None,
    }
}

fn extract_expr_borrows(expr: &Expr, ty: &Ty, span: Span) -> Vec<ActiveBorrow> {
    if !ty.is_ref() && ty.provenance().is_empty() {
        return Vec::new();
    }
    if let Some((root, field_path)) = extract_place_path(expr) {
        return vec![ActiveBorrow {
            root,
            field_path,
            _mutable: ty.is_mut_ref(),
            span,
        }];
    }
    ty.provenance()
        .origins
        .into_iter()
        .filter(|o| o != "static")
        .map(|root| ActiveBorrow {
            root,
            field_path: String::new(),
            _mutable: ty.is_mut_ref(),
            span,
        })
        .collect()
}

fn map_call_provenance(sig: &FnSig, args: &[CallArg], arg_tys: &[Ty]) -> ProvenanceSet {
    let mut out = ProvenanceSet::empty();
    for origin in &sig.ret.provenance().origins {
        if origin == "static" {
            out.origins.insert("static".to_string());
            continue;
        }
        if let Some(idx) = sig.params.iter().position(|(n, _, _, _)| n == origin) {
            if let Some(arg) = args.get(idx) {
                if let Some(root) = place_root_name(&arg.value) {
                    out.origins.insert(root);
                } else if let Some(at) = arg_tys.get(idx) {
                    out = out.union(&at.provenance());
                }
            }
        } else {
            out.origins.insert(origin.clone());
        }
    }
    out
}

fn expr_path_name(expr: &Expr) -> Option<String> {
    match &expr.kind {
        ExprKind::Path { path, .. } => Some(path.display()),
        ExprKind::Field { base, field } => {
            let b = expr_path_name(base)?;
            Some(format!("{b}.{}", field.name))
        }
        _ => None,
    }
}

fn extract_handler_name(expr: &Expr) -> Option<String> {
    match &expr.kind {
        ExprKind::Call { callee, .. } => expr_path_name(callee),
        ExprKind::MethodCall {
            receiver, method, ..
        } => {
            let b = expr_path_name(receiver)?;
            Some(format!("{b}.{}", method.name))
        }
        _ => expr_path_name(expr),
    }
}

fn iterable_elem_ty(ty: &Ty) -> Ty {
    match ty.strip_ref() {
        Ty::Array { elem, .. } | Ty::Slice { elem, .. } => (**elem).clone(),
        Ty::Named { name, args, .. } if name == "Vec" && args.len() == 1 => args[0].clone(),
        Ty::Named { name, args, .. } if name == "Range" && args.len() == 1 => args[0].clone(),
        Ty::Named { name, args, .. } if name == "Map" && args.len() == 2 => {
            Ty::Tuple(vec![args[0].clone(), args[1].clone()])
        }
        Ty::Bytes => Ty::U8,
        Ty::Str => Ty::Char,
        _ => Ty::Unknown,
    }
}

fn expr_contains_jump(expr: &Expr) -> bool {
    match &expr.kind {
        ExprKind::Return(_) | ExprKind::Break(_) | ExprKind::Continue => true,
        ExprKind::Block(b) => {
            b.stmts.iter().any(|s| match &s.kind {
                StmtKind::Expr(e) => expr_contains_jump(e),
                _ => false,
            }) || b.tail.as_deref().is_some_and(expr_contains_jump)
        }
        ExprKind::If {
            then_block,
            else_branch,
            ..
        } => {
            then_block.stmts.iter().any(|s| match &s.kind {
                StmtKind::Expr(e) => expr_contains_jump(e),
                _ => false,
            }) || else_branch.as_deref().is_some_and(expr_contains_jump)
        }
        _ => false,
    }
}

fn collect_stmt_uses(stmt: &Stmt, out: &mut HashSet<String>) {
    match &stmt.kind {
        StmtKind::Let { init, else_block, .. } => {
            collect_expr_uses(init, out);
            if let Some(eb) = else_block {
                for s in &eb.stmts {
                    collect_stmt_uses(s, out);
                }
                if let Some(t) = &eb.tail {
                    collect_expr_uses(t, out);
                }
            }
        }
        StmtKind::Var { init, .. } => collect_expr_uses(init, out),
        StmtKind::Use { init, on_close, .. } => {
            collect_expr_uses(init, out);
            if let Some(oc) = on_close {
                collect_expr_uses(oc, out);
            }
        }
        StmtKind::Defer(e) | StmtKind::ErrDefer(e) | StmtKind::Expr(e) => collect_expr_uses(e, out),
        StmtKind::Check { cond, else_expr } => {
            collect_expr_uses(cond, out);
            collect_expr_uses(else_expr, out);
        }
        StmtKind::Assert { cond, message } => {
            collect_expr_uses(cond, out);
            if let Some(m) = message {
                collect_expr_uses(m, out);
            }
        }
        StmtKind::Item(_) => {}
    }
}

fn collect_expr_uses(expr: &Expr, out: &mut HashSet<String>) {
    match &expr.kind {
        ExprKind::Path { path, .. } => {
            if let Some(first) = path.segments.first() {
                out.insert(first.name.clone());
            }
        }
        ExprKind::SelfVal => {
            out.insert("self".to_string());
        }
        ExprKind::Field { base, .. }
        | ExprKind::TupleIndex { base, .. }
        | ExprKind::Unary { expr: base, .. }
        | ExprKind::TryOp(base)
        | ExprKind::Throw(base)
        | ExprKind::Become(base)
        | ExprKind::Comptime(base) => collect_expr_uses(base, out),
        ExprKind::Binary { lhs, rhs, .. } => {
            collect_expr_uses(lhs, out);
            collect_expr_uses(rhs, out);
        }
        ExprKind::Assign { target, value, .. } => {
            collect_expr_uses(target, out);
            collect_expr_uses(value, out);
        }
        ExprKind::Call { callee, args, .. } => {
            collect_expr_uses(callee, out);
            for a in args {
                collect_expr_uses(&a.value, out);
            }
        }
        ExprKind::MethodCall { receiver, args, .. } => {
            collect_expr_uses(receiver, out);
            for a in args {
                collect_expr_uses(&a.value, out);
            }
        }
        ExprKind::Index { base, index } => {
            collect_expr_uses(base, out);
            collect_expr_uses(index, out);
        }
        ExprKind::Block(b) | ExprKind::Loop { body: b } => {
            for s in &b.stmts {
                collect_stmt_uses(s, out);
            }
            if let Some(t) = &b.tail {
                collect_expr_uses(t, out);
            }
        }
        ExprKind::If {
            cond,
            then_block,
            else_branch,
        } => {
            collect_expr_uses(cond, out);
            for s in &then_block.stmts {
                collect_stmt_uses(s, out);
            }
            if let Some(t) = &then_block.tail {
                collect_expr_uses(t, out);
            }
            if let Some(eb) = else_branch {
                collect_expr_uses(eb, out);
            }
        }
        ExprKind::While { cond, body } => {
            collect_expr_uses(cond, out);
            for s in &body.stmts {
                collect_stmt_uses(s, out);
            }
        }
        ExprKind::For { iter, body, .. } => {
            collect_expr_uses(iter, out);
            for s in &body.stmts {
                collect_stmt_uses(s, out);
            }
        }
        ExprKind::Match {
            scrutinee, arms, ..
        } => {
            collect_expr_uses(scrutinee, out);
            for a in arms {
                collect_expr_uses(&a.body, out);
            }
        }
        ExprKind::Closure { body, .. } => collect_expr_uses(body, out),
        ExprKind::Tuple(xs) | ExprKind::Array(xs) => {
            for x in xs {
                collect_expr_uses(x, out);
            }
        }
        ExprKind::StructLit { fields, spread, .. } => {
            for f in fields {
                collect_expr_uses(&f.value, out);
            }
            if let Some(sp) = spread {
                collect_expr_uses(sp, out);
            }
        }
        ExprKind::InterpStr(parts) | ExprKind::TaggedStr { parts, .. } => {
            for p in parts {
                if let InterpPart::Expr(e) = p {
                    collect_expr_uses(e, out);
                }
            }
        }
        ExprKind::View { nodes, .. } => collect_view_uses(nodes, out),
        ExprKind::Return(Some(e)) | ExprKind::Break(Some(e)) | ExprKind::Resume(Some(e)) => {
            collect_expr_uses(e, out);
        }
        ExprKind::Try { body, catch_arms } => {
            collect_expr_uses(body, out);
            if let Some(arms) = catch_arms {
                for a in arms {
                    collect_expr_uses(&a.body, out);
                }
            }
        }
        ExprKind::With { bindings, body } => {
            for b in bindings {
                collect_expr_uses(&b.handler, out);
            }
            for s in &body.stmts {
                collect_stmt_uses(s, out);
            }
            if let Some(t) = &body.tail {
                collect_expr_uses(t, out);
            }
        }
        ExprKind::Handle { expr, arms, .. } => {
            collect_expr_uses(expr, out);
            for a in arms {
                collect_expr_uses(&a.body, out);
            }
        }
        ExprKind::Range { start, end, .. } => {
            if let Some(s) = start {
                collect_expr_uses(s, out);
            }
            if let Some(e) = end {
                collect_expr_uses(e, out);
            }
        }
        _ => {}
    }
}

fn collect_view_uses(nodes: &[ViewNode], out: &mut HashSet<String>) {
    for n in nodes {
        match n {
            ViewNode::Element(el) => {
                for a in &el.attrs {
                    if let ViewAttrValue::Expr(e) = &a.value {
                        collect_expr_uses(e, out);
                    }
                }
                collect_view_uses(&el.children, out);
            }
            ViewNode::Text(e)
            | ViewNode::Expr(e)
            | ViewNode::Raw(e)
            | ViewNode::CodeGrace(e)
            | ViewNode::Component(e) => collect_expr_uses(e, out),
            ViewNode::If {
                cond,
                then_nodes,
                else_nodes,
                ..
            } => {
                collect_expr_uses(cond, out);
                collect_view_uses(then_nodes, out);
                collect_view_uses(else_nodes, out);
            }
            ViewNode::For { iter, body, .. } => {
                collect_expr_uses(iter, out);
                collect_view_uses(body, out);
            }
            ViewNode::Stmt(s) => collect_stmt_uses(s, out),
        }
    }
}

fn stdlib_static_return_type(module: &str, method: &str) -> Option<Ty> {
    match (module, method) {
        ("math", "popcnt" | "clz" | "ctz" | "rotl" | "rotr" | "saturating_add" | "saturating_sub") => {
            Some(Ty::I64)
        }
        ("bits", "zigzag_decode" | "varint_len" | "bswap64" | "bswap32") => Some(Ty::I64),
        ("bytes", "find_byte" | "count_byte") => Some(Ty::I64),
        ("bytes", "eq") => Some(Ty::Bool),
        ("bytes", "fill") => Some(Ty::Unit),
        ("text", "len" | "cmp" | "find" | "count_byte" | "parse_i64_or") => Some(Ty::I64),
        ("text", "eq" | "starts_with" | "ends_with" | "is_valid_utf8") => Some(Ty::Bool),
        ("text", "trim" | "to_ascii_lower" | "to_ascii_upper" | "from_i64") => Some(Ty::Str),
        ("sort", "i64_asc" | "i64_desc") => Some(Ty::Unit),
        ("sort", "nth_i64") => Some(Ty::I64),
        ("hash", "wyhash_bytes" | "wyhash_str" | "wyhash_u64" | "crc32c_bytes" | "crc32c_str" | "siphash13_bytes" | "fnv1a_bytes") => {
            Some(Ty::I64)
        }
        ("crypto", "sha256_str" | "sha256_bytes" | "hmac_sha256_str") => Some(Ty::Str),
        ("crypto", "sha256_raw") => Some(Ty::Bytes),
        ("crypto", "chacha20_xor") => Some(Ty::Unit),
        ("crypto", "ct_eq_bytes" | "ct_eq_str") => Some(Ty::Bool),
        ("enc", "hex_encode_bytes" | "hex_encode_str" | "base64_encode_bytes" | "base64_encode_str" | "base64url_encode_bytes") => {
            Some(Ty::Str)
        }
        ("enc", "hex_decode" | "base64_decode") => Some(Ty::Bytes),
        ("json", "validate") => Some(Ty::Bool),
        ("json", "minify" | "stringify_i64_vec") => Some(Ty::Str),
        ("io", "print" | "println" | "eprintln" | "flush") => Some(Ty::Unit),
        ("fs", "read_text") => Some(Ty::Str),
        ("fs", "read_bytes") => Some(Ty::Bytes),
        ("fs", "write_text" | "write_bytes" | "exists" | "remove" | "mkdir_all" | "copy_file") => {
            Some(Ty::Bool)
        }
        ("fs", "file_size") => Some(Ty::I64),
        (
            "web",
            "escape_html"
                | "escape_attr"
                | "slugify"
                | "minify_css"
                | "highlight_grace"
                | "markdown_to_html"
                | "document"
                | "islands_runtime_js"
                | "island_tag",
        ) => Some(Ty::Str),
        ("http", "serve_dir") => Some(Ty::I64),
        // Browser Wasm32 island host intrinsics
        (
            "dom",
            "set_text"
                | "set_html"
                | "set_i64"
                | "set_fixed1"
                | "set_attr"
                | "set_style"
                | "set_width_pct"
                | "set_class",
        ) => Some(Ty::Unit),
        (
            "canvas",
            "clear"
                | "rect"
                | "round_rect"
                | "stroke_rect"
                | "circle"
                | "glow"
                | "alpha_rect"
                | "line"
                | "text"
                | "text_right"
                | "text_i64",
        ) => Some(Ty::Unit),
        ("mem", "load") => Some(Ty::I64),
        ("mem", "store") => Some(Ty::Unit),
        ("wasm", "state_get" | "now_ms") => Some(Ty::I64),
        ("wasm", "state_set" | "log_i64") => Some(Ty::Unit),
        ("time", "now_ns") => Some(Ty::I64),
        ("rand", "splitmix64") => Some(Ty::I64),
        _ => None,
    }
}
