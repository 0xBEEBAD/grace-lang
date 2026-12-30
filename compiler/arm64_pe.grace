//! Direct Windows ARM64 PE32+ linker. Share section layout, import grouping
//! and base relocations with the AMD64 linker. Code uses only PC-relative
//! branches and ADRP pairs, so only initialized pointers need DIR64 fixups.

use std.fs
use std.io
use std.str
use compiler.mir.*
use compiler.arm64_enc.*
use compiler.arm64_isel.{arm64_codegen}
use compiler.pe_linker.{PAGE, MAX_IMAGE, REL_PC32_IAT, align_up, collect_calls,
    emit_imports, valid_ro, layout_globals, emit_data, emit_relocs, image}

const IMAGE_FILE_MACHINE_ARM64: i64 = 0xaa64

fn startup_args(mut a: Arm64Asm) {
    // The Windows runtime reads the command line and environment itself.
    a64_mov(mut a, 0, 31)
    a64_mov(mut a, 1, 31)
    a64_mov(mut a, 2, 31)
    a64_addr(mut a, 28, 31, 0)
    a64_mov(mut a, 3, 28)
}

fn emit_start(mut a: Arm64Asm, entry: i64, init: i64, returns_void: bool) {
    a64_emit(mut a, 0xA9BF7BFD) // stp fp, lr, [sp, #-16]!
    a64_addr(mut a, 29, 31, 0)
    a64_addr(mut a, 3, 31, -64)
    a64_emit(mut a, 0x927AE463) // and x3, x3, #-64
    a64_addr(mut a, 31, 3, 0)
    var i = 0
    while i < 4 {
        a64_emit(mut a, 0xA9007FFF | (i << 16)) // stp xzr, xzr, [sp, #16*i]
        i += 1
    }
    if init >= 0 {
        startup_args(mut a)
        a64_call(mut a, init, false, false)
    }
    startup_args(mut a)
    a64_call(mut a, entry, false, false)
    if returns_void { a64_mov_imm(mut a, 0, 0) }
    a64_call(mut a, A64_PE_EXIT, true, false) // ExitProcess consumes w0
    a64_emit(mut a, 0xD4200000) // brk #0
}

// The getter returns the address immediately after its RET. CreateThread
// supplies the join record in x0. Keep Windows' x18 untouched and preserve
// its nonvolatile x28 while the worker uses x28 as the Grace thread pointer.
fn emit_thread_start(mut a: Arm64Asm) {
    a64_emit(mut a, 0x10000040) // adr x0, .+8
    a64_emit(mut a, 0xD65F03C0)
    a64_emit(mut a, 0xA9BE7BFD) // stp fp, lr, [sp, #-32]!
    a64_addr(mut a, 29, 31, 0)
    a64_mem(mut a, true, MW_I64, 28, 31, 16)
    a64_addr(mut a, 28, 0, 40)
    a64_mem(mut a, false, MW_I64, 16, 0, 32)
    a64_emit(mut a, 0xD63F0200) // blr x16
    a64_mem(mut a, false, MW_I64, 28, 31, 16)
    a64_emit(mut a, 0xA8C27BFD) // ldp fp, lr, [sp], #32
    a64_emit(mut a, 0xD65F03C0)
}

// Fixed-arity Win32 calls already use the selector's AAPCS64 layout,
// including independent GP/FP registers and eight-byte scalar stack slots.
// A tail branch through IP0 preserves LR, SP and every argument register.
fn emit_import(mut a: Arm64Asm, id: i64) {
    a64_symbol(mut a, 16, REL_PC32_IAT, id, 0)
    a64_mem(mut a, false, MW_I64, 16, 16, 0)
    a64_emit(mut a, 0xD61F0200) // br x16
}

fn patch_code(mut a: Arm64Asm, m: MirMod, text_len: i64, ro_rva: i64, globals: Vec[i64],
              thunks: Vec[i64], slots: Vec[i64], exit_id: i64) -> bool {
    var i = 0
    while i < a.rel_pos.len() {
        let pos = a.rel_pos[i]
        let id = a.rel_sym[i]
        var kind = a.rel_kind[i]
        var target = 0
        if kind == A64_REL_CALL || kind == A64_REL_FN {
            if id < 0 || id >= a.fn_offs.len() || id >= m.fn_names.len() ||
               a.fn_offs[id] < 0 || a.fn_offs[id] >= text_len || (a.fn_offs[id] & 3) != 0 { return false }
            target = PAGE + a.fn_offs[id]
        } else if kind == A64_REL_RO {
            if !valid_ro(m, id) { return false }
            target = ro_rva + m.ro_offs[id]
        } else if kind == A64_REL_GLOB {
            if id < 0 || id >= globals.len() { return false }
            target = globals[id]
        } else if kind == A64_REL_EXT {
            target = thunks[if id == A64_PE_EXIT { exit_id } else { id }]
        } else if kind == REL_PC32_IAT {
            target = slots[id]
            kind = A64_REL_GLOB // ADRP + ADD of the loader-filled IAT slot
        } else { return false }
        let addend = a.rel_addend[i]
        if target <= 0 || addend < -target || addend > MAX_IMAGE - target ||
           !a64_patch_reloc(mut a.code, pos, kind, PAGE + pos, target + addend) { return false }
        i += 1
    }
    true
}

fn link_error(mut a: Arm64Asm, msg: str) -> Bytes {
    a.error = msg
    Bytes.new()
}

/// Append startup and import stubs to the selected code and patch it in
/// place. On failure return an empty buffer with a diagnostic in a.error.
pub fn arm64_pe_link_bytes(m: MirMod, mut a: Arm64Asm, entry_fn: i64, init_fn: i64) -> Bytes {
    if !a64_fix_labels(mut a) { return Bytes.new() }
    let text_len = a.code.len()
    if text_len == 0 || (text_len & 3) != 0 || entry_fn < 0 || entry_fn >= m.fn_ret_ty.len() ||
       init_fn < -1 || init_fn >= m.fn_names.len() { return link_error(mut a, "invalid code or entry point") }
    let nrel = a.rel_pos.len()
    if a.rel_kind.len() != nrel || a.rel_sym.len() != nrel || a.rel_addend.len() != nrel {
        return link_error(mut a, "inconsistent relocation table")
    }
    let n = m.ext_syms.len()
    let exit_id = m.ext_sym_map.get_or("ExitProcess", n)
    var sites = Vec[i64].zeroed(n)
    if n > 0 && !collect_calls(m, mut sites) { return link_error(mut a, "invalid import signature") }
    var thunks = Vec[i64].zeroed(n + 1)
    thunks[exit_id] = -1
    var i = 0
    while i < nrel {
        let kind = a.rel_kind[i]
        let pos = a.rel_pos[i]
        let width = if kind == A64_REL_CALL || kind == A64_REL_EXT { 4 } else { 8 }
        if pos < 0 || pos > text_len - width || (pos & 3) != 0 || kind == REL_PC32_IAT {
            return link_error(mut a, "invalid code relocation")
        }
        let id = a.rel_sym[i]
        if kind == A64_REL_EXT && id != A64_PE_EXIT {
            if id < 0 || id >= n || sites[id] == 0 { return link_error(mut a, "invalid import") }
            thunks[id] = -1
        }
        i += 1
    }

    let start = PAGE + text_len
    emit_start(mut a, entry_fn, init_fn, m.fn_ret_ty[entry_fn] == MT_VOID)
    i = 0
    while i <= n {
        if thunks[i] == -1 {
            let name = if i == n { "ExitProcess" } else { m.ext_syms.get(i) }
            if str.len(name) == 0 || str.count_byte(name, 0) != 0 { return link_error(mut a, "invalid import name") }
            thunks[i] = PAGE + a.code.len()
            if str.eq(name, "grace_win_thread_start") {
                if m.in_aux_len[sites[i] - 1] != 0 { return link_error(mut a, "invalid thread getter signature") }
                emit_thread_start(mut a)
            } else { emit_import(mut a, i) }
        }
        i += 1
    }

    let ro_rva = align_up(PAGE + a.code.len(), PAGE)
    if ro_rva + m.rodata.len() > MAX_IMAGE { return link_error(mut a, "image too large") }
    var ro = Bytes.with_capacity(m.rodata.len() + 128 + n * 64)
    ro.push_bytes(m.rodata)
    var slots = Vec[i64].zeroed(n + 1)
    let imports = emit_imports(m.ext_syms, a.rel_kind, a.rel_sym, nrel, mut ro, ro_rva, mut slots)
    let data_rva = align_up(ro_rva + ro.len(), PAGE)
    var globals = Vec[i64].zeroed(m.glob_sizes.len())
    let size = layout_globals(m, data_rva, mut globals)
    if size < 0 { return link_error(mut a, "invalid global layout") }
    if !patch_code(mut a, m, text_len, ro_rva, globals, thunks, slots, exit_id) {
        return link_error(mut a, "invalid or out-of-range relocation")
    }
    var data = Bytes.new()
    var fixes = Vec[i64].new()
    if !emit_data(m, globals, ro_rva, data_rva, mut data, mut fixes) {
        return link_error(mut a, "invalid global initializer")
    }
    let exe = image(a.code, start, ro, ro_rva, imports, data, data_rva, size, emit_relocs(fixes), IMAGE_FILE_MACHINE_ARM64)
    if exe.len() == 0 { return link_error(mut a, "image too large") }
    exe
}

/// Write a standalone Windows ARM64 executable and return its size or zero.
pub fn arm64_pe_codegen_module(m: MirMod, entry_fn: i64, init_fn: i64, out_path: str) -> i64 with fs.Write {
    var a = arm64_new()
    a.windows = true
    if !arm64_codegen(mut a, m, false) {
        io.eprintln("error: Windows ARM64 code generation failed: " + a.error)
        return 0
    }
    let exe = arm64_pe_link_bytes(m, mut a, entry_fn, init_fn)
    if exe.len() == 0 {
        io.eprintln("error: ARM64 PE: " + a.error)
        return 0
    }
    let parent = fs.path_parent(out_path)
    if str.len(parent) > 0 && !fs.mkdir_all(parent) { return 0 }
    if !fs.write_bytes(out_path, exe) { return 0 }
    exe.len()
}
