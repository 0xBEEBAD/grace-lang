// Linux AArch64 ELF64. Only live external calls require a dynamic loader.
// All local addresses are resolved here, including the two calls in _start.
use std.fs
use std.io
use std.str
use compiler.mir.*
use compiler.arm64_enc.*
use compiler.arm64_isel.*

const BASE: i64 = 0x400000
// Separate permissions even on Linux kernels with 16 KiB or 64 KiB pages.
const PAGE: i64 = 65536
const PLT_HEADER: i64 = 32
const PLT_ENTRY: i64 = 16
const PLT_ENTRY_ANDROID: i64 = 12

fn align_up(n: i64, alignment: i64) -> i64 {
    (n + alignment - 1) & -alignment
}

fn pad_to(mut elf: Bytes, end: i64) {
    if end > elf.len() { elf.push_bytes(Bytes.zeroed(end - elf.len())) }
}

fn next_vdelta(base: i64, prev_last_vpage: i64, prev_vdelta: i64, seg_off: i64) -> i64 {
    let cand_vpage = (base + seg_off + prev_vdelta) & -PAGE
    if cand_vpage <= prev_last_vpage { return prev_vdelta + PAGE }
    prev_vdelta
}

fn segment(mut elf: Bytes, kind: i64, flags: i64, off: i64, vaddr: i64, filesz: i64, memsz: i64, alignment: i64) {
    elf.push_u32_le(kind)
    elf.push_u32_le(flags)
    elf.push_u64_le(off)
    elf.push_u64_le(vaddr)
    elf.push_u64_le(vaddr)
    elf.push_u64_le(filesz)
    elf.push_u64_le(memsz)
    elf.push_u64_le(alignment)
}

fn header(mut elf: Bytes, e_type: i64, entry: i64, phnum: i64) {
    elf.push_u32_le(0x464C457F) // ELF magic
    elf.push_u32_le(0x00010102) // ELFCLASS64, little endian, version 1, SysV
    elf.push_u64_le(0)
    elf.push_u16_le(e_type)     // ET_EXEC (2) or ET_DYN (3)
    elf.push_u16_le(183)        // EM_AARCH64
    elf.push_u32_le(1)
    elf.push_u64_le(entry)
    elf.push_u64_le(64)         // e_phoff
    elf.push_u64_le(0)          // e_shoff
    elf.push_u32_le(0)          // e_flags
    elf.push_u16_le(64)         // e_ehsize
    elf.push_u16_le(56)         // e_phentsize
    elf.push_u16_le(phnum)
    pad_to(mut elf, 64)
}

// x19 holds the kernel's initial SP across init, which can clobber x0..x3.
fn startup_args(mut s: Arm64Asm, dynamic: bool) {
    a64_mem(mut s, false, MW_I64, 0, 19, 0) // argc
    a64_addr(mut s, 1, 19, 8)              // argv
    a64_addr(mut s, 2, 19, 16)
    a64_emit(mut s, 0x8B000C42)            // envp = x2 + (argc << 3)
    a64_addr(mut s, 3, 31, 0)              // TLS at SP
    if dynamic {
        // The loader owns TPIDR_EL0. The executable's first TLS word follows
        // the 16-byte AArch64 thread control block on both glibc and musl.
        a64_emit(mut s, 0xD53BD051)        // mrs x17, tpidr_el0
        a64_mem(mut s, true, MW_I64, 3, 17, 16)
    } else {
        a64_emit(mut s, 0xD51BD043)        // msr tpidr_el0, x3
    }
}

fn startup(entry_fn: i64, init_fn: i64, returns_void: bool, dynamic: bool) -> Arm64Asm {
    var s = arm64_new()
    a64_mov(mut s, 29, 31)                 // terminate the frame chain
    a64_addr(mut s, 19, 31, 0)
    a64_addr(mut s, 3, 31, -64)
    a64_emit(mut s, 0x927AE463)            // and x3, x3, #-64
    a64_addr(mut s, 31, 3, 0)              // reserve TLS above all call frames
    // A module without a runtime initializer also gets clean TLS.
    var i = 0
    while i < 4 {
        a64_emit(mut s, 0xA9007FFF | (i << 16)) // stp xzr, xzr, [sp, #16*i]
        i += 1
    }
    if init_fn >= 0 {
        startup_args(mut s, dynamic)
        a64_call(mut s, init_fn, false, false)
    }
    startup_args(mut s, dynamic)
    a64_call(mut s, entry_fn, false, false)
    if returns_void { a64_mov_imm(mut s, 0, 0) }
    a64_mov_imm(mut s, 8, 94)              // SYS_exit_group(x0)
    a64_emit(mut s, 0xD4000001)            // svc #0
    a64_emit(mut s, 0xD4200000)            // brk #0
    s
}

// Android PIE startup keeps Grace TLS in x28 so Bionic's tpidr_el0 is untouched.
// Static PIEs with initialized rodata pointers self-relocate .data before init.
fn startup_android(
    entry_fn: i64, init_fn: i64, returns_void: bool, static_rel_count: i64,
    mut bias_pos: i64, mut reltab_pos: i64,
) -> Arm64Asm {
    var s = arm64_new()
    a64_mov(mut s, 29, 31)                 // terminate the frame chain
    a64_addr(mut s, 19, 31, 0)             // save kernel initial SP
    a64_addr(mut s, 3, 31, -64)
    a64_emit(mut s, 0x927AE463)            // and x3, x3, #-64
    a64_addr(mut s, 31, 3, 0)              // reserve aligned TLS above all call frames
    var i = 0
    while i < 4 {
        a64_emit(mut s, 0xA9007FFF | (i << 16)) // stp xzr, xzr, [sp, #16*i]
        i += 1
    }
    a64_mov(mut s, 28, 3)                  // x28 = main thread TLS
    if static_rel_count > 0 {
        bias_pos = s.code.len()
        a64_emit(mut s, 0x90000009)        // adrp x9, #0 (patched to load_bias)
        reltab_pos = s.code.len()
        a64_emit(mut s, 0x9000000A)        // adrp x10, reltab
        a64_emit(mut s, 0x9100014A)        // add  x10, x10, #lo12
        a64_mov_imm(mut s, 11, static_rel_count)
        a64_emit(mut s, 0xA8C1354C)        // ldp  x12, x13, [x10], #16
        a64_emit(mut s, 0x8B0D012E)        // add  x14, x9, x13
        a64_emit(mut s, 0xF82C692E)        // str  x14, [x9, x12]
        a64_emit(mut s, 0xD100056B)        // sub  x11, x11, #1
        a64_emit(mut s, 0xB5FFFF8B)        // cbnz x11, #-16
    }
    if init_fn >= 0 {
        a64_mem(mut s, false, MW_I64, 0, 19, 0) // argc
        a64_addr(mut s, 1, 19, 8)               // argv
        a64_addr(mut s, 2, 19, 16)
        a64_emit(mut s, 0x8B000C42)             // envp = x2 + (argc << 3)
        a64_mov(mut s, 3, 28)                   // tls
        a64_call(mut s, init_fn, false, false)
    }
    a64_mem(mut s, false, MW_I64, 0, 19, 0)
    a64_addr(mut s, 1, 19, 8)
    a64_addr(mut s, 2, 19, 16)
    a64_emit(mut s, 0x8B000C42)
    a64_mov(mut s, 3, 28)
    a64_call(mut s, entry_fn, false, false)
    if returns_void { a64_mov_imm(mut s, 0, 0) }
    a64_mov_imm(mut s, 8, 94)              // SYS_exit_group(x0)
    a64_emit(mut s, 0xD4000001)            // svc #0
    a64_emit(mut s, 0xD4200000)            // brk #0
    s
}

// AAPCS64 uses IP0 (x16) for the slot address and IP1 (x17) for the
// destination. ADRP always counts 4 KiB pages, independent of PAGE.
fn plt_jump(mut elf: Bytes, base: i64, slot_vaddr: i64) -> bool {
    let pc_vaddr = base + elf.len()
    let pages = (slot_vaddr >> 12) - (pc_vaddr >> 12)
    if pages < 0 || pages >= 1048576 { return false }
    let lo = slot_vaddr & 4095
    elf.push_u32_le(0x90000010 | ((pages & 3) << 29) | ((pages >> 2) << 5)) // adrp x16
    elf.push_u32_le(0xF9400211 | ((lo >> 3) << 10)) // ldr x17, [x16, #lo]
    elf.push_u32_le(0x91000210 | (lo << 10))        // add x16, x16, #lo
    elf.push_u32_le(0xD61F0220)                     // br x17
    true
}

fn emit_plt(mut elf: Bytes, base: i64, got_vaddr: i64, count: i64) -> bool {
    // PLT0 saves the unresolved slot address and LR for ld.so's resolver.
    elf.push_u32_le(0xA9BF7BF0) // stp x16, x30, [sp, #-16]!
    if !plt_jump(mut elf, base, got_vaddr + 16) { return false }
    var i = 0
    while i < 3 { elf.push_u32_le(0xD503201F); i += 1 } // nop
    i = 0
    while i < count {
        if !plt_jump(mut elf, base, got_vaddr + 24 + i * 8) { return false }
        i += 1
    }
    true
}

// Android Bionic always binds eagerly (DF_BIND_NOW), so omit dead PLT0 and
// emit direct 3-instruction 12-byte GOT stubs matching Mach-O __stubs.
fn emit_plt_android(mut elf: Bytes, base: i64, got_vaddr: i64, count: i64) -> bool {
    var i = 0
    while i < count {
        let slot_vaddr = got_vaddr + 24 + i * 8
        let pc_vaddr = base + elf.len()
        let pages = (slot_vaddr >> 12) - (pc_vaddr >> 12)
        if pages < 0 || pages >= 1048576 { return false }
        let lo = slot_vaddr & 4095
        elf.push_u32_le(0x90000010 | ((pages & 3) << 29) | ((pages >> 2) << 5)) // adrp x16
        elf.push_u32_le(0xF9400210 | ((lo >> 3) << 10)) // ldr x16, [x16, #lo]
        elf.push_u32_le(0xD61F0200)                     // br x16
        i += 1
    }
    true
}

fn dyn_entry(mut buf: Bytes, tag: i64, value: i64) {
    buf.push_u64_le(tag)
    buf.push_u64_le(value)
}

fn dyn_string(mut buf: Bytes, name: str) -> i64 {
    let off = buf.len()
    buf.push_str(name)
    buf.push(0)
    off
}

// Raw clone would share the caller's libc thread pointer. Supply the Linux
// runtime with callable PLT addresses only if it uses threads and the image
// already needs a loader. Static images keep the zero-valued hooks.
fn bind_thread_hook(m: MirMod, mut imports: StrVec, mut values: Vec[i64], name: str, base: i64,
                    plt: i64, plt_hdr: i64, plt_ent: i64) -> i64 {
    let id = m.glob_name_map.get_or("gm_std_rt_ulinux__g_linux_" + name, -1)
    if id < 0 { return -1 }
    var i = 0
    while i < imports.len() && !str.eq(imports.get(i), name) { i += 1 }
    if i == imports.len() { imports.push(name) }
    values[id] = base + plt + plt_hdr + i * plt_ent
    id
}

fn a64_normalize_lib(name: str) -> str {
    if str.contains(name, "/") || str.contains(name, ".so") { return str.concat(name, "") }
    if str.starts_with(name, "lib") { return str.concat(name, ".so") }
    str.concat("lib", str.concat(name, ".so"))
}

fn dyn_needed_uniq(mut rw: Bytes, mut strings: Bytes, mut seen: StrVec, name: str) {
    if str.len(name) == 0 { return }
    var i = 0
    while i < seen.len() {
        if str.eq(seen.get(i), name) { return }
        i += 1
    }
    seen.push(name)
    dyn_entry(mut rw, 1, dyn_string(mut strings, name))
}

// Append read-only loader metadata after the program's constants and put
// .dynamic and .got.plt before its writable globals. Return the GOT vaddr.
fn dynamic_tables(mut ro: Bytes, mut rw: Bytes, imports: StrVec, link_libs: StrVec, musl: bool,
                  interp: str, off: i64, ro_vdelta: i64, plt: i64) -> i64 {
    let n = imports.len()
    let _ = dyn_string(mut ro, interp)
    pad_to(mut ro, align_up(off + ro.len(), 4) - off)
    let hash = off + ro.len()
    // All symbols are undefined imports. A single SysV hash bucket chains
    // the entire table without any exported definitions to look up.
    ro.push_u32_le(1)
    ro.push_u32_le(n + 1)
    ro.push_u32_le(1)
    ro.push_u32_le(0) // STN_UNDEF
    var i = 1
    while i < n { ro.push_u32_le(i + 1); i += 1 }
    ro.push_u32_le(0)

    var strings = Bytes.new()
    strings.push(0)
    var seen_libs = StrVec.with_capacity(8)
    // DT_NEEDED. musl implements the loader and pthread APIs in libc.
    if musl {
        dyn_needed_uniq(mut rw, mut strings, mut seen_libs, "libc.so")
    } else {
        dyn_needed_uniq(mut rw, mut strings, mut seen_libs, "libc.so.6")
        dyn_needed_uniq(mut rw, mut strings, mut seen_libs, "libdl.so.2")
        for name in imports {
            if str.starts_with(name, "pthread_") {
                dyn_needed_uniq(mut rw, mut strings, mut seen_libs, "libpthread.so.0")
                break
            }
        }
    }
    var li = 0
    while li < link_libs.len() {
        dyn_needed_uniq(mut rw, mut strings, mut seen_libs, a64_normalize_lib(link_libs.get(li)))
        li += 1
    }
    pad_to(mut ro, align_up(off + ro.len(), 8) - off)
    let symtab = off + ro.len()
    pad_to(mut ro, ro.len() + 24) // null Elf64_Sym
    i = 0
    while i < n {
        ro.push_u32_le(dyn_string(mut strings, imports.get(i)))
        ro.push_u32_le(0x12) // STB_GLOBAL | STT_FUNC, STV_DEFAULT, SHN_UNDEF
        ro.push_u64_le(0)
        ro.push_u64_le(0)
        i += 1
    }
    let strtab = off + ro.len()
    ro.push_bytes(strings)
    pad_to(mut ro, align_up(off + ro.len(), 8) - off)
    let rela = off + ro.len()
    let ro_end = rela + n * 24 + 8 // .rela.plt then one TLS word
    let ro_last_vpage = (BASE + ro_end - 1 + ro_vdelta) & -PAGE
    let rw_off = align_up(ro_end, 16)
    let rw_vdelta = next_vdelta(BASE, ro_last_vpage, ro_vdelta, rw_off)
    let rw_vaddr = BASE + rw_off + rw_vdelta

    dyn_entry(mut rw, 4, BASE + hash + ro_vdelta)    // DT_HASH
    dyn_entry(mut rw, 5, BASE + strtab + ro_vdelta)  // DT_STRTAB
    dyn_entry(mut rw, 6, BASE + symtab + ro_vdelta)  // DT_SYMTAB
    dyn_entry(mut rw, 10, strings.len())             // DT_STRSZ
    dyn_entry(mut rw, 11, 24)                        // DT_SYMENT
    dyn_entry(mut rw, 9, 24)                         // DT_RELAENT
    dyn_entry(mut rw, 2, n * 24)                     // DT_PLTRELSZ
    dyn_entry(mut rw, 20, 7)                         // DT_PLTREL = DT_RELA
    dyn_entry(mut rw, 23, BASE + rela + ro_vdelta)   // DT_JMPREL
    let got_vaddr = rw_vaddr + rw.len() + 32         // two remaining Elf64_Dyn entries
    dyn_entry(mut rw, 3, got_vaddr)                  // DT_PLTGOT
    dyn_entry(mut rw, 0, 0)                          // DT_NULL
    rw.push_u64_le(rw_vaddr)                         // _DYNAMIC
    rw.push_u64_le(0)                                // link_map
    rw.push_u64_le(0)                                // resolver
    i = 0
    while i < n {
        ro.push_u64_le(got_vaddr + 24 + i * 8)
        ro.push_u64_le(((i + 1) << 32) | 1026) // R_AARCH64_JUMP_SLOT
        ro.push_u64_le(0)
        rw.push_u64_le(BASE + plt) // unresolved slots all enter PLT0
        i += 1
    }
    ro.push_u64_le(0) // PT_TLS initialization image
    got_vaddr
}

// Android Bionic PIE dynamic tables (base = 0, BIND_NOW, DF_1_PIE, R_AARCH64_RELATIVE).
// Reserves `dyn_rel_count * 24` bytes at `rela_dyn_off` for .data pointer relocations
// once global virtual addresses are known.
fn dynamic_tables_android(
    mut ro: Bytes, mut rw: Bytes, imports: StrVec, link_libs: StrVec,
    interp: str, off: i64, ro_vdelta: i64, dyn_rel_count: i64,
    mut rela_dyn_off: i64, mut dyn_size: i64,
) -> i64 {
    let n = imports.len()
    let _ = dyn_string(mut ro, interp)
    pad_to(mut ro, align_up(off + ro.len(), 4) - off)
    let hash = off + ro.len()
    ro.push_u32_le(1)
    ro.push_u32_le(n + 1)
    ro.push_u32_le(if n > 0 { 1 } else { 0 })
    ro.push_u32_le(0) // STN_UNDEF
    var i = 1
    while i < n { ro.push_u32_le(i + 1); i += 1 }
    if n > 0 { ro.push_u32_le(0) }

    var strings = Bytes.new()
    strings.push(0)
    var seen_libs = StrVec.with_capacity(8)
    // Android Bionic includes pthreads in libc.so and dynamic loading in libdl.so.
    dyn_needed_uniq(mut rw, mut strings, mut seen_libs, "libc.so")
    dyn_needed_uniq(mut rw, mut strings, mut seen_libs, "libdl.so")
    var li = 0
    while li < link_libs.len() {
        dyn_needed_uniq(mut rw, mut strings, mut seen_libs, a64_normalize_lib(link_libs.get(li)))
        li += 1
    }
    pad_to(mut ro, align_up(off + ro.len(), 8) - off)
    let symtab = off + ro.len()
    pad_to(mut ro, ro.len() + 24) // null Elf64_Sym
    i = 0
    while i < n {
        ro.push_u32_le(dyn_string(mut strings, imports.get(i)))
        ro.push_u32_le(0x12) // STB_GLOBAL | STT_FUNC, STV_DEFAULT, SHN_UNDEF
        ro.push_u64_le(0)
        ro.push_u64_le(0)
        i += 1
    }
    let strtab = off + ro.len()
    ro.push_bytes(strings)
    pad_to(mut ro, align_up(off + ro.len(), 8) - off)
    let rela_dyn = off + ro.len()
    rela_dyn_off = rela_dyn
    if dyn_rel_count > 0 {
        pad_to(mut ro, ro.len() + dyn_rel_count * 24)
    }
    let rela_plt = off + ro.len()
    let ro_end = rela_plt + n * 24
    let ro_last_vpage = (ro_end - 1 + ro_vdelta) & -PAGE
    let rw_off = align_up(ro_end, 16)
    let rw_vdelta = next_vdelta(0, ro_last_vpage, ro_vdelta, rw_off)
    let rw_vaddr = rw_off + rw_vdelta

    dyn_entry(mut rw, 30, 8)                              // DT_FLAGS = DF_BIND_NOW
    dyn_entry(mut rw, 0x6FFFFFFB, 1)                      // DT_FLAGS_1 = DF_1_NOW (API 21+ warning-free)
    dyn_entry(mut rw, 4, hash + ro_vdelta)                // DT_HASH
    dyn_entry(mut rw, 5, strtab + ro_vdelta)              // DT_STRTAB
    dyn_entry(mut rw, 6, symtab + ro_vdelta)              // DT_SYMTAB
    dyn_entry(mut rw, 10, strings.len())                  // DT_STRSZ
    dyn_entry(mut rw, 11, 24)                             // DT_SYMENT
    if dyn_rel_count > 0 || n > 0 {
        dyn_entry(mut rw, 9, 24)                          // DT_RELAENT
    }
    if dyn_rel_count > 0 {
        dyn_entry(mut rw, 7, rela_dyn + ro_vdelta)        // DT_RELA
        dyn_entry(mut rw, 8, dyn_rel_count * 24)          // DT_RELASZ
        dyn_entry(mut rw, 0x6FFFFFF9, dyn_rel_count)      // DT_RELACOUNT
    }
    var pltgot_patch = -1
    if n > 0 {
        dyn_entry(mut rw, 2, n * 24)                      // DT_PLTRELSZ
        dyn_entry(mut rw, 20, 7)                          // DT_PLTREL = DT_RELA
        dyn_entry(mut rw, 23, rela_plt + ro_vdelta)       // DT_JMPREL
        pltgot_patch = rw.len() + 8
        dyn_entry(mut rw, 3, 0)                           // DT_PLTGOT (patched below)
    }
    dyn_entry(mut rw, 0, 0)                               // DT_NULL
    dyn_size = rw.len()
    let got_vaddr = rw_vaddr + dyn_size
    if pltgot_patch >= 0 {
        rw.write_u64_le(pltgot_patch, got_vaddr)
    }
    if n > 0 {
        rw.push_u64_le(rw_vaddr)                          // _DYNAMIC
        rw.push_u64_le(0)                                 // link_map
        rw.push_u64_le(0)                                 // resolver
        i = 0
        while i < n {
            ro.push_u64_le(got_vaddr + 24 + i * 8)
            ro.push_u64_le(((i + 1) << 32) | 1026)        // R_AARCH64_JUMP_SLOT
            ro.push_u64_le(0)
            rw.push_u64_le(0)                             // eagerly bound by linker64
            i += 1
        }
    }
    got_vaddr
}

fn valid_ro(m: MirMod, id: i64) -> bool {
    id >= 0 && id < m.ro_offs.len() && m.ro_offs[id] >= 0 && m.ro_offs[id] < m.rodata.len()
}

// Append one code buffer and patch its copy in the ELF. The input buffers
// remain reusable. Both _start and the selected functions use MIR symbol IDs.
fn append_code(mut elf: Bytes, part: Arm64Asm, m: MirMod, a: Arm64Asm, base: i64,
               text: i64, ro: i64, globals: Vec[i64], plt: i64, plt_hdr: i64, plt_ent: i64, slots: Vec[i64]) -> str {
    let count = part.rel_pos.len()
    let off = elf.len()
    elf.push_bytes(part.code)
    var i = 0
    while i < count {
        let pos = part.rel_pos[i]
        let kind = part.rel_kind[i]
        let sym = part.rel_sym[i]
        if pos < 0 || pos > part.code.len() - 4 { return "invalid relocation offset" }
        var target = 0
        if kind == A64_REL_CALL || kind == A64_REL_FN {
            if sym < 0 || sym >= m.fn_names.len() || sym >= a.fn_offs.len() || a.fn_offs[sym] < 0 ||
               a.fn_offs[sym] >= a.code.len() || (a.fn_offs[sym] & 3) != 0 {
                if sym >= 0 && sym < m.fn_names.len() { return "undefined function " + m.fn_names.get(sym) }
                return "invalid function ID " + str.from_i64(sym)
            }
            target = text + a.fn_offs[sym]
        } else if kind == A64_REL_RO {
            if !valid_ro(m, sym) { return "invalid rodata ID " + str.from_i64(sym) }
            target = ro + m.ro_offs[sym]
        } else if kind == A64_REL_GLOB {
            if sym < 0 || sym >= globals.len() { return "invalid global ID " + str.from_i64(sym) }
            target = globals[sym]
        } else if kind == A64_REL_EXT {
            target = plt + plt_hdr + (slots[sym] - 1) * plt_ent
        } else {
            return "unknown relocation kind " + str.from_i64(kind)
        }
        target += part.rel_addend[i]
        let site = off + pos
        if target < 0 || !a64_patch_reloc(mut elf, site, kind, base + site, target) {
            return "invalid or out-of-range relocation at file offset " + str.from_i64(site)
        }
        i += 1
    }
    ""
}

fn link_error(mut a: Arm64Asm, msg: str) -> Bytes {
    a.error = msg
    Bytes.new()
}

/// Link selected code, using the GNU interpreter only for live imports.
/// An empty result means linking failed with a diagnostic in a.error.
/// Pass -1 for init_fn in modules without a runtime.
pub fn arm64_elf_link_bytes(m: MirMod, mut a: Arm64Asm, entry_fn: i64, init_fn: i64) -> Bytes {
    arm64_elf_link_bytes_inner(m, mut a, entry_fn, init_fn, false, false)
}

/// For dynamic programs set a.dynamic_tls before instruction selection.
pub fn arm64_elf_link_bytes_ex(m: MirMod, mut a: Arm64Asm, entry_fn: i64, init_fn: i64, musl: bool) -> Bytes {
    arm64_elf_link_bytes_inner(m, mut a, entry_fn, init_fn, musl, false)
}

/// Link an Android AArch64 PIE executable (ET_DYN, 64 KiB page-aligned segments).
/// Static PIEs self-relocate .data; dynamic PIEs bind eagerly via /system/bin/linker64.
pub fn arm64_elf_link_bytes_android(m: MirMod, mut a: Arm64Asm, entry_fn: i64, init_fn: i64) -> Bytes {
    arm64_elf_link_bytes_inner(m, mut a, entry_fn, init_fn, false, true)
}

fn arm64_elf_link_bytes_inner(m: MirMod, mut a: Arm64Asm, entry_fn: i64, init_fn: i64, musl: bool, android: bool) -> Bytes {
    if !a64_fix_labels(mut a) { return Bytes.new() }
    if a.code.len() == 0 || (a.code.len() & 3) != 0 { return link_error(mut a, "empty or unaligned code") }
    if entry_fn < 0 || entry_fn >= m.fn_ret_ty.len() { return link_error(mut a, "invalid entry function") }
    if init_fn < -1 || init_fn >= m.fn_names.len() { return link_error(mut a, "invalid init function") }
    let n = m.glob_sizes.len()
    if m.glob_init_i64.len() != n || m.glob_ro_id.len() != n {
        return link_error(mut a, "inconsistent global table")
    }
    let count = a.rel_pos.len()
    if a.rel_kind.len() != count || a.rel_sym.len() != count || a.rel_addend.len() != count {
        return link_error(mut a, "inconsistent relocation table")
    }
    // Give each referenced import one PLT entry, even when called repeatedly.
    // The MIR symbol table can still contain calls removed by optimization.
    var slots = Vec[i64].zeroed(m.ext_syms.len())
    var imports = StrVec.new()
    var i = 0
    while i < count {
        if a.rel_kind[i] == A64_REL_EXT {
            let id = a.rel_sym[i]
            if id < 0 || id >= slots.len() { return link_error(mut a, "invalid external symbol ID") }
            if a.rel_addend[i] != 0 { return link_error(mut a, "invalid external call addend") }
            if slots[id] == 0 {
                let name = m.ext_syms.get(id)
                if str.len(name) == 0 { return link_error(mut a, "empty external symbol name") }
                imports.push(name)
                slots[id] = imports.len()
            }
        }
        i += 1
    }
    let base = if android { 0 } else { BASE }
    let e_type = if android { 3 } else { 2 }
    let dynamic = imports.len() > 0 || (android && m.link_libs.len() > 0)
    var ro_rel_count = 0
    if android {
        var g0 = 0
        while g0 < n {
            if m.glob_ro_id[g0] >= 0 { ro_rel_count += 1 }
            g0 += 1
        }
    }
    let static_rel_count = if android && !dynamic { ro_rel_count } else { 0 }
    var phnum = 2 // RX plus non-executable PT_GNU_STACK
    if m.rodata.len() > 0 || dynamic || static_rel_count > 0 { phnum += 1 }
    if n > 0 || dynamic { phnum += 1 }
    if dynamic { phnum += if android { 3 } else { 4 } } // PT_PHDR, PT_INTERP, PT_DYNAMIC[, PT_TLS]

    var bias_pos = -1
    var reltab_pos = -1
    let start = if android {
        startup_android(entry_fn, init_fn, m.fn_ret_ty[entry_fn] == MT_VOID, static_rel_count, mut bias_pos, mut reltab_pos)
    } else {
        startup(entry_fn, init_fn, m.fn_ret_ty[entry_fn] == MT_VOID, dynamic)
    }
    let start_off = align_up(64 + phnum * 56, 16)
    let text_off = align_up(start_off + start.code.len(), 16)
    let text_end = text_off + a.code.len()
    let plt = align_up(text_end, 16)
    var values = Vec[i64].with_capacity(n)
    i = 0
    while i < n { values.push(m.glob_init_i64[i]); i += 1 }
    let plt_hdr = if android { 0 } else { PLT_HEADER }
    let plt_ent = if android { PLT_ENTRY_ANDROID } else { PLT_ENTRY }
    var gid_pc = -1
    var gid_pj = -1
    if dynamic {
        gid_pc = bind_thread_hook(m, mut imports, mut values, "pthread_create", base, plt, plt_hdr, plt_ent)
        gid_pj = bind_thread_hook(m, mut imports, mut values, "pthread_join", base, plt, plt_hdr, plt_ent)
    }
    let has_plt = dynamic && imports.len() > 0
    let rx_end = if has_plt { plt + plt_hdr + plt_ent * imports.len() } else { text_end }
    let has_ro = m.rodata.len() > 0 || dynamic || static_rel_count > 0
    let rx_last_vpage = (base + rx_end - 1) & -PAGE
    let ro_off = if has_ro { align_up(rx_end, 16) } else { rx_end }
    let ro_vdelta = if has_ro { next_vdelta(base, rx_last_vpage, 0, ro_off) } else { 0 }
    let ro_vaddr = base + ro_off + ro_vdelta
    let interp = if android { "/system/bin/linker64" } else if musl { "/lib/ld-musl-aarch64.so.1" } else { "/lib/ld-linux-aarch64.so.1" }
    let interp_off = ro_off + m.rodata.len()
    let interp_vaddr = base + interp_off + ro_vdelta
    var ro = Bytes.new()
    var rw = Bytes.new()
    var got_vaddr = 0
    var rela_dyn_off = 0
    var dyn_size = 0
    let dyn_rel_count = if android && dynamic {
        ro_rel_count + (if gid_pc >= 0 { 1 } else { 0 }) + (if gid_pj >= 0 { 1 } else { 0 })
    } else { 0 }
    var reltab_off = 0
    if dynamic {
        if android {
            got_vaddr = dynamic_tables_android(
                mut ro, mut rw, imports, m.link_libs, interp, interp_off, ro_vdelta,
                dyn_rel_count, mut rela_dyn_off, mut dyn_size,
            )
        } else {
            got_vaddr = dynamic_tables(mut ro, mut rw, imports, m.link_libs, musl, interp, interp_off, ro_vdelta, plt)
        }
    } else if static_rel_count > 0 {
        pad_to(mut ro, align_up(interp_off, 8) - interp_off)
        reltab_off = interp_off + ro.len()
        pad_to(mut ro, ro.len() + static_rel_count * 16)
    }
    let ro_end = interp_off + ro.len()
    let prev_end = if has_ro { ro_end } else { rx_end }
    let prev_vdelta = if has_ro { ro_vdelta } else { 0 }
    let prev_last_vpage = (base + prev_end - 1 + prev_vdelta) & -PAGE
    let rw_off = align_up(prev_end, 16)
    let rw_vdelta = next_vdelta(base, prev_last_vpage, prev_vdelta, rw_off)
    let rw_vaddr = base + rw_off + rw_vdelta

    // Lay out initialized globals first, then zero-initialized globals. The
    // kernel zero-fills the tail of the RW segment beyond its last initializer.
    var globals = Vec[i64].zeroed(n)
    var glob_foffs = Vec[i64].zeroed(n)
    var filesz = rw.len()
    var memsz = rw.len()
    var pass = 0
    while pass < 2 {
        var g = 0
        while g < n {
            let rid = m.glob_ro_id[g]
            let initialized = rid >= 0 || values[g] != 0
            if initialized == (pass == 0) {
                if rid < -1 || (rid >= 0 && !valid_ro(m, rid)) {
                    return link_error(mut a, "invalid rodata initializer for global " + str.from_i64(g))
                }
                let size = m.glob_sizes[g]
                memsz = align_up(memsz, if size > 8 { 16 } else { 8 })
                if size < 0 || size > 0xFFFFFFFF - memsz {
                    return link_error(mut a, "invalid size or global data exceeds the 4 GiB ADRP range")
                }
                globals[g] = rw_vaddr + memsz
                glob_foffs[g] = rw_off + memsz
                if initialized { filesz = memsz + 8 }
                memsz += if size < 8 { 8 } else { size }
            }
            g += 1
        }
        pass += 1
    }
    if n > 0 && filesz == 0 { filesz = 8 } // file-backed first page for pure BSS
    var end = rx_end
    if ro_end > ro_off { end = ro_end }
    if filesz > 0 { end = rw_off + filesz }
    var elf = Bytes.with_capacity(end)
    header(mut elf, e_type, base + start_off, phnum)
    if dynamic {
        let len = str.len(interp) + 1
        segment(mut elf, 6, 4, 64, base + 64, phnum * 56, phnum * 56, 8) // PT_PHDR
        segment(mut elf, 3, 4, interp_off, interp_vaddr, len, len, 1)    // PT_INTERP
    }
    segment(mut elf, 1, 5, 0, base, rx_end, rx_end, PAGE)
    if ro_end > ro_off { segment(mut elf, 1, 4, ro_off, ro_vaddr, ro_end - ro_off, ro_end - ro_off, PAGE) }
    if filesz > 0 { segment(mut elf, 1, 6, rw_off, rw_vaddr, filesz, memsz, PAGE) }
    if dynamic {
        let pt_dyn_sz = if android { dyn_size } else { got_vaddr - rw_vaddr }
        segment(mut elf, 2, 6, rw_off, rw_vaddr, pt_dyn_sz, pt_dyn_sz, 8) // PT_DYNAMIC
        if !android {
            segment(mut elf, 7, 4, ro_end - 8, base + ro_end - 8 + ro_vdelta, 8, 8, 8) // PT_TLS
        }
    }
    elf.push_u32_le(0x6474E551) // PT_GNU_STACK
    elf.push_u32_le(6)          // PF_R | PF_W
    pad_to(mut elf, 64 + phnum * 56 - 8)
    elf.push_u64_le(16)

    pad_to(mut elf, start_off)
    let start_err = append_code(mut elf, start, m, a, base, base + text_off, ro_vaddr, globals, base + plt, plt_hdr, plt_ent, slots)
    if str.len(start_err) != 0 { return link_error(mut a, start_err) }
    if static_rel_count > 0 {
        let bsite = start_off + bias_pos
        let bpages = 0 - (bsite >> 12)
        elf.write_u32_le(bsite, 0x90000009 | ((bpages & 3) << 29) | (((bpages >> 2) & 0x7FFFF) << 5))
        let rsite = start_off + reltab_pos
        let reltab_vaddr = base + reltab_off + ro_vdelta
        if !a64_patch_reloc(mut elf, rsite, A64_REL_RO, base + rsite, reltab_vaddr) {
            return link_error(mut a, "static PIE reltab out of ADRP range")
        }
    }
    pad_to(mut elf, text_off)
    let text_err = append_code(mut elf, a, m, a, base, base + text_off, ro_vaddr, globals, base + plt, plt_hdr, plt_ent, slots)
    if str.len(text_err) != 0 { return link_error(mut a, text_err) }
    if has_plt {
        pad_to(mut elf, plt)
        let plt_ok = if android {
            emit_plt_android(mut elf, base, got_vaddr, imports.len())
        } else {
            emit_plt(mut elf, base, got_vaddr, imports.len())
        }
        if !plt_ok { return link_error(mut a, "GOT exceeds ADRP range") }
    }
    if ro_end > ro_off {
        pad_to(mut elf, ro_off)
        elf.push_bytes(m.rodata)
        elf.push_bytes(ro)
    }
    if dynamic {
        pad_to(mut elf, rw_off)
        elf.push_bytes(rw)
    }
    if n > 0 {
        pad_to(mut elf, end)
        var rpos = rela_dyn_off
        var spos = reltab_off
        var g = 0
        while g < n {
            let rid = m.glob_ro_id[g]
            if rid >= 0 {
                let target_va = ro_vaddr + m.ro_offs[rid]
                elf.write_u64_le(glob_foffs[g], target_va)
                if android {
                    if dynamic {
                        elf.write_u64_le(rpos, globals[g])
                        elf.write_u64_le(rpos + 8, 1027) // R_AARCH64_RELATIVE
                        elf.write_u64_le(rpos + 16, target_va)
                        rpos += 24
                    } else {
                        elf.write_u64_le(spos, globals[g])
                        elf.write_u64_le(spos + 8, target_va)
                        spos += 16
                    }
                }
            } else if values[g] != 0 {
                elf.write_u64_le(glob_foffs[g], values[g])
                if android && dynamic && (g == gid_pc || g == gid_pj) {
                    elf.write_u64_le(rpos, globals[g])
                    elf.write_u64_le(rpos + 8, 1027) // R_AARCH64_RELATIVE
                    elf.write_u64_le(rpos + 16, values[g])
                    rpos += 24
                }
            }
            g += 1
        }
    }
    elf
}

fn arm64_elf_write(elf: Bytes, out_path: str) -> i64 with fs.Write {
    let parent = fs.path_parent(out_path)
    if str.len(parent) > 0 && !fs.mkdir_all(parent) {
        io.eprintln("error: cannot create output directory " + parent)
        return 0
    }
    if !fs.write_bytes(out_path, elf) {
        io.eprintln("error: cannot write AArch64 ELF " + out_path)
        return 0
    }
    if !fs.chmod_exec(out_path) {
        io.eprintln("error: cannot mark AArch64 ELF executable " + out_path)
        return 0
    }
    elf.len()
}

/// Parallel sharded Android AArch64 PIE ELF codegen & link.
pub fn arm64_elf_codegen_shards_module_android(
    m: MirMod,
    shards: Vec[MirMod],
    fids: Vec[i64],
    starts: Vec[i64],
    lens: Vec[i64],
    entry_fn: i64,
    init_fn: i64,
    out_path: str,
) -> i64 with fs.Write {
    var a = arm64_new()
    a.android = true
    if !arm64_codegen_from_shards(mut a, shards, fids, starts, lens, m.fn_entry_bb.len(), false, false) {
        io.eprintln("error: Android AArch64 code generation failed: " + a.error)
        return 0
    }
    let elf = arm64_elf_link_bytes_android(m, mut a, entry_fn, init_fn)
    if elf.len() == 0 {
        io.eprintln("error: Android AArch64 ELF: " + a.error)
        return 0
    }
    arm64_elf_write(elf, out_path)
}

/// Generate a runnable Android AArch64 PIE executable. Returns its file size or 0.
pub fn arm64_elf_codegen_module_android(m: MirMod, entry_fn: i64, init_fn: i64, out_path: str) -> i64 with fs.Write {
    var a = arm64_new()
    a.android = true
    if !arm64_codegen(mut a, m, false) {
        io.eprintln("error: Android AArch64 code generation failed: " + a.error)
        return 0
    }
    let elf = arm64_elf_link_bytes_android(m, mut a, entry_fn, init_fn)
    if elf.len() == 0 {
        io.eprintln("error: Android AArch64 ELF: " + a.error)
        return 0
    }
    arm64_elf_write(elf, out_path)
}

/// Generate a runnable Linux AArch64 executable. Returns its file size or 0.
pub fn arm64_elf_codegen_module(m: MirMod, entry_fn: i64, init_fn: i64, out_path: str) -> i64 with fs.Write {
    arm64_elf_codegen_module_ex(m, entry_fn, init_fn, out_path, false)
}

/// Parallel sharded Linux AArch64 ELF codegen & link.
pub fn arm64_elf_codegen_shards_module_ex(
    m: MirMod,
    shards: Vec[MirMod],
    fids: Vec[i64],
    starts: Vec[i64],
    lens: Vec[i64],
    entry_fn: i64,
    init_fn: i64,
    out_path: str,
    musl: bool
) -> i64 with fs.Write {
    var a = arm64_new()
    let dyn_tls = m.ext_syms.len() > 0
    if !arm64_codegen_from_shards(mut a, shards, fids, starts, lens, m.fn_entry_bb.len(), false, dyn_tls) {
        io.eprintln("error: AArch64 code generation failed: " + a.error)
        return 0
    }
    if dyn_tls {
        var i = 0
        while i < a.rel_kind.len() && a.rel_kind[i] != A64_REL_EXT { i += 1 }
        if i == a.rel_kind.len() {
            a = arm64_new()
            if !arm64_codegen_from_shards(mut a, shards, fids, starts, lens, m.fn_entry_bb.len(), false, false) {
                io.eprintln("error: AArch64 code generation failed: " + a.error)
                return 0
            }
        }
    }
    let elf = arm64_elf_link_bytes_ex(m, mut a, entry_fn, init_fn, musl)
    if elf.len() == 0 {
        io.eprintln("error: AArch64 ELF: " + a.error)
        return 0
    }
    let parent = fs.path_parent(out_path)
    if str.len(parent) > 0 && !fs.mkdir_all(parent) {
        io.eprintln("error: cannot create output directory " + parent)
        return 0
    }
    if !fs.write_bytes(out_path, elf) {
        io.eprintln("error: cannot write AArch64 ELF " + out_path)
        return 0
    }
    if !fs.chmod_exec(out_path) {
        io.eprintln("error: cannot mark AArch64 ELF executable " + out_path)
        return 0
    }
    elf.len()
}

/// Select the target's loader and libc for external calls. Programs without
/// imports always use the same static, syscall-only executable format.
pub fn arm64_elf_codegen_module_ex(m: MirMod, entry_fn: i64, init_fn: i64, out_path: str, musl: bool) -> i64 with fs.Write {
    var a = arm64_new()
    a.dynamic_tls = m.ext_syms.len() > 0
    if !arm64_codegen(mut a, m, false) {
        io.eprintln("error: AArch64 code generation failed: " + a.error)
        return 0
    }
    // If optimization removed the last call, re-select static TLS accesses.
    if a.dynamic_tls {
        var i = 0
        while i < a.rel_kind.len() && a.rel_kind[i] != A64_REL_EXT { i += 1 }
        if i == a.rel_kind.len() {
            a = arm64_new()
            if !arm64_codegen(mut a, m, false) {
                io.eprintln("error: AArch64 code generation failed: " + a.error)
                return 0
            }
        }
    }
    let elf = arm64_elf_link_bytes_ex(m, mut a, entry_fn, init_fn, musl)
    if elf.len() == 0 {
        io.eprintln("error: AArch64 ELF: " + a.error)
        return 0
    }
    let parent = fs.path_parent(out_path)
    if str.len(parent) > 0 && !fs.mkdir_all(parent) {
        io.eprintln("error: cannot create output directory " + parent)
        return 0
    }
    if !fs.write_bytes(out_path, elf) {
        io.eprintln("error: cannot write AArch64 ELF " + out_path)
        return 0
    }
    if !fs.chmod_exec(out_path) {
        io.eprintln("error: cannot mark AArch64 ELF executable " + out_path)
        return 0
    }
    elf.len()
}
