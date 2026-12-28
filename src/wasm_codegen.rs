//! Direct Pure-Rust WebAssembly 1.0 Binary Emitter (`--target wasm32` & `grace web build`).
//!
//! Zero external `clang` or `wasm-ld` needed! Emits ultra-compact standalone `.wasm`
//! modules (typically 0.4 – 4 KiB) directly executable in browsers, Node, Bun, Wasmtime,
//! or Grace's `<grace-island>` runtime:
//! - Pure numeric modules emit ZERO imports (100% standalone Wasm32 MVP)
//! - Browser islands lazily import only the `env.dom_*` / `env.canvas_*` host calls they use
//! - String literals are deduplicated into a linear memory Data section at offset 1024 and
//!   passed as packed `i64 = ((len as u64) << 32) | (ptr as u64)` values
//! - Persistent island state (`wasm.state_get/set`) maps to linear memory offset 24576 (1024 i64s)
//! - Scratch linear memory (`mem.load/store`) maps to linear memory offset 32768 (4096 i64s)

use crate::ast::*;
use std::collections::HashMap;

const WASM_MAGIC: [u8; 4] = [0x00, b'a', b's', b'm'];
const WASM_VERSION: [u8; 4] = [0x01, 0x00, 0x00, 0x00];

const VALTYPE_I32: u8 = 0x7F;
const VALTYPE_I64: u8 = 0x7E;

const STR_BASE_OFFSET: u32 = 1024;
const STATE_BASE_OFFSET: u32 = 24576; // 1024 i64 persistent state slots (24 KiB .. 32 KiB)
const MEM_BASE_OFFSET: u32 = 32768; // 4096 i64 scratch slots (32 KiB .. 64 KiB)

#[derive(Clone, Debug, PartialEq, Eq)]
struct ImportSpec {
    name: &'static str,
    params: &'static [u8],
    has_ret: bool,
}

fn lookup_host_import(module: &str, method: &str) -> Option<ImportSpec> {
    use VALTYPE_I32 as I32;
    use VALTYPE_I64 as I64;
    match (module, method) {
        // DOM host bindings (strings unpacked as (ptr: i32, len: i32))
        ("dom", "set_text") => Some(ImportSpec {
            name: "dom_set_text",
            params: &[I32, I32, I32, I32],
            has_ret: false,
        }),
        ("dom", "set_html") => Some(ImportSpec {
            name: "dom_set_html",
            params: &[I32, I32, I32, I32],
            has_ret: false,
        }),
        ("dom", "set_i64") => Some(ImportSpec {
            name: "dom_set_i64",
            params: &[I32, I32, I64],
            has_ret: false,
        }),
        ("dom", "set_fixed1") => Some(ImportSpec {
            name: "dom_set_fixed1",
            params: &[I32, I32, I64, I32, I32],
            has_ret: false,
        }),
        ("dom", "set_attr") => Some(ImportSpec {
            name: "dom_set_attr",
            params: &[I32, I32, I32, I32, I32, I32],
            has_ret: false,
        }),
        ("dom", "set_style") => Some(ImportSpec {
            name: "dom_set_style",
            params: &[I32, I32, I32, I32, I32, I32],
            has_ret: false,
        }),
        ("dom", "set_width_pct") => Some(ImportSpec {
            name: "dom_set_width_pct",
            params: &[I32, I32, I64],
            has_ret: false,
        }),
        ("dom", "set_class") => Some(ImportSpec {
            name: "dom_set_class",
            params: &[I32, I32, I32, I32, I64],
            has_ret: false,
        }),
        // 2D Canvas host bindings (coordinates/sizes in i64 CSS px, colors/text as packed str)
        ("canvas", "clear") => Some(ImportSpec {
            name: "canvas_clear",
            params: &[I64, I64, I32, I32],
            has_ret: false,
        }),
        ("canvas", "rect") => Some(ImportSpec {
            name: "canvas_rect",
            params: &[I64, I64, I64, I64, I32, I32],
            has_ret: false,
        }),
        ("canvas", "round_rect") => Some(ImportSpec {
            name: "canvas_round_rect",
            params: &[I64, I64, I64, I64, I64, I32, I32],
            has_ret: false,
        }),
        ("canvas", "stroke_rect") => Some(ImportSpec {
            name: "canvas_stroke_rect",
            params: &[I64, I64, I64, I64, I64, I32, I32],
            has_ret: false,
        }),
        ("canvas", "circle") => Some(ImportSpec {
            name: "canvas_circle",
            params: &[I64, I64, I64, I32, I32],
            has_ret: false,
        }),
        ("canvas", "glow") => Some(ImportSpec {
            name: "canvas_glow",
            params: &[I64, I64, I64, I64, I32, I32],
            has_ret: false,
        }),
        ("canvas", "alpha_rect") => Some(ImportSpec {
            name: "canvas_alpha_rect",
            params: &[I64, I64, I64, I64, I64, I32, I32],
            has_ret: false,
        }),
        ("canvas", "line") => Some(ImportSpec {
            name: "canvas_line",
            params: &[I64, I64, I64, I64, I64, I32, I32],
            has_ret: false,
        }),
        ("canvas", "text") => Some(ImportSpec {
            name: "canvas_text",
            params: &[I64, I64, I64, I32, I32, I32, I32],
            has_ret: false,
        }),
        ("canvas", "text_right") => Some(ImportSpec {
            name: "canvas_text_right",
            params: &[I64, I64, I64, I32, I32, I32, I32],
            has_ret: false,
        }),
        ("canvas", "text_i64") => Some(ImportSpec {
            name: "canvas_text_i64",
            params: &[I64, I64, I64, I32, I32, I64],
            has_ret: false,
        }),
        ("wasm", "log_i64") => Some(ImportSpec {
            name: "log_i64",
            params: &[I64],
            has_ret: false,
        }),
        ("wasm", "now_ms") => Some(ImportSpec {
            name: "now_ms",
            params: &[],
            has_ret: true,
        }),
        _ => None,
    }
}

/// Which arguments of a host import are packed strings (`(ptr: i32, len: i32)`).
fn host_str_arg_mask(module: &str, method: &str) -> u8 {
    match (module, method) {
        ("dom", "set_text") | ("dom", "set_html") => 0b0011,
        ("dom", "set_i64") | ("dom", "set_width_pct") => 0b0001,
        ("dom", "set_fixed1") => 0b0101,
        ("dom", "set_attr") | ("dom", "set_style") => 0b0111,
        ("dom", "set_class") => 0b0011,
        ("canvas", "clear") => 0b0100,
        ("canvas", "rect") => 0b0001_0000,
        ("canvas", "round_rect") | ("canvas", "stroke_rect") | ("canvas", "line") | ("canvas", "alpha_rect") => 0b0010_0000,
        ("canvas", "glow") => 0b0001_0000,
        ("canvas", "circle") => 0b1000,
        ("canvas", "text") | ("canvas", "text_right") => 0b0001_1000,
        ("canvas", "text_i64") => 0b1000,
        _ => 0,
    }
}

pub struct WasmEmitter {
    fn_indices: HashMap<String, u32>,
    import_specs: Vec<ImportSpec>,
    import_indices: HashMap<String, u32>,
    consts: HashMap<String, i64>,
    str_data: Vec<u8>,
    str_pool: HashMap<String, (u32, u32)>,
}

impl WasmEmitter {
    pub fn new() -> Self {
        Self {
            fn_indices: HashMap::new(),
            import_specs: Vec::new(),
            import_indices: HashMap::new(),
            consts: HashMap::new(),
            str_data: Vec::new(),
            str_pool: HashMap::new(),
        }
    }

    fn intern_str(&mut self, s: &str) -> (u32, u32) {
        if let Some(&pair) = self.str_pool.get(s) {
            return pair;
        }
        let ptr = STR_BASE_OFFSET + self.str_data.len() as u32;
        let len = s.len() as u32;
        self.str_data.extend_from_slice(s.as_bytes());
        self.str_data.push(0); // NUL terminator for convenience
        self.str_pool.insert(s.to_string(), (ptr, len));
        (ptr, len)
    }

    fn register_import(&mut self, spec: ImportSpec) {
        if !self.import_indices.contains_key(spec.name) {
            let idx = self.import_specs.len() as u32;
            self.import_indices.insert(spec.name.to_string(), idx);
            self.import_specs.push(spec);
        }
    }

    fn prescan_imports_block(&mut self, b: &Block) {
        for s in &b.stmts {
            match &s.kind {
                StmtKind::Let { init, .. } | StmtKind::Var { init, .. } => {
                    self.prescan_imports_expr(init);
                }
                StmtKind::Assert { cond, .. } => self.prescan_imports_expr(cond),
                StmtKind::Check { cond, else_expr } => {
                    self.prescan_imports_expr(cond);
                    self.prescan_imports_expr(else_expr);
                }
                StmtKind::Expr(e) => self.prescan_imports_expr(e),
                _ => {}
            }
        }
        if let Some(t) = &b.tail {
            self.prescan_imports_expr(t);
        }
    }

    fn prescan_imports_expr(&mut self, e: &Expr) {
        match &e.kind {
            ExprKind::MethodCall {
                receiver,
                method,
                args,
                ..
            } => {
                if let ExprKind::Path { path, .. } = &receiver.kind {
                    if let Some(spec) = lookup_host_import(&path.display(), &method.name) {
                        self.register_import(spec);
                    }
                }
                self.prescan_imports_expr(receiver);
                for a in args {
                    self.prescan_imports_expr(&a.value);
                }
            }
            ExprKind::Call { callee, args, .. } => {
                self.prescan_imports_expr(callee);
                for a in args {
                    self.prescan_imports_expr(&a.value);
                }
            }
            ExprKind::Unary { expr, .. }
            | ExprKind::Return(Some(expr))
            | ExprKind::Break(Some(expr))
            | ExprKind::Become(expr)
            | ExprKind::TryOp(expr) => self.prescan_imports_expr(expr),
            ExprKind::Binary { lhs, rhs, .. }
            | ExprKind::Assign {
                target: lhs,
                value: rhs,
                ..
            } => {
                self.prescan_imports_expr(lhs);
                self.prescan_imports_expr(rhs);
            }
            ExprKind::Block(b) | ExprKind::Loop { body: b } | ExprKind::With { body: b, .. } => {
                self.prescan_imports_block(b);
            }
            ExprKind::If {
                cond,
                then_block,
                else_branch,
            } => {
                self.prescan_imports_expr(cond);
                self.prescan_imports_block(then_block);
                if let Some(eb) = else_branch {
                    self.prescan_imports_expr(eb);
                }
            }
            ExprKind::While { cond, body } => {
                self.prescan_imports_expr(cond);
                self.prescan_imports_block(body);
            }
            ExprKind::For { iter, body, .. } => {
                self.prescan_imports_expr(iter);
                self.prescan_imports_block(body);
            }
            ExprKind::Range { start, end, .. } => {
                if let Some(s) = start {
                    self.prescan_imports_expr(s);
                }
                if let Some(en) = end {
                    self.prescan_imports_expr(en);
                }
            }
            ExprKind::Match {
                scrutinee, arms, ..
            } => {
                self.prescan_imports_expr(scrutinee);
                for a in arms {
                    self.prescan_imports_expr(&a.body);
                }
            }
            _ => {}
        }
    }

    /// Emits a complete, valid `.wasm` binary exporting every `pub fn` (and `main`).
    pub fn emit(&mut self, file: &SourceFile) -> Result<Vec<u8>, String> {
        let mut fns: Vec<&FnDecl> = Vec::new();
        let mut exports: Vec<(String, u32)> = Vec::new();

        // 1. Collect module-level integer/string constants and pre-scan host imports.
        for item in &file.items {
            match &item.kind {
                ItemKind::Const(c) => {
                    if let Some(val) = eval_const_i64(&c.value, self) {
                        self.consts.insert(c.name.name.clone(), val);
                    }
                }
                ItemKind::Fn(f) => {
                    if let Some(body) = &f.body {
                        match body {
                            FnBody::Block(b) => self.prescan_imports_block(b),
                            FnBody::Expr(e) => self.prescan_imports_expr(e),
                        }
                    }
                }
                _ => {}
            }
        }

        let num_imports = self.import_specs.len() as u32;

        // 2. Assign function indices (imports occupy 0..num_imports, defined fns follow).
        for item in &file.items {
            if let ItemKind::Fn(f) = &item.kind {
                if f.body.is_some() {
                    let idx = num_imports + fns.len() as u32;
                    self.fn_indices.insert(f.name.name.clone(), idx);
                    if item.vis == Visibility::Pub || f.name.name == "main" {
                        exports.push((f.name.name.clone(), idx));
                    }
                    fns.push(f);
                }
            }
        }

        // 3. Emit all function bodies first so every string literal is interned into `str_data`.
        let mut encoded_bodies: Vec<Vec<u8>> = Vec::with_capacity(fns.len());
        for f in &fns {
            encoded_bodies.push(self.emit_fn_body(f)?);
        }

        let mut wasm = Vec::new();
        wasm.extend_from_slice(&WASM_MAGIC);
        wasm.extend_from_slice(&WASM_VERSION);

        // Section 1: Type section (one type per import + one type per defined function)
        let total_types = self.import_specs.len() + fns.len();
        let mut type_sec = Vec::new();
        write_uleb(&mut type_sec, total_types as u32);
        for imp in &self.import_specs {
            type_sec.push(0x60);
            write_uleb(&mut type_sec, imp.params.len() as u32);
            type_sec.extend_from_slice(imp.params);
            if imp.has_ret {
                write_uleb(&mut type_sec, 1);
                type_sec.push(VALTYPE_I64);
            } else {
                write_uleb(&mut type_sec, 0);
            }
        }
        for f in &fns {
            type_sec.push(0x60);
            write_uleb(&mut type_sec, f.params.len() as u32);
            for _ in 0..f.params.len() {
                type_sec.push(VALTYPE_I64);
            }
            write_uleb(&mut type_sec, 1);
            type_sec.push(VALTYPE_I64);
        }
        write_section(&mut wasm, 1, &type_sec);

        // Section 2: Import section (only emitted when host imports are used!)
        if !self.import_specs.is_empty() {
            let mut imp_sec = Vec::new();
            write_uleb(&mut imp_sec, self.import_specs.len() as u32);
            for (i, imp) in self.import_specs.iter().enumerate() {
                write_name(&mut imp_sec, "env");
                write_name(&mut imp_sec, imp.name);
                imp_sec.push(0x00); // func import
                write_uleb(&mut imp_sec, i as u32); // type idx
            }
            write_section(&mut wasm, 2, &imp_sec);
        }

        // Section 3: Function section
        let mut func_sec = Vec::new();
        write_uleb(&mut func_sec, fns.len() as u32);
        for i in 0..fns.len() {
            write_uleb(&mut func_sec, num_imports + i as u32);
        }
        write_section(&mut wasm, 3, &func_sec);

        // Section 5: Memory section (2 pages = 128 KiB: strings + 8 KiB state + 96 KiB scratch)
        let mut mem_sec = Vec::new();
        write_uleb(&mut mem_sec, 1);
        mem_sec.push(0x00);
        write_uleb(&mut mem_sec, 2);
        write_section(&mut wasm, 5, &mem_sec);

        // Section 7: Export section
        let mut exp_sec = Vec::new();
        write_uleb(&mut exp_sec, (exports.len() + 1) as u32);
        write_name(&mut exp_sec, "memory");
        exp_sec.push(0x02);
        write_uleb(&mut exp_sec, 0);
        for (name, idx) in &exports {
            write_name(&mut exp_sec, name);
            exp_sec.push(0x00);
            write_uleb(&mut exp_sec, *idx);
        }
        write_section(&mut wasm, 7, &exp_sec);

        // Section 10: Code section
        let mut code_sec = Vec::new();
        write_uleb(&mut code_sec, encoded_bodies.len() as u32);
        for body_bytes in &encoded_bodies {
            write_uleb(&mut code_sec, body_bytes.len() as u32);
            code_sec.extend_from_slice(body_bytes);
        }
        write_section(&mut wasm, 10, &code_sec);

        // Section 11: Data section (only emitted when string literals exist!)
        if !self.str_data.is_empty() {
            let mut data_sec = Vec::new();
            write_uleb(&mut data_sec, 1); // 1 active data segment
            data_sec.push(0x00); // memory 0
            data_sec.push(0x41); // i32.const
            write_sleb(&mut data_sec, STR_BASE_OFFSET as i64);
            data_sec.push(0x0B); // end init expr
            write_uleb(&mut data_sec, self.str_data.len() as u32);
            data_sec.extend_from_slice(&self.str_data);
            write_section(&mut wasm, 11, &data_sec);
        }

        Ok(wasm)
    }

    fn emit_fn_body(&mut self, f: &FnDecl) -> Result<Vec<u8>, String> {
        let mut locals: HashMap<String, u32> = HashMap::new();
        for (i, p) in f.params.iter().enumerate() {
            locals.insert(p.name.name.clone(), i as u32);
        }
        let mut extra_locals = 0u32;
        // Reserve 1 internal scratch local for string unpacking / match scrutinee
        let str_tmp_idx = locals.len() as u32;
        locals.insert("__wasm_str_tmp".to_string(), str_tmp_idx);
        extra_locals += 1;

        if let Some(FnBody::Block(b)) = &f.body {
            collect_wasm_locals(b, &mut locals, &mut extra_locals);
        } else if let Some(FnBody::Expr(e)) = &f.body {
            collect_expr_locals(e, &mut locals, &mut extra_locals);
        }

        let mut instrs = Vec::new();
        match &f.body {
            Some(FnBody::Block(b)) => self.emit_block(b, &locals, &mut instrs, true, 0)?,
            Some(FnBody::Expr(e)) => self.emit_expr(e, &locals, &mut instrs, 0)?,
            None => {
                instrs.push(0x42);
                write_sleb(&mut instrs, 0);
            }
        }
        instrs.push(0x0B); // end

        let mut out = Vec::new();
        if extra_locals > 0 {
            write_uleb(&mut out, 1);
            write_uleb(&mut out, extra_locals);
            out.push(VALTYPE_I64);
        } else {
            write_uleb(&mut out, 0);
        }
        out.extend_from_slice(&instrs);
        Ok(out)
    }

    fn emit_block(
        &mut self,
        b: &Block,
        locals: &HashMap<String, u32>,
        out: &mut Vec<u8>,
        want_value: bool,
        loop_depth: u32,
    ) -> Result<(), String> {
        for stmt in &b.stmts {
            match &stmt.kind {
                StmtKind::Let { pat, init, .. } | StmtKind::Var { pat, init, .. } => {
                    self.emit_expr(init, locals, out, loop_depth)?;
                    if let PatternKind::Ident { name, .. } = &pat.kind {
                        if let Some(&idx) = locals.get(&name.name) {
                            out.push(0x21); // local.set
                            write_uleb(out, idx);
                        } else {
                            out.push(0x1A); // drop
                        }
                    } else {
                        out.push(0x1A);
                    }
                }
                StmtKind::Assert { cond, .. } => {
                    self.emit_expr(cond, locals, out, loop_depth)?;
                    out.push(0x50); // i64.eqz
                    out.push(0x04); // if void
                    out.push(0x40);
                    out.push(0x00); // unreachable (trap!)
                    out.push(0x0B); // end
                }
                StmtKind::Expr(e) => {
                    self.emit_expr(e, locals, out, loop_depth)?;
                    out.push(0x1A); // drop
                }
                _ => {}
            }
        }
        if let Some(tail) = &b.tail {
            self.emit_expr(tail, locals, out, loop_depth)?;
            if !want_value {
                out.push(0x1A);
            }
        } else if want_value {
            out.push(0x42);
            write_sleb(out, 0);
        }
        Ok(())
    }

    fn emit_expr(
        &mut self,
        expr: &Expr,
        locals: &HashMap<String, u32>,
        out: &mut Vec<u8>,
        loop_depth: u32,
    ) -> Result<(), String> {
        match &expr.kind {
            ExprKind::Literal(Literal::Int(v, _)) => {
                out.push(0x42); // i64.const
                write_sleb(out, *v as i64);
            }
            ExprKind::Literal(Literal::Bool(b)) => {
                out.push(0x42);
                write_sleb(out, if *b { 1 } else { 0 });
            }
            ExprKind::Literal(Literal::Char(c)) => {
                out.push(0x42);
                write_sleb(out, *c as i64);
            }
            ExprKind::Literal(Literal::Str(s)) | ExprKind::Literal(Literal::CStr(s)) => {
                let (ptr, len) = self.intern_str(s);
                let packed = ((len as u64) << 32) | (ptr as u64);
                out.push(0x42); // i64.const
                write_sleb(out, packed as i64);
            }
            ExprKind::Unit => {
                out.push(0x42);
                write_sleb(out, 0);
            }
            ExprKind::Path { path, .. } => {
                let name = path.display();
                if let Some(&idx) = locals.get(&name) {
                    out.push(0x20); // local.get
                    write_uleb(out, idx);
                } else if let Some(&cval) = self.consts.get(&name) {
                    out.push(0x42);
                    write_sleb(out, cval);
                } else {
                    return Err(format!("wasm: unbound local `{name}`"));
                }
            }
            ExprKind::Unary { op, expr: inner } => match op {
                UnaryOp::Neg => {
                    out.push(0x42);
                    write_sleb(out, 0);
                    self.emit_expr(inner, locals, out, loop_depth)?;
                    out.push(0x7D); // i64.sub
                }
                UnaryOp::Not => {
                    self.emit_expr(inner, locals, out, loop_depth)?;
                    out.push(0x50); // i64.eqz -> i32
                    out.push(0xAD); // i64.extend_i32_u
                }
                UnaryOp::BitNot => {
                    self.emit_expr(inner, locals, out, loop_depth)?;
                    out.push(0x42);
                    write_sleb(out, -1);
                    out.push(0x85); // i64.xor
                }
                _ => self.emit_expr(inner, locals, out, loop_depth)?,
            },
            ExprKind::Binary { op, lhs, rhs } => {
                if matches!(op, BinaryOp::And | BinaryOp::Or) {
                    // Short-circuit logical && / || yielding 0 or 1
                    self.emit_expr(lhs, locals, out, loop_depth)?;
                    out.push(0x42);
                    write_sleb(out, 0);
                    out.push(0x52); // i64.ne -> i32
                    out.push(0x04); // if i64
                    out.push(VALTYPE_I64);
                    if *op == BinaryOp::And {
                        self.emit_expr(rhs, locals, out, loop_depth + 1)?;
                        out.push(0x42);
                        write_sleb(out, 0);
                        out.push(0x52);
                        out.push(0xAD);
                        out.push(0x05);
                        out.push(0x42);
                        write_sleb(out, 0);
                    } else {
                        out.push(0x42);
                        write_sleb(out, 1);
                        out.push(0x05);
                        self.emit_expr(rhs, locals, out, loop_depth + 1)?;
                        out.push(0x42);
                        write_sleb(out, 0);
                        out.push(0x52);
                        out.push(0xAD);
                    }
                    out.push(0x0B);
                    return Ok(());
                }
                self.emit_expr(lhs, locals, out, loop_depth)?;
                self.emit_expr(rhs, locals, out, loop_depth)?;
                match op {
                    BinaryOp::Add => out.push(0x7C),
                    BinaryOp::Sub => out.push(0x7D),
                    BinaryOp::Mul => out.push(0x7E),
                    BinaryOp::Div => out.push(0x7F),
                    BinaryOp::Rem => out.push(0x81),
                    BinaryOp::BitAnd => out.push(0x83),
                    BinaryOp::BitOr => out.push(0x84),
                    BinaryOp::BitXor => out.push(0x85),
                    BinaryOp::Shl => out.push(0x86),
                    BinaryOp::Shr => out.push(0x87),
                    BinaryOp::Eq => {
                        out.push(0x51);
                        out.push(0xAD);
                    }
                    BinaryOp::Ne => {
                        out.push(0x52);
                        out.push(0xAD);
                    }
                    BinaryOp::Lt => {
                        out.push(0x53);
                        out.push(0xAD);
                    }
                    BinaryOp::Gt => {
                        out.push(0x55);
                        out.push(0xAD);
                    }
                    BinaryOp::Le => {
                        out.push(0x57);
                        out.push(0xAD);
                    }
                    BinaryOp::Ge => {
                        out.push(0x59);
                        out.push(0xAD);
                    }
                    BinaryOp::Coalesce => out.push(0x1A),
                    BinaryOp::And | BinaryOp::Or => unreachable!(),
                }
            }
            ExprKind::Assign { op, target, value } => {
                if let ExprKind::Path { path, .. } = &target.kind {
                    let idx = *locals
                        .get(&path.display())
                        .ok_or_else(|| format!("wasm: unbound target `{}`", path.display()))?;
                    if *op == AssignOp::Assign {
                        self.emit_expr(value, locals, out, loop_depth)?;
                    } else {
                        out.push(0x20);
                        write_uleb(out, idx);
                        self.emit_expr(value, locals, out, loop_depth)?;
                        match op {
                            AssignOp::AddAssign => out.push(0x7C),
                            AssignOp::SubAssign => out.push(0x7D),
                            AssignOp::MulAssign => out.push(0x7E),
                            AssignOp::DivAssign => out.push(0x7F),
                            AssignOp::RemAssign => out.push(0x81),
                            AssignOp::BitAndAssign => out.push(0x83),
                            AssignOp::BitOrAssign => out.push(0x84),
                            AssignOp::BitXorAssign => out.push(0x85),
                            AssignOp::ShlAssign => out.push(0x86),
                            AssignOp::ShrAssign => out.push(0x87),
                            AssignOp::Assign => unreachable!(),
                        }
                    }
                    out.push(0x21);
                    write_uleb(out, idx);
                }
                out.push(0x42);
                write_sleb(out, 0);
            }
            ExprKind::If {
                cond,
                then_block,
                else_branch,
            } => {
                self.emit_expr(cond, locals, out, loop_depth)?;
                out.push(0x42);
                write_sleb(out, 0);
                out.push(0x52); // i64.ne -> i32
                out.push(0x04); // if i64
                out.push(VALTYPE_I64);
                self.emit_block(then_block, locals, out, true, loop_depth + 1)?;
                out.push(0x05); // else
                if let Some(eb) = else_branch {
                    self.emit_expr(eb, locals, out, loop_depth + 1)?;
                } else {
                    out.push(0x42);
                    write_sleb(out, 0);
                }
                out.push(0x0B); // end
            }
            ExprKind::While { cond, body } => {
                out.push(0x02); // block void (depth 1 from inside loop)
                out.push(0x40);
                out.push(0x03); // loop void (depth 0 from inside loop)
                out.push(0x40);
                self.emit_expr(cond, locals, out, 0)?;
                out.push(0x50); // i64.eqz
                out.push(0x0D); // br_if 1
                write_uleb(out, 1);
                self.emit_block(body, locals, out, false, 0)?;
                out.push(0x0C); // br 0
                write_uleb(out, 0);
                out.push(0x0B); // end loop
                out.push(0x0B); // end block
                out.push(0x42);
                write_sleb(out, 0);
            }
            ExprKind::Loop { body } => {
                out.push(0x02); // block void
                out.push(0x40);
                out.push(0x03); // loop void
                out.push(0x40);
                self.emit_block(body, locals, out, false, 0)?;
                out.push(0x0C);
                write_uleb(out, 0);
                out.push(0x0B);
                out.push(0x0B);
                out.push(0x42);
                write_sleb(out, 0);
            }
            ExprKind::For {
                pat, iter, body, ..
            } => {
                if let ExprKind::Range {
                    start,
                    end,
                    inclusive,
                } = &iter.kind
                {
                    let idx_local = match &pat.kind {
                        PatternKind::Ident { name, .. } => locals.get(&name.name).copied(),
                        _ => None,
                    };
                    let btmp = locals[&format!("__wasm_bound_{}", expr.span.start)];
                    if let Some(s) = start {
                        self.emit_expr(s, locals, out, loop_depth)?;
                    } else {
                        out.push(0x42);
                        write_sleb(out, 0);
                    }
                    if let Some(il) = idx_local {
                        out.push(0x21);
                        write_uleb(out, il);
                    } else {
                        out.push(0x1A);
                    }
                    if let Some(en) = end {
                        self.emit_expr(en, locals, out, loop_depth)?;
                    } else {
                        out.push(0x42);
                        write_sleb(out, 0);
                    }
                    out.push(0x21);
                    write_uleb(out, btmp);

                    if let Some(il) = idx_local {
                        out.push(0x02); // block void
                        out.push(0x40);
                        out.push(0x03); // loop void
                        out.push(0x40);
                        out.push(0x20); // local.get i
                        write_uleb(out, il);
                        out.push(0x20); // local.get hi
                        write_uleb(out, btmp);
                        out.push(if *inclusive { 0x55 } else { 0x59 }); // i64.gt_s or i64.ge_s
                        out.push(0x0D); // br_if 1 (exit)
                        write_uleb(out, 1);
                        self.emit_block(body, locals, out, false, 0)?;
                        out.push(0x20);
                        write_uleb(out, il);
                        out.push(0x42);
                        write_sleb(out, 1);
                        out.push(0x7C); // i64.add
                        out.push(0x21);
                        write_uleb(out, il);
                        out.push(0x0C); // br 0
                        write_uleb(out, 0);
                        out.push(0x0B); // end loop
                        out.push(0x0B); // end block
                    }
                }
                out.push(0x42);
                write_sleb(out, 0);
            }
            ExprKind::Break(_) => {
                out.push(0x0C); // br (loop_depth + 1)
                write_uleb(out, loop_depth + 1);
                out.push(0x42);
                write_sleb(out, 0);
            }
            ExprKind::Continue => {
                out.push(0x0C); // br loop_depth
                write_uleb(out, loop_depth);
                out.push(0x42);
                write_sleb(out, 0);
            }
            ExprKind::Match {
                scrutinee, arms, ..
            } => {
                let stmp = locals["__wasm_str_tmp"];
                self.emit_expr(scrutinee, locals, out, loop_depth)?;
                out.push(0x21);
                write_uleb(out, stmp);
                self.emit_match_chain(stmp, arms, 0, locals, out, loop_depth)?;
            }
            ExprKind::MethodCall {
                receiver,
                method,
                args,
                ..
            } => {
                if let ExprKind::Path { path, .. } = &receiver.kind {
                    let mod_name = path.display();
                    // Direct 1-instruction WASM linear memory intrinsics (state & scratch arrays!)
                    if mod_name == "wasm" && method.name == "state_get" {
                        if let Some(a0) = args.first() {
                            self.emit_expr(&a0.value, locals, out, loop_depth)?;
                            out.push(0xA7); // i32.wrap_i64
                            out.push(0x41); // i32.const 3
                            write_sleb(out, 3);
                            out.push(0x74); // i32.shl (* 8)
                            out.push(0x29); // i64.load
                            write_uleb(out, 3); // align 8
                            write_uleb(out, STATE_BASE_OFFSET);
                            return Ok(());
                        }
                    }
                    if mod_name == "wasm" && method.name == "state_set" && args.len() >= 2 {
                        self.emit_expr(&args[0].value, locals, out, loop_depth)?;
                        out.push(0xA7);
                        out.push(0x41);
                        write_sleb(out, 3);
                        out.push(0x74);
                        self.emit_expr(&args[1].value, locals, out, loop_depth)?;
                        out.push(0x37); // i64.store
                        write_uleb(out, 3);
                        write_uleb(out, STATE_BASE_OFFSET);
                        out.push(0x42);
                        write_sleb(out, 0);
                        return Ok(());
                    }
                    if mod_name == "mem" && method.name == "load" {
                        if let Some(a0) = args.first() {
                            self.emit_expr(&a0.value, locals, out, loop_depth)?;
                            out.push(0xA7);
                            out.push(0x41);
                            write_sleb(out, 3);
                            out.push(0x74);
                            out.push(0x29); // i64.load
                            write_uleb(out, 3);
                            write_uleb(out, MEM_BASE_OFFSET);
                            return Ok(());
                        }
                    }
                    if mod_name == "mem" && method.name == "store" && args.len() >= 2 {
                        self.emit_expr(&args[0].value, locals, out, loop_depth)?;
                        out.push(0xA7);
                        out.push(0x41);
                        write_sleb(out, 3);
                        out.push(0x74);
                        self.emit_expr(&args[1].value, locals, out, loop_depth)?;
                        out.push(0x37); // i64.store
                        write_uleb(out, 3);
                        write_uleb(out, MEM_BASE_OFFSET);
                        out.push(0x42);
                        write_sleb(out, 0);
                        return Ok(());
                    }
                    // Imported browser host call (`dom.*`, `canvas.*`, `wasm.*`)
                    if let Some(spec) = lookup_host_import(&mod_name, &method.name) {
                        let mask = host_str_arg_mask(&mod_name, &method.name);
                        let stmp = locals["__wasm_str_tmp"];
                        for (i, a) in args.iter().enumerate() {
                            self.emit_expr(&a.value, locals, out, loop_depth)?;
                            if (mask & (1u8 << i)) != 0 {
                                // Unpack packed i64 `(len << 32) | ptr` into (ptr: i32, len: i32)
                                out.push(0x22); // local.tee stmp
                                write_uleb(out, stmp);
                                out.push(0xA7); // i32.wrap_i64 (ptr)
                                out.push(0x20); // local.get stmp
                                write_uleb(out, stmp);
                                out.push(0x42); // i64.const 32
                                write_sleb(out, 32);
                                out.push(0x88); // i64.shr_u
                                out.push(0xA7); // i32.wrap_i64 (len)
                            }
                        }
                        let idx = self.import_indices[spec.name];
                        out.push(0x10); // call
                        write_uleb(out, idx);
                        if !spec.has_ret {
                            out.push(0x42);
                            write_sleb(out, 0);
                        }
                        return Ok(());
                    }
                }
                out.push(0x42);
                write_sleb(out, 0);
            }
            ExprKind::Call { callee, args, .. } => {
                for a in args {
                    self.emit_expr(&a.value, locals, out, loop_depth)?;
                }
                if let ExprKind::Path { path, .. } = &callee.kind {
                    let idx = *self
                        .fn_indices
                        .get(&path.display())
                        .ok_or_else(|| format!("wasm: unknown function `{}`", path.display()))?;
                    out.push(0x10); // call
                    write_uleb(out, idx);
                }
            }
            ExprKind::Become(call_expr) => {
                if let ExprKind::Call { callee, args, .. } = &call_expr.kind {
                    for a in args {
                        self.emit_expr(&a.value, locals, out, loop_depth)?;
                    }
                    if let ExprKind::Path { path, .. } = &callee.kind {
                        let idx = *self
                            .fn_indices
                            .get(&path.display())
                            .ok_or_else(|| {
                                format!("wasm: unknown become target `{}`", path.display())
                            })?;
                        out.push(0x10);
                        write_uleb(out, idx);
                        out.push(0x0F); // return
                    }
                }
            }
            ExprKind::Return(v) => {
                if let Some(e) = v {
                    self.emit_expr(e, locals, out, loop_depth)?;
                } else {
                    out.push(0x42);
                    write_sleb(out, 0);
                }
                out.push(0x0F);
            }
            ExprKind::Block(b) => self.emit_block(b, locals, out, true, loop_depth)?,
            _ => {
                out.push(0x42);
                write_sleb(out, 0);
            }
        }
        Ok(())
    }

    fn emit_match_chain(
        &mut self,
        stmp: u32,
        arms: &[MatchArm],
        idx: usize,
        locals: &HashMap<String, u32>,
        out: &mut Vec<u8>,
        loop_depth: u32,
    ) -> Result<(), String> {
        if idx >= arms.len() {
            out.push(0x42);
            write_sleb(out, 0);
            return Ok(());
        }
        let arm = &arms[idx];
        match &arm.pat.kind {
            PatternKind::Wildcard => self.emit_expr(&arm.body, locals, out, loop_depth),
            PatternKind::Ident { name, .. } => {
                if let Some(&li) = locals.get(&name.name) {
                    out.push(0x20);
                    write_uleb(out, stmp);
                    out.push(0x21);
                    write_uleb(out, li);
                }
                self.emit_expr(&arm.body, locals, out, loop_depth)
            }
            PatternKind::Literal(Literal::Int(n, _)) => {
                out.push(0x20);
                write_uleb(out, stmp);
                out.push(0x42);
                write_sleb(out, *n as i64);
                out.push(0x51); // i64.eq -> i32
                out.push(0x04); // if i64
                out.push(VALTYPE_I64);
                self.emit_expr(&arm.body, locals, out, loop_depth + 1)?;
                out.push(0x05);
                self.emit_match_chain(stmp, arms, idx + 1, locals, out, loop_depth + 1)?;
                out.push(0x0B);
                Ok(())
            }
            _ => self.emit_expr(&arm.body, locals, out, loop_depth),
        }
    }
}

fn eval_const_i64(e: &Expr, emitter: &mut WasmEmitter) -> Option<i64> {
    match &e.kind {
        ExprKind::Literal(Literal::Int(n, _)) => Some(*n as i64),
        ExprKind::Literal(Literal::Bool(b)) => Some(if *b { 1 } else { 0 }),
        ExprKind::Literal(Literal::Str(s)) => {
            let (p, l) = emitter.intern_str(s);
            Some((((l as u64) << 32) | (p as u64)) as i64)
        }
        ExprKind::Unary {
            op: UnaryOp::Neg,
            expr,
        } => Some(-eval_const_i64(expr, emitter)?),
        _ => None,
    }
}

fn collect_wasm_locals(b: &Block, locals: &mut HashMap<String, u32>, extra: &mut u32) {
    for stmt in &b.stmts {
        match &stmt.kind {
            StmtKind::Let { pat, init, .. } | StmtKind::Var { pat, init, .. } => {
                if let PatternKind::Ident { name, .. } = &pat.kind {
                    if !locals.contains_key(&name.name) {
                        let idx = locals.len() as u32;
                        locals.insert(name.name.clone(), idx);
                        *extra += 1;
                    }
                }
                collect_expr_locals(init, locals, extra);
            }
            StmtKind::Expr(e) => collect_expr_locals(e, locals, extra),
            _ => {}
        }
    }
    if let Some(tail) = &b.tail {
        collect_expr_locals(tail, locals, extra);
    }
}

fn collect_expr_locals(e: &Expr, locals: &mut HashMap<String, u32>, extra: &mut u32) {
    match &e.kind {
        ExprKind::Block(b) | ExprKind::While { body: b, .. } | ExprKind::Loop { body: b } => {
            collect_wasm_locals(b, locals, extra);
        }
        ExprKind::For { pat, body, .. } => {
            if let PatternKind::Ident { name, .. } = &pat.kind {
                if !locals.contains_key(&name.name) {
                    let idx = locals.len() as u32;
                    locals.insert(name.name.clone(), idx);
                    *extra += 1;
                }
            }
            let bkey = format!("__wasm_bound_{}", e.span.start);
            if !locals.contains_key(&bkey) {
                let idx = locals.len() as u32;
                locals.insert(bkey, idx);
                *extra += 1;
            }
            collect_wasm_locals(body, locals, extra);
        }
        ExprKind::If {
            then_block,
            else_branch,
            ..
        } => {
            collect_wasm_locals(then_block, locals, extra);
            if let Some(eb) = else_branch {
                collect_expr_locals(eb, locals, extra);
            }
        }
        ExprKind::Match { arms, .. } => {
            for a in arms {
                if let PatternKind::Ident { name, .. } = &a.pat.kind {
                    if !locals.contains_key(&name.name) {
                        let idx = locals.len() as u32;
                        locals.insert(name.name.clone(), idx);
                        *extra += 1;
                    }
                }
                collect_expr_locals(&a.body, locals, extra);
            }
        }
        _ => {}
    }
}

fn write_section(wasm: &mut Vec<u8>, id: u8, payload: &[u8]) {
    wasm.push(id);
    write_uleb(wasm, payload.len() as u32);
    wasm.extend_from_slice(payload);
}

fn write_name(out: &mut Vec<u8>, s: &str) {
    write_uleb(out, s.len() as u32);
    out.extend_from_slice(s.as_bytes());
}

fn write_uleb(out: &mut Vec<u8>, mut val: u32) {
    loop {
        let mut byte = (val & 0x7F) as u8;
        val >>= 7;
        if val != 0 {
            byte |= 0x80;
        }
        out.push(byte);
        if val == 0 {
            break;
        }
    }
}

fn write_sleb(out: &mut Vec<u8>, mut val: i64) {
    loop {
        let byte = (val & 0x7F) as u8;
        val >>= 7;
        let done = (val == 0 && (byte & 0x40) == 0) || (val == -1 && (byte & 0x40) != 0);
        if done {
            out.push(byte);
            break;
        } else {
            out.push(byte | 0x80);
        }
    }
}
