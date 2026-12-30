// Direct MIR -> Wasm32. Grace values keep the native ABI (including 8-byte
// pointers). Only linear-memory addresses and table indices narrow to i32.
// Wasm locals hold SSA values. A br_table dispatcher handles arbitrary CFGs,
// with parallel phi copies on the incoming edges.
use compiler.mir.*
use std.str
use std.collections.{StrMap}

const WASM_TLS: i64 = 1024
const WASM_DATA: i64 = 4096
const WASM_STACK: i64 = 8388608
const WASM_I64: i64 = 0x7e
const WASM_F64: i64 = 0x7c
const WASM_F32: i64 = 0x7d
const WASM_VEC: i64 = 0x7b

static mut g_wasm_mir_error: str = ""

pub fn wasm_mir_error() -> str { g_wasm_mir_error }

fn fail(msg: str) {
    if str.len(g_wasm_mir_error) == 0 { g_wasm_mir_error = str.concat("wasm: ", msg) }
}

fn uleb(mut out: Bytes, n: i64) {
    var x = n
    while x >= 128 { out.push((x & 127) | 128); x = x >> 7 }
    out.push(x)
}

fn sleb(mut out: Bytes, n: i64) {
    var x = n
    while x < -64 || x >= 64 { out.push((x & 127) | 128); x = x >> 7 }
    out.push(x & 127)
}

fn opcode(mut out: Bytes, op: i64, arg: i64) {
    out.push(op)
    uleb(mut out, arg)
}

fn iconst(mut out: Bytes, n: i64) {
    out.push(0x42)
    sleb(mut out, n)
}

fn index_const(mut out: Bytes, n: i64) {
    out.push(0x41)
    sleb(mut out, n)
}

fn name(mut out: Bytes, s: str) {
    uleb(mut out, str.len(s))
    out.push_str(s)
}

fn blob(mut out: Bytes, b: Bytes) {
    uleb(mut out, b.len())
    out.push_bytes(b)
}

fn section(mut out: Bytes, id: i64, data: Bytes) {
    out.push(id)
    blob(mut out, data)
}

fn align(n: i64, a: i64) -> i64 { (n + a - 1) & -a }

fn val_type(ty: i64) -> i64 {
    if ty == MT_F64 { return WASM_F64 }
    if ty == MT_F32 { return WASM_F32 }
    if mir_ty_is_vec(ty) { return WASM_VEC }
    WASM_I64
}

// A 256-bit value occupies two consecutive v128 parameters, locals or results.
fn width(ty: i64) -> i64 {
    if ty == MT_VOID { return 0 }
    if ty == MT_V256 { return 2 }
    1
}

fn slots(n: i64) -> Vec[i64] {
    var v = Vec[i64].with_capacity(n)
    while v.len() < n { v.push(-1) }
    v
}

struct Wasm {
    // Functions in traversal order. Table slot zero is the null function.
    functions: Vec[i64],
    slot: Vec[i64],
    import_id: Vec[i64],
    imports: Vec[i64],
    ro: Vec[i64],
    globals: Vec[i64],
    data: Bytes,
    stack_base: i64,
    types: StrMap,
    type_data: Bytes,
    // Reuse maps indexed by module-wide IDs across all functions.
    local: Vec[i64],
    offset: Vec[i64],
    label: Vec[i64],
    pc: i64,
    tmp: i64,
    frame: i64,
}

fn take_bytes(take b: Bytes) -> Bytes { b }
fn take_types(take t: StrMap) -> StrMap { t }

impl Wasm {
    pub fn __drop(mut self) {
        let _functions = mir_take_vec(take self.functions)
        let _slot = mir_take_vec(take self.slot)
        let _import_id = mir_take_vec(take self.import_id)
        let _imports = mir_take_vec(take self.imports)
        let _ro = mir_take_vec(take self.ro)
        let _globals = mir_take_vec(take self.globals)
        let _data = take_bytes(take self.data)
        let _types = take_types(take self.types)
        let _type_data = take_bytes(take self.type_data)
        let _local = mir_take_vec(take self.local)
        let _offset = mir_take_vec(take self.offset)
        let _label = mir_take_vec(take self.label)
    }
}

fn new_wasm(m: MirMod) -> Wasm {
    Wasm {
        functions: Vec[i64].new(), slot: slots(m.fn_names.len()),
        import_id: slots(m.ext_syms.len()), imports: Vec[i64].new(),
        ro: slots(m.ro_offs.len()), globals: slots(m.glob_names.len()),
        data: Bytes.new(), stack_base: 0,
        types: StrMap.with_capacity(32), type_data: Bytes.new(),
        local: slots(m.vreg_ty.len()), offset: slots(m.vreg_ty.len()),
        label: slots(m.bb_first.len()), pc: 0, tmp: 0, frame: 0,
    }
}

fn enqueue(mut w: Wasm, m: MirMod, fid: i64) {
    if fid < 0 || fid >= m.fn_names.len() { fail("invalid function index"); return }
    if w.slot[fid] >= 0 { return }
    if m.fn_entry_bb[fid] < 0 { fail("missing body for " + m.fn_names.get(fid)); return }
    w.functions.push(fid)
    w.slot[fid] = w.functions.len()
}

fn fn_index(w: Wasm, fid: i64) -> i64 { w.imports.len() + w.slot[fid] - 1 }

fn raw_name(s: str) -> str {
    if str.starts_with(s, "gm_") {
        let i = str.find(s, "__")
        if i >= 0 { return str.slice(s, i + 2, str.len(s)) }
    }
    str.concat("", s)
}

fn intrinsic(s: str) -> bool {
    s == "grace_wasm_memory_grow" || s == "grace_wasm_memory_size"
}

// Trace calls and address-taken functions from the public roots. Unreferenced
// externs, global initializers and literals must not leak into the client.
fn trace(mut w: Wasm, m: MirMod, entry: i64, init: i64) {
    enqueue(mut w, m, entry)
    if init >= 0 { enqueue(mut w, m, init) }
    var i = 0
    while i < m.fn_names.len() {
        if (m.fn_flags[i] & MF_EXPORT) != 0 { enqueue(mut w, m, i) }
        i += 1
    }
    i = 0
    while i < w.functions.len() {
        let blocks = mir_fn_bbs(m, w.functions[i])
        var j = 0
        while j < blocks.len() {
            var ins = m.bb_first[blocks[j]]
            while ins >= 0 {
                let op = m.in_op[ins]
                let id = m.in_imm[ins]
                if op == MOP_CONST_FN || op == MOP_CALL || op == MOP_TAILCALL {
                    enqueue(mut w, m, id)
                } else if op == MOP_CONST_GLOBAL {
                    w.globals[id] = 0
                    let rid = m.glob_ro_id[id]
                    if rid >= 0 { w.ro[rid] = 0 }
                } else if op == MOP_CONST_STR {
                    w.ro[id] = 0
                } else if op == MOP_CALL_EXT && w.import_id[id] < 0 && !intrinsic(m.ext_syms.get(id)) {
                    w.import_id[id] = w.imports.len()
                    w.imports.push(ins)
                }
                ins = m.in_next[ins]
            }
            j += 1
        }
        i += 1
    }
}

fn layout(mut w: Wasm, m: MirMod) {
    var i = 0
    while i < w.ro.len() {
        if w.ro[i] >= 0 {
            w.ro[i] = WASM_DATA + w.data.len()
            let off = m.ro_offs[i]
            var j = 0
            while j < m.ro_lens[i] { w.data.push(m.rodata[off + j]); j += 1 }
            w.data.push(0)
        }
        i += 1
    }
    // Place initialized globals first, then leave zero-initialized storage
    // outside the active data segment.
    var pos = WASM_DATA + w.data.len()
    var pass = 0
    while pass < 2 {
        i = 0
        while i < w.globals.len() {
            let rid = m.glob_ro_id[i]
            let initialized = rid >= 0 || m.glob_init_i64[i] != 0
            if w.globals[i] >= 0 && initialized == (pass == 0) {
                pos = align(pos, 16)
                w.globals[i] = pos
                if initialized {
                    while WASM_DATA + w.data.len() < pos { w.data.push(0) }
                    w.data.push_u64_le(if rid >= 0 { w.ro[rid] } else { m.glob_init_i64[i] })
                }
                pos += if m.glob_sizes[i] < 8 { 8 } else { m.glob_sizes[i] }
            }
            i += 1
        }
        pass += 1
    }
    w.stack_base = align(pos, 65536)
    if w.stack_base + WASM_STACK > 4294967296 { fail("static data exceeds Wasm32 memory") }
}

fn param_type(m: MirMod, fid: i64, index: i64) -> i64 {
    let v = m.fn_param_vregs[m.fn_param_vregs_start[fid] + index]
    if v < 0 { return MT_I64 }
    m.vreg_ty[v]
}

// A signature key is a string of nonzero Wasm type bytes with a separator.
// Parameter source is either a function, a call site, or neither (start).
fn signature(mut w: Wasm, m: MirMod, fid: i64, ins: i64, result: i64) -> i64 {
    var n = 0
    if fid >= 0 { n = m.fn_nparams[fid] }
    else if ins >= 0 { n = m.in_aux_len[ins] }
    var key = StringBuilder.with_capacity(n + 4)
    var i = 0
    while i < n {
        let ty = if fid >= 0 { param_type(m, fid, i) } else { m.vreg_ty[m.aux_a[m.in_aux_start[ins] + i]] }
        key.push_byte(val_type(ty))
        if ty == MT_V256 { key.push_byte(WASM_VEC) }
        i += 1
    }
    key.push_byte(0x40)
    if result != MT_VOID { key.push_byte(val_type(result)) }
    if result == MT_V256 { key.push_byte(WASM_VEC) }
    let s = key.finish()
    let id = w.types.get_or(s, -1)
    if id >= 0 { return id }
    let next = w.types.len()
    w.types.insert(s, next)
    let params = str.len(s) - 1 - width(result)
    opcode(mut w.type_data, 0x60, params)
    i = 0
    while i < str.len(s) {
        if i == params { w.type_data.push(width(result)) }
        else { w.type_data.push(str.byte_at(s, i)) }
        i += 1
    }
    next
}

fn get(mut out: Bytes, w: Wasm, v: i64) {
    opcode(mut out, 0x20, w.local[v])
}

fn read_value(mut out: Bytes, w: Wasm, m: MirMod, v: i64) {
    get(mut out, w, v)
    if m.vreg_ty[v] == MT_V256 { opcode(mut out, 0x20, w.local[v] + 1) }
}

fn save_value(mut out: Bytes, w: Wasm, m: MirMod, v: i64) {
    if m.vreg_ty[v] == MT_V256 { opcode(mut out, 0x21, w.local[v] + 1) }
    opcode(mut out, 0x21, w.local[v])
}

fn addr(mut out: Bytes, w: Wasm, v: i64) {
    get(mut out, w, v)
    out.push(0xa7) // i32.wrap_i64
}

fn locals(mut out: Bytes, mut w: Wasm, m: MirMod, fid: i64, blocks: Vec[i64]) {
    var first = 0
    var i = 0
    while i < m.fn_nparams[fid] {
        let v = m.fn_param_vregs[m.fn_param_vregs_start[fid] + i]
        if v >= 0 { w.local[v] = first }
        first += width(param_type(m, fid, i))
        i += 1
    }
    var types = Bytes.new()
    w.pc = first
    types.push(0x7f) // i32 program counter
    w.tmp = first + 1
    types.push(WASM_I64)
    w.frame = 0
    i = 0
    while i < blocks.len() {
        let bb = blocks[i]
        w.label[bb] = i
        var ins = m.bb_first[bb]
        while ins >= 0 {
            let v = m.in_dst[ins]
            if v >= 0 && m.in_op[ins] != MOP_ARG {
                let ty = m.vreg_ty[v]
                w.local[v] = first + types.len()
                types.push(val_type(ty))
                if ty == MT_V256 { types.push(WASM_VEC) }
                if m.in_op[ins] == MOP_ALLOCA {
                    let a = m.in_sub[ins]
                    if a > 64 || (a & (a - 1)) != 0 { fail("invalid alloca alignment in " + m.fn_names.get(fid)) }
                    if a > 1 { w.frame = align(w.frame, a) }
                    w.offset[v] = w.frame
                    w.frame += m.in_imm[ins]
                }
            }
            ins = m.in_next[ins]
        }
        i += 1
    }
    w.frame = align(w.frame, 64)
    if w.frame > WASM_STACK { fail("frame exceeds stack in " + m.fn_names.get(fid)) }
    var groups = Bytes.new()
    var count = 0
    i = 0
    while i < types.len() {
        var j = i + 1
        while j < types.len() && types[j] == types[i] { j += 1 }
        uleb(mut groups, j - i)
        groups.push(types[i])
        count += 1
        i = j
    }
    uleb(mut out, count)
    out.push_bytes(groups)
    if w.frame > 0 {
        opcode(mut out, 0x23, 0) // global.get sp
        iconst(mut out, w.frame)
        out.push(0x7d)
        opcode(mut out, 0x24, 0)
        opcode(mut out, 0x23, 0)
        iconst(mut out, w.stack_base)
        out.push(0x53) // i64.lt_s (also catches negative addresses)
        opcode(mut out, 0x04, 0x40)
        out.push(0x00)
        out.push(0x0b)
    }
}

fn restore_stack(mut out: Bytes, w: Wasm) {
    if w.frame == 0 { return }
    opcode(mut out, 0x23, 0)
    iconst(mut out, w.frame)
    out.push(0x7c)
    opcode(mut out, 0x24, 0)
}

// Every phi reads its old input before any destination is overwritten.
// Popping the operand stack in reverse order also handles cyclic swaps.
fn edge(mut out: Bytes, w: Wasm, m: MirMod, from: i64, to: i64) {
    var phi = m.bb_first[to]
    var last = -1
    while phi >= 0 && m.in_op[phi] == MOP_PHI {
        let end = m.in_aux_start[phi] + m.in_aux_len[phi]
        var k = m.in_aux_start[phi]
        while k < end && m.aux_a[k] != from { k += 1 }
        if k == end { fail("missing phi input"); return }
        read_value(mut out, w, m, m.aux_b[k])
        last = phi
        phi = m.in_next[phi]
    }
    while last >= 0 {
        save_value(mut out, w, m, m.in_dst[last])
        last = m.in_prev[last]
    }
    index_const(mut out, w.label[to])
    opcode(mut out, 0x21, w.pc)
}

fn int_cc(cc: i64) -> i64 {
    if cc == CC_EQ { return 0x51 }
    if cc == CC_NE { return 0x52 }
    if cc == CC_SLT { return 0x53 }
    if cc == CC_ULT { return 0x54 }
    if cc == CC_SGT { return 0x55 }
    if cc == CC_UGT { return 0x56 }
    if cc == CC_SLE { return 0x57 }
    if cc == CC_ULE { return 0x58 }
    if cc == CC_SGE { return 0x59 }
    0x5a
}

fn same_type(a: i64, b: i64) -> bool {
    width(a) == width(b) && val_type(a) == val_type(b)
}

fn call(mut out: Bytes, mut w: Wasm, m: MirMod, ins: i64, result: i64) {
    let op = m.in_op[ins]
    let id = m.in_imm[ins]
    let n = m.in_aux_len[ins]
    let direct = op == MOP_CALL || op == MOP_TAILCALL
    if direct && n != m.fn_nparams[id] {
        fail("wrong argument count for " + m.fn_names.get(id))
        return
    }
    var i = 0
    while i < n {
        let v = m.aux_a[m.in_aux_start[ins] + i]
        if direct && !same_type(m.vreg_ty[v], param_type(m, id, i)) {
            fail("wrong argument type for " + m.fn_names.get(id) + " at index " + str.from_i64(i))
            return
        }
        read_value(mut out, w, m, v)
        i += 1
    }
    if op == MOP_CALL_IND || op == MOP_TAILCALL_IND {
        addr(mut out, w, m.in_a[ins])
        let code = if op == MOP_TAILCALL_IND { 0x13 } else { 0x11 }
        opcode(mut out, code, signature(mut w, m, -1, ins, result))
        out.push(0)
    } else if op == MOP_CALL_EXT {
        let sym = m.ext_syms.get(id)
        if intrinsic(sym) {
            let nargs = if sym == "grace_wasm_memory_size" { 0 } else { 1 }
            if n != nargs || !same_type(result, MT_I64) ||
               (n == 1 && !same_type(m.vreg_ty[m.aux_a[m.in_aux_start[ins]]], MT_I64)) {
                fail("invalid signature for " + sym)
                return
            }
        }
        if sym == "grace_wasm_memory_size" {
            opcode(mut out, 0x3f, 0)
            out.push(0xad)
        } else if sym == "grace_wasm_memory_grow" {
            out.push(0xa7)
            opcode(mut out, 0x40, 0)
            out.push(0xac) // sign-extend -1 on failure
        } else {
            let first = w.imports[w.import_id[id]]
            if first != ins && signature(mut w, m, -1, first, m.in_ty[first]) != signature(mut w, m, -1, ins, result) {
                fail("inconsistent import signature for " + sym)
            }
            opcode(mut out, 0x10, w.import_id[id])
        }
    } else {
        let actual = m.fn_ret_ty[id]
        if !same_type(actual, result) && (result != MT_VOID || op == MOP_TAILCALL) {
            fail("wrong result type for " + m.fn_names.get(id))
            return
        }
        opcode(mut out, if op == MOP_TAILCALL { 0x12 } else { 0x10 }, fn_index(w, id))
        if result == MT_VOID && actual != MT_VOID {
            out.push(0x1a)
            if actual == MT_V256 { out.push(0x1a) }
        }
    }
}

fn terminator(mut out: Bytes, mut w: Wasm, m: MirMod, fid: i64, ins: i64, depth: i64) {
    let op = m.in_op[ins]
    let a = m.in_a[ins]
    let bb = m.in_bb[ins]
    let imm = m.in_imm[ins]
    if op == MOP_JMP {
        edge(mut out, w, m, bb, imm)
        opcode(mut out, 0x0c, depth)
    } else if op == MOP_BR || op == MOP_BR_ICMP {
        var t = m.in_b[ins]
        var f = m.in_c[ins]
        get(mut out, w, a)
        if op == MOP_BR_ICMP {
            get(mut out, w, t)
            out.push(int_cc(m.in_sub[ins]))
            t = mir_unpack_true_bb(imm)
            f = mir_unpack_false_bb(imm)
        } else {
            out.push(0x50) // i64.eqz
            out.push(0x45)
        }
        opcode(mut out, 0x04, 0x40)
        edge(mut out, w, m, bb, t)
        out.push(0x05)
        edge(mut out, w, m, bb, f)
        out.push(0x0b)
        opcode(mut out, 0x0c, depth)
    } else if op == MOP_RET {
        restore_stack(mut out, w)
        if a >= 0 { read_value(mut out, w, m, a) }
        out.push(0x0f)
    } else if op == MOP_TAILCALL || op == MOP_TAILCALL_IND {
        // 'become' must not grow either the Grace stack or the Wasm stack.
        restore_stack(mut out, w)
        call(mut out, mut w, m, ins, m.fn_ret_ty[fid])
    } else {
        out.push(0x00) // trap or unreachable
    }
}

fn function_body(mut w: Wasm, m: MirMod, fid: i64) -> Bytes {
    let blocks = mir_fn_bbs(m, fid)
    let n = blocks.len()
    var out = Bytes.with_capacity(256)
    locals(mut out, mut w, m, fid, blocks)
    let dispatch = n > 1 || mir_bb_succ_count(m, blocks[0]) != 0
    var i = 0
    if dispatch {
        opcode(mut out, 0x03, 0x40) // loop
        while i < n { opcode(mut out, 0x02, 0x40); i += 1 }
        opcode(mut out, 0x20, w.pc) // initially zero, the entry block
        opcode(mut out, 0x0e, n)
        i = 0
        while i < n { uleb(mut out, i); i += 1 }
        out.push(0)
    }
    i = 0
    while i < n {
        if dispatch { out.push(0x0b) }
        let bb = blocks[i]
        var ins = m.bb_first[bb]
        while ins >= 0 {
            let op = m.in_op[ins]
            if op >= MOP_JMP && op <= MOP_UNREACHABLE {
                terminator(mut out, mut w, m, fid, ins, n - i - 1)
            } else if op != MOP_ARG && op != MOP_PHI && op != MOP_NOP {
                instruction(mut out, mut w, m, ins)
                let dst = m.in_dst[ins]
                if dst >= 0 { save_value(mut out, w, m, dst) }
            }
            ins = m.in_next[ins]
        }
        i += 1
    }
    if dispatch {
        out.push(0x0b)
        out.push(0x00) // no fallthrough from the dispatcher
    }
    out.push(0x0b)
    out
}

fn effective_addr(mut out: Bytes, w: Wasm, base: i64, idx: i64, scale: i64, disp: i64) {
    get(mut out, w, base)
    if idx >= 0 {
        get(mut out, w, idx)
        if scale != 1 { iconst(mut out, scale); out.push(0x7e) }
        out.push(0x7c)
    }
    if disp != 0 { iconst(mut out, disp); out.push(0x7c) }
}

fn memory_op(mut out: Bytes, mw: i64, store: bool) {
    // Conservative alignment hints allow packed and unaligned accesses.
    if mw == MW_V128 || mw == MW_V256 { opcode(mut out, 0xfd, if store { 11 } else { 0 }) }
    else if mw == MW_F64 { out.push(if store { 0x39 } else { 0x2b }) }
    else if mw == MW_F32 { out.push(if store { 0x38 } else { 0x2a }) }
    else if mw == MW_I64 { out.push(if store { 0x37 } else { 0x29 }) }
    else if store { out.push(0x3c + (mw - 1) / 2) }
    else if mw == MW_U8 { out.push(0x31) }
    else if mw == MW_I8 { out.push(0x30) }
    else if mw == MW_U16 { out.push(0x33) }
    else if mw == MW_I16 { out.push(0x32) }
    else if mw == MW_U32 { out.push(0x35) }
    else { out.push(0x34) }
    out.push(0)
    out.push(0)
}

fn memory(mut out: Bytes, w: Wasm, m: MirMod, ins: i64) {
    let op = m.in_op[ins]
    let a = m.in_a[ins]
    let b = m.in_b[ins]
    let c = m.in_c[ins]
    let sub = m.in_sub[ins]
    let disp = m.in_imm[ins]
    if op == MOP_PREFETCH { return }
    if op == MOP_LEA { effective_addr(mut out, w, a, b, c, disp); return }
    if op == MOP_MEMCPY || op == MOP_MEMMOVE || op == MOP_MEMSET {
        addr(mut out, w, a)
        addr(mut out, w, b)
        addr(mut out, w, c)
        opcode(mut out, 0xfc, if op == MOP_MEMSET { 11 } else { 10 })
        out.push(0)
        if op != MOP_MEMSET { out.push(0) }
        return
    }
    let store = op == MOP_STORE || op == MOP_STORE_IDX || op == MOP_VSTORE
    let val = if op == MOP_STORE_IDX { c } else { b }
    let index = if op == MOP_LOAD_IDX || op == MOP_STORE_IDX { b } else { -1 }
    let scale = if op == MOP_STORE_IDX { mir_unpack_store_idx_scale(sub) } else { c }
    var mw = sub & 255
    if op == MOP_VLOAD || op == MOP_VSTORE {
        let ty = if store { m.vreg_ty[val] } else { m.in_ty[ins] }
        mw = if ty == MT_V256 { MW_V256 } else { MW_V128 }
    }
    var part = 0
    loop {
        effective_addr(mut out, w, a, index, scale, disp + part * 16)
        out.push(0xa7)
        if store { opcode(mut out, 0x20, w.local[val] + part) }
        memory_op(mut out, mw, store)
        if mw != MW_V256 || part == 1 { break }
        part += 1
    }
}

// Memory is private to the browser instance. With no calls during an update,
// a load/modify/store is indivisible, even when a host call re-enters Wasm.
fn atomic(mut out: Bytes, w: Wasm, m: MirMod, ins: i64) {
    let op = m.in_op[ins]
    if op == MOP_FENCE || op == MOP_PAUSE { return }
    let a = m.in_a[ins]
    let b = m.in_b[ins]
    addr(mut out, w, a)
    if op == MOP_ATOMIC_STORE {
        get(mut out, w, b)
        memory_op(mut out, MW_I64, true)
        return
    }
    memory_op(mut out, MW_I64, false)
    if op == MOP_ATOMIC_LOAD { return }
    if op == MOP_ATOMIC_CAS {
        get(mut out, w, b)
        out.push(0x51)
        opcode(mut out, 0x04, WASM_I64)
        addr(mut out, w, a)
        get(mut out, w, m.in_c[ins])
        memory_op(mut out, MW_I64, true)
        iconst(mut out, 1)
        out.push(0x05)
        iconst(mut out, 0)
        out.push(0x0b)
        return
    }
    opcode(mut out, 0x22, w.tmp) // local.tee old value for the result
    addr(mut out, w, a)
    if op != MOP_ATOMIC_XCHG { opcode(mut out, 0x20, w.tmp) }
    get(mut out, w, b)
    if op == MOP_ATOMIC_XADD { out.push(0x7c) }
    else if op == MOP_ATOMIC_AND { out.push(0x83) }
    else if op == MOP_ATOMIC_OR { out.push(0x84) }
    else if op == MOP_ATOMIC_XOR { out.push(0x85) }
    memory_op(mut out, MW_I64, true)
}

fn int_op(op: i64) -> i64 {
    if op == MOP_ADD { return 0x7c }
    if op == MOP_SUB { return 0x7d }
    if op == MOP_MUL { return 0x7e }
    if op == MOP_SDIV { return 0x7f }
    if op == MOP_UDIV { return 0x80 }
    if op == MOP_SREM { return 0x81 }
    if op == MOP_UREM { return 0x82 }
    if op == MOP_AND { return 0x83 }
    if op == MOP_OR { return 0x84 }
    if op == MOP_XOR { return 0x85 }
    if op == MOP_SHL { return 0x86 }
    if op == MOP_ASHR { return 0x87 }
    if op == MOP_LSHR { return 0x88 }
    if op == MOP_ROTL { return 0x89 }
    0x8a
}

fn half(mut out: Bytes, w: Wasm, v: i64, high: bool) {
    get(mut out, w, v)
    if high { iconst(mut out, 32); out.push(0x88) }
    else { out.push(0xa7); out.push(0xad) }
}

// Four unsigned 32x32 products. Save t = ah*bl + high(al*bl), then
// high(a*b) = ah*bh + high(t) + high(low(t) + al*bh).
fn mul_high(mut out: Bytes, w: Wasm, a: i64, b: i64) {
    half(mut out, w, a, true)
    half(mut out, w, b, false)
    out.push(0x7e)
    half(mut out, w, a, false)
    half(mut out, w, b, false)
    out.push(0x7e)
    iconst(mut out, 32)
    out.push(0x88)
    out.push(0x7c)
    opcode(mut out, 0x22, w.tmp)
    iconst(mut out, 32)
    out.push(0x88)
    half(mut out, w, a, true)
    half(mut out, w, b, true)
    out.push(0x7e)
    out.push(0x7c)
    opcode(mut out, 0x20, w.tmp)
    out.push(0xa7)
    out.push(0xad)
    half(mut out, w, a, false)
    half(mut out, w, b, true)
    out.push(0x7e)
    out.push(0x7c)
    iconst(mut out, 32)
    out.push(0x88)
    out.push(0x7c)
}

fn checked_int(mut out: Bytes, w: Wasm, op: i64, a: i64, b: i64) {
    if op == MOP_SMUL_OVF {
        // Avoid both trap cases of i64.div_s when testing (a*b)/b != a.
        get(mut out, w, b)
        out.push(0x50)
        opcode(mut out, 0x04, WASM_I64)
        iconst(mut out, 0)
        out.push(0x05)
        get(mut out, w, b)
        iconst(mut out, -1)
        out.push(0x51)
        opcode(mut out, 0x04, WASM_I64)
        get(mut out, w, a)
        iconst(mut out, 0x8000000000000000)
        out.push(0x51)
        out.push(0xad)
        out.push(0x05)
        get(mut out, w, a)
        get(mut out, w, b)
        out.push(0x7e)
        get(mut out, w, b)
        out.push(0x7f)
        get(mut out, w, a)
        out.push(0x52)
        out.push(0xad)
        out.push(0x0b)
        out.push(0x0b)
        return
    }
    let add = op == MOP_SADD_OVF || op == MOP_SADD_SAT
    get(mut out, w, a)
    get(mut out, w, b)
    out.push(if add { 0x7c } else { 0x7d })
    opcode(mut out, 0x22, w.tmp)
    get(mut out, w, a)
    out.push(0x85)
    if add { opcode(mut out, 0x20, w.tmp) } else { get(mut out, w, a) }
    get(mut out, w, b)
    out.push(0x85)
    out.push(0x83)
    iconst(mut out, 0)
    out.push(0x53)
    if op == MOP_SADD_OVF || op == MOP_SSUB_OVF { out.push(0xad); return }
    opcode(mut out, 0x04, WASM_I64)
    get(mut out, w, a)
    iconst(mut out, 63)
    out.push(0x87)
    iconst(mut out, 0x7fffffffffffffff)
    out.push(0x85)
    out.push(0x05)
    opcode(mut out, 0x20, w.tmp)
    out.push(0x0b)
}

fn integer(mut out: Bytes, w: Wasm, m: MirMod, ins: i64) {
    let op = m.in_op[ins]
    let a = m.in_a[ins]
    let b = m.in_b[ins]
    if op == MOP_NEG { iconst(mut out, 0); get(mut out, w, a); out.push(0x7d) }
    else if op == MOP_NOT { get(mut out, w, a); iconst(mut out, -1); out.push(0x85) }
    else if op >= MOP_CLZ && op <= MOP_POPCNT {
        get(mut out, w, a)
        out.push(0x79 + op - MOP_CLZ)
    } else if op == MOP_BSWAP {
        let n = if m.in_sub[ins] == 0 { 8 } else { m.in_sub[ins] }
        var i = 0
        while i < n {
            get(mut out, w, a)
            if i > 0 { iconst(mut out, 8 * i); out.push(0x88) }
            iconst(mut out, 255)
            out.push(0x83)
            if i + 1 < n { iconst(mut out, 8 * (n - 1 - i)); out.push(0x86) }
            if i > 0 { out.push(0x84) }
            i += 1
        }
    } else if op == MOP_MULHI_U { mul_high(mut out, w, a, b) }
    else if op >= MOP_SADD_SAT { checked_int(mut out, w, op, a, b) }
    else {
        get(mut out, w, a)
        get(mut out, w, b)
        out.push(int_op(op))
    }
}

fn float_op(op: i64) -> i64 {
    if op == MOP_FABS { return 0x99 }
    if op == MOP_FNEG { return 0x9a }
    if op == MOP_FCEIL { return 0x9b }
    if op == MOP_FFLOOR { return 0x9c }
    if op == MOP_FTRUNC { return 0x9d }
    if op == MOP_FROUND { return 0x9e }
    if op == MOP_FSQRT { return 0x9f }
    if op == MOP_FMIN { return 0xa4 }
    if op == MOP_FMAX { return 0xa5 }
    0xa0 + op - MOP_FADD
}

fn float_cc(cc: i64) -> i64 {
    if cc == CC_EQ { return 0x61 }
    if cc == CC_NE { return 0x62 }
    if cc == CC_SLT || cc == CC_ULT { return 0x63 }
    if cc == CC_SGT || cc == CC_UGT { return 0x64 }
    if cc == CC_SLE || cc == CC_ULE { return 0x65 }
    0x66
}

// Wasm SIMD 1.0 has no binary16 operations. Use the now-dead dispatch
// selector as an i32 scratch local until the next control-flow edge.
fn f16_to_f32(mut out: Bytes, w: Wasm) {
    out.push(0xa7)
    opcode(mut out, 0x22, w.pc)
    index_const(mut out, 0x8000)
    out.push(0x71)
    index_const(mut out, 16)
    out.push(0x74) // sign bit
    opcode(mut out, 0x20, w.pc)
    index_const(mut out, 0x7fff)
    out.push(0x71)
    opcode(mut out, 0x22, w.pc)
    index_const(mut out, 0x400)
    out.push(0x49)
    opcode(mut out, 0x04, 0x7f)
    // Subnormal: mantissa * 2^-24, exactly representable in binary32.
    opcode(mut out, 0x20, w.pc)
    out.push(0xb3)
    out.push(0x43)
    out.push_u32_le(0x33800000)
    out.push(0x94)
    out.push(0xbc)
    out.push(0x05)
    opcode(mut out, 0x20, w.pc)
    index_const(mut out, 13)
    out.push(0x74)
    index_const(mut out, 0x70000000) // exponent 31 -> 255
    index_const(mut out, 0x38000000) // ordinary exponent bias adjustment
    opcode(mut out, 0x20, w.pc)
    index_const(mut out, 0x7c00)
    out.push(0x4f)
    out.push(0x1b)
    out.push(0x6a)
    out.push(0x0b)
    out.push(0x72)
    out.push(0xbe)
}

fn f32_to_f16(mut out: Bytes, w: Wasm) {
    out.push(0xbc)
    opcode(mut out, 0x22, w.pc)
    index_const(mut out, 16)
    out.push(0x76)
    index_const(mut out, 0x8000)
    out.push(0x71)
    opcode(mut out, 0x20, w.pc)
    index_const(mut out, 0x7fffffff)
    out.push(0x71)
    opcode(mut out, 0x22, w.pc)
    index_const(mut out, 0x38800000)
    out.push(0x49)
    opcode(mut out, 0x04, 0x7f)
    // At 0.5 the binary32 ulp is 2^-24. Addition rounds subnormals to
    // exactly the desired significand with ties to even.
    opcode(mut out, 0x20, w.pc)
    out.push(0xbe)
    out.push(0x43)
    out.push_u32_le(0x3f000000)
    out.push(0x92)
    out.push(0xbc)
    index_const(mut out, 0x3f000000)
    out.push(0x6b)
    out.push(0x05)
    opcode(mut out, 0x20, w.pc)
    index_const(mut out, 0x47800000)
    out.push(0x4f)
    opcode(mut out, 0x04, 0x7f)
    // Overflow and infinity map to infinity. Preserve the NaN payload.
    opcode(mut out, 0x20, w.pc)
    index_const(mut out, 13)
    out.push(0x76)
    index_const(mut out, 0x3ff)
    out.push(0x71)
    index_const(mut out, 0x7e00)
    out.push(0x72)
    index_const(mut out, 0x7c00)
    opcode(mut out, 0x20, w.pc)
    index_const(mut out, 0x7f800000)
    out.push(0x4b)
    out.push(0x1b)
    out.push(0x05)
    // Round normal numbers by adding 0xfff and the retained low bit.
    opcode(mut out, 0x20, w.pc)
    index_const(mut out, 0x38000000 - 0xfff)
    out.push(0x6b)
    opcode(mut out, 0x20, w.pc)
    index_const(mut out, 13)
    out.push(0x76)
    index_const(mut out, 1)
    out.push(0x71)
    out.push(0x6a)
    index_const(mut out, 13)
    out.push(0x76)
    out.push(0x0b)
    out.push(0x0b)
    out.push(0x72)
}

fn floating(mut out: Bytes, w: Wasm, m: MirMod, ins: i64) {
    let op = m.in_op[ins]
    let a = m.in_a[ins]
    let b = m.in_b[ins]
    let single = m.vreg_ty[a] == MT_F32
    let delta = if single { 14 } else { 0 }
    get(mut out, w, a)
    if op == MOP_FCMP {
        get(mut out, w, b)
        out.push(float_cc(m.in_sub[ins]) - (if single { 6 } else { 0 }))
        out.push(0xad)
    } else if op == MOP_I64_TO_F64 { out.push(0xb9) }
    else if op == MOP_F64_TO_I64 { opcode(mut out, 0xfc, 6) } // trunc_sat_f64_s
    else if op == MOP_F64_TO_F32 { out.push(0xb6) }
    else if op == MOP_F32_TO_F64 { out.push(0xbb) }
    else if op == MOP_F64_TO_BITS { out.push(0xbd) }
    else if op == MOP_BITS_TO_F64 { out.push(0xbf) }
    else if op == MOP_F32_TO_BITS { out.push(0xbc); out.push(0xad) }
    else if op == MOP_BITS_TO_F32 { out.push(0xa7); out.push(0xbe) }
    else if op == MOP_F16_TO_F32 { f16_to_f32(mut out, w) }
    else if op == MOP_F32_TO_F16 { f32_to_f16(mut out, w); out.push(0xad) }
    else if op == MOP_FFMA {
        get(mut out, w, b)
        out.push(0xa2 - delta)
        get(mut out, w, m.in_c[ins])
        out.push(0xa0 - delta)
    } else {
        if op <= MOP_FDIV || op == MOP_FMIN || op == MOP_FMAX { get(mut out, w, b) }
        out.push(float_op(op) - delta)
    }
}

fn unsupported(m: MirMod, ins: i64) {
    fail("unsupported " + mir_op_name(m.in_op[ins]) + " in " + m.fn_names.get(m.bb_fn[m.in_bb[ins]]))
}

fn instruction(mut out: Bytes, mut w: Wasm, m: MirMod, ins: i64) {
    let op = m.in_op[ins]
    let imm = m.in_imm[ins]
    let a = m.in_a[ins]
    let b = m.in_b[ins]
    let c = m.in_c[ins]
    if op == MOP_CONST_I64 { iconst(mut out, imm) }
    else if op == MOP_CONST_F64 {
        out.push(0x44)
        out.push_u64_le(imm)
        if m.in_ty[ins] == MT_F32 { out.push(0xb6) }
    } else if op == MOP_CONST_STR { iconst(mut out, w.ro[imm]) }
    else if op == MOP_CONST_GLOBAL { iconst(mut out, w.globals[imm]) }
    else if op == MOP_CONST_FN { iconst(mut out, w.slot[imm]) }
    else if op == MOP_COPY || op == MOP_BLACK_BOX { read_value(mut out, w, m, a) }
    else if op == MOP_ALLOCA {
        opcode(mut out, 0x23, 0)
        let offset = w.offset[m.in_dst[ins]]
        if offset != 0 { iconst(mut out, offset); out.push(0x7c) }
    } else if op >= MOP_ADD && op <= MOP_SMUL_OVF { integer(mut out, w, m, ins) }
    else if op == MOP_ICMP {
        get(mut out, w, a)
        get(mut out, w, b)
        out.push(int_cc(m.in_sub[ins]))
        out.push(0xad)
    } else if op == MOP_SELECT {
        var i = 0
        while i < width(m.in_ty[ins]) {
            opcode(mut out, 0x20, w.local[b] + i)
            opcode(mut out, 0x20, w.local[c] + i)
            get(mut out, w, a)
            out.push(0x50)
            out.push(0x45)
            out.push(0x1b)
            i += 1
        }
    } else if op >= MOP_FADD && op <= MOP_F32_TO_F16 { floating(mut out, w, m, ins) }
    else if (op >= MOP_LOAD && op <= MOP_PREFETCH) || op == MOP_VLOAD || op == MOP_VSTORE {
        memory(mut out, w, m, ins)
    } else if op >= MOP_CALL && op <= MOP_CALL_EXT {
        call(mut out, mut w, m, ins, m.in_ty[ins])
        if m.in_dst[ins] < 0 && m.in_ty[ins] != MT_VOID {
            out.push(0x1a)
            if m.in_ty[ins] == MT_V256 { out.push(0x1a) }
        }
    } else if op >= MOP_ATOMIC_LOAD && op <= MOP_PAUSE { atomic(mut out, w, m, ins) }
    else if op == MOP_THREAD_PTR { opcode(mut out, 0x23, 1) }
    else if op == MOP_SET_THREAD_PTR { get(mut out, w, a); opcode(mut out, 0x24, 1) }
    else if op >= MOP_VSPLAT && op <= MOP_VSHL { vector(mut out, w, m, ins) }
    else { unsupported(m, ins) }
}

fn emit_start(mut code: Bytes, w: Wasm, m: MirMod, entry: i64, init: i64) {
    var body = Bytes.new()
    body.push(0)
    if init >= 0 {
        if m.fn_nparams[init] != 4 { fail("runtime init requires argc, argv, envp and TLS"); return }
        var p = 0
        while p < 4 {
            if !same_type(param_type(m, init, p), MT_I64) { fail("invalid runtime init parameter"); return }
            p += 1
        }
        iconst(mut body, 0)
        iconst(mut body, 0)
        iconst(mut body, 0)
        iconst(mut body, WASM_TLS)
        opcode(mut body, 0x10, fn_index(w, init))
        if m.fn_ret_ty[init] != MT_VOID { body.push(0x1a) }
        if m.fn_ret_ty[init] == MT_V256 { body.push(0x1a) }
    }
    if m.fn_nparams[entry] != 0 { fail("entry function must take no arguments"); return }
    opcode(mut body, 0x10, fn_index(w, entry))
    body.push(0x0b)
    blob(mut code, body)
}

fn emit_exports(mut out: Bytes, w: Wasm, m: MirMod) {
    var exports = Bytes.new()
    var names = StrMap.with_capacity(16)
    var count = 2
    var i = 0
    while i < w.functions.len() {
        let fid = w.functions[i]
        if (m.fn_flags[fid] & MF_EXPORT) != 0 { count += 1 }
        i += 1
    }
    uleb(mut exports, count)
    name(mut exports, "memory")
    opcode(mut exports, 2, 0)
    name(mut exports, "start")
    opcode(mut exports, 0, w.imports.len() + w.functions.len())
    names.insert("start", 1)
    names.insert("memory", 1)
    i = 0
    while i < w.functions.len() {
        let fid = w.functions[i]
        if (m.fn_flags[fid] & MF_EXPORT) != 0 {
            let s = raw_name(m.fn_names.get(fid))
            if names.contains(s) { fail("duplicate export " + s); return }
            names.insert(s, 1)
            name(mut exports, s)
            opcode(mut exports, 0, fn_index(w, fid))
        }
        i += 1
    }
    section(mut out, 7, exports)
}

fn emit_memory(mut out: Bytes, w: Wasm) {
    var table = Bytes.new()
    table.push(1)
    table.push(0x70)
    opcode(mut table, 0, w.functions.len() + 1)
    section(mut out, 4, table)
    let stack_top = w.stack_base + WASM_STACK
    var mem = Bytes.new()
    mem.push(1)
    opcode(mut mem, 0, stack_top / 65536)
    section(mut out, 5, mem)
    var globals = Bytes.new()
    globals.push(2)
    opcode(mut globals, WASM_I64, 1)
    iconst(mut globals, stack_top)
    globals.push(0x0b)
    opcode(mut globals, WASM_I64, 1)
    iconst(mut globals, WASM_TLS)
    globals.push(0x0b)
    section(mut out, 6, globals)
}

fn segment(mut out: Bytes, base: i64) {
    out.push(1)
    out.push(0)
    index_const(mut out, base)
    out.push(0x0b)
}

pub fn wasm_codegen_mir(m: MirMod, entry_fn: i64, init_fn: i64) -> Bytes {
    g_wasm_mir_error = ""
    var w = new_wasm(m)
    trace(mut w, m, entry_fn, init_fn)
    if str.len(g_wasm_mir_error) != 0 { return Bytes.new() }
    layout(mut w, m)
    var imports = Bytes.new()
    uleb(mut imports, w.imports.len())
    var i = 0
    while i < w.imports.len() {
        let ins = w.imports[i]
        name(mut imports, "grace")
        name(mut imports, m.ext_syms.get(m.in_imm[ins]))
        opcode(mut imports, 0, signature(mut w, m, -1, ins, m.in_ty[ins]))
        i += 1
    }
    var functions = Bytes.new()
    var elements = Bytes.new()
    var code = Bytes.new()
    let n = w.functions.len()
    uleb(mut functions, n + 1)
    uleb(mut code, n + 1)
    segment(mut elements, 1)
    uleb(mut elements, n)
    i = 0
    while i < n {
        let fid = w.functions[i]
        uleb(mut functions, signature(mut w, m, fid, -1, m.fn_ret_ty[fid]))
        uleb(mut elements, fn_index(w, fid))
        let body = function_body(mut w, m, fid)
        if str.len(g_wasm_mir_error) != 0 { return Bytes.new() }
        blob(mut code, body)
        i += 1
    }
    uleb(mut functions, signature(mut w, m, -1, -1, m.fn_ret_ty[entry_fn]))
    emit_start(mut code, w, m, entry_fn, init_fn)

    var out = Bytes.with_capacity(code.len() + w.data.len() + 256)
    out.push_u32_le(0x6d736100)
    out.push_u32_le(1)
    var types = Bytes.new()
    uleb(mut types, w.types.len())
    types.push_bytes(w.type_data)
    section(mut out, 1, types)
    if w.imports.len() > 0 { section(mut out, 2, imports) }
    section(mut out, 3, functions)
    emit_memory(mut out, w)
    emit_exports(mut out, w, m)
    section(mut out, 9, elements)
    section(mut out, 10, code)
    if w.data.len() > 0 {
        var data = Bytes.new()
        segment(mut data, WASM_DATA)
        blob(mut data, w.data)
        section(mut out, 11, data)
    }
    if str.len(g_wasm_mir_error) != 0 { return Bytes.new() }
    out
}

// MIR lane kinds occur in narrow/wide pairs. The low bit selects two
// v128 halves. The remaining bits select u8, i32, i64, f32 or f64.
fn simd(mut out: Bytes, op: i64) { opcode(mut out, 0xfd, op) }

fn vec_get(mut out: Bytes, w: Wasm, v: i64, part: i64) {
    opcode(mut out, 0x20, w.local[v] + part)
}

fn lanes(kind: i64) -> i64 {
    if kind == 0 { return 16 }
    if kind == 1 || kind == 3 { return 4 }
    2
}

fn lane_get(mut out: Bytes, w: Wasm, v: i64, kind: i64, i: i64) {
    let n = lanes(kind)
    vec_get(mut out, w, v, i / n)
    simd(mut out, if kind == 0 { 22 } else { 25 + 2 * kind })
    out.push(i % n)
    if kind == 0 { out.push(0xad) }
    else if kind == 1 { out.push(0xac) }
}

fn lane_set(mut out: Bytes, kind: i64, i: i64) {
    if kind < 2 { out.push(0xa7) }
    simd(mut out, if kind == 0 { 23 } else { 26 + 2 * kind })
    out.push(i)
}

fn reduce(mut out: Bytes, w: Wasm, a: i64, sub: i64, mode: i64) {
    let kind = sub >> 1
    let n = mir_vsub_lane_count(sub)
    lane_get(mut out, w, a, kind, 0)
    var i = 1
    while i < n {
        if kind < 3 && mode != 0 {
            opcode(mut out, 0x22, w.tmp)
            lane_get(mut out, w, a, kind, i)
            opcode(mut out, 0x20, w.tmp)
            lane_get(mut out, w, a, kind, i)
            out.push(if mode == 1 { 0x53 } else { 0x55 })
            out.push(0x1b)
        } else {
            lane_get(mut out, w, a, kind, i)
            if kind < 3 { out.push(0x7c) }
            else {
                let op = if mode == 0 { 0xa0 } else { 0xa3 + mode }
                out.push(if kind == 3 { op - 14 } else { op })
            }
        }
        i += 1
    }
    if kind == 3 { out.push(0xbb) }
}

fn vec_compare(kind: i64, cc: i64) -> i64 {
    if kind == 3 { return 65 + float_cc(cc) - 0x61 }
    if kind == 4 { return 71 + float_cc(cc) - 0x61 }
    if kind == 2 { return 214 + float_cc(cc) - 0x61 }
    35 + kind * 20 + int_cc(cc) - 0x51
}

fn vec_binary(op: i64, kind: i64, imm: i64) -> i64 {
    if op == MOP_VCMP { return vec_compare(kind, imm) }
    if op == MOP_VAND { return 78 }
    if op == MOP_VOR { return 80 }
    if op == MOP_VXOR { return 81 }
    if kind >= 3 {
        let base = if kind == 3 { 224 } else { 236 }
        if op == MOP_VABS { return base }
        if op == MOP_VSQRT { return base + 3 }
        if op == MOP_VMIN { return base + 8 }
        if op == MOP_VMAX { return base + 9 }
        if op >= MOP_VADD && op <= MOP_VDIV { return base + 4 + op - MOP_VADD }
    } else {
        let base = if kind == 0 { 96 } else { 128 + 32 * kind }
        if op == MOP_VABS { return base }
        if op == MOP_VADD { return base + 14 + 2 * imm }
        if op == MOP_VSUB { return base + 17 + 2 * imm }
        if op == MOP_VMUL { return base + 21 }
        if op == MOP_VMIN { return if kind == 0 { 119 } else { 182 } }
        if op == MOP_VMAX { return if kind == 0 { 121 } else { 184 } }
    }
    -1
}

// Wasm has scalar-count shifts and no integer SIMD division. Evaluate
// these operations lane-wise while retaining the packed vector ABI.
fn vec_scalar(mut out: Bytes, w: Wasm, m: MirMod, ins: i64, part: i64) {
    let kind = m.in_sub[ins] >> 1
    let n = lanes(kind)
    let op = m.in_op[ins]
    let a = m.in_a[ins]
    let b = m.in_b[ins]
    vec_get(mut out, w, a, part)
    var i = 0
    while i < n {
        let idx = part * n + i
        lane_get(mut out, w, a, kind, idx)
        lane_get(mut out, w, b, kind, idx)
        if op == MOP_VSHL || op == MOP_VSHR {
            iconst(mut out, 128 / n - 1)
            out.push(0x83)
            if op == MOP_VSHL { out.push(0x86) }
            else { out.push(if m.in_imm[ins] == 1 { 0x87 } else { 0x88 }) }
        } else if op == MOP_VMUL { out.push(0x7e) }
        else if op == MOP_VDIV { out.push(if kind == 0 { 0x80 } else { 0x7f }) }
        else if op == MOP_VMIN || op == MOP_VMAX {
            lane_get(mut out, w, a, kind, idx)
            lane_get(mut out, w, b, kind, idx)
            out.push(if op == MOP_VMIN { 0x53 } else { 0x55 })
            out.push(0x1b)
        } else {
            // Signed saturating i32/i64 arithmetic.
            out.push(if op == MOP_VADD { 0x7c } else { 0x7d })
            let shift = if kind == 1 { 31 } else { 63 }
            opcode(mut out, 0x22, w.tmp)
            lane_get(mut out, w, a, kind, idx)
            out.push(0x85)
            if op == MOP_VADD { opcode(mut out, 0x20, w.tmp) }
            else { lane_get(mut out, w, a, kind, idx) }
            lane_get(mut out, w, b, kind, idx)
            out.push(0x85)
            out.push(0x83)
            iconst(mut out, 1 << shift)
            out.push(0x83)
            out.push(0x50)
            opcode(mut out, 0x04, WASM_I64)
            opcode(mut out, 0x20, w.tmp)
            out.push(0x05)
            lane_get(mut out, w, a, kind, idx)
            iconst(mut out, shift)
            out.push(0x87)
            iconst(mut out, if kind == 1 { 0x7fffffff } else { 0x7fffffffffffffff })
            out.push(0x85)
            out.push(0x0b)
        }
        lane_set(mut out, kind, i)
        i += 1
    }
}

fn vec_widen(mut out: Bytes, w: Wasm, m: MirMod, ins: i64, part: i64) {
    let a = m.in_a[ins]
    let mode = m.in_imm[ins]
    if mode == 4 {
        vec_get(mut out, w, a, part)
        simd(mut out, if m.in_sub[ins] >= VSUB_F32X4 { 250 } else { 248 })
        return
    }
    get(mut out, w, a)
    if mir_ty_is_int(m.vreg_ty[a]) { simd(mut out, 18) } // i64x2.splat
    let unsigned = if (mode & 1) == 0 { 2 } else { 0 }
    if mode < 2 { simd(mut out, 135 + unsigned) } // i16x8.extend_low_i8x16
    simd(mut out, 167 + unsigned + part) // i32x4.extend_low/high_i16x8
    if m.in_sub[ins] >= VSUB_F32X4 { simd(mut out, 250) }
}

fn vec_pack(mut out: Bytes, w: Wasm, m: MirMod, ins: i64, part: i64) {
    let a = m.in_a[ins]
    let b = m.in_b[ins]
    let sub = m.in_sub[ins]
    if b < 0 {
        simd(mut out, 12) // v128.const zero
        out.push_u64_le(0)
        out.push_u64_le(0)
        var lane = 0
        while lane < 4 * width(m.vreg_ty[a]) {
            lane_get(mut out, w, a, 3, lane)
            f32_to_f16(mut out, w)
            simd(mut out, 26) // i16x8.replace_lane
            out.push(lane)
            lane += 1
        }
        return
    }
    let src = if part == 0 { a } else { b }
    get(mut out, w, src)
    if sub == VSUB_U8X16 { return } // concatenate two halves
    vec_get(mut out, w, src, 1)
    simd(mut out, 13) // i8x16.shuffle: truncate i32 -> i16 or i16 -> i8
    var i = 0
    while i < 16 {
        out.push(if sub == VSUB_I32X8 { (i / 2) * 4 + (i & 1) } else { 2 * i })
        i += 1
    }
}

fn vector(mut out: Bytes, w: Wasm, m: MirMod, ins: i64) {
    let op = m.in_op[ins]
    let sub = m.in_sub[ins]
    let a = m.in_a[ins]
    let b = m.in_b[ins]
    let c = m.in_c[ins]
    let imm = m.in_imm[ins]
    let kind = sub >> 1
    let n = lanes(kind)
    if op == MOP_VEXTRACT {
        lane_get(mut out, w, a, kind, imm)
        if kind == 3 { out.push(0xbb) }
        return
    }
    if op == MOP_VREDUCE { reduce(mut out, w, a, sub, imm); return }
    if op == MOP_VMOVEMASK {
        let mask = if n == 16 { 100 } else if n == 4 { 164 } else { 196 }
        get(mut out, w, a)
        simd(mut out, mask)
        if m.vreg_ty[a] == MT_V256 {
            vec_get(mut out, w, a, 1)
            simd(mut out, mask)
            index_const(mut out, n)
            out.push(0x74)
            out.push(0x72)
        }
        out.push(0xad)
        return
    }
    var part = 0
    while part < width(m.in_ty[ins]) {
        if op == MOP_VSPLAT {
            get(mut out, w, a)
            if kind < 2 { out.push(0xa7) }
            simd(mut out, if kind == 0 { 15 } else { 16 + kind })
        } else if op == MOP_VINSERT {
            vec_get(mut out, w, a, part)
            if imm / n == part {
                get(mut out, w, b)
                lane_set(mut out, kind, imm % n)
            }
        } else if op == MOP_VBLEND {
            vec_get(mut out, w, b, part)
            vec_get(mut out, w, c, part)
            vec_get(mut out, w, a, part)
            simd(mut out, 82)
        } else if op == MOP_VFMA {
            vec_get(mut out, w, a, part)
            vec_get(mut out, w, b, part)
            simd(mut out, vec_binary(MOP_VMUL, kind, 0))
            vec_get(mut out, w, c, part)
            simd(mut out, vec_binary(MOP_VADD, kind, 0))
        } else if op == MOP_VSHUF {
            vec_get(mut out, w, a, part)
            vec_get(mut out, w, if b < 0 { a } else { b }, part)
            if kind == 3 {
                simd(mut out, 13)
                var i = 0
                while i < 16 {
                    let word = ((imm >> (2 * (i / 4))) & 3) + (i / 8) * 4
                    out.push(4 * word + (i & 3))
                    i += 1
                }
            } else {
                index_const(mut out, 0x8f)
                simd(mut out, 15)
                simd(mut out, 78)
                simd(mut out, 14)
            }
        } else if op == MOP_VWIDEN { vec_widen(mut out, w, m, ins, part) }
        else if op == MOP_VPACK { vec_pack(mut out, w, m, ins, part) }
        else if op == MOP_VMADDUBSW || op == MOP_VMADDWD {
            var i = 0
            while i < width(m.vreg_ty[a]) {
                vec_get(mut out, w, a, i)
                simd(mut out, (if op == MOP_VMADDUBSW { 137 } else { 135 }) + part)
                vec_get(mut out, w, b, i)
                simd(mut out, 135 + part)
                simd(mut out, 186) // i32x4.dot_i16x8_s
                if i > 0 { simd(mut out, 174) }
                i += 1
            }
        } else if op == MOP_VSHL || op == MOP_VSHR || (op == MOP_VMUL && kind == 0) ||
                  (op == MOP_VDIV && kind < 3) || ((op == MOP_VMIN || op == MOP_VMAX) && kind == 2) ||
                  ((op == MOP_VADD || op == MOP_VSUB) && imm == 1 && (kind == 1 || kind == 2)) {
            vec_scalar(mut out, w, m, ins, part)
        } else {
            let code = vec_binary(op, kind, imm)
            if code < 0 { unsupported(m, ins); return }
            vec_get(mut out, w, a, part)
            if b >= 0 { vec_get(mut out, w, b, part) }
            simd(mut out, code)
        }
        part += 1
    }
}
