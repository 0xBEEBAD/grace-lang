// Target-specific checks for the Windows x86-64 selector. These inspect the
// generated machine code directly, independently of the PE import table.
use std.str
use compiler.mir.*
use compiler.x64_enc.*
use compiler.x64_isel.*

fn count_opcode(code: Bytes, a: i64, b: i64, c: i64) -> i64 {
    var hits = 0
    var i = 0
    while i + 3 <= code.len() {
        if code[i] == a && code[i + 1] == b && code[i + 2] == c { hits += 1 }
        i += 1
    }
    hits
}

test "x64 per-thread pointer uses Windows TEB ArbitraryUserPointer and Linux GS base" {
    var m = mir_new()
    let entry = mir_add_fn(mut m, "current", 0, MT_PTR, 0)
    let bb = mir_add_bb(mut m, entry)
    let ptr = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, bb, MOP_THREAD_PTR, MT_PTR, 0, ptr, -1, -1, -1, 0)
    let _ = mir_emit(mut m, bb, MOP_RET, MT_VOID, 0, -1, ptr, -1, -1, 0)
    let win = x64_codegen_to_asm_windows(m)
    let linux = x64_codegen_to_asm(m)
    assert str.len(win.error) == 0
    assert win.code.len() == linux.code.len()
    assert win.code[0] == 0x65 && win.code[2] == 0x8B
    assert win.code[3] == 4 && win.code[4] == 0x25
    assert win.code.read_u32_le(5) == 0x28
    assert linux.code.read_u32_le(5) == 0
}

test "Windows x64 probes large frames and outgoing arguments page by page" {
    var m = mir_new()
    let entry = mir_add_fn(mut m, "frame", 0, MT_I64, 0)
    let bb = mir_add_bb(mut m, entry)
    let slot = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, bb, MOP_ALLOCA, MT_PTR, 16, slot, -1, -1, -1, 8208)
    // Six arguments use registers. The next 512 occupy a full page.
    let target = mir_add_ext_sym(mut m, "external")
    var args = Vec[i64].with_capacity(518)
    for i in 0..518 { args.push(slot) }
    let retv = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit_call(mut m, bb, MOP_CALL_EXT, MT_I64, retv, -1, target, args)
    let _ = mir_emit(mut m, bb, MOP_RET, MT_VOID, 0, -1, retv, -1, -1, 0)
    let win = x64_codegen_to_asm_windows(m)
    let linux = x64_codegen_to_asm(m)
    assert str.len(win.error) == 0
    // test dword ptr [rsp],eax inside the loop, at the end of the partial
    // frame page, and in the outgoing stack-argument reservation.
    assert count_opcode(win.code, 0x85, 0x04, 0x24) == 3
    assert count_opcode(linux.code, 0x85, 0x04, 0x24) == 0
    assert win.rel_kind.len() == 1 && win.rel_kind[0] == REL_PC32_EXT
}

test "Windows x64 errors on reachable Linux syscalls and accepts unreachable and trap paths" {
    var m = mir_new()
    let f = mir_add_fn(mut m, "linux_only", 0, MT_VOID, 0)
    let bb = mir_add_bb(mut m, f)
    let dead = mir_add_bb(mut m, f)
    let _ = mir_emit(mut m, bb, MOP_TRAP, MT_VOID, 0, -1, -1, -1, -1, -1)
    let args = Vec[i64].new()
    let _ = mir_emit_call(mut m, dead, MOP_SYSCALL, MT_VOID, -1, -1, 39, args)
    let _ = mir_emit(mut m, dead, MOP_RET, MT_VOID, 0, -1, -1, -1, -1, 0)
    let win = x64_codegen_to_asm_windows(m)
    assert str.len(win.error) == 0
    assert win.code.len() == 2 && win.code[0] == 0x0f && win.code[1] == 0x0b
    let term = m.bb_last[bb]
    m.in_op[term] = MOP_JMP
    m.in_imm[term] = dead
    let rejected = x64_codegen_to_asm_windows(m)
    assert str.contains(rejected.error, "syscall")
    assert str.contains(rejected.error, "linux_only")
}

test "Windows x64 rejects the AArch64 thread pointer setter" {
    var m = mir_new()
    let f = mir_add_fn(mut m, "arm_only", 1, MT_VOID, 0)
    let bb = mir_add_bb(mut m, f)
    let ptr = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, bb, MOP_ARG, MT_PTR, 0, ptr, -1, -1, -1, 0)
    let _ = mir_emit(mut m, bb, MOP_SET_THREAD_PTR, MT_VOID, 0, -1, ptr, -1, -1, 0)
    let _ = mir_emit(mut m, bb, MOP_RET, MT_VOID, 0, -1, -1, -1, -1, 0)
    assert str.len(mir_verify(m)) == 0
    let win = x64_codegen_to_asm_windows(m)
    assert str.contains(win.error, "set_thread_ptr")
    assert str.contains(win.error, "arm_only")
}
