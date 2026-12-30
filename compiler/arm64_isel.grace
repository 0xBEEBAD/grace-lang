// AArch64 instruction selection from SSA MIR. The allocator keeps argument
// registers free, so calls and returns can be marshalled without spilling a
// permutation of live argument registers. A Grace V256 uses two adjacent Qs.
use std.str
use compiler.mir.*
use compiler.arm64_enc.*
use compiler.arm64_regalloc.*
use compiler.arm64_simd.*

fn align16(n: i64) -> i64 { (n + 15) & -16 }

fn fp_reg(ty: i64) -> bool { ty == MT_F32 || ty == MT_F64 || ty == MT_V128 || ty == MT_V256 }

fn reg_width(ty: i64) -> i64 {
    if ty == MT_F32 { return MW_F32 }
    if ty == MT_F64 { return MW_F64 }
    if ty == MT_V128 { return MW_V128 }
    if ty == MT_V256 { return MW_V256 }
    MW_I64
}

fn slot_size(ty: i64) -> i64 {
    if ty == MT_V256 { return 32 }
    if ty == MT_V128 { return 16 }
    8
}

// Apple packs stack arguments at their natural alignment. Linux and Windows
// round the same scalar arguments to full eight-byte stack slots.
fn arg_width(darwin: bool, ty: i64) -> i64 {
    if darwin {
        if ty == MT_BOOL { return MW_U8 }
        if ty == MT_I8 { return MW_I8 }
        if ty == MT_I16 { return MW_I16 }
        if ty == MT_I32 { return MW_I32 }
    }
    reg_width(ty)
}

fn reg_move(mut a: Arm64Asm, ty: i64, dst: i64, src: i64) {
    if dst == src { return }
    if ty == MT_F32 { a64_rr(mut a, 0x1E204000, dst, src) }
    else if ty == MT_F64 { a64_rr(mut a, 0x1E604000, dst, src) }
    else if ty == MT_V128 || ty == MT_V256 {
        a64_vmov(mut a, dst, src)
        if ty == MT_V256 { a64_vmov(mut a, dst + 1, src + 1) }
    } else { a64_mov(mut a, dst, src) }
}

struct A64Frame {
    local_base: i64,
    save_base: i64,
    size: i64,
    incoming: i64,
    phi_base: i64,
    framed: bool,
    simd_mask: i64,
    long_br: bool,
}

struct A64Args {
    ngp: i64,
    nfp: i64,
    stack: i64,
    darwin: bool,
}

fn arg_start(darwin: bool) -> A64Args {
    A64Args { ngp: 0, nfp: 0, stack: 0, darwin: darwin }
}

// A negative return value encodes a stack argument at offset -1-result.
fn arg_next(mut state: A64Args, ty: i64) -> i64 {
    if fp_reg(ty) {
        let width = if ty == MT_V256 { 2 } else { 1 }
        if state.nfp + width <= 8 {
            let r = state.nfp
            state.nfp += width
            return r
        }
        state.nfp = 8
    } else if state.ngp < 8 {
        let r = state.ngp
        state.ngp += 1
        return r
    }
    let size = if state.darwin { mir_ty_size(ty) } else { slot_size(ty) }
    let alignment = if size > 16 { 16 } else { size }
    let off = (state.stack + alignment - 1) & -alignment
    state.stack = off + size
    -1 - off
}

fn call_arg(m: MirMod, iid: i64, i: i64) -> i64 {
    m.aux_a[m.in_aux_start[iid] + i]
}

fn arg_size(m: MirMod, iid: i64, darwin: bool) -> i64 {
    if m.in_aux_len[iid] <= 4 { return 0 }
    var args = arg_start(darwin)
    var i = 0
    while i < m.in_aux_len[iid] {
        let _ = arg_next(mut args, m.vreg_ty[call_arg(m, iid, i)])
        i += 1
    }
    align16(args.stack)
}

fn is_simd(op: i64) -> bool {
    (op >= MOP_VSPLAT && op <= MOP_VSHL) || (op >= MOP_AESENC && op <= MOP_SHA256MSG2)
}

// The SIMD selector uses v0..v7 for scratch. Only a spilled operand or
// result needs one of v8..v15, whose low halves must survive each call.
fn simd_spill_mask(m: MirMod, ra: Arm64Alloc, v: i64, idx: i64) -> i64 {
    if v < 0 || ra.reg[v] >= 0 || !fp_reg(m.vreg_ty[v]) { return 0 }
    let mask = if m.vreg_ty[v] == MT_V256 { 3 } else { 1 }
    mask << (8 + 2 * idx)
}

// Layout at increasing addresses: outgoing arguments, register saves, locals,
// parallel-copy scratch, previous FP + LR, incoming stack arguments.
fn plan_frame(m: MirMod, cfg: MirCfg, ra: Arm64Alloc, darwin: bool) -> A64Frame {
    var incoming = arg_start(darwin)
    var i = 0
    while i < m.fn_nparams[cfg.fid] {
        let pv = m.fn_param_vregs[m.fn_param_vregs_start[cfg.fid] + i]
        let _ = arg_next(mut incoming, if pv >= 0 { m.vreg_ty[pv] } else { MT_I64 })
        i += 1
    }
    let incoming_size = align16(incoming.stack)
    var outgoing = 0
    var max_phi = 0
    var have_call = false
    var simd_mask = 0
    var count = 0
    i = 0
    while i < cfg.n_rpo {
        var bytes = 0
        var phis = 0
        var iid = m.bb_first[cfg.rpo[i]]
        while iid >= 0 {
            count += 1
            let op = m.in_op[iid]
            if op == MOP_PHI { bytes += slot_size(m.in_ty[iid]); phis += 1 }
            if op == MOP_CALL || op == MOP_CALL_IND || op == MOP_CALL_EXT ||
                op == MOP_TAILCALL || op == MOP_TAILCALL_IND {
                let n = arg_size(m, iid, darwin)
                if (op != MOP_TAILCALL && op != MOP_TAILCALL_IND) || n > incoming_size {
                    if n > outgoing { outgoing = n }
                    have_call = true
                }
            }
            if op == MOP_FIBER_SWAP { have_call = true }
            if is_simd(op) && op != MOP_VLOAD && op != MOP_VSTORE {
                let mask = mir_op_vreg_mask(op)
                simd_mask |= simd_spill_mask(m, ra, m.in_a[iid], 0)
                if (mask & 2) != 0 { simd_mask |= simd_spill_mask(m, ra, m.in_b[iid], 1) }
                if (mask & 4) != 0 { simd_mask |= simd_spill_mask(m, ra, m.in_c[iid], 2) }
                simd_mask |= simd_spill_mask(m, ra, m.in_dst[iid], 3)
            }
            iid = m.in_next[iid]
        }
        if phis > 1 && bytes > max_phi { max_phi = bytes }
        i += 1
    }
    var save_bytes = 0
    var saved = ra.saved_mask | simd_mask
    while saved != 0 {
        save_bytes += 8
        saved &= saved - 1
    }
    let locals = outgoing + align16(save_bytes)
    let phi = locals + align16(ra.frame_size)
    let size = phi + align16(max_phi)
    A64Frame {
        local_base: locals, save_base: outgoing, size: size,
        incoming: incoming_size, phi_base: phi, simd_mask: simd_mask,
        framed: have_call || size != 0 || incoming_size != 0,
        long_br: count > 8192,
    }
}

fn save_bank(mut a: Arm64Asm, store: bool, base: i64, mask: i64, fp: bool) -> i64 {
    var off = base
    var r = if fp { 8 } else { 19 }
    let end = if fp { 15 } else { 27 }
    while r <= end {
        if (mask & (1 << r)) != 0 {
            if off < 512 && (mask & (2 << r)) != 0 {
                var pair = if fp { 0x6D000000 } else { 0xA9000000 }
                if !store { pair |= 0x400000 }
                a64_emit(mut a, pair | (off << 12) | ((r + 1) << 10) | (31 << 5) | r)
                off += 16
                r += 1
            } else {
                a64_mem(mut a, store, if fp { MW_F64 } else { MW_I64 }, r, 31, off)
                off += 8
            }
        }
        r += 1
    }
    off
}

fn save_regs(mut a: Arm64Asm, ra: Arm64Alloc, f: A64Frame, store: bool) {
    var off = f.save_base
    if ra.saved_mask != 0 { off = save_bank(mut a, store, off, ra.saved_mask, false) }
    if f.simd_mask != 0 { let _ = save_bank(mut a, store, off, f.simd_mask, true) }
}

fn enter_frame(mut a: Arm64Asm, ra: Arm64Alloc, f: A64Frame) {
    if !f.framed { return }
    a64_emit(mut a, 0xA9BF7BFD) // stp fp, lr, [sp, #-16]!
    a64_emit(mut a, 0x910003FD) // mov fp, sp
    // Touch each Windows stack guard page in order, including any outgoing
    // argument area. x16 is volatile and incoming x0..x7 are still live.
    if a.windows && f.size >= 4096 {
        let probe = a64_label(mut a)
        a64_mov_imm(mut a, 16, f.size >> 12)
        a64_bind(mut a, probe)
        a64_addr(mut a, 31, 31, -4096)
        a64_mem(mut a, false, MW_I64, 31, 31, 0)
        a64_addr(mut a, 16, 16, -1)
        a64_branch(mut a, 0xB5000010, probe) // cbnz x16, probe
        if (f.size & 4095) != 0 {
            a64_addr(mut a, 31, 31, -(f.size & 4095))
            a64_mem(mut a, false, MW_I64, 31, 31, 0)
        }
    } else { a64_addr(mut a, 31, 31, -f.size) }
    save_regs(mut a, ra, f, true)
}

fn leave_frame(mut a: Arm64Asm, ra: Arm64Alloc, f: A64Frame) {
    if !f.framed { return }
    save_regs(mut a, ra, f, false)
    if f.size != 0 { a64_emit(mut a, 0x910003BF) } // mov sp, fp
    a64_emit(mut a, 0xA8C17BFD)
}

fn int_const(m: MirMod, v: i64) -> bool {
    v >= 0 && m.vreg_def[v] >= 0 && m.in_op[m.vreg_def[v]] == MOP_CONST_I64
}

fn remat(m: MirMod, v: i64) -> bool {
    let id = m.vreg_def[v]
    if id < 0 { return false }
    let op = m.in_op[id]
    (op >= MOP_CONST_I64 && op <= MOP_CONST_FN) || op == MOP_ALLOCA
}

// Load a value into its allocated register, rematerializing constants and
// stack addresses into the requested temporary when necessary.
fn source(mut a: Arm64Asm, m: MirMod, ra: Arm64Alloc, f: A64Frame, v: i64, tmp: i64) -> i64 {
    if v < 0 { return -1 }
    if ra.reg[v] >= 0 { return ra.reg[v] }
    let id = m.vreg_def[v]
    let op = m.in_op[id]
    let imm = m.in_imm[id]
    if op == MOP_CONST_I64 {
        a64_mov_imm(mut a, tmp, imm)
    } else if op == MOP_CONST_F64 {
        a64_mov_imm(mut a, 8, imm)
        a64_rr(mut a, 0x9E670000, tmp, 8)
        if m.vreg_ty[v] == MT_F32 { a64_rr(mut a, 0x1E624000, tmp, tmp) }
    } else if op == MOP_CONST_STR || op == MOP_CONST_GLOBAL || op == MOP_CONST_FN {
        let kind = if op == MOP_CONST_STR { A64_REL_RO } else if op == MOP_CONST_GLOBAL { A64_REL_GLOB } else { A64_REL_FN }
        a64_symbol(mut a, tmp, kind, imm, 0)
    } else if op == MOP_ALLOCA {
        let align = m.in_sub[id]
        var off = f.local_base + ra.offset[v]
        if align > 16 { off += align - 1 }
        a64_addr(mut a, tmp, 31, off)
        if align > 16 {
            var shift = 0
            while (1 << shift) < align && shift < 62 { shift += 1 }
            if (1 << shift) != align { a.error = "invalid AArch64 alloca alignment"; return tmp }
            let mask = 0x92400000 | ((64 - shift) << 16) | ((63 - shift) << 10)
            a64_rr(mut a, mask, tmp, tmp)
        }
    } else {
        a64_mem(mut a, false, reg_width(m.vreg_ty[v]), tmp, 31, f.local_base + ra.offset[v])
    }
    tmp
}

fn into_reg(mut a: Arm64Asm, m: MirMod, ra: Arm64Alloc, f: A64Frame, v: i64, rd: i64) {
    let src = source(mut a, m, ra, f, v, rd)
    reg_move(mut a, m.vreg_ty[v], rd, src)
}

fn destination(ra: Arm64Alloc, v: i64, tmp: i64) -> i64 {
    if v >= 0 && ra.reg[v] >= 0 { return ra.reg[v] }
    tmp
}

fn commit_reg(mut a: Arm64Asm, m: MirMod, ra: Arm64Alloc, f: A64Frame, v: i64, reg: i64) {
    if v < 0 { return }
    let ty = m.vreg_ty[v]
    if ra.reg[v] >= 0 { reg_move(mut a, ty, ra.reg[v], reg) }
    else { a64_mem(mut a, true, reg_width(ty), reg, 31, f.local_base + ra.offset[v]) }
}

fn emit_args(mut a: Arm64Asm, m: MirMod, ra: Arm64Alloc, f: A64Frame, fid: i64) {
    var args = arg_start(a.darwin)
    var i = 0
    while i < m.fn_nparams[fid] {
        let v = m.fn_param_vregs[m.fn_param_vregs_start[fid] + i]
        let ty = if v < 0 { MT_I64 } else { m.vreg_ty[v] }
        let r = arg_next(mut args, ty)
        if v >= 0 && m.vreg_def[v] >= 0 && m.in_dead[m.vreg_def[v]] == 0 {
            if r >= 0 { commit_reg(mut a, m, ra, f, v, r) }
            else {
                let rd = destination(ra, v, if fp_reg(ty) { 0 } else { 8 })
                a64_mem(mut a, false, arg_width(a.darwin, ty), rd, 29, 16 + (-1 - r))
                commit_reg(mut a, m, ra, f, v, rd)
            }
        }
        i += 1
    }
}

fn emit_call(mut a: Arm64Asm, m: MirMod, ra: Arm64Alloc, f: A64Frame, iid: i64) {
    let op = m.in_op[iid]
    let tail = op == MOP_TAILCALL || op == MOP_TAILCALL_IND
    let jump = tail && arg_size(m, iid, a.darwin) <= f.incoming
    let indirect = op == MOP_CALL_IND || op == MOP_TAILCALL_IND
    // Stack arguments first. This leaves x0..x7 and v0..v7 available for
    // assembling spilled pairs without disturbing already assigned arguments.
    let passes = if m.in_aux_len[iid] <= 4 { 1 } else { 2 }
    var pass = passes
    while pass > 0 {
        var args = arg_start(a.darwin)
        var i = 0
        while i < m.in_aux_len[iid] {
            let v = call_arg(m, iid, i)
            let ty = m.vreg_ty[v]
            let r = arg_next(mut args, ty)
            if r < 0 && pass == 2 {
                let src = source(mut a, m, ra, f, v, 0)
                a64_mem(mut a, true, arg_width(a.darwin, ty), src, if jump { 29 } else { 31 }, (if jump { 16 } else { 0 }) - 1 - r)
            } else if r >= 0 && pass == 1 {
                into_reg(mut a, m, ra, f, v, r)
            }
            i += 1
        }
        pass -= 1
    }
    if indirect { into_reg(mut a, m, ra, f, m.in_a[iid], 16) }
    if jump { leave_frame(mut a, ra, f) }
    if indirect { a64_emit(mut a, if jump { 0xD61F0200 } else { 0xD63F0200 }) }
    else { a64_call(mut a, m.in_imm[iid], op == MOP_CALL_EXT, jump) }
    if tail && !jump {
        leave_frame(mut a, ra, f)
        a64_emit(mut a, 0xD65F03C0)
    } else if !tail {
        commit_reg(mut a, m, ra, f, m.in_dst[iid], 0)
    }
}

// A64 condition encoding. FP LT and LE use MI and LS to exclude unordered.
fn condition(cc: i64, fp: bool) -> i64 {
    if cc == CC_EQ { return 0 }
    if cc == CC_NE { return 1 }
    if cc == CC_SLT || (fp && cc == CC_ULT) { return if fp { 4 } else { 11 } }
    if cc == CC_SLE || (fp && cc == CC_ULE) { return if fp { 9 } else { 13 } }
    if cc == CC_SGT || (fp && cc == CC_UGT) { return 12 }
    if cc == CC_SGE || (fp && cc == CC_UGE) { return 10 }
    if cc == CC_ULT { return 3 }
    if cc == CC_ULE { return 9 }
    if cc == CC_UGT { return 8 }
    2
}

fn cset(mut a: Arm64Asm, rd: i64, cond: i64) {
    a64_emit(mut a, 0x9A9F07E0 | ((cond ^ 1) << 12) | rd)
}

fn cmp_values(mut a: Arm64Asm, m: MirMod, ra: Arm64Alloc, f: A64Frame, v0: i64, v1: i64) {
    let x = source(mut a, m, ra, f, v0, 4)
    if int_const(m, v1) {
        let imm = m.in_imm[m.vreg_def[v1]]
        if imm >= 0 && imm < 4096 { a64_rr(mut a, 0xF1000000 | (imm << 10), 31, x); return }
        if imm < 0 && imm > -4096 { a64_rr(mut a, 0xB1000000 | ((-imm) << 10), 31, x); return }
    }
    let y = source(mut a, m, ra, f, v1, 5)
    a64_rrr(mut a, 0xEB000000, 31, x, y)
}

// Returns the N:immr:imms fields of a repeating bitmask immediate or -1.
// The element is a rotation of one nonempty run of ones and a run of zeros.
fn logical_imm(x: i64) -> i64 {
    if x == 0 || x == -1 { return -1 }
    var bits = 64
    while bits > 2 {
        let half = bits >> 1
        let mask = (1 << half) - 1
        if (x & mask) != ((x >> half) & mask) { break }
        bits = half
    }
    var prev = (x >> (bits - 1)) & 1
    var start = -1
    var len = 0
    var i = 0
    while i < bits {
        let cur = (x >> i) & 1
        if cur != 0 {
            if prev == 0 {
                if start >= 0 { return -1 }
                start = i
            }
            len += 1
        }
        prev = cur
        i += 1
    }
    if start < 0 { return -1 }
    let n = if bits == 64 { 1 << 22 } else { 0 }
    let r = (bits - start) & (bits - 1)
    let s = ((-2 * bits) | (len - 1)) & 63
    n | (r << 16) | (s << 10)
}

fn int_imm(mut a: Arm64Asm, op: i64, dst: i64, x: i64, imm: i64) -> bool {
    if op == MOP_ADD || op == MOP_SUB {
        if imm > -16777216 && imm < 16777216 {
            a64_addr(mut a, dst, x, if op == MOP_SUB { -imm } else { imm })
            return true
        }
    } else if op == MOP_AND || op == MOP_OR || op == MOP_XOR {
        let enc = logical_imm(imm)
        if enc < 0 { return false }
        let base = if op == MOP_AND { 0x92000000 } else if op == MOP_OR { 0xB2000000 } else { 0xD2000000 }
        a64_rr(mut a, base | enc, dst, x)
        return true
    } else if op == MOP_SHL || op == MOP_ASHR || op == MOP_LSHR || op == MOP_ROTR || op == MOP_ROTL {
        let k = imm & 63
        if k == 0 { a64_mov(mut a, dst, x) }
        else if op == MOP_SHL { a64_rr(mut a, 0xD3400000 | ((64 - k) << 16) | ((63 - k) << 10), dst, x) }
        else if op == MOP_LSHR { a64_rr(mut a, 0xD340FC00 | (k << 16), dst, x) }
        else if op == MOP_ASHR { a64_rr(mut a, 0x9340FC00 | (k << 16), dst, x) }
        else {
            let amount = if op == MOP_ROTL { 64 - k } else { k }
            a64_rrr(mut a, 0x93C00000 | (amount << 10), dst, x, x)
        }
        return true
    }
    false
}

fn emit_int(mut a: Arm64Asm, m: MirMod, ra: Arm64Alloc, f: A64Frame, iid: i64) {
    let op = m.in_op[iid]
    let dst = m.in_dst[iid]
    let d = destination(ra, dst, 7)
    var v0 = m.in_a[iid]
    var v1 = m.in_b[iid]
    if op == MOP_ICMP {
        cmp_values(mut a, m, ra, f, v0, v1)
        cset(mut a, d, condition(m.in_sub[iid], false))
        commit_reg(mut a, m, ra, f, dst, d)
        return
    }
    if int_const(m, v0) && (op == MOP_ADD || op == MOP_AND || op == MOP_OR || op == MOP_XOR) {
        let t = v0
        v0 = v1
        v1 = t
    }
    let x = source(mut a, m, ra, f, v0, 4)
    if int_const(m, v1) && int_imm(mut a, op, d, x, m.in_imm[m.vreg_def[v1]]) {
        commit_reg(mut a, m, ra, f, dst, d)
        return
    }
    let y = source(mut a, m, ra, f, v1, 5)
    if op == MOP_ADD { a64_rrr(mut a, 0x8B000000, d, x, y) }
    else if op == MOP_SUB { a64_rrr(mut a, 0xCB000000, d, x, y) }
    else if op == MOP_MUL { a64_rrr(mut a, 0x9B007C00, d, x, y) }
    else if op == MOP_MULHI_U { a64_rrr(mut a, 0x9BC07C00, d, x, y) }
    else if op == MOP_SDIV || op == MOP_UDIV || op == MOP_SREM || op == MOP_UREM {
        let div = if op == MOP_SDIV || op == MOP_SREM { 0x9AC00C00 } else { 0x9AC00800 }
        if op == MOP_SREM || op == MOP_UREM {
            a64_rrr(mut a, div, 8, x, y)
            a64_rrr(mut a, 0x9B008000 | (x << 10), d, 8, y)
        } else { a64_rrr(mut a, div, d, x, y) }
    } else if op == MOP_AND { a64_rrr(mut a, 0x8A000000, d, x, y) }
    else if op == MOP_OR { a64_rrr(mut a, 0xAA000000, d, x, y) }
    else if op == MOP_XOR { a64_rrr(mut a, 0xCA000000, d, x, y) }
    else if op == MOP_SHL { a64_rrr(mut a, 0x9AC02000, d, x, y) }
    else if op == MOP_LSHR { a64_rrr(mut a, 0x9AC02400, d, x, y) }
    else if op == MOP_ASHR { a64_rrr(mut a, 0x9AC02800, d, x, y) }
    else if op == MOP_ROTR { a64_rrr(mut a, 0x9AC02C00, d, x, y) }
    else if op == MOP_ROTL {
        a64_rrr(mut a, 0xCB000000, 8, 31, y)
        a64_rrr(mut a, 0x9AC02C00, d, x, 8)
    } else if op == MOP_NEG { a64_rrr(mut a, 0xCB000000, d, 31, x) }
    else if op == MOP_NOT { a64_rrr(mut a, 0xAA200000, d, 31, x) }
    else if op == MOP_CLZ { a64_rr(mut a, 0xDAC01000, d, x) }
    else if op == MOP_CTZ {
        a64_rr(mut a, 0xDAC00000, d, x)
        a64_rr(mut a, 0xDAC01000, d, d)
    } else if op == MOP_POPCNT {
        a64_rr(mut a, 0x9E670000, 0, x)
        a64_emit(mut a, 0x0E205800)
        a64_emit(mut a, 0x0E31B800)
        a64_emit(mut a, 0x0E013C00 | d)
    } else if op == MOP_BSWAP {
        if m.in_sub[iid] == 2 || m.in_ty[iid] == MT_I16 {
            a64_rr(mut a, 0x5AC00400, d, x)
            a64_rr(mut a, 0x53003C00, d, d)
        } else if m.in_sub[iid] == 4 || m.in_ty[iid] == MT_I32 { a64_rr(mut a, 0x5AC00800, d, x) }
        else { a64_rr(mut a, 0xDAC00C00, d, x) }
    } else if op == MOP_SADD_OVF || op == MOP_SSUB_OVF {
        a64_rrr(mut a, if op == MOP_SADD_OVF { 0xAB000000 } else { 0xEB000000 }, 31, x, y)
        cset(mut a, d, 6)
    } else if op == MOP_SMUL_OVF {
        a64_rrr(mut a, 0x9B007C00, 8, x, y)
        a64_rrr(mut a, 0x9B407C00, 16, x, y)
        a64_rrr(mut a, 0xEB80FC00, 31, 16, 8)
        cset(mut a, d, 1)
    } else if op == MOP_SADD_SAT || op == MOP_SSUB_SAT {
        // Overflow clamps to MAX xor the sign mask of the first operand.
        a64_mov_imm(mut a, 8, 0x7FFFFFFFFFFFFFFF)
        a64_rrr(mut a, 0xCA80FC00, 8, 8, x)
        a64_rrr(mut a, if op == MOP_SADD_SAT { 0xAB000000 } else { 0xEB000000 }, d, x, y)
        a64_rrr(mut a, 0x9A806000, d, 8, d)
    } else { a.error = "unsupported AArch64 integer opcode"; return }
    commit_reg(mut a, m, ra, f, dst, d)
}

fn emit_float(mut a: Arm64Asm, m: MirMod, ra: Arm64Alloc, f: A64Frame, iid: i64) {
    let op = m.in_op[iid]
    let dst = m.in_dst[iid]
    let d = destination(ra, dst, 7)
    let x = source(mut a, m, ra, f, m.in_a[iid], 4)
    let y = source(mut a, m, ra, f, m.in_b[iid], 5)
    let precision = if m.vreg_ty[m.in_a[iid]] == MT_F32 { 0 } else { 1 << 22 }
    if op == MOP_FADD { a64_rrr(mut a, 0x1E202800 | precision, d, x, y) }
    else if op == MOP_FSUB { a64_rrr(mut a, 0x1E203800 | precision, d, x, y) }
    else if op == MOP_FMUL { a64_rrr(mut a, 0x1E200800 | precision, d, x, y) }
    else if op == MOP_FDIV { a64_rrr(mut a, 0x1E201800 | precision, d, x, y) }
    else if op == MOP_FNEG { a64_rr(mut a, 0x1E214000 | precision, d, x) }
    else if op == MOP_FSQRT { a64_rr(mut a, 0x1E21C000 | precision, d, x) }
    else if op == MOP_FABS { a64_rr(mut a, 0x1E20C000 | precision, d, x) }
    else if op == MOP_FMIN || op == MOP_FMAX {
        a64_rrr(mut a, 0x1E202000 | precision, 0, x, y)
        let cond = if op == MOP_FMIN { 4 } else { 12 }
        a64_rrr(mut a, 0x1E200C00 | precision | (cond << 12), d, x, y)
    } else if op == MOP_FFMA {
        let z = source(mut a, m, ra, f, m.in_c[iid], 6)
        a64_rrr(mut a, 0x1F000000 | precision | (z << 10), d, x, y)
    } else if op == MOP_FFLOOR { a64_rr(mut a, 0x1E254000 | precision, d, x) }
    else if op == MOP_FCEIL { a64_rr(mut a, 0x1E24C000 | precision, d, x) }
    else if op == MOP_FROUND { a64_rr(mut a, 0x1E264000 | precision, d, x) }
    else if op == MOP_FTRUNC { a64_rr(mut a, 0x1E25C000 | precision, d, x) }
    else if op == MOP_FCMP {
        a64_rrr(mut a, 0x1E202000 | precision, 0, x, y)
        cset(mut a, d, condition(m.in_sub[iid], true))
    } else if op == MOP_I64_TO_F64 { a64_rr(mut a, if m.in_ty[iid] == MT_F32 { 0x9E220000 } else { 0x9E620000 }, d, x) }
    else if op == MOP_F64_TO_I64 { a64_rr(mut a, 0x9E380000 | precision, d, x) }
    else if op == MOP_F64_TO_F32 { a64_rr(mut a, 0x1E624000, d, x) }
    else if op == MOP_F32_TO_F64 { a64_rr(mut a, 0x1E22C000, d, x) }
    else if op == MOP_F64_TO_BITS { a64_rr(mut a, 0x9E660000, d, x) }
    else if op == MOP_BITS_TO_F64 { a64_rr(mut a, 0x9E670000, d, x) }
    else if op == MOP_F32_TO_BITS { a64_rr(mut a, 0x1E260000, d, x) }
    else if op == MOP_BITS_TO_F32 { a64_rr(mut a, 0x1E270000, d, x) }
    else if op == MOP_F16_TO_F32 {
        a64_rr(mut a, 0x1E270000, d, x)
        a64_rr(mut a, 0x1EE24000, d, d)
    } else if op == MOP_F32_TO_F16 {
        a64_rr(mut a, 0x1E23C000, 0, x)
        a64_rr(mut a, 0x1E260000, d, 0)
        a64_rr(mut a, 0x53003C00, d, d)
    } else { a.error = "unsupported AArch64 floating-point opcode"; return }
    commit_reg(mut a, m, ra, f, dst, d)
}

fn mem_loop(mut a: Arm64Asm, reverse: bool, fill: bool, done: i64) {
    let chunk = a64_label(mut a)
    let tail = a64_label(mut a)
    let bytes = a64_label(mut a)
    let step = if fill { 16 } else { 32 }
    if reverse {
        a64_rrr(mut a, 0x8B000000, 0, 0, 2)
        a64_rrr(mut a, 0x8B000000, 1, 1, 2)
    }
    a64_rr(mut a, 0xF1000000 | (step << 10), 31, 2)
    a64_branch(mut a, 0x54000003, tail) // b.lo
    a64_bind(mut a, chunk)
    if fill { a64_emit(mut a, 0x3C810400) } // str q0,[x0],16
    else if reverse {
        a64_emit(mut a, 0xADFF0420) // ldp q0,q1,[x1,-32]!
        a64_emit(mut a, 0xADBF0400)
    } else {
        a64_emit(mut a, 0xACC10420)
        a64_emit(mut a, 0xAC810400)
    }
    a64_addr(mut a, 2, 2, -step)
    a64_rr(mut a, 0xF1000000 | (step << 10), 31, 2)
    a64_branch(mut a, 0x54000002, chunk)
    a64_bind(mut a, tail)
    a64_branch(mut a, 0xB4000002, done)
    a64_bind(mut a, bytes)
    if fill { a64_emit(mut a, 0x38001401) }
    else if reverse {
        a64_emit(mut a, 0x385FFC23)
        a64_emit(mut a, 0x381FFC03)
    } else {
        a64_emit(mut a, 0x38401423)
        a64_emit(mut a, 0x38001403)
    }
    a64_emit(mut a, 0xF1000442)
    a64_branch(mut a, 0x54000001, bytes)
}

fn memory_bulk(mut a: Arm64Asm, m: MirMod, ra: Arm64Alloc, f: A64Frame, iid: i64) {
    let op = m.in_op[iid]
    let count = m.in_c[iid]
    let fill = op == MOP_MEMSET
    into_reg(mut a, m, ra, f, m.in_a[iid], 0)
    into_reg(mut a, m, ra, f, m.in_b[iid], 1)
    if fill { a64_emit(mut a, 0x4E010C20) } // dup v0.16b,w1
    if int_const(m, count) {
        let n = m.in_imm[m.vreg_def[count]]
        if n == 0 { return }
        if n == 1 || n == 2 || n == 4 || n == 8 {
            let w = if n == 1 { MW_U8 } else if n == 2 { MW_U16 } else if n == 4 { MW_U32 } else { MW_I64 }
            if fill { a64_rr(mut a, 0x9E660000, 3, 0) }
            else { a64_mem(mut a, false, w, 3, 1, 0) }
            a64_mem(mut a, true, w, 3, 0, 0)
            return
        }
        if n >= 16 && n <= 64 {
            // Read all fragments before any store for overlapping memmove.
            let blocks = (n + 15) >> 4
            var i = 0
            while !fill && i < blocks {
                let off = if i + 1 == blocks { n - 16 } else { i * 16 }
                a64_mem(mut a, false, MW_V128, i, 1, off)
                i += 1
            }
            i = 0
            while i < blocks {
                let off = if i + 1 == blocks { n - 16 } else { i * 16 }
                a64_mem(mut a, true, MW_V128, if fill { 0 } else { i }, 0, off)
                i += 1
            }
            return
        }
    }
    into_reg(mut a, m, ra, f, count, 2)
    let done = a64_label(mut a)
    if op == MOP_MEMMOVE {
        let forward = a64_label(mut a)
        a64_rrr(mut a, 0xEB000000, 31, 0, 1)
        a64_branch(mut a, 0x54000009, forward)
        mem_loop(mut a, true, false, done)
        a64_branch(mut a, 0x14000000, done)
        a64_bind(mut a, forward)
    }
    mem_loop(mut a, false, fill, done)
    a64_bind(mut a, done)
}

fn addr_scale(mut a: Arm64Asm, d: i64, base: i64, idx: i64, scale: i64) {
    if scale == 1 || scale == 2 || scale == 4 || scale == 8 || scale == 16 || scale == 32 {
        var shift = 0
        while (1 << shift) != scale { shift += 1 }
        a64_rrr(mut a, 0x8B000000 | (shift << 10), d, base, idx)
    } else {
        a64_mov_imm(mut a, 8, scale)
        a64_rrr(mut a, 0x9B000000 | (base << 10), d, idx, 8)
    }
}

fn emit_memory(mut a: Arm64Asm, m: MirMod, ra: Arm64Alloc, f: A64Frame, iid: i64) {
    let op = m.in_op[iid]
    if op == MOP_MEMCPY || op == MOP_MEMSET || op == MOP_MEMMOVE {
        memory_bulk(mut a, m, ra, f, iid)
        return
    }
    let dst = m.in_dst[iid]
    let sub = m.in_sub[iid]
    let va = m.in_a[iid]
    let vb = m.in_b[iid]
    let vc = m.in_c[iid]
    let def = m.vreg_def[va]
    let indexed = op == MOP_LOAD_IDX || op == MOP_STORE_IDX || (op == MOP_LEA && vb >= 0)
    let store = op == MOP_STORE || op == MOP_STORE_IDX || op == MOP_VSTORE
    var w = if op == MOP_STORE_IDX { mir_unpack_store_idx_mw(sub) } else { sub }
    if op == MOP_VLOAD { w = reg_width(m.vreg_ty[dst]) }
    if op == MOP_VSTORE { w = reg_width(m.vreg_ty[vb]) }
    var base = 31
    var disp = m.in_imm[iid]
    var index = -1
    var scaled = false
    if !indexed && op != MOP_PREFETCH && m.in_op[def] == MOP_ALLOCA && m.in_sub[def] <= 16 {
        disp += f.local_base + ra.offset[va]
    } else { base = source(mut a, m, ra, f, va, 4) }
    if indexed {
        let idx = source(mut a, m, ra, f, vb, 5)
        let scale = if op == MOP_STORE_IDX { mir_unpack_store_idx_scale(sub) } else { vc }
        if op != MOP_LEA && disp == 0 && w != MW_V256 && (scale == 1 || scale == mir_mw_bytes(w)) {
            index = idx
            scaled = scale != 1
        } else {
            let addr = if op == MOP_LEA { destination(ra, dst, 7) } else { 16 }
            addr_scale(mut a, addr, base, idx, scale)
            base = addr
        }
    }
    if op == MOP_LEA {
        let d = destination(ra, dst, 7)
        a64_addr(mut a, d, base, disp)
        commit_reg(mut a, m, ra, f, dst, d)
        return
    }
    if op == MOP_PREFETCH {
        a64_rr(mut a, 0xF9800000, if sub == 0 { 0 } else { 16 }, base)
        return
    }
    var rt = destination(ra, dst, 6)
    if store {
        let v = if op == MOP_STORE_IDX { vc } else { vb }
        if int_const(m, v) && m.in_imm[m.vreg_def[v]] == 0 { rt = 31 }
        else { rt = source(mut a, m, ra, f, v, 6) }
    }
    if index >= 0 { a64_mem_index(mut a, store, w, rt, base, index, scaled) }
    else { a64_mem(mut a, store, w, rt, base, disp) }
    if !store { commit_reg(mut a, m, ra, f, dst, rt) }
}

// Acquire/release exclusive loops run on baseline ARMv8. No dependency on
// ARMv8.1 LSE or helper calls. CAS returns a boolean or the previous value.
fn emit_atomic(mut a: Arm64Asm, m: MirMod, ra: Arm64Alloc, f: A64Frame, iid: i64) {
    let op = m.in_op[iid]
    if op == MOP_FENCE { a64_emit(mut a, 0xD5033BBF); return }
    if op == MOP_PAUSE { a64_emit(mut a, 0xD503203F); return }
    let dst = m.in_dst[iid]
    let d = destination(ra, dst, 7)
    let ptr = source(mut a, m, ra, f, m.in_a[iid], 4)
    let b = source(mut a, m, ra, f, m.in_b[iid], 5)
    if op == MOP_ATOMIC_STORE {
        a64_rr(mut a, 0xC89FFC00, b, ptr)
        return
    }
    if op == MOP_ATOMIC_LOAD { a64_rr(mut a, 0xC8DFFC00, d, ptr) }
    else {
        let c = source(mut a, m, ra, f, m.in_c[iid], 6)
        let again = a64_label(mut a)
        let fail = a64_label(mut a)
        let done = a64_label(mut a)
        a64_bind(mut a, again)
        a64_rr(mut a, 0xC85FFC00, d, ptr)
        var newval = 1
        if op == MOP_ATOMIC_CAS {
            a64_rrr(mut a, 0xEB000000, 31, d, b)
            a64_branch(mut a, 0x54000001, fail)
            newval = c
        } else if op == MOP_ATOMIC_XCHG { newval = b }
        else if op == MOP_ATOMIC_XADD { a64_rrr(mut a, 0x8B000000, 1, d, b) }
        else if op == MOP_ATOMIC_AND { a64_rrr(mut a, 0x8A000000, 1, d, b) }
        else if op == MOP_ATOMIC_OR { a64_rrr(mut a, 0xAA000000, 1, d, b) }
        else if op == MOP_ATOMIC_XOR { a64_rrr(mut a, 0xCA000000, 1, d, b) }
        a64_rr(mut a, 0xC803FC00, newval, ptr)
        a64_branch(mut a, 0x35000003, again)
        if op == MOP_ATOMIC_CAS {
            if m.in_ty[iid] == MT_BOOL { a64_mov_imm(mut a, d, 1) }
            a64_branch(mut a, 0x14000000, done)
            a64_bind(mut a, fail)
            a64_emit(mut a, 0xD5033F5F) // clrex
            if m.in_ty[iid] == MT_BOOL { a64_mov_imm(mut a, d, 0) }
            a64_bind(mut a, done)
        }
    }
    commit_reg(mut a, m, ra, f, dst, d)
}

fn emit_syscall(mut a: Arm64Asm, m: MirMod, ra: Arm64Alloc, f: A64Frame, iid: i64) {
    let n = m.in_aux_len[iid]
    let clone = m.in_sub[iid] == 1
    if n > 8 || (clone && (a.darwin || n != 6)) { a.error = "unsupported AArch64 syscall ABI"; return }
    var i = 0
    while i < n {
        into_reg(mut a, m, ra, f, call_arg(m, iid, i), i)
        i += 1
    }
    let nr = if a.darwin { 16 } else { 8 }
    if clone {
        // The portable intrinsic passes flags, sp, ptid, ctid, entry, arg.
        // Linux AArch64 clone wants flags, sp, ptid, tls, ctid. A child
        // cannot reference any of the parent's spills after switching SP.
        a64_emit(mut a, 0xA9BF1424) // stp x4,x5,[x1,#-16]!
        a64_mov(mut a, 4, 3)
        a64_mov(mut a, 3, 31)
        a64_mov_imm(mut a, nr, 220)
        a64_emit(mut a, 0xD4000001)
        let parent = a64_label(mut a)
        a64_branch(mut a, 0xB5000000, parent)
        a64_emit(mut a, 0xA8C103F0) // ldp x16,x0,[sp],16
        a64_mov(mut a, 29, 31)
        a64_emit(mut a, 0xD63F0200)
        a64_mov(mut a, 0, 31)
        a64_mov_imm(mut a, 8, 93) // SYS_exit
        a64_emit(mut a, 0xD4000001)
        a64_emit(mut a, 0xD4200000)
        a64_bind(mut a, parent)
    } else {
        if m.in_a[iid] >= 0 { into_reg(mut a, m, ra, f, m.in_a[iid], nr) }
        else { a64_mov_imm(mut a, nr, m.in_imm[iid]) }
        a64_emit(mut a, if a.darwin { 0xD4001001 } else { 0xD4000001 })
        if a.darwin { a64_emit(mut a, 0xDA803400) } // cneg x0,x0,cs
    }
    commit_reg(mut a, m, ra, f, m.in_dst[iid], 0)
}

fn fiber_regs(mut a: Arm64Asm, store: bool) {
    var i = 0
    while i < 10 {
        let reg = if i < 6 { 19 + 2 * i } else { 8 + 2 * (i - 6) }
        var op = if i < 6 { 0xA9000000 } else { 0x6D000000 }
        if !store { op |= 0x400000 }
        a64_emit(mut a, op | (i << 16) | ((reg + 1) << 10) | (31 << 5) | reg)
        i += 1
    }
}

fn emit_fiber(mut a: Arm64Asm, m: MirMod, ra: Arm64Alloc, f: A64Frame, iid: i64) {
    into_reg(mut a, m, ra, f, m.in_a[iid], 0)
    into_reg(mut a, m, ra, f, m.in_b[iid], 1)
    let swap = a64_label(mut a)
    let resume = a64_label(mut a)
    a64_branch(mut a, 0x94000000, swap)
    a64_branch(mut a, 0x14000000, resume)
    a64_bind(mut a, swap)
    a64_addr(mut a, 31, 31, -160)
    fiber_regs(mut a, true)
    a64_addr(mut a, 2, 31, 0)
    a64_mem(mut a, true, MW_I64, 2, 0, 0)
    a64_addr(mut a, 31, 1, 0)
    fiber_regs(mut a, false)
    a64_addr(mut a, 31, 31, 160)
    a64_emit(mut a, 0xD65F03C0)
    a64_bind(mut a, resume)
}

fn location_overlap(m: MirMod, ra: Arm64Alloc, dst: i64, src: i64) -> bool {
    if remat(m, src) { return false }
    let d = ra.reg[dst]
    let s = ra.reg[src]
    let dt = m.vreg_ty[dst]
    let st = m.vreg_ty[src]
    if d >= 0 || s >= 0 {
        if d < 0 || s < 0 || fp_reg(dt) != fp_reg(st) { return false }
        return d == s || (dt == MT_V256 && d + 1 == s) || (st == MT_V256 && s + 1 == d)
    }
    let a = ra.offset[dst]
    let b = ra.offset[src]
    a < b + slot_size(st) && b < a + slot_size(dt)
}

fn phi_input(m: MirMod, iid: i64, bb: i64) -> i64 {
    var j = m.in_aux_start[iid]
    let end = j + m.in_aux_len[iid]
    while j < end {
        if m.aux_a[j] == bb { return m.aux_b[j] }
        j += 1
    }
    -1
}

fn has_phis(m: MirMod, target: i64) -> bool {
    let id = m.bb_first[target]
    id >= 0 && m.in_op[id] == MOP_PHI
}

// Emit acyclic edge copies in dependency order. If the remaining graph has a
// cycle, stage the remaining sources before overwriting any destinations.
// This also handles partial overlaps between paired and single Q registers.
fn edge_copies(mut a: Arm64Asm, m: MirMod, ra: Arm64Alloc, f: A64Frame, bb: i64, target: i64) {
    if !has_phis(m, target) { return }
    var srcs = Vec[i64].with_capacity(8)
    var dsts = Vec[i64].with_capacity(8)
    var iid = m.bb_first[target]
    while iid >= 0 && m.in_op[iid] == MOP_PHI {
        let src = phi_input(m, iid, bb)
        let dst = m.in_dst[iid]
        if src < 0 { a.error = "missing incoming value on AArch64 phi edge"; return }
        if src != dst && (ra.reg[src] < 0 || ra.reg[src] != ra.reg[dst]) {
            srcs.push(src)
            dsts.push(dst)
        }
        iid = m.in_next[iid]
    }
    var remaining = srcs.len()
    while remaining > 0 {
        let mark = remaining
        var i = 0
        while i < srcs.len() {
            if srcs[i] >= 0 {
                var blocked = false
                var j = 0
                while j < srcs.len() {
                    if i != j && srcs[j] >= 0 && location_overlap(m, ra, dsts[i], srcs[j]) { blocked = true; break }
                    j += 1
                }
                if !blocked {
                    let d = destination(ra, dsts[i], 0)
                    let s = source(mut a, m, ra, f, srcs[i], d)
                    commit_reg(mut a, m, ra, f, dsts[i], s)
                    srcs[i] = -1
                    remaining -= 1
                }
            }
            i += 1
        }
        if remaining == mark { break }
    }
    if remaining == 0 { return }
    var pass = 0
    while pass < 2 {
        var off = f.phi_base
        var i = 0
        while i < srcs.len() {
            if srcs[i] >= 0 {
                let ty = m.vreg_ty[dsts[i]]
                if pass == 0 {
                    let s = source(mut a, m, ra, f, srcs[i], 0)
                    a64_mem(mut a, true, reg_width(ty), s, 31, off)
                } else {
                    let d = destination(ra, dsts[i], 0)
                    a64_mem(mut a, false, reg_width(ty), d, 31, off)
                    commit_reg(mut a, m, ra, f, dsts[i], d)
                }
                off += slot_size(ty)
            }
            i += 1
        }
        pass += 1
    }
}

fn branch_at(mut a: Arm64Asm, word: i64, label: i64, long_br: bool) {
    if long_br {
        let invert = if (word & 0xFF000000) == 0x54000000 { 1 } else { 1 << 24 }
        a64_emit(mut a, (word ^ invert) | (2 << 5))
        a64_branch(mut a, 0x14000000, label)
    } else { a64_branch(mut a, word, label) }
}

fn emit_terminator(mut a: Arm64Asm, m: MirMod, ra: Arm64Alloc, f: A64Frame, cfg: MirCfg, iid: i64, next: i64) {
    let op = m.in_op[iid]
    let va = m.in_a[iid]
    let bb = m.in_bb[iid]
    if op == MOP_RET {
        if va >= 0 { into_reg(mut a, m, ra, f, va, 0) }
        leave_frame(mut a, ra, f)
        a64_emit(mut a, 0xD65F03C0)
        return
    }
    if op == MOP_TAILCALL || op == MOP_TAILCALL_IND {
        emit_call(mut a, m, ra, f, iid)
        return
    }
    if op == MOP_TRAP || op == MOP_UNREACHABLE {
        let ro = m.in_imm[iid]
        if !a.windows && op == MOP_TRAP && ro >= 0 && ro < m.ro_lens.len() {
            a64_mov_imm(mut a, 0, 2)
            a64_symbol(mut a, 1, A64_REL_RO, ro, 0)
            a64_mov_imm(mut a, 2, m.ro_lens[ro])
            a64_mov_imm(mut a, if a.darwin { 16 } else { 8 }, if a.darwin { 4 } else { 64 })
            a64_emit(mut a, if a.darwin { 0xD4001001 } else { 0xD4000001 })
        }
        a64_exit(mut a, 101)
        return
    }
    if op == MOP_JMP {
        let target = m.in_imm[iid]
        edge_copies(mut a, m, ra, f, bb, target)
        if target != next { a64_branch(mut a, 0x14000000, cfg.bb_to_rpo.get_or(target, -1)) }
        return
    }
    var t = if op == MOP_BR { m.in_b[iid] } else { mir_unpack_true_bb(m.in_imm[iid]) }
    var b = if op == MOP_BR { m.in_c[iid] } else { mir_unpack_false_bb(m.in_imm[iid]) }
    if t == b {
        edge_copies(mut a, m, ra, f, bb, t)
        if t != next { a64_branch(mut a, 0x14000000, cfg.bb_to_rpo.get_or(t, -1)) }
        return
    }
    // Choose the fallthrough before selecting the condition. Edges with
    // parallel copies branch to a private trampoline, never to the phi block.
    let flip = t == next || (b != next && !has_phis(m, b) && has_phis(m, t))
    if flip { let x = b; b = t; t = x }
    var word = 0
    if op == MOP_BR {
        let r = source(mut a, m, ra, f, va, 4)
        word = (if flip { 0xB4000000 } else { 0xB5000000 }) | r
    } else {
        cmp_values(mut a, m, ra, f, va, m.in_b[iid])
        word = 0x54000000 | (condition(m.in_sub[iid], false) ^ (if flip { 1 } else { 0 }))
    }
    let tl = cfg.bb_to_rpo.get_or(t, -1)
    let bl = cfg.bb_to_rpo.get_or(b, -1)
    if has_phis(m, t) {
        let stub = a64_label(mut a)
        branch_at(mut a, word, stub, f.long_br)
        edge_copies(mut a, m, ra, f, bb, b)
        a64_branch(mut a, 0x14000000, bl)
        a64_bind(mut a, stub)
        edge_copies(mut a, m, ra, f, bb, t)
        if t != next { a64_branch(mut a, 0x14000000, tl) }
    } else {
        branch_at(mut a, word, tl, f.long_br)
        edge_copies(mut a, m, ra, f, bb, b)
        if b != next { a64_branch(mut a, 0x14000000, bl) }
    }
}

fn emit_select(mut a: Arm64Asm, m: MirMod, ra: Arm64Alloc, f: A64Frame, iid: i64) {
    let cond = source(mut a, m, ra, f, m.in_a[iid], 4)
    let ty = m.in_ty[iid]
    let dst = m.in_dst[iid]
    let x = source(mut a, m, ra, f, m.in_b[iid], 0)
    let y = source(mut a, m, ra, f, m.in_c[iid], 2)
    let d = destination(ra, dst, 6)
    a64_rr(mut a, 0xF1000000, 31, cond)
    if ty == MT_F64 || ty == MT_F32 {
        a64_rrr(mut a, if ty == MT_F32 { 0x1E201C00 } else { 0x1E601C00 }, d, x, y)
    } else if ty == MT_V128 || ty == MT_V256 {
        let rhs = a64_label(mut a)
        let done = a64_label(mut a)
        a64_branch(mut a, 0x54000000, rhs)
        reg_move(mut a, ty, d, x)
        a64_branch(mut a, 0x14000000, done)
        a64_bind(mut a, rhs)
        reg_move(mut a, ty, d, y)
        a64_bind(mut a, done)
    } else { a64_rrr(mut a, 0x9A801000, d, x, y) }
    commit_reg(mut a, m, ra, f, dst, d)
}

fn simd_input(mut a: Arm64Asm, m: MirMod, ra: Arm64Alloc, f: A64Frame, v: i64, idx: i64) -> i64 {
    if v < 0 { return -1 }
    let tmp = if fp_reg(m.vreg_ty[v]) { 8 + 2 * idx } else { 4 + idx }
    source(mut a, m, ra, f, v, tmp)
}

fn emit_instruction(mut a: Arm64Asm, m: MirMod, ra: Arm64Alloc, f: A64Frame, iid: i64) {
    let op = m.in_op[iid]
    if op == MOP_NOP || op == MOP_PHI || op == MOP_ALLOCA || op == MOP_ARG ||
        (op >= MOP_CONST_I64 && op <= MOP_CONST_FN) { return }
    let dst = m.in_dst[iid]
    let d = destination(ra, dst, 7)
    if op == MOP_COPY || op == MOP_BLACK_BOX {
        let rd = destination(ra, dst, 6)
        let src = source(mut a, m, ra, f, m.in_a[iid], rd)
        commit_reg(mut a, m, ra, f, dst, src)
    } else if (op >= MOP_ADD && op <= MOP_SMUL_OVF) || op == MOP_ICMP {
        emit_int(mut a, m, ra, f, iid)
    } else if op == MOP_SELECT {
        emit_select(mut a, m, ra, f, iid)
    } else if op >= MOP_FADD && op <= MOP_F32_TO_F16 {
        emit_float(mut a, m, ra, f, iid)
    } else if (op >= MOP_LOAD && op <= MOP_PREFETCH) || op == MOP_VLOAD || op == MOP_VSTORE {
        emit_memory(mut a, m, ra, f, iid)
    } else if op >= MOP_CALL && op <= MOP_CALL_EXT {
        emit_call(mut a, m, ra, f, iid)
    } else if op == MOP_SYSCALL {
        if a.windows {
            a.error = "unsupported Windows ARM64 syscall in " + m.fn_names.get(m.bb_fn[m.in_bb[iid]])
            return
        }
        emit_syscall(mut a, m, ra, f, iid)
    } else if op >= MOP_ATOMIC_LOAD && op <= MOP_PAUSE {
        emit_atomic(mut a, m, ra, f, iid)
    } else if op == MOP_FIBER_SWAP {
        emit_fiber(mut a, m, ra, f, iid)
    } else if op == MOP_THREAD_PTR {
        if a.windows || a.darwin { a64_mov(mut a, d, 28) }
        else {
            a64_emit(mut a, 0xD53BD040 | d) // mrs xD, tpidr_el0
            if a.dynamic_tls { a64_mem(mut a, false, MW_I64, d, d, 16) }
        }
        commit_reg(mut a, m, ra, f, dst, d)
    } else if op == MOP_SET_THREAD_PTR {
        let x = source(mut a, m, ra, f, m.in_a[iid], 4)
        if a.windows || a.darwin { a64_mov(mut a, 28, x) }
        else if a.dynamic_tls {
            a64_emit(mut a, 0xD53BD051) // mrs x17, tpidr_el0
            a64_mem(mut a, true, MW_I64, x, 17, 16)
        } else { a64_emit(mut a, 0xD51BD040 | x) }
    } else if op == MOP_RDTSC {
        a64_emit(mut a, 0xD53BE040 | d) // cntvct_el0
        commit_reg(mut a, m, ra, f, dst, d)
    } else if op == MOP_CRC32_U8 || op == MOP_CRC32_U64 {
        let x = source(mut a, m, ra, f, m.in_a[iid], 4)
        let y = source(mut a, m, ra, f, m.in_b[iid], 5)
        a64_rrr(mut a, if op == MOP_CRC32_U8 { 0x1AC05000 } else { 0x9AC05C00 }, d, x, y)
        commit_reg(mut a, m, ra, f, dst, d)
    } else if is_simd(op) {
        let rd = if fp_reg(m.in_ty[iid]) { destination(ra, dst, 14) } else { d }
        let mask = mir_op_vreg_mask(op)
        let x = simd_input(mut a, m, ra, f, m.in_a[iid], 0)
        let y = if (mask & 2) != 0 { simd_input(mut a, m, ra, f, m.in_b[iid], 1) } else { -1 }
        let z = if (mask & 4) != 0 { simd_input(mut a, m, ra, f, m.in_c[iid], 2) } else { -1 }
        if !arm64_simd(mut a, m, iid, rd, x, y, z) {
            if str.len(a.error) == 0 { a.error = "unsupported AArch64 SIMD opcode" }
            return
        }
        commit_reg(mut a, m, ra, f, dst, rd)
    } else if op == MOP_CPUID {
        a.error = "CPUID is an x86 instruction and cannot be emitted on AArch64"
    } else { a.error = "unrecognized AArch64 MIR instruction" }
}

fn codegen_function(mut a: Arm64Asm, m: MirMod, mut ra: Arm64Alloc, fid: i64) -> bool {
    let cfg = mir_analyze_cfg(m, fid, CFG_LOOPS)
    if cfg.n_rpo == 0 { a.error = "empty AArch64 function"; return false }
    arm64_regalloc_into(m, cfg, mut ra)
    let frame = plan_frame(m, cfg, ra, a.darwin)
    while (a.code.len() & 15) != 0 { a64_emit(mut a, 0xD503201F) }
    a.fn_offs[fid] = a.code.len()
    // Reserve RPO label numbers before the prologue uses local labels.
    var i = 0
    while i < cfg.n_rpo { let _ = a64_label(mut a); i += 1 }
    enter_frame(mut a, ra, frame)
    emit_args(mut a, m, ra, frame, fid)
    i = 0
    while i < cfg.n_rpo {
        let bb = cfg.rpo[i]
        let next = if i + 1 < cfg.n_rpo { cfg.rpo[i + 1] } else { -1 }
        a64_bind(mut a, i)
        var iid = m.bb_first[bb]
        while iid >= 0 {
            if mir_is_terminator(m.in_op[iid]) { emit_terminator(mut a, m, ra, frame, cfg, iid, next) }
            else { emit_instruction(mut a, m, ra, frame, iid) }
            if str.len(a.error) > 0 { return false }
            iid = m.in_next[iid]
        }
        i += 1
    }
    a64_fix_labels(mut a)
}

pub fn arm64_codegen(mut a: Arm64Asm, m: MirMod, darwin: bool) -> bool {
    if (a.code.len() & 3) != 0 || a.fn_offs.len() != 0 {
        a.error = "AArch64 code generation requires a fresh instruction buffer"
        return false
    }
    a.darwin = darwin
    var ra = arm64_regalloc_new(m)
    var fid = 0
    while fid < m.fn_names.len() { a.fn_offs.push(-1); fid += 1 }
    fid = 0
    while fid < m.fn_names.len() {
        if m.fn_entry_bb[fid] >= 0 && !codegen_function(mut a, m, mut ra, fid) { return false }
        fid += 1
    }
    true
}
