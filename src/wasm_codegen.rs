//! Direct Pure-Rust WebAssembly 1.0 Binary Emitter (`--target wasm32`).
//!
//! Zero external `wasm-ld` needed! Emits ultra-compact standalone `.wasm` modules
//! directly executable in Node, Bun, browsers, Wasmtime, or Grace's `ffi(sandbox: wasm)`.

use crate::ast::*;
use std::collections::HashMap;

const WASM_MAGIC: [u8; 4] = [0x00, b'a', b's', b'm'];
const WASM_VERSION: [u8; 4] = [0x01, 0x00, 0x00, 0x00];

const VALTYPE_I64: u8 = 0x7E;

pub struct WasmEmitter {
    fn_indices: HashMap<String, u32>,
    fn_sigs: Vec<(usize, bool)>, // (param_count, has_return)
}

impl WasmEmitter {
    pub fn new() -> Self {
        Self {
            fn_indices: HashMap::new(),
            fn_sigs: Vec::new(),
        }
    }

    /// Emits a complete, valid `.wasm` binary exporting every `pub fn` (and `main`).
    pub fn emit(&mut self, file: &SourceFile) -> Result<Vec<u8>, String> {
        let mut fns: Vec<&FnDecl> = Vec::new();
        let mut exports: Vec<(String, u32)> = Vec::new();

        for item in &file.items {
            if let ItemKind::Fn(f) = &item.kind {
                if f.body.is_some() {
                    let idx = fns.len() as u32;
                    self.fn_indices.insert(f.name.name.clone(), idx);
                    self.fn_sigs.push((f.params.len(), true));
                    if item.vis == Visibility::Pub || f.name.name == "main" {
                        exports.push((f.name.name.clone(), idx));
                    }
                    fns.push(f);
                }
            }
        }

        let mut wasm = Vec::new();
        wasm.extend_from_slice(&WASM_MAGIC);
        wasm.extend_from_slice(&WASM_VERSION);

        // Section 1: Type section
        let mut type_sec = Vec::new();
        write_uleb(&mut type_sec, fns.len() as u32);
        for &(pcount, _) in &self.fn_sigs {
            type_sec.push(0x60); // func
            write_uleb(&mut type_sec, pcount as u32);
            for _ in 0..pcount {
                type_sec.push(VALTYPE_I64);
            }
            write_uleb(&mut type_sec, 1);
            type_sec.push(VALTYPE_I64);
        }
        write_section(&mut wasm, 1, &type_sec);

        // Section 3: Function section
        let mut func_sec = Vec::new();
        write_uleb(&mut func_sec, fns.len() as u32);
        for idx in 0..fns.len() {
            write_uleb(&mut func_sec, idx as u32);
        }
        write_section(&mut wasm, 3, &func_sec);

        // Section 5: Memory section (1 page = 64 KiB)
        let mut mem_sec = Vec::new();
        write_uleb(&mut mem_sec, 1);
        mem_sec.push(0x00); // min only
        write_uleb(&mut mem_sec, 1);
        write_section(&mut wasm, 5, &mem_sec);

        // Section 7: Export section
        let mut exp_sec = Vec::new();
        write_uleb(&mut exp_sec, (exports.len() + 1) as u32);
        // Export memory
        write_name(&mut exp_sec, "memory");
        exp_sec.push(0x02);
        write_uleb(&mut exp_sec, 0);
        for (name, idx) in &exports {
            write_name(&mut exp_sec, name);
            exp_sec.push(0x00); // func export
            write_uleb(&mut exp_sec, *idx);
        }
        write_section(&mut wasm, 7, &exp_sec);

        // Section 10: Code section
        let mut code_sec = Vec::new();
        write_uleb(&mut code_sec, fns.len() as u32);
        for f in &fns {
            let body_bytes = self.emit_fn_body(f)?;
            write_uleb(&mut code_sec, body_bytes.len() as u32);
            code_sec.extend_from_slice(&body_bytes);
        }
        write_section(&mut wasm, 10, &code_sec);

        Ok(wasm)
    }

    fn emit_fn_body(&self, f: &FnDecl) -> Result<Vec<u8>, String> {
        let mut locals: HashMap<String, u32> = HashMap::new();
        for (i, p) in f.params.iter().enumerate() {
            locals.insert(p.name.name.clone(), i as u32);
        }
        let mut extra_locals = 0u32;
        if let Some(FnBody::Block(b)) = &f.body {
            collect_wasm_locals(b, &mut locals, &mut extra_locals);
        }

        let mut instrs = Vec::new();
        match &f.body {
            Some(FnBody::Block(b)) => self.emit_block(b, &locals, &mut instrs, true)?,
            Some(FnBody::Expr(e)) => self.emit_expr(e, &locals, &mut instrs)?,
            None => {
                instrs.push(0x42); // i64.const 0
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
        &self,
        b: &Block,
        locals: &HashMap<String, u32>,
        out: &mut Vec<u8>,
        want_value: bool,
    ) -> Result<(), String> {
        for stmt in &b.stmts {
            match &stmt.kind {
                StmtKind::Let { pat, init, .. } | StmtKind::Var { pat, init, .. } => {
                    self.emit_expr(init, locals, out)?;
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
                    self.emit_expr(cond, locals, out)?;
                    out.push(0x50); // i64.eqz
                    out.push(0x04); // if void
                    out.push(0x40);
                    out.push(0x00); // unreachable (trap!)
                    out.push(0x0B); // end
                }
                StmtKind::Expr(e) => {
                    self.emit_expr(e, locals, out)?;
                    out.push(0x1A); // drop
                }
                _ => {}
            }
        }
        if let Some(tail) = &b.tail {
            self.emit_expr(tail, locals, out)?;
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
        &self,
        expr: &Expr,
        locals: &HashMap<String, u32>,
        out: &mut Vec<u8>,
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
            ExprKind::Unit => {
                out.push(0x42);
                write_sleb(out, 0);
            }
            ExprKind::Path { path, .. } => {
                let name = path.display();
                let idx = locals
                    .get(&name)
                    .copied()
                    .ok_or_else(|| format!("wasm: unbound local `{name}`"))?;
                out.push(0x20); // local.get
                write_uleb(out, idx);
            }
            ExprKind::Unary { op, expr: inner } => match op {
                UnaryOp::Neg => {
                    out.push(0x42);
                    write_sleb(out, 0);
                    self.emit_expr(inner, locals, out)?;
                    out.push(0x7D); // i64.sub
                }
                UnaryOp::Not => {
                    self.emit_expr(inner, locals, out)?;
                    out.push(0x50); // i64.eqz -> i32
                    out.push(0xAD); // i64.extend_i32_u
                }
                UnaryOp::BitNot => {
                    self.emit_expr(inner, locals, out)?;
                    out.push(0x42);
                    write_sleb(out, -1);
                    out.push(0x85); // i64.xor
                }
                _ => self.emit_expr(inner, locals, out)?,
            },
            ExprKind::Binary { op, lhs, rhs } => {
                self.emit_expr(lhs, locals, out)?;
                self.emit_expr(rhs, locals, out)?;
                match op {
                    BinaryOp::Add => out.push(0x7C),    // i64.add
                    BinaryOp::Sub => out.push(0x7D),    // i64.sub
                    BinaryOp::Mul => out.push(0x7E),    // i64.mul
                    BinaryOp::Div => out.push(0x7F),    // i64.div_s
                    BinaryOp::Rem => out.push(0x81),    // i64.rem_s
                    BinaryOp::BitAnd => out.push(0x83), // i64.and
                    BinaryOp::BitOr => out.push(0x84),  // i64.or
                    BinaryOp::BitXor => out.push(0x85), // i64.xor
                    BinaryOp::Shl => out.push(0x86),    // i64.shl
                    BinaryOp::Shr => out.push(0x87),    // i64.shr_s
                    BinaryOp::Eq => {
                        out.push(0x51); // i64.eq -> i32
                        out.push(0xAD); // i64.extend_i32_u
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
                    BinaryOp::And => out.push(0x83),
                    BinaryOp::Or => out.push(0x84),
                    BinaryOp::Coalesce => out.push(0x1A), // drop rhs
                }
            }
            ExprKind::Assign { op, target, value } => {
                if let ExprKind::Path { path, .. } = &target.kind {
                    let idx = *locals
                        .get(&path.display())
                        .ok_or_else(|| format!("wasm: unbound target `{}`", path.display()))?;
                    if *op == AssignOp::Assign {
                        self.emit_expr(value, locals, out)?;
                    } else {
                        out.push(0x20); // local.get
                        write_uleb(out, idx);
                        self.emit_expr(value, locals, out)?;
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
                    out.push(0x21); // local.set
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
                self.emit_expr(cond, locals, out)?;
                out.push(0x42);
                write_sleb(out, 0);
                out.push(0x52); // i64.ne -> i32
                out.push(0x04); // if i64
                out.push(VALTYPE_I64);
                self.emit_block(then_block, locals, out, true)?;
                out.push(0x05); // else
                if let Some(eb) = else_branch {
                    self.emit_expr(eb, locals, out)?;
                } else {
                    out.push(0x42);
                    write_sleb(out, 0);
                }
                out.push(0x0B); // end
            }
            ExprKind::While { cond, body } => {
                // block $exit { loop $head { br_if $exit (!cond); body; br $head } }
                out.push(0x02); // block void
                out.push(0x40);
                out.push(0x03); // loop void
                out.push(0x40);
                self.emit_expr(cond, locals, out)?;
                out.push(0x50); // i64.eqz -> i32
                out.push(0x0D); // br_if 1 (exit block)
                write_uleb(out, 1);
                self.emit_block(body, locals, out, false)?;
                out.push(0x0C); // br 0 (loop head)
                write_uleb(out, 0);
                out.push(0x0B); // end loop
                out.push(0x0B); // end block
                out.push(0x42); // push unit 0
                write_sleb(out, 0);
            }
            ExprKind::Call { callee, args, .. } => {
                for a in args {
                    self.emit_expr(&a.value, locals, out)?;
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
                        self.emit_expr(&a.value, locals, out)?;
                    }
                    if let ExprKind::Path { path, .. } = &callee.kind {
                        let idx = *self
                            .fn_indices
                            .get(&path.display())
                            .ok_or_else(|| format!("wasm: unknown become target `{}`", path.display()))?;
                        out.push(0x10); // call (MVP compatible; return_call is 0x12)
                        write_uleb(out, idx);
                        out.push(0x0F); // return
                    }
                }
            }
            ExprKind::Return(v) => {
                if let Some(e) = v {
                    self.emit_expr(e, locals, out)?;
                } else {
                    out.push(0x42);
                    write_sleb(out, 0);
                }
                out.push(0x0F); // return
            }
            ExprKind::Block(b) => self.emit_block(b, locals, out, true)?,
            _ => {
                out.push(0x42);
                write_sleb(out, 0);
            }
        }
        Ok(())
    }
}

fn collect_wasm_locals(b: &Block, locals: &mut HashMap<String, u32>, extra: &mut u32) {
    for stmt in &b.stmts {
        match &stmt.kind {
            StmtKind::Let { pat, .. } | StmtKind::Var { pat, .. } => {
                if let PatternKind::Ident { name, .. } = &pat.kind {
                    if !locals.contains_key(&name.name) {
                        let idx = locals.len() as u32;
                        locals.insert(name.name.clone(), idx);
                        *extra += 1;
                    }
                }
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
