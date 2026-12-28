//! Deterministic Static Relational Verifier (Difference-Bound Matrix / Octagon Domain).
//!
//! Pure Rust, zero external SMT solver, O(k^3) over tracked terms per function (microseconds).
//! Discharges:
//! - Static `requires` preconditions at call sites (`unproved_precondition` if unprovable)
//! - Static `ensures` postconditions at return sites (`unproved_postcondition`)
//! - Refined `where` type constructors (`type Percent = u8 where self <= 100`)
//! - Array/slice bounds checks (`buf[at..at + 4]`, `buf[i]`) for zero-check LLVM codegen!
//! - Division-by-zero checks (`a / d` when `d >= 1` or `d <= -1`)

use crate::ast::*;
use crate::diag::{DiagBag, Diagnostic};
use std::collections::{HashMap, HashSet};

const INF: i64 = i64::MAX / 4;

/// Difference-Bound Matrix storing constraints `v[i] - v[j] <= m[i][j]`.
/// Node `0` is always the constant `ZERO = 0`, so:
/// - `x <= c` is `x - ZERO <= c` (`m[x][0] <= c`)
/// - `x >= c` is `ZERO - x <= -c` (`m[0][x] <= -c`)
/// - `x + k <= y` is `x - y <= -k` (`m[x][y] <= -k`)
#[derive(Clone, Debug)]
pub struct Dbm {
    vars: HashMap<String, usize>,
    names: Vec<String>,
    /// Row-major `n * n` matrix where `entry(i, j) = upper bound on (v_i - v_j)`.
    m: Vec<i64>,
    n: usize,
    /// True if constraints are unsatisfiable (dead/infeasible branch).
    pub infeasible: bool,
}

impl Dbm {
    pub fn new() -> Self {
        Self {
            vars: HashMap::new(),
            names: vec!["0".to_string()],
            m: vec![0],
            n: 1,
            infeasible: false,
        }
    }

    pub fn var_id(&mut self, name: &str) -> usize {
        if let Some(&id) = self.vars.get(name) {
            return id;
        }
        let id = self.n;
        let new_n = self.n + 1;
        let mut new_m = vec![INF; new_n * new_n];
        for i in 0..self.n {
            for j in 0..self.n {
                new_m[i * new_n + j] = self.m[i * self.n + j];
            }
        }
        new_m[id * new_n + id] = 0;
        self.m = new_m;
        self.n = new_n;
        self.vars.insert(name.to_string(), id);
        self.names.push(name.to_string());
        id
    }

    #[inline]
    fn get(&self, i: usize, j: usize) -> i64 {
        self.m[i * self.n + j]
    }

    #[inline]
    fn set(&mut self, i: usize, j: usize, v: i64) {
        self.m[i * self.n + j] = v;
    }

    /// Adds constraint `v_i - v_j <= bound` and closes incrementally.
    pub fn add_diff(&mut self, i: usize, j: usize, bound: i64) {
        if self.infeasible {
            return;
        }
        if bound >= self.get(i, j) {
            return;
        }
        self.set(i, j, bound);
        // Incremental closure for the new edge (i -> j): O(n^2)
        for a in 0..self.n {
            let ai = self.get(a, i);
            if ai >= INF {
                continue;
            }
            for b in 0..self.n {
                let jb = self.get(j, b);
                if jb >= INF {
                    continue;
                }
                let cand = ai.saturating_add(bound).saturating_add(jb);
                if cand < self.get(a, b) {
                    self.set(a, b, cand);
                }
            }
        }
        for k in 0..self.n {
            if self.get(k, k) < 0 {
                self.infeasible = true;
                break;
            }
        }
    }

    /// Adds `x <= c`
    pub fn add_upper(&mut self, x: &str, c: i64) {
        let id = self.var_id(x);
        self.add_diff(id, 0, c);
    }

    /// Adds `x >= c`
    pub fn add_lower(&mut self, x: &str, c: i64) {
        let id = self.var_id(x);
        self.add_diff(0, id, c.saturating_neg());
    }

    /// Adds `x == c`
    pub fn add_eq_const(&mut self, x: &str, c: i64) {
        self.add_upper(x, c);
        self.add_lower(x, c);
    }

    /// Adds `lhs - rhs <= c` (equivalently `lhs <= rhs + c`)
    pub fn add_rel(&mut self, lhs: &str, rhs: &str, c: i64) {
        let a = self.var_id(lhs);
        let b = self.var_id(rhs);
        self.add_diff(a, b, c);
    }

    /// Adds `lhs == rhs + offset`
    pub fn add_eq_offset(&mut self, lhs: &str, rhs: &str, offset: i64) {
        self.add_rel(lhs, rhs, offset);
        self.add_rel(rhs, lhs, offset.saturating_neg());
    }

    /// Queries whether `lhs - rhs <= c` is entailed by the DBM.
    pub fn entails_diff(&self, lhs: Option<&str>, rhs: Option<&str>, c: i64) -> bool {
        if self.infeasible {
            return true;
        }
        let i = match lhs {
            None => 0,
            Some(n) => match self.vars.get(n) {
                Some(&id) => id,
                None => return false,
            },
        };
        let j = match rhs {
            None => 0,
            Some(n) => match self.vars.get(n) {
                Some(&id) => id,
                None => return false,
            },
        };
        self.get(i, j) <= c
    }

    pub fn lower_bound(&self, x: &str) -> Option<i64> {
        let &id = self.vars.get(x)?;
        let b = self.get(0, id);
        if b < INF {
            Some(b.saturating_neg())
        } else {
            None
        }
    }

    pub fn upper_bound(&self, x: &str) -> Option<i64> {
        let &id = self.vars.get(x)?;
        let b = self.get(id, 0);
        if b < INF {
            Some(b)
        } else {
            None
        }
    }

    /// Forgets all constraints on variable `x` (when reassigned in a loop or mutation).
    pub fn forget(&mut self, x: &str) {
        let Some(&id) = self.vars.get(x) else { return };
        for k in 0..self.n {
            if k != id {
                self.set(id, k, INF);
                self.set(k, id, INF);
            }
        }
        self.set(id, id, 0);
    }
}

/// Linear term `var + offset` (or pure constant `offset` when `var` is `None`).
#[derive(Clone, Debug)]
struct LinearTerm {
    var: Option<String>,
    offset: i64,
}

/// Summary of static proofs discharged across a compilation unit.
#[derive(Clone, Debug, Default)]
pub struct ProofReport {
    /// Spans of array/slice index & range expressions statically proved in-bounds (0 runtime checks!).
    pub discharged_bounds: HashSet<(u32, u32)>,
    /// Spans of `/` and `%` operations statically proved non-zero.
    pub discharged_div0: HashSet<(u32, u32)>,
    /// Spans of `requires` call sites statically verified.
    pub discharged_preconditions: usize,
    /// Spans of refined type constructions statically verified.
    pub discharged_refinements: usize,
}

#[derive(Clone)]
struct FnContract {
    params: Vec<String>,
    requires: Vec<Expr>,
    _ensures: Vec<EnsuresClause>,
}

#[derive(Clone)]
struct RefinedSpec {
    pred: Expr,
}

pub struct Verifier<'a> {
    diags: &'a mut DiagBag,
    contracts: HashMap<String, FnContract>,
    refined: HashMap<String, RefinedSpec>,
    pub report: ProofReport,
}

impl<'a> Verifier<'a> {
    pub fn new(diags: &'a mut DiagBag) -> Self {
        Self {
            diags,
            contracts: HashMap::new(),
            refined: HashMap::new(),
            report: ProofReport::default(),
        }
    }

    pub fn verify_file(mut self, file: &SourceFile) -> ProofReport {
        // Collect contracts and refined types
        for item in &file.items {
            match &item.kind {
                ItemKind::Fn(f) => {
                    if !f.requires.is_empty() || !f.ensures.is_empty() {
                        self.contracts.insert(
                            f.name.name.clone(),
                            FnContract {
                                params: f.params.iter().map(|p| p.name.name.clone()).collect(),
                                requires: f.requires.clone(),
                                _ensures: f.ensures.clone(),
                            },
                        );
                    }
                }
                ItemKind::TypeAlias(ta) => {
                    if let Some(ref pred) = ta.refinement {
                        self.refined.insert(
                            ta.name.name.clone(),
                            RefinedSpec { pred: pred.clone() },
                        );
                    }
                }
                _ => {}
            }
        }

        // Verify all functions, methods, and tests
        for item in &file.items {
            match &item.kind {
                ItemKind::Fn(f) => self.verify_fn(f),
                ItemKind::Impl(imp) => {
                    for sub in &imp.items {
                        if let ItemKind::Fn(f) = &sub.kind {
                            self.verify_fn(f);
                        }
                    }
                }
                ItemKind::Test(t) => {
                    let mut dbm = Dbm::new();
                    self.verify_block(&t.body, &mut dbm, &[]);
                }
                _ => {}
            }
        }

        self.report
    }

    fn verify_fn(&mut self, f: &FnDecl) {
        let Some(body) = &f.body else { return };
        let mut dbm = Dbm::new();

        // Inject unsigned/length non-negativity facts from parameter types
        for p in &f.params {
            if let Some(ty) = &p.ty {
                match &ty.kind {
                    TypeKind::Path { path, .. }
                        if matches!(
                            path.display().as_str(),
                            "u8" | "u16" | "u32" | "u64" | "u128" | "usize"
                        ) =>
                    {
                        dbm.add_lower(&p.name.name, 0);
                    }
                    TypeKind::Slice(_) | TypeKind::Path { .. } => {
                        let len_var = format!("{}.len()", p.name.name);
                        dbm.add_lower(&len_var, 0);
                    }
                    TypeKind::Array { len, .. } => {
                        let len_var = format!("{}.len()", p.name.name);
                        if let ExprKind::Literal(Literal::Int(n, _)) = &len.kind {
                            dbm.add_eq_const(&len_var, *n as i64);
                        } else {
                            dbm.add_lower(&len_var, 0);
                        }
                    }
                    _ => {}
                }
            }
        }

        // Inject `requires` preconditions as assumed facts inside the callee
        for req in &f.requires {
            assume_expr(req, &mut dbm, true);
        }

        match body {
            FnBody::Block(blk) => self.verify_block(blk, &mut dbm, &f.ensures),
            FnBody::Expr(expr) => {
                self.verify_expr(expr, &mut dbm);
                self.check_ensures(expr, &dbm, &f.ensures);
            }
        }
    }

    fn verify_block(&mut self, blk: &Block, dbm: &mut Dbm, ensures: &[EnsuresClause]) {
        for stmt in &blk.stmts {
            match &stmt.kind {
                StmtKind::Let { pat, init, .. } | StmtKind::Var { pat, init, .. } => {
                    self.verify_expr(init, dbm);
                    if let PatternKind::Ident { name, .. } = &pat.kind {
                        record_binding_facts(&name.name, init, dbm);
                    }
                }
                StmtKind::Use { init, .. } => self.verify_expr(init, dbm),
                StmtKind::Defer(e) | StmtKind::ErrDefer(e) => self.verify_expr(e, dbm),
                StmtKind::Check { cond, else_expr } => {
                    self.verify_expr(cond, dbm);
                    let mut else_dbm = dbm.clone();
                    assume_expr(cond, &mut else_dbm, false);
                    self.verify_expr(else_expr, &mut else_dbm);
                    // Because `else` diverges, `cond` is GUARANTEED true for the rest of the block!
                    assume_expr(cond, dbm, true);
                }
                StmtKind::Assert { cond, .. } => {
                    self.verify_expr(cond, dbm);
                    assume_expr(cond, dbm, true);
                }
                StmtKind::Expr(e) => self.verify_expr(e, dbm),
                StmtKind::Item(_) => {}
            }
        }
        if let Some(tail) = &blk.tail {
            self.verify_expr(tail, dbm);
            if !ensures.is_empty() {
                self.check_ensures(tail, dbm, ensures);
            }
        }
    }

    fn verify_expr(&mut self, expr: &Expr, dbm: &mut Dbm) {
        match &expr.kind {
            ExprKind::Binary { op, lhs, rhs } => {
                self.verify_expr(lhs, dbm);
                self.verify_expr(rhs, dbm);
                if matches!(op, BinaryOp::Div | BinaryOp::Rem) {
                    if let Some(t) = extract_linear(rhs) {
                        let non_zero = match t.var {
                            None => t.offset != 0,
                            Some(ref v) => {
                                dbm.entails_diff(None, Some(v), -(1 - t.offset))
                                    || dbm.entails_diff(Some(v), None, -1 - t.offset)
                            }
                        };
                        if non_zero {
                            self.report
                                .discharged_div0
                                .insert((expr.span.start, expr.span.end));
                        }
                    }
                }
            }
            ExprKind::Assign { op, target, value } => {
                if matches!(target.kind, ExprKind::Index { .. }) {
                    self.verify_expr(target, dbm);
                }
                self.verify_expr(value, dbm);
                if let ExprKind::Path { path, .. } = &target.kind {
                    let name = path.display();
                    match op {
                        AssignOp::Assign => {
                            dbm.forget(&name);
                            record_binding_facts(&name, value, dbm);
                        }
                        AssignOp::AddAssign => {
                            if let Some(LinearTerm { var: None, offset }) = extract_linear(value) {
                                if offset >= 0 {
                                    // Monotone increase preserves lower bound!
                                    let lb = dbm.lower_bound(&name);
                                    dbm.forget(&name);
                                    if let Some(l) = lb {
                                        dbm.add_lower(&name, l.saturating_add(offset));
                                    }
                                } else {
                                    dbm.forget(&name);
                                }
                            } else {
                                dbm.forget(&name);
                            }
                        }
                        _ => dbm.forget(&name),
                    }
                }
            }
            ExprKind::Index { base, index } => {
                self.verify_expr(base, dbm);
                self.verify_expr(index, dbm);
                if let Some(base_name) = canonical_term(base) {
                    let len_var = format!("{base_name}.len()");
                    let proved = match &index.kind {
                        ExprKind::Range {
                            start,
                            end,
                            inclusive,
                        } => {
                            let lo = start
                                .as_deref()
                                .and_then(extract_linear)
                                .unwrap_or(LinearTerm {
                                    var: None,
                                    offset: 0,
                                });
                            let hi = end
                                .as_deref()
                                .and_then(extract_linear)
                                .unwrap_or(LinearTerm {
                                    var: Some(len_var.clone()),
                                    offset: 0,
                                });
                            let lo_ge_0 = entails_ge(dbm, &lo, &LinearTerm { var: None, offset: 0 });
                            let hi_adj = if *inclusive {
                                LinearTerm {
                                    var: hi.var.clone(),
                                    offset: hi.offset + 1,
                                }
                            } else {
                                hi
                            };
                            let lo_le_hi = entails_le(dbm, &lo, &hi_adj);
                            let hi_le_len = entails_le(
                                dbm,
                                &hi_adj,
                                &LinearTerm {
                                    var: Some(len_var),
                                    offset: 0,
                                },
                            );
                            lo_ge_0 && lo_le_hi && hi_le_len
                        }
                        _ => {
                            if let Some(idx) = extract_linear(index) {
                                let ge_0 =
                                    entails_ge(dbm, &idx, &LinearTerm { var: None, offset: 0 });
                                let lt_len = entails_lt(
                                    dbm,
                                    &idx,
                                    &LinearTerm {
                                        var: Some(len_var),
                                        offset: 0,
                                    },
                                );
                                ge_0 && lt_len
                            } else {
                                false
                            }
                        }
                    };
                    if proved {
                        self.report
                            .discharged_bounds
                            .insert((expr.span.start, expr.span.end));
                    }
                }
            }
            ExprKind::Call { callee, args, .. } => {
                for a in args {
                    self.verify_expr(&a.value, dbm);
                }
                if let ExprKind::Path { path, .. } = &callee.kind {
                    let cname = path.display();
                    // 1. Check `requires` contracts at call site!
                    if let Some(contract) = self.contracts.get(&cname).cloned() {
                        let subst: HashMap<String, Expr> = contract
                            .params
                            .iter()
                            .zip(args.iter())
                            .map(|(p, a)| (p.clone(), a.value.clone()))
                            .collect();
                        for req in &contract.requires {
                            let inst = subst_expr(req, &subst);
                            if entails_expr(dbm, &inst) {
                                self.report.discharged_preconditions += 1;
                            } else {
                                self.diags.push(
                                    Diagnostic::error(
                                        "unproved_precondition",
                                        format!(
                                            "cannot statically prove precondition `{}` for call to `{cname}`",
                                            pretty_pred(&inst)
                                        ),
                                        expr.span,
                                    )
                                    .with_help(format!(
                                        "establish `{}` via `check {} else throw ...`, an `if` guard, or a caller `requires` clause",
                                        pretty_pred(&inst),
                                        pretty_pred(&inst)
                                    )),
                                );
                            }
                        }
                    }
                    // 2. Check refined `where` type constructor! (`Percent(n)`)
                    if let Some(refined) = self.refined.get(&cname).cloned() {
                        if let Some(arg) = args.first() {
                            let mut subst = HashMap::new();
                            subst.insert("self".to_string(), arg.value.clone());
                            let inst = subst_expr(&refined.pred, &subst);
                            if entails_expr(dbm, &inst) {
                                self.report.discharged_refinements += 1;
                            } else {
                                self.diags.push(
                                    Diagnostic::error(
                                        "unproved_refinement",
                                        format!(
                                            "cannot statically prove refinement `{}` for `{cname}`",
                                            pretty_pred(&inst)
                                        ),
                                        expr.span,
                                    )
                                    .with_help(format!(
                                        "guard with `if {}` / `check {} else ...` or call `{cname}.try_new(...)` for runtime validation",
                                        pretty_pred(&inst),
                                        pretty_pred(&inst)
                                    )),
                                );
                            }
                        }
                    }
                }
            }
            ExprKind::MethodCall { receiver, args, .. } => {
                self.verify_expr(receiver, dbm);
                for a in args {
                    self.verify_expr(&a.value, dbm);
                }
            }
            ExprKind::If {
                cond,
                then_block,
                else_branch,
            } => {
                self.verify_expr(cond, dbm);
                let mut then_dbm = dbm.clone();
                assume_expr(cond, &mut then_dbm, true);
                self.verify_block(then_block, &mut then_dbm, &[]);
                if let Some(eb) = else_branch {
                    let mut else_dbm = dbm.clone();
                    assume_expr(cond, &mut else_dbm, false);
                    self.verify_expr(eb, &mut else_dbm);
                }
                // If `then` always diverges (`if x < 4 { throw ... }`), the negation holds after `if`!
                if block_diverges(then_block) && else_branch.is_none() {
                    assume_expr(cond, dbm, false);
                }
            }
            ExprKind::While { cond, body } => {
                // Conservatively forget loop-mutated vars before entering loop header
                let mut mutated = HashSet::new();
                collect_mutated_vars(body, &mut mutated);
                for v in &mutated {
                    dbm.forget(v);
                }
                self.verify_expr(cond, dbm);
                let mut body_dbm = dbm.clone();
                assume_expr(cond, &mut body_dbm, true);
                self.verify_block(body, &mut body_dbm, &[]);
                assume_expr(cond, dbm, false);
            }
            ExprKind::Block(b) | ExprKind::Loop { body: b } => self.verify_block(b, dbm, &[]),
            ExprKind::Match {
                scrutinee, arms, ..
            } => {
                self.verify_expr(scrutinee, dbm);
                for arm in arms {
                    let mut arm_dbm = dbm.clone();
                    if let Some(g) = &arm.guard {
                        assume_expr(g, &mut arm_dbm, true);
                    }
                    self.verify_expr(&arm.body, &mut arm_dbm);
                }
            }
            ExprKind::For { pat, iter, body, .. } => {
                self.verify_expr(iter, dbm);
                let mut body_dbm = dbm.clone();
                // Inject range loop bounds (`for i in lo..hi` => `lo <= i < hi`) into DBM!
                if let (
                    PatternKind::Ident { name, .. },
                    ExprKind::Range {
                        start,
                        end,
                        inclusive,
                    },
                ) = (&pat.kind, &iter.kind)
                {
                    let ivar = LinearTerm {
                        var: Some(name.name.clone()),
                        offset: 0,
                    };
                    if let Some(lo) = start.as_deref().and_then(extract_linear) {
                        add_term_le(&mut body_dbm, &lo, &ivar);
                    } else {
                        body_dbm.add_lower(&name.name, 0);
                    }
                    if let Some(hi) = end.as_deref().and_then(extract_linear) {
                        let hi_bound = if *inclusive {
                            hi
                        } else {
                            LinearTerm {
                                var: hi.var,
                                offset: hi.offset - 1,
                            }
                        };
                        add_term_le(&mut body_dbm, &ivar, &hi_bound);
                    }
                }
                self.verify_block(body, &mut body_dbm, &[]);
            }
            ExprKind::With { bindings, body } => {
                for b in bindings {
                    self.verify_expr(&b.handler, dbm);
                }
                self.verify_block(body, dbm, &[]);
            }
            ExprKind::Handle { expr, arms, .. } => {
                self.verify_expr(expr, dbm);
                for a in arms {
                    let mut arm_dbm = dbm.clone();
                    self.verify_expr(&a.body, &mut arm_dbm);
                }
            }
            ExprKind::Try { body, catch_arms } => {
                let mut try_dbm = dbm.clone();
                self.verify_expr(body, &mut try_dbm);
                if let Some(arms) = catch_arms {
                    for a in arms {
                        let mut arm_dbm = dbm.clone();
                        self.verify_expr(&a.body, &mut arm_dbm);
                    }
                }
            }
            ExprKind::Return(Some(e))
            | ExprKind::Break(Some(e))
            | ExprKind::Throw(e)
            | ExprKind::Become(e)
            | ExprKind::Unary { expr: e, .. }
            | ExprKind::TryOp(e) => self.verify_expr(e, dbm),
            _ => {}
        }
    }

    fn check_ensures(&mut self, ret_expr: &Expr, dbm: &Dbm, ensures: &[EnsuresClause]) {
        for ens in ensures {
            let mut local_dbm = dbm.clone();
            let binder = ens
                .binder
                .as_ref()
                .map(|b| b.name.clone())
                .unwrap_or_else(|| "result".to_string());
            record_binding_facts(&binder, ret_expr, &mut local_dbm);
            if !entails_expr(&local_dbm, &ens.cond) {
                self.diags.error(
                    "unproved_postcondition",
                    format!(
                        "cannot statically prove postcondition `ensures {}`",
                        pretty_pred(&ens.cond)
                    ),
                    ens.span,
                );
            }
        }
    }
}

// ---------- Predicate & Linear Term Extraction ----------

fn canonical_term(expr: &Expr) -> Option<String> {
    match &expr.kind {
        ExprKind::Path { path, .. } => Some(path.display()),
        ExprKind::SelfVal => Some("self".to_string()),
        ExprKind::Field { base, field } => Some(format!("{}.{}", canonical_term(base)?, field.name)),
        ExprKind::MethodCall {
            receiver,
            method,
            args,
            ..
        } if args.is_empty() && method.name == "len" => {
            Some(format!("{}.len()", canonical_term(receiver)?))
        }
        _ => None,
    }
}

fn extract_linear(expr: &Expr) -> Option<LinearTerm> {
    match &expr.kind {
        ExprKind::Literal(Literal::Int(v, _)) => Some(LinearTerm {
            var: None,
            offset: *v as i64,
        }),
        ExprKind::Unary {
            op: UnaryOp::Neg,
            expr,
        } => {
            let t = extract_linear(expr)?;
            if t.var.is_none() {
                Some(LinearTerm {
                    var: None,
                    offset: -t.offset,
                })
            } else {
                None
            }
        }
        ExprKind::Binary { op, lhs, rhs } => {
            let l = extract_linear(lhs)?;
            let r = extract_linear(rhs)?;
            match op {
                BinaryOp::Add => match (l.var, r.var) {
                    (None, None) => Some(LinearTerm {
                        var: None,
                        offset: l.offset.saturating_add(r.offset),
                    }),
                    (Some(v), None) | (None, Some(v)) => Some(LinearTerm {
                        var: Some(v),
                        offset: l.offset.saturating_add(r.offset),
                    }),
                    _ => None,
                },
                BinaryOp::Sub => match (l.var, r.var) {
                    (None, None) => Some(LinearTerm {
                        var: None,
                        offset: l.offset.saturating_sub(r.offset),
                    }),
                    (Some(v), None) => Some(LinearTerm {
                        var: Some(v),
                        offset: l.offset.saturating_sub(r.offset),
                    }),
                    _ => None,
                },
                _ => None,
            }
        }
        _ => canonical_term(expr).map(|v| LinearTerm {
            var: Some(v),
            offset: 0,
        }),
    }
}

fn record_binding_facts(name: &str, init: &Expr, dbm: &mut Dbm) {
    if let Some(t) = extract_linear(init) {
        match t.var {
            None => dbm.add_eq_const(name, t.offset),
            Some(v) => dbm.add_eq_offset(name, &v, t.offset),
        }
    }
    match &init.kind {
        ExprKind::Array(xs) => {
            dbm.add_eq_const(&format!("{name}.len()"), xs.len() as i64);
        }
        ExprKind::Literal(Literal::ByteStr(b)) => {
            dbm.add_eq_const(&format!("{name}.len()"), b.len() as i64);
        }
        ExprKind::Literal(Literal::Str(s)) => {
            dbm.add_eq_const(&format!("{name}.len()"), s.len() as i64);
        }
        ExprKind::MethodCall { method, args, .. } if method.name == "zeroed" => {
            if let Some(arg) = args.first() {
                if let Some(t) = extract_linear(&arg.value) {
                    let len_name = format!("{name}.len()");
                    match t.var {
                        None => dbm.add_eq_const(&len_name, t.offset),
                        Some(v) => dbm.add_eq_offset(&len_name, &v, t.offset),
                    }
                }
            }
        }
        _ => {}
    }
}

fn assume_expr(expr: &Expr, dbm: &mut Dbm, truth: bool) {
    match &expr.kind {
        ExprKind::Binary {
            op: BinaryOp::And,
            lhs,
            rhs,
        } if truth => {
            assume_expr(lhs, dbm, true);
            assume_expr(rhs, dbm, true);
        }
        ExprKind::Binary {
            op: BinaryOp::Or,
            lhs,
            rhs,
        } if !truth => {
            assume_expr(lhs, dbm, false);
            assume_expr(rhs, dbm, false);
        }
        ExprKind::Unary {
            op: UnaryOp::Not,
            expr,
        } => assume_expr(expr, dbm, !truth),
        ExprKind::Binary { op, lhs, rhs } => {
            let eff_op = if truth {
                *op
            } else {
                match op {
                    BinaryOp::Lt => BinaryOp::Ge,
                    BinaryOp::Le => BinaryOp::Gt,
                    BinaryOp::Gt => BinaryOp::Le,
                    BinaryOp::Ge => BinaryOp::Lt,
                    BinaryOp::Eq => BinaryOp::Ne,
                    BinaryOp::Ne => BinaryOp::Eq,
                    _ => return,
                }
            };
            // Handle `len - at >= k` => `at + k <= len`
            if let ExprKind::Binary {
                op: BinaryOp::Sub,
                lhs: a,
                rhs: b,
            } = &lhs.kind
            {
                if let (Some(ta), Some(tb), Some(tr)) =
                    (extract_linear(a), extract_linear(b), extract_linear(rhs))
                {
                    if let (Some(va), Some(vb), None) = (ta.var, tb.var, tr.var) {
                        let k = tr.offset - ta.offset + tb.offset;
                        match eff_op {
                            BinaryOp::Ge => dbm.add_rel(&vb, &va, -k),
                            BinaryOp::Gt => dbm.add_rel(&vb, &va, -(k + 1)),
                            BinaryOp::Le => dbm.add_rel(&va, &vb, k),
                            BinaryOp::Lt => dbm.add_rel(&va, &vb, k - 1),
                            _ => {}
                        }
                        return;
                    }
                }
            }
            let (Some(l), Some(r)) = (extract_linear(lhs), extract_linear(rhs)) else {
                return;
            };
            match eff_op {
                BinaryOp::Le => add_term_le(dbm, &l, &r),
                BinaryOp::Lt => add_term_le(
                    dbm,
                    &l,
                    &LinearTerm {
                        var: r.var,
                        offset: r.offset - 1,
                    },
                ),
                BinaryOp::Ge => add_term_le(dbm, &r, &l),
                BinaryOp::Gt => add_term_le(
                    dbm,
                    &r,
                    &LinearTerm {
                        var: l.var,
                        offset: l.offset - 1,
                    },
                ),
                BinaryOp::Eq => {
                    add_term_le(dbm, &l, &r);
                    add_term_le(dbm, &r, &l);
                }
                _ => {}
            }
        }
        _ => {}
    }
}

/// Adds `l <= r`, i.e., `l.var - r.var <= r.offset - l.offset`.
fn add_term_le(dbm: &mut Dbm, l: &LinearTerm, r: &LinearTerm) {
    let diff = r.offset.saturating_sub(l.offset);
    match (&l.var, &r.var) {
        (Some(lv), Some(rv)) => dbm.add_rel(lv, rv, diff),
        (Some(lv), None) => dbm.add_upper(lv, diff),
        (None, Some(rv)) => dbm.add_lower(rv, -diff),
        (None, None) => {
            if l.offset > r.offset {
                dbm.infeasible = true;
            }
        }
    }
}

fn entails_le(dbm: &Dbm, l: &LinearTerm, r: &LinearTerm) -> bool {
    let diff = r.offset.saturating_sub(l.offset);
    match (&l.var, &r.var) {
        (None, None) => l.offset <= r.offset,
        _ => dbm.entails_diff(l.var.as_deref(), r.var.as_deref(), diff),
    }
}

fn entails_lt(dbm: &Dbm, l: &LinearTerm, r: &LinearTerm) -> bool {
    entails_le(
        dbm,
        l,
        &LinearTerm {
            var: r.var.clone(),
            offset: r.offset - 1,
        },
    )
}

fn entails_ge(dbm: &Dbm, l: &LinearTerm, r: &LinearTerm) -> bool {
    entails_le(dbm, r, l)
}

fn entails_expr(dbm: &Dbm, expr: &Expr) -> bool {
    match &expr.kind {
        ExprKind::Literal(Literal::Bool(b)) => *b,
        ExprKind::Binary {
            op: BinaryOp::And,
            lhs,
            rhs,
        } => entails_expr(dbm, lhs) && entails_expr(dbm, rhs),
        ExprKind::Binary {
            op: BinaryOp::Or,
            lhs,
            rhs,
        } => entails_expr(dbm, lhs) || entails_expr(dbm, rhs),
        ExprKind::Binary { op, lhs, rhs } => {
            let (Some(l), Some(r)) = (extract_linear(lhs), extract_linear(rhs)) else {
                return false;
            };
            match op {
                BinaryOp::Le => entails_le(dbm, &l, &r),
                BinaryOp::Lt => entails_lt(dbm, &l, &r),
                BinaryOp::Ge => entails_ge(dbm, &l, &r),
                BinaryOp::Gt => entails_lt(dbm, &r, &l),
                BinaryOp::Eq => entails_le(dbm, &l, &r) && entails_le(dbm, &r, &l),
                BinaryOp::Ne => entails_lt(dbm, &l, &r) || entails_lt(dbm, &r, &l),
                _ => false,
            }
        }
        _ => false,
    }
}

fn subst_expr(expr: &Expr, map: &HashMap<String, Expr>) -> Expr {
    let kind = match &expr.kind {
        ExprKind::Path { path, .. } => {
            if let Some(rep) = map.get(&path.display()) {
                return rep.clone();
            }
            expr.kind.clone()
        }
        ExprKind::SelfVal => {
            if let Some(rep) = map.get("self") {
                return rep.clone();
            }
            ExprKind::SelfVal
        }
        ExprKind::Binary { op, lhs, rhs } => ExprKind::Binary {
            op: *op,
            lhs: Box::new(subst_expr(lhs, map)),
            rhs: Box::new(subst_expr(rhs, map)),
        },
        ExprKind::Unary { op, expr: inner } => ExprKind::Unary {
            op: *op,
            expr: Box::new(subst_expr(inner, map)),
        },
        ExprKind::MethodCall {
            receiver,
            method,
            type_args,
            args,
        } => ExprKind::MethodCall {
            receiver: Box::new(subst_expr(receiver, map)),
            method: method.clone(),
            type_args: type_args.clone(),
            args: args
                .iter()
                .map(|a| CallArg {
                    label: a.label.clone(),
                    mode: a.mode,
                    value: subst_expr(&a.value, map),
                    span: a.span,
                })
                .collect(),
        },
        ExprKind::Field { base, field } => ExprKind::Field {
            base: Box::new(subst_expr(base, map)),
            field: field.clone(),
        },
        other => other.clone(),
    };
    Expr {
        kind,
        span: expr.span,
    }
}

fn pretty_pred(expr: &Expr) -> String {
    match &expr.kind {
        ExprKind::Literal(Literal::Int(v, _)) => v.to_string(),
        ExprKind::Literal(Literal::Bool(b)) => b.to_string(),
        ExprKind::Path { path, .. } => path.display(),
        ExprKind::SelfVal => "self".to_string(),
        ExprKind::MethodCall {
            receiver, method, ..
        } => format!("{}.{}()", pretty_pred(receiver), method.name),
        ExprKind::Field { base, field } => format!("{}.{}", pretty_pred(base), field.name),
        ExprKind::Binary { op, lhs, rhs } => {
            let sym = match op {
                BinaryOp::Add => "+",
                BinaryOp::Sub => "-",
                BinaryOp::Le => "<=",
                BinaryOp::Lt => "<",
                BinaryOp::Ge => ">=",
                BinaryOp::Gt => ">",
                BinaryOp::Eq => "==",
                BinaryOp::Ne => "!=",
                BinaryOp::And => "&&",
                BinaryOp::Or => "||",
                _ => "?",
            };
            format!("{} {sym} {}", pretty_pred(lhs), pretty_pred(rhs))
        }
        _ => "<expr>".to_string(),
    }
}

fn block_diverges(blk: &Block) -> bool {
    let last_div = blk.tail.as_deref().is_some_and(expr_diverges);
    last_div
        || blk.stmts.iter().any(|s| match &s.kind {
            StmtKind::Expr(e) => expr_diverges(e),
            _ => false,
        })
}

fn expr_diverges(e: &Expr) -> bool {
    matches!(
        e.kind,
        ExprKind::Return(_) | ExprKind::Throw(_) | ExprKind::Break(_) | ExprKind::Continue | ExprKind::Become(_)
    )
}

fn collect_mutated_vars(blk: &Block, out: &mut HashSet<String>) {
    for s in &blk.stmts {
        if let StmtKind::Expr(e) = &s.kind {
            if let ExprKind::Assign { target, .. } = &e.kind {
                if let ExprKind::Path { path, .. } = &target.kind {
                    out.insert(path.display());
                }
            }
        }
    }
}
