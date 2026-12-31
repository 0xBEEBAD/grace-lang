// Exercise the actual ELF loader and process entry ABI on Linux AArch64 or
// under qemu-user. Header and relocation checks also run without an emulator.
use std.fs
use std.str
use std.sys
use std.time
use compiler.mir.*
use compiler.arm64_enc.*
use compiler.arm64_elf.*

fn temp_path() -> str {
    fs.path_join(sys.temp_dir(), "grace_a64_elf_" + str.from_i64(sys.pid()) + "_" + str.from_i64(time.now_ns()))
}

fn run_image(path: str, status: i64, output: str) with fs.Write {
    var args = StrVec.new()
    if !str.eq(sys.os(), "linux") || !str.eq(sys.arch(), "aarch64") {
        let qemu = sys.find_in_path("qemu-aarch64-static")
        if str.len(qemu) == 0 {
            let _ = fs.remove(path)
            println("  skipped execution (qemu-aarch64-static unavailable)")
            return
        }
        args.push(qemu)
    }
    args.push(path)
    args.push("alpha")
    args.push("beta")
    let actual = sys.exec_capture(args)
    let _ = fs.remove(path)
    assert(actual == status, "unexpected AArch64 exit " + str.from_i64(actual) + " " + sys.last_stderr())
    assert str.eq(sys.last_stdout(), output)
}

fn check_image(elf: Bytes, status: i64, output: str) with fs.Write {
    assert elf.read_u32_le(0) == 0x464C457F
    assert elf.read_u32_le(4) == 0x00010102
    assert elf.read_u16_le(16) == 2
    assert elf.read_u16_le(18) == 183
    assert elf.read_u64_le(32) == 64
    let entry = elf.read_u64_le(24)
    assert entry >= elf.read_u64_le(80) && entry < elf.read_u64_le(80) + elf.read_u64_le(96)
    let stack = 64 + (elf.read_u16_le(56) - 1) * 56
    assert elf.read_u32_le(stack) == 0x6474E551
    assert elf.read_u32_le(stack + 4) == 6
    let path = temp_path()
    assert fs.write_bytes(path, elf)
    assert fs.chmod_exec(path)
    run_image(path, status, output)
}

// Check all four incoming registers, the process stack layout and the thread
// pointer before either function has made a call or allocated a frame.
fn check_args(mut a: Arm64Asm, fail: i64) {
    a64_emit(mut a, 0xF1000C1F) // cmp x0, #3
    a64_branch(mut a, 0x54000001, fail)
    a64_addr(mut a, 5, 1, 32)
    a64_emit(mut a, 0xEB05005F) // cmp x2, x5 (envp == argv + argc + 1)
    a64_branch(mut a, 0x54000001, fail)
    a64_mem(mut a, false, MW_I64, 4, 1, 24)
    a64_branch(mut a, 0xB5000004, fail) // cbnz x4 (argv[argc])
    a64_emit(mut a, 0xF240147F) // tst x3, #63
    a64_branch(mut a, 0x54000001, fail)
    a64_addr(mut a, 4, 31, 0)
    a64_emit(mut a, 0xEB04007F) // cmp x3, sp (via x4)
    a64_branch(mut a, 0x54000001, fail)
    a64_emit(mut a, 0xD53BD044) // mrs x4, tpidr_el0
    a64_emit(mut a, 0xEB04007F) // cmp x3, x4
    a64_branch(mut a, 0x54000001, fail)
}

test "AArch64 ELF startup preserves the kernel arguments and reserves aligned TLS across init and main" {
    var m = mir_new()
    let init = mir_add_fn(mut m, "init", 4, MT_VOID, 0)
    let main = mir_add_fn(mut m, "main", 4, MT_I64, 0)
    var a = arm64_new()
    let fail = a64_label(mut a)
    a.fn_offs.push(a.code.len())
    check_args(mut a, fail)
    a64_mov_imm(mut a, 4, 71)
    a64_mem(mut a, true, MW_I64, 4, 3, 56)
    a64_emit(mut a, 0xD51BD05F) // msr tpidr_el0, xzr
    a64_mov(mut a, 0, 31)
    a64_mov(mut a, 1, 31)
    a64_mov(mut a, 2, 31)
    a64_mov(mut a, 3, 31)
    a64_emit(mut a, 0xD65F03C0)

    a.fn_offs.push(a.code.len())
    check_args(mut a, fail)
    a64_mem(mut a, false, MW_I64, 9, 3, 56)
    a64_mem(mut a, false, MW_I64, 1, 1, 8)
    a64_mov_imm(mut a, 0, 1)
    a64_mov_imm(mut a, 2, 5)
    a64_mov_imm(mut a, 8, 64) // write(1, argv[1], 5)
    a64_emit(mut a, 0xD4000001)
    a64_mov(mut a, 0, 9)
    a64_emit(mut a, 0xD65F03C0)
    a64_bind(mut a, fail)
    a64_exit(mut a, 101)

    let elf = arm64_elf_link_bytes(m, mut a, main, init)
    assert(elf.len() > 0, a.error)
    assert elf.read_u16_le(56) == 2
    check_image(elf, 71, "alpha")
}

test "AArch64 ELF resolves function pointers, immutable data, initialized globals and large BSS" {
    var m = mir_new()
    let finish = mir_add_fn(mut m, "finish", 0, MT_I64, 0)
    let main = mir_add_fn(mut m, "main", 0, MT_I64, 0)
    let _ = mir_intern_str(mut m, "before")
    let ro = mir_intern_str(mut m, "++hello")
    let buffer = mir_add_global(mut m, "buffer", 2097152, 0)
    let ptr = mir_add_global_ro(mut m, "ptr", 8, ro)
    let count = mir_add_global(mut m, "count", 8, 5)
    var a = arm64_new()
    a.fn_offs.push(a.code.len())
    a64_symbol(mut a, 4, A64_REL_GLOB, buffer, 2097144)
    a64_mem(mut a, false, MW_I64, 0, 4, 0)
    a64_emit(mut a, 0xD65F03C0)
    // Force the function-address ADRP in main to reach a previous page.
    a.code.push_bytes(Bytes.zeroed(4096))
    a.fn_offs.push(a.code.len())
    let fail = a64_label(mut a)
    a64_symbol(mut a, 1, A64_REL_GLOB, ptr, 0)
    a64_mem(mut a, false, MW_I64, 1, 1, 0)
    a64_addr(mut a, 1, 1, 2)
    a64_symbol(mut a, 4, A64_REL_RO, ro, 2)
    a64_emit(mut a, 0xEB04003F) // cmp x1, x4
    a64_branch(mut a, 0x54000001, fail)
    a64_symbol(mut a, 2, A64_REL_GLOB, count, 0)
    a64_mem(mut a, false, MW_I64, 2, 2, 0)
    a64_mov_imm(mut a, 0, 1)
    a64_mov_imm(mut a, 8, 64)
    a64_emit(mut a, 0xD4000001)
    a64_symbol(mut a, 4, A64_REL_GLOB, buffer, 2097144)
    a64_mem(mut a, false, MW_I64, 5, 4, 0)
    a64_branch(mut a, 0xB5000005, fail) // BSS must start clear
    a64_mem(mut a, true, MW_I64, 0, 4, 0)
    a64_symbol(mut a, 16, A64_REL_FN, finish, 0)
    a64_emit(mut a, 0xD61F0200) // br x16
    a64_bind(mut a, fail)
    a64_exit(mut a, 101)

    let elf = arm64_elf_link_bytes(m, mut a, main, -1)
    assert(elf.len() > 0, a.error)
    assert elf.read_u16_le(56) == 4
    var i = 0
    while i < 3 {
        let ph = 64 + i * 56
        assert elf.read_u32_le(ph) == 1
        let flags = if i == 0 { 5 } else if i == 1 { 4 } else { 6 }
        assert elf.read_u32_le(ph + 4) == flags
        assert elf.read_u64_le(ph + 48) == 65536
        assert ((elf.read_u64_le(ph + 8) & 65535) == (elf.read_u64_le(ph + 16) & 65535))
        i += 1
    }
    let rw = 64 + 2 * 56
    assert elf.read_u64_le(rw + 32) == 16
    assert elf.read_u64_le(rw + 40) == 2097152 + 16
    assert elf.len() == elf.read_u64_le(rw + 8) + 16
    check_image(elf, 5, "hello")
}

test "AArch64 ELF rejects unresolved symbols, malformed instructions and out-of-range relocations" {
    var m = mir_new()
    let main = mir_add_fn(mut m, "main", 0, MT_I64, 0)
    let missing = mir_add_fn(mut m, "missing", 0, MT_VOID, 0)
    let ext = mir_add_ext_sym(mut m, "strlen")
    var a = arm64_new()
    a.fn_offs.push(0)
    a64_call(mut a, ext + 1, true, false)
    assert arm64_elf_link_bytes(m, mut a, main, -1).len() == 0
    assert str.contains(a.error, "external symbol ID")
    a.error = ""
    a.rel_sym[0] = ext
    a.rel_addend[0] = 4
    assert arm64_elf_link_bytes(m, mut a, main, -1).len() == 0
    assert str.contains(a.error, "addend")
    a.error = ""
    a.rel_addend[0] = 0
    a.rel_kind[0] = A64_REL_CALL
    a.rel_sym[0] = missing
    assert arm64_elf_link_bytes(m, mut a, main, -1).len() == 0
    assert str.contains(a.error, "missing")
    a.error = ""
    a.rel_sym[0] = main
    a.rel_addend[0] = 134217728
    assert arm64_elf_link_bytes(m, mut a, main, -1).len() == 0
    assert str.contains(a.error, "out-of-range")
    a.error = ""
    a.rel_addend[0] = 0
    a.rel_kind[0] = A64_REL_FN // incomplete ADRP + ADD
    assert arm64_elf_link_bytes(m, mut a, main, -1).len() == 0
    a.error = ""
    a.rel_pos.clear()
    assert arm64_elf_link_bytes(m, mut a, main, -1).len() == 0
    assert str.contains(a.error, "table")
}

test "AArch64 ELF validates data symbols and rodata-backed global initializers" {
    var m = mir_new()
    let main = mir_add_fn(mut m, "main", 0, MT_I64, 0)
    let ro = mir_intern_str(mut m, "x")
    var a = arm64_new()
    a.fn_offs.push(0)
    a64_symbol(mut a, 1, A64_REL_RO, ro, 0)
    a64_mem(mut a, false, MW_U8, 0, 1, 0)
    a64_emit(mut a, 0xD65F03C0)
    let elf = arm64_elf_link_bytes(m, mut a, main, -1)
    assert(elf.len() > 0, a.error)
    assert elf.read_u16_le(56) == 3
    check_image(elf, 120, "")

    a.rel_kind[0] = A64_REL_GLOB
    assert arm64_elf_link_bytes(m, mut a, main, -1).len() == 0
    assert str.contains(a.error, "global")
    a.error = ""
    let _ = mir_add_global_ro(mut m, "bad", 8, ro + 1)
    assert arm64_elf_link_bytes(m, mut a, main, -1).len() == 0
    assert str.contains(a.error, "initializer")
    a.error = ""
    a.rel_kind[0] = A64_REL_RO
    m.glob_ro_id[0] = -1
    m.ro_offs[ro] = m.rodata.len()
    assert arm64_elf_link_bytes(m, mut a, main, -1).len() == 0
    assert str.contains(a.error, "rodata")
}

test "AArch64 ELF supports BSS-only globals and clears the exit status for a void entry" {
    var m = mir_new()
    let main = mir_add_fn(mut m, "main", 0, MT_VOID, 0)
    let buf = mir_add_global(mut m, "buffer", 8192, 0)
    var a = arm64_new()
    a.fn_offs.push(0)
    a64_symbol(mut a, 1, A64_REL_GLOB, buf, 8184)
    a64_mov_imm(mut a, 0, 42)
    a64_mem(mut a, true, MW_I64, 0, 1, 0)
    a64_emit(mut a, 0xD65F03C0)
    let elf = arm64_elf_link_bytes(m, mut a, main, -1)
    assert(elf.len() > 0, a.error)
    assert elf.read_u16_le(56) == 3
    assert elf.read_u64_le(64 + 56 + 40) == 8192
    check_image(elf, 0, "")
}

fn value(mut m: MirMod, bb: i64, op: i64, ty: i64, sub: i64, src: i64, imm: i64) -> i64 {
    let dst = mir_new_vreg(mut m, ty)
    let _ = mir_emit(mut m, bb, op, ty, sub, dst, src, -1, -1, imm)
    dst
}

test "AArch64 ELF module codegen links verified MIR with TLS, calls and a global string pointer" {
    var m = mir_new()
    let _ = mir_add_ext_sym(mut m, "dead_import") // no actual call, still static
    let ro = mir_intern_str(mut m, "A")
    let global = mir_add_global_ro(mut m, "letter", 8, ro)

    let init = mir_add_fn(mut m, "init", 4, MT_VOID, 0)
    let first = mir_add_bb(mut m, init)
    let argc = value(mut m, first, MOP_ARG, MT_I64, 0, -1, 0)
    let _ = value(mut m, first, MOP_ARG, MT_PTR, 0, -1, 1)
    let _ = value(mut m, first, MOP_ARG, MT_PTR, 0, -1, 2)
    let tls = value(mut m, first, MOP_ARG, MT_PTR, 0, -1, 3)
    let _ = mir_emit(mut m, first, MOP_STORE, MT_VOID, MW_I64, -1, tls, argc, -1, 56)
    let _ = mir_emit(mut m, first, MOP_RET, MT_VOID, 0, -1, -1, -1, -1, 0)

    let lookup = mir_add_fn(mut m, "lookup", 0, MT_I64, 0)
    let block = mir_add_bb(mut m, lookup)
    let addr = value(mut m, block, MOP_CONST_GLOBAL, MT_PTR, 0, -1, global)
    let ptr = value(mut m, block, MOP_LOAD, MT_PTR, MW_I64, addr, 0)
    let letter = value(mut m, block, MOP_LOAD, MT_I64, MW_U8, ptr, 0)
    let _ = mir_emit(mut m, block, MOP_RET, MT_VOID, 0, -1, letter, -1, -1, 0)

    let main = mir_add_fn(mut m, "main", 0, MT_I64, 0)
    let bb = mir_add_bb(mut m, main)
    let ch = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit_call(mut m, bb, MOP_CALL, MT_I64, ch, -1, lookup, Vec[i64].new())
    let tp = value(mut m, bb, MOP_THREAD_PTR, MT_PTR, 0, -1, 0)
    let count = value(mut m, bb, MOP_LOAD, MT_I64, MW_I64, tp, 56)
    let sum = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, bb, MOP_ADD, MT_I64, 0, sum, count, ch, -1, 0)
    let _ = mir_emit(mut m, bb, MOP_RET, MT_VOID, 0, -1, sum, -1, -1, 0)

    let err = mir_verify(m)
    assert(str.len(err) == 0, err)
    let path = temp_path()
    let size = arm64_elf_codegen_module(m, main, init, path)
    assert size > 0 && fs.file_size(path) == size
    assert fs.read_bytes(path).read_u16_le(56) == 4
    run_image(path, 68, "")
}

fn external(mut m: MirMod, bb: i64, name: str, args: Vec[i64]) -> i64 {
    let sym = mir_add_ext_sym(mut m, name)
    let dst = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit_call(mut m, bb, MOP_CALL_EXT, MT_I64, dst, -1, sym, args)
    dst
}

fn dynamic_module(musl: bool) -> MirMod {
    var m = mir_new()
    let _ = mir_add_ext_sym(mut m, "unused")
    let libc = mir_intern_str(mut m, if musl { "libc.so" } else { "libc.so.6" })
    let symbol = mir_intern_str(mut m, "strlen")
    let msg = mir_intern_str(mut m, "hello")
    let global = mir_add_global_ro(mut m, "message", 8, msg)
    let buf = mir_add_global(mut m, "buffer", 131072, 0)

    let init = mir_add_fn(mut m, "init", 4, MT_VOID, 0)
    let first = mir_add_bb(mut m, init)
    let argc = value(mut m, first, MOP_ARG, MT_I64, 0, -1, 0)
    let _ = value(mut m, first, MOP_ARG, MT_PTR, 0, -1, 1)
    let _ = value(mut m, first, MOP_ARG, MT_PTR, 0, -1, 2)
    let tls = value(mut m, first, MOP_ARG, MT_PTR, 0, -1, 3)
    let _ = mir_emit(mut m, first, MOP_SET_THREAD_PTR, MT_VOID, 0, -1, tls, -1, -1, 0)
    let _ = mir_emit(mut m, first, MOP_STORE, MT_VOID, MW_I64, -1, tls, argc, -1, 56)
    let _ = mir_emit(mut m, first, MOP_RET, MT_VOID, 0, -1, -1, -1, -1, 0)

    let main = mir_add_fn(mut m, "main", 0, MT_I64, 0)
    let bb = mir_add_bb(mut m, main)
    var args = Vec[i64].new()
    args.push(value(mut m, bb, MOP_CONST_STR, MT_PTR, 0, -1, libc))
    args.push(value(mut m, bb, MOP_CONST_I64, MT_I64, 0, -1, 2)) // RTLD_NOW
    let lib_handle = external(mut m, bb, "dlopen", args)
    args.clear()
    args.push(lib_handle)
    args.push(value(mut m, bb, MOP_CONST_STR, MT_PTR, 0, -1, symbol))
    let fnptr = external(mut m, bb, "dlsym", args)
    let addr = value(mut m, bb, MOP_CONST_GLOBAL, MT_PTR, 0, -1, global)
    args.clear()
    args.push(value(mut m, bb, MOP_LOAD, MT_PTR, MW_I64, addr, 0))
    let first_len = external(mut m, bb, "strlen", args)
    let second_len = external(mut m, bb, "strlen", args)
    let indirect = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit_call(mut m, bb, MOP_CALL_IND, MT_I64, indirect, fnptr, 0, args)
    let ptr = value(mut m, bb, MOP_CONST_GLOBAL, MT_PTR, 0, -1, buf)
    let _ = mir_emit(mut m, bb, MOP_STORE, MT_VOID, MW_I64, -1, ptr, indirect, -1, 131064)
    let last = value(mut m, bb, MOP_LOAD, MT_I64, MW_I64, ptr, 131064)
    let tp = value(mut m, bb, MOP_THREAD_PTR, MT_PTR, 0, -1, 0)
    let count = value(mut m, bb, MOP_LOAD, MT_I64, MW_I64, tp, 56)
    let a = mir_new_vreg(mut m, MT_I64)
    let b = mir_new_vreg(mut m, MT_I64)
    let sum = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, bb, MOP_ADD, MT_I64, 0, a, first_len, second_len, -1, 0)
    let _ = mir_emit(mut m, bb, MOP_ADD, MT_I64, 0, b, last, count, -1, 0)
    let _ = mir_emit(mut m, bb, MOP_ADD, MT_I64, 0, sum, a, b, -1, 0)
    let _ = mir_emit(mut m, bb, MOP_RET, MT_VOID, 0, -1, sum, -1, -1, 0)
    m
}

fn vaddr_to_off(elf: Bytes, vaddr: i64) -> i64 {
    let phnum = elf.read_u16_le(56)
    var i = 0
    while i < phnum {
        let ph = 64 + i * 56
        if elf.read_u32_le(ph) == 1 {
            let off = elf.read_u64_le(ph + 8)
            let va = elf.read_u64_le(ph + 16)
            let filesz = elf.read_u64_le(ph + 32)
            if vaddr >= va && vaddr < va + filesz {
                return off + (vaddr - va)
            }
        }
        i += 1
    }
    assert(false, "vaddr not covered by any PT_LOAD")
    0
}

fn check_dynamic(musl: bool) with fs.Read + fs.Write {
    let m = dynamic_module(musl)
    let err = mir_verify(m)
    assert(str.len(err) == 0, err)
    let path = temp_path()
    let size = arm64_elf_codegen_module_ex(m, 1, 0, path, musl)
    let elf = fs.read_bytes(path)
    assert size > 0 && size == elf.len()
    assert elf.read_u16_le(56) == 8
    assert elf.read_u32_le(64) == 6 // PT_PHDR precedes PT_INTERP and PT_LOAD
    assert elf.read_u32_le(120) == 3
    let interp = if musl { "/lib/ld-musl-aarch64.so.1" } else { "/lib/ld-linux-aarch64.so.1" }
    let off = elf.read_u64_le(128)
    assert elf.read_u64_le(152) == str.len(interp) + 1
    assert elf.slice_copy(off, str.len(interp)).to_str() == interp
    assert elf[off + str.len(interp)] == 0
    let dyn_ph = 64 + 5 * 56
    assert elf.read_u32_le(dyn_ph) == 2
    assert elf.read_u32_le(dyn_ph + 56) == 7 // PT_TLS
    assert elf.read_u32_le(dyn_ph + 112) == 0x6474E551
    // Verify packed file offsets: no 64 KiB page gap wasted on disk, while keeping
    // distinct 64 KiB virtual pages and p_offset % 65536 == p_vaddr % 65536.
    assert elf.len() < 16384
    var pi = 2
    var prev_vpage = -1
    while pi < 5 {
        let ph = 64 + pi * 56
        assert elf.read_u32_le(ph) == 1
        let po = elf.read_u64_le(ph + 8)
        let pv = elf.read_u64_le(ph + 16)
        assert((po & 65535) == (pv & 65535))
        let vp = pv >> 16
        assert vp > prev_vpage
        prev_vpage = (pv + elf.read_u64_le(ph + 40) - 1) >> 16
        pi += 1
    }
    var tags = Vec[i64].zeroed(24)
    var p = elf.read_u64_le(dyn_ph + 8)
    var needed = Vec[i64].new()
    while elf.read_u64_le(p) != 0 {
        let tag = elf.read_u64_le(p)
        tags[tag] = elf.read_u64_le(p + 8)
        if tag == 1 { needed.push(tags[tag]) }
        p += 16
    }
    assert needed.len() == (if musl { 1 } else { 2 })
    let strings = vaddr_to_off(elf, tags[5])
    let libc = if musl { "libc.so" } else { "libc.so.6" }
    assert elf.slice_copy(strings + needed[0], str.len(libc)).to_str() == libc
    assert elf[strings + needed[0] + str.len(libc)] == 0
    if !musl { assert elf.slice_copy(strings + needed[1], 10).to_str() == "libdl.so.2" }
    assert tags[9] == 24 && tags[20] == 7 && tags[2] == 3 * 24 // three JUMP_SLOT relocations
    let got = tags[3]
    let got_off = vaddr_to_off(elf, got)
    let plt = elf.read_u64_le(got_off + 24)
    assert elf.read_u32_le(vaddr_to_off(elf, plt)) == 0xA9BF7BF0 // PLT0 saves x16 and LR
    let rela_off = vaddr_to_off(elf, tags[23])
    let sym_off = vaddr_to_off(elf, tags[6])
    var i = 0
    while i < 3 {
        let rela = rela_off + i * 24
        assert elf.read_u64_le(rela) == got + 24 + i * 8
        assert elf.read_u64_le(got_off + 24 + i * 8) == plt
        assert elf.read_u64_le(rela + 8) == (((i + 1) << 32) | 1026)
        assert elf.read_u64_le(rela + 16) == 0
        let sym = sym_off + (i + 1) * 24
        let name = strings + elf.read_u32_le(sym)
        let expected = if i == 0 { "dlopen" } else if i == 1 { "dlsym" } else { "strlen" }
        assert elf.slice_copy(name, str.len(expected)).to_str() == expected
        i += 1
    }
    // Set QEMU_LD_PREFIX to an AArch64 sysroot to run these on another arch.
    let prefix = if sys.arch() == "aarch64" { "" } else { sys.env("QEMU_LD_PREFIX") }
    if fs.exists(prefix + interp) {
        run_image(path, 18, "") // 3 * strlen("hello") + argc
    } else {
        let _ = fs.remove(path)
        println("  skipped execution (missing " + interp + ")")
    }
}

test "AArch64 ELF resolves dlopen, dlsym and repeated calls alongside glibc TLS" {
    check_dynamic(false)
}

test "AArch64 ELF supports musl's loader and integrated libdl" {
    check_dynamic(true)
}
