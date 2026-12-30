// These exercise ARM64 allocations directly, including on non-ARM hosts.
use std.str
use compiler.mir.*
use compiler.arm64_regalloc.*

fn allocate(m: MirMod, fid: i64) -> Arm64Alloc {
    let err = mir_verify(m)
    assert(str.len(err) == 0, err)
    let cfg = mir_build_local_cfg(m, fid)
    var ra = arm64_regalloc_new(m)
    arm64_regalloc_into(m, cfg, mut ra)
    ra
}

fn value(mut m: MirMod, bb: i64, op: i64, ty: i64, sub: i64,
         a: i64, b: i64, c: i64, imm: i64) -> i64 {
    let v = mir_new_vreg(mut m, ty)
    let _ = mir_emit(mut m, bb, op, ty, sub, v, a, b, c, imm)
    v
}

fn param(mut m: MirMod, bb: i64, ty: i64, i: i64) -> i64 {
    value(mut m, bb, MOP_ARG, ty, 0, -1, -1, -1, i)
}

fn finish(mut m: MirMod, bb: i64, v: i64) {
    let _ = mir_emit(mut m, bb, MOP_RET, MT_VOID, 0, -1, v, -1, -1, 0)
}

fn external_call(mut m: MirMod, bb: i64, ty: i64, args: Vec[i64]) -> i64 {
    let ext = mir_add_ext_sym(mut m, "external")
    let dst = if ty == MT_VOID { -1 } else { mir_new_vreg(mut m, ty) }
    let _ = mir_emit_call(mut m, bb, MOP_CALL_EXT, ty, dst, -1, ext, args)
    dst
}

test "arm64 allocator keeps all early-clobber operands disjoint and reuses expired registers" {
    var m = mir_new()
    let fn_id = mir_add_fn(mut m, "choose", 3, MT_I64, 0)
    let bb = mir_add_bb(mut m, fn_id)
    let x = param(mut m, bb, MT_I64, 0)
    let y = param(mut m, bb, MT_I64, 1)
    let c = param(mut m, bb, MT_BOOL, 2)
    let z = value(mut m, bb, MOP_SELECT, MT_I64, 0, c, x, y, 0)
    let neg = value(mut m, bb, MOP_NEG, MT_I64, 0, z, -1, -1, 0)
    finish(mut m, bb, neg)
    let ra = allocate(m, fn_id)
    assert ra.frame_size == 0 && ra.saved_mask == 0
    assert ra.reg[x] >= 9 && ra.reg[x] <= 15
    assert ra.reg[x] != ra.reg[y] && ra.reg[x] != ra.reg[c] && ra.reg[c] != ra.reg[y]
    assert ra.reg[z] != ra.reg[x] && ra.reg[z] != ra.reg[y] && ra.reg[z] != ra.reg[c]
    assert ra.reg[neg] == ra.reg[x]
}

test "arm64 allocator reserves aligned Q pairs and spills only values live through calls" {
    var m = mir_new()
    let fid = mir_add_fn(mut m, "mixed", 6, MT_V256, 0)
    let bb = mir_add_bb(mut m, fid)
    let p = param(mut m, bb, MT_PTR, 0)
    let f = param(mut m, bb, MT_F64, 1)
    let wide = param(mut m, bb, MT_V256, 2)
    let a = param(mut m, bb, MT_V256, 3)
    let b = param(mut m, bb, MT_V256, 4)
    let c = param(mut m, bb, MT_V256, 5)
    let x = value(mut m, bb, MOP_VFMA, MT_V256, VSUB_F64X4, a, b, c, 0)
    var args = Vec[i64].new()
    args.push(x)
    let y = external_call(mut m, bb, MT_V256, args)
    let _ = mir_emit(mut m, bb, MOP_STORE, MT_VOID, MW_F64, -1, p, f, -1, 0)
    let result = value(mut m, bb, MOP_VADD, MT_V256, VSUB_F64X4, wide, y, -1, 0)
    finish(mut m, bb, result)
    let ra = allocate(m, fid)
    assert ra.reg[p] >= 19 && ra.reg[p] <= 27
    assert ra.saved_mask == (1 << ra.reg[p])
    assert ra.reg[wide] == -1 && ra.reg[f] == -1
    assert ra.offset[wide] % 16 == 0 && ra.offset[f] % 8 == 0
    assert ra.offset[wide] >= ra.offset[f] + 8 || ra.offset[f] >= ra.offset[wide] + 32
    assert ra.frame_size == 48
    var mask = 0
    var v = a
    while v <= x {
        let reg = ra.reg[v]
        assert reg >= 16 && reg <= 30 && reg % 2 == 0
        assert((mask & (3 << reg)) == 0, "overlapping Q pairs")
        mask = mask | (3 << reg)
        v += 1
    }
    assert ra.reg[y] >= 16 && ra.reg[y] != ra.reg[x]
    assert ra.reg[result] >= 16 && ra.reg[result] != ra.reg[y]
}

fn phi(mut m: MirMod, bb: i64, v: i64, left: i64, a: i64, right: i64, b: i64) {
    var preds = Vec[i64].new()
    var values = Vec[i64].new()
    preds.push(left)
    preds.push(right)
    values.push(a)
    values.push(b)
    let ty = m.vreg_ty[v]
    let _ = mir_emit_phi(mut m, bb, ty, v, preds, values)
}

test "arm64 PHI sources cross calls only on their own incoming edges" {
    var m = mir_new()
    let fid = mir_add_fn(mut m, "diamond", 3, MT_F64, 0)
    let entry = mir_add_bb(mut m, fid)
    let left = mir_add_bb(mut m, fid)
    let right = mir_add_bb(mut m, fid)
    let join = mir_add_bb(mut m, fid)
    let cond = param(mut m, entry, MT_BOOL, 0)
    let a = param(mut m, entry, MT_F64, 1)
    let b = param(mut m, entry, MT_F64, 2)
    let _ = mir_emit(mut m, entry, MOP_BR, MT_VOID, 0, -1, cond, left, right, 0)
    let args = Vec[i64].new()
    let _ = external_call(mut m, left, MT_VOID, args)
    let _ = mir_emit(mut m, left, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, join)
    let _ = mir_emit(mut m, right, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, join)
    let x = mir_new_vreg(mut m, MT_F64)
    phi(mut m, join, x, left, a, right, b)
    finish(mut m, join, x)
    let ra = allocate(m, fid)
    assert ra.reg[a] == -1
    assert ra.reg[b] >= 16 && ra.reg[x] >= 16
    assert ra.frame_size == 16 && ra.saved_mask == 0
}

test "arm64 simultaneous PHI swap and loop live-ins survive a fiber switch on a critical edge" {
    var m = mir_new()
    let fid = mir_add_fn(mut m, "swap", 6, MT_I64, 0)
    let entry = mir_add_bb(mut m, fid)
    let body = mir_add_bb(mut m, fid)
    let latch = mir_add_bb(mut m, fid)
    let done = mir_add_bb(mut m, fid)
    let a = param(mut m, entry, MT_I64, 0)
    let b = param(mut m, entry, MT_I64, 1)
    let invariant = param(mut m, entry, MT_F32, 2)
    let old = param(mut m, entry, MT_PTR, 3)
    let new_sp = param(mut m, entry, MT_PTR, 4)
    let cond = param(mut m, entry, MT_BOOL, 5)
    let _ = mir_emit(mut m, entry, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, body)
    let x = mir_new_vreg(mut m, MT_I64)
    let y = mir_new_vreg(mut m, MT_I64)
    phi(mut m, body, x, entry, a, latch, y)
    phi(mut m, body, y, entry, b, latch, x)
    let _ = value(mut m, body, MOP_F32_TO_F64, MT_F64, 0, invariant, -1, -1, 0)
    let _ = mir_emit(mut m, body, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, latch)
    let _ = mir_emit(mut m, latch, MOP_FIBER_SWAP, MT_VOID, 0, -1, old, new_sp, -1, 0)
    let _ = mir_emit(mut m, latch, MOP_BR, MT_VOID, 0, -1, cond, body, done, 0)
    finish(mut m, done, x)
    let ra = allocate(m, fid)
    assert ra.reg[x] >= 19 && ra.reg[y] >= 19 && ra.reg[x] != ra.reg[y]
    assert ra.reg[invariant] == -1 && ra.frame_size == 16
    assert ra.reg[old] >= 19 && ra.reg[new_sp] >= 19 && ra.reg[cond] >= 19
    assert ra.reg[old] != ra.reg[new_sp] && ra.reg[old] != ra.reg[cond]
    assert ra.saved_mask == ((1 << ra.reg[x]) | (1 << ra.reg[y]) |
                              (1 << ra.reg[old]) | (1 << ra.reg[new_sp]) | (1 << ra.reg[cond]))
}

test "arm64 constants and local addresses are rematerialized and frame state resets per function" {
    var m = mir_new()
    let fid = mir_add_fn(mut m, "frame", 0, MT_VOID, 0)
    let bb = mir_add_bb(mut m, fid)
    let glob = mir_add_global(mut m, "data", 8, 0)
    let text = mir_intern_str(mut m, "hello")
    let _ = value(mut m, bb, MOP_CONST_I64, MT_I64, 0, -1, -1, -1, -1)
    let _ = value(mut m, bb, MOP_CONST_F64, MT_F64, 0, -1, -1, -1, 0)
    let _ = value(mut m, bb, MOP_CONST_STR, MT_PTR, 0, -1, -1, -1, text)
    let _ = value(mut m, bb, MOP_CONST_GLOBAL, MT_PTR, 0, -1, -1, -1, glob)
    let _ = value(mut m, bb, MOP_CONST_FN, MT_PTR, 0, -1, -1, -1, fid)
    let small = value(mut m, bb, MOP_ALLOCA, MT_PTR, 1, -1, -1, -1, 3)
    let wide = value(mut m, bb, MOP_ALLOCA, MT_PTR, 64, -1, -1, -1, 32)
    let last = value(mut m, bb, MOP_ALLOCA, MT_PTR, 8, -1, -1, -1, 8)
    finish(mut m, bb, -1)
    let leaf = mir_add_fn(mut m, "leaf", 1, MT_I64, 0)
    let entry = mir_add_bb(mut m, leaf)
    let x = param(mut m, entry, MT_I64, 0)
    finish(mut m, entry, x)
    var ra = allocate(m, fid)
    var v = 0
    while v <= last {
        assert ra.reg[v] == -1
        v += 1
    }
    assert ra.offset[small] == 0
    assert ra.offset[wide] == 16
    assert ra.offset[last] >= ra.offset[wide] + 32 + 48
    assert ra.frame_size == 112
    let cfg = mir_build_local_cfg(m, leaf)
    arm64_regalloc_into(m, cfg, mut ra)
    assert ra.frame_size == 0 && ra.saved_mask == 0
    assert ra.reg[x] >= 9 && ra.reg[x] <= 15
}

fn slot_bytes(ty: i64) -> i64 {
    if ty == MT_V256 { return 32 }
    if ty == MT_V128 { return 16 }
    8
}

// All operands in a single call are live at once. Check the entire footprint,
// including upper halves of register pairs and every byte of a spill slot.
fn check_operands(m: MirMod, ra: Arm64Alloc, values: Vec[i64]) {
    var gpr = 0
    var fp = 0
    var i = 0
    while i < values.len() {
        let v = values[i]
        let reg = ra.reg[v]
        let ty = m.vreg_ty[v]
        if reg == -1 {
            let start = ra.offset[v]
            let size = slot_bytes(ty)
            let alignment = if size == 8 { 8 } else { 16 }
            assert start >= 0 && start % alignment == 0
            assert start + size <= ra.frame_size
            var j = 0
            while j < i {
                let u = values[j]
                if ra.reg[u] == -1 {
                    assert start + size <= ra.offset[u] || start >= ra.offset[u] + slot_bytes(m.vreg_ty[u])
                }
                j += 1
            }
        } else if mir_ty_is_float(ty) || mir_ty_is_vec(ty) {
            assert reg >= 16 && reg <= 31
            if ty == MT_V256 { assert reg % 2 == 0 }
            let mask = if ty == MT_V256 { 3 << reg } else { 1 << reg }
            assert((fp & mask) == 0, "overlapping FP/SIMD operands")
            fp = fp | mask
        } else {
            assert((reg >= 9 && reg <= 15) || (reg >= 19 && reg <= 27), "reserved GPR")
            assert((gpr & (1 << reg)) == 0, "overlapping GPR operands")
            gpr = gpr | (1 << reg)
        }
        i += 1
    }
}

test "arm64 pressure across both banks keeps indirect call target and stack arguments distinct" {
    var m = mir_new()
    let fid = mir_add_fn(mut m, "pressure", 78, MT_VOID, 0)
    let bb = mir_add_bb(mut m, fid)
    let fnptr = param(mut m, bb, MT_PTR, 0)
    var args = Vec[i64].new()
    var i = 1
    while i < 78 {
        let ty = if i < 66 { MT_I64 } else if i < 76 { MT_V256 } else { MT_F64 }
        args.push(param(mut m, bb, ty, i))
        i += 1
    }
    let _ = mir_emit_call(mut m, bb, MOP_CALL_IND, MT_VOID, -1, fnptr, 0, args)
    finish(mut m, bb, -1)
    let ra = allocate(m, fid)
    args.push(fnptr)
    check_operands(m, ra, args)
    assert ra.saved_mask == (511 << 19)
    assert ra.frame_size == 480
}

test "arm64 live-through-call GPR pressure uses exactly x19 through x27 then spills" {
    var m = mir_new()
    let fid = mir_add_fn(mut m, "across", 11, MT_VOID, 0)
    let bb = mir_add_bb(mut m, fid)
    var args = Vec[i64].new()
    var i = 0
    while i < 11 {
        args.push(param(mut m, bb, MT_I64, i))
        i += 1
    }
    let _ = mir_emit_call(mut m, bb, MOP_CALL, MT_VOID, -1, -1, fid, args)
    let _ = external_call(mut m, bb, MT_VOID, args)
    finish(mut m, bb, -1)
    let ra = allocate(m, fid)
    check_operands(m, ra, args)
    assert ra.saved_mask == (511 << 19)
    assert ra.frame_size == 16
    i = 0
    while i < args.len() {
        let reg = ra.reg[args[i]]
        assert reg == -1 || (reg >= 19 && reg <= 27)
        i += 1
    }
}

test "arm64 evicting a wide value makes both Q registers available to scalar operands" {
    var m = mir_new()
    let fid = mir_add_fn(mut m, "eviction", 9, MT_VOID, 0)
    let bb = mir_add_bb(mut m, fid)
    var args = Vec[i64].new()
    var i = 0
    while i < 8 {
        args.push(param(mut m, bb, MT_V256, i))
        i += 1
    }
    let x = param(mut m, bb, MT_I64, 8)
    let a = value(mut m, bb, MOP_BITS_TO_F64, MT_F64, 0, x, -1, -1, 0)
    let b = value(mut m, bb, MOP_FABS, MT_F64, 0, a, -1, -1, 0)
    args.push(a)
    args.push(b)
    let _ = external_call(mut m, bb, MT_VOID, args)
    finish(mut m, bb, -1)
    let ra = allocate(m, fid)
    check_operands(m, ra, args)
    assert ra.frame_size == 32
    assert ra.reg[a] >= 16 && ra.reg[b] == ra.reg[a] + 1
}

test "arm64 syscalls and inline memory operations preserve live caller registers" {
    var m = mir_new()
    let fid = mir_add_fn(mut m, "sys", 4, MT_V128, 0)
    let bb = mir_add_bb(mut m, fid)
    let ptr = param(mut m, bb, MT_PTR, 0)
    let src = param(mut m, bb, MT_PTR, 1)
    let len = param(mut m, bb, MT_I64, 2)
    let v = param(mut m, bb, MT_V128, 3)
    let nr = value(mut m, bb, MOP_CONST_I64, MT_I64, 0, -1, -1, -1, 64)
    var args = Vec[i64].new()
    args.push(ptr)
    args.push(len)
    let result = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit_call(mut m, bb, MOP_SYSCALL, MT_I64, result, nr, 0, args)
    let _ = mir_emit(mut m, bb, MOP_MEMCPY, MT_VOID, 0, -1, ptr, src, len, 0)
    let _ = mir_emit(mut m, bb, MOP_ATOMIC_STORE, MT_VOID, 0, -1, ptr, result, -1, 0)
    finish(mut m, bb, v)
    let ra = allocate(m, fid)
    args.push(src)
    args.push(result)
    args.push(v)
    check_operands(m, ra, args)
    assert ra.saved_mask == 0 && ra.frame_size == 0
}

test "arm64 spill slots are reused after the last use but never within the same instruction" {
    var m = mir_new()
    let fid = mir_add_fn(mut m, "spills", 2, MT_V256, 0)
    let bb = mir_add_bb(mut m, fid)
    let callee = param(mut m, bb, MT_PTR, 0)
    let a = param(mut m, bb, MT_V256, 1)
    let args = Vec[i64].new()
    let _ = mir_emit_call(mut m, bb, MOP_CALL_IND, MT_VOID, -1, callee, 0, args)
    let b = value(mut m, bb, MOP_VABS, MT_V256, VSUB_F64X4, a, -1, -1, 0)
    let _ = mir_emit_call(mut m, bb, MOP_CALL_IND, MT_VOID, -1, callee, 0, args)
    let c = value(mut m, bb, MOP_VABS, MT_V256, VSUB_F64X4, b, -1, -1, 0)
    let _ = mir_emit_call(mut m, bb, MOP_CALL_IND, MT_VOID, -1, callee, 0, args)
    finish(mut m, bb, c)
    let ra = allocate(m, fid)
    assert ra.reg[callee] >= 19 && ra.reg[callee] <= 27
    assert ra.reg[a] == -1 && ra.reg[b] == -1 && ra.reg[c] == -1
    assert ra.offset[a] != ra.offset[b] && ra.offset[c] == ra.offset[a]
    assert ra.frame_size == 64
}

test "arm64 an aligned Q pair can evict two independent scalar owners" {
    var m = mir_new()
    let fid = mir_add_fn(mut m, "pair", 17, MT_VOID, 0)
    let bb = mir_add_bb(mut m, fid)
    var args = Vec[i64].new()
    var i = 0
    while i < 16 {
        args.push(param(mut m, bb, MT_F64, i))
        i += 1
    }
    let ptr = param(mut m, bb, MT_PTR, 16)
    let wide = value(mut m, bb, MOP_LOAD, MT_V256, MW_V256, ptr, -1, -1, 0)
    args.push(wide)
    let _ = external_call(mut m, bb, MT_VOID, args)
    finish(mut m, bb, -1)
    let ra = allocate(m, fid)
    check_operands(m, ra, args)
    assert ra.reg[wide] >= 16 && ra.frame_size == 16
}
