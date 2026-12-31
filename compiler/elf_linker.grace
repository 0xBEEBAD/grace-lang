// compiler/elf_linker.grace — Direct Linux x86_64 ELF-64 Static & Dynamic Linker.
//
// Zero external tools (`clang`, `as`, `ld`, `libc` not required):
//   - No live external calls -> standalone static Linux x86_64 ELF-64 executable.
//   - Live imports -> dynamic Linux x86_64 ELF-64 executable
//     with the selected glibc or musl interpreter and libraries, `.interp`,
//     `.hash`, `.dynsym`, `.dynstr`, `.rela.plt`, `.dynamic`, `.got.plt`, and `.plt`.
//   - Generates Linux `_start` trampoline (extracts argc/argv/envp, aligns RSP to 16,
//     optionally invokes `init_fn(argc, argv, envp, tls_mem)`, invokes `entry_fn()`, and exits
//     cleanly via `SYS_exit_group` = 231).

use std.str
use std.fs
use compiler.x64_enc.*

pub const ELF_BASE_VADDR: i64 = 0x400000
pub const ELF_PAGE_SIZE:  i64 = 0x1000

// ELF-64 Program Header Types
const PT_LOAD:      i64 = 1
const PT_DYNAMIC:   i64 = 2
const PT_INTERP:    i64 = 3
const PT_PHDR:      i64 = 6
const PT_GNU_STACK: i64 = 0x6474E551

// ELF-64 Program Header Flags
const PF_X: i64 = 1
const PF_W: i64 = 2
const PF_R: i64 = 4

// ELF-64 Dynamic Section Tags
const DT_NULL:     i64 = 0
const DT_NEEDED:   i64 = 1
const DT_PLTRELSZ: i64 = 2
const DT_PLTGOT:   i64 = 3
const DT_HASH:     i64 = 4
const DT_STRTAB:   i64 = 5
const DT_SYMTAB:   i64 = 6
const DT_RELAENT:  i64 = 9
const DT_STRSZ:    i64 = 10
const DT_SYMENT:   i64 = 11
const DT_PLTREL:   i64 = 20
const DT_JMPREL:   i64 = 23
const DT_RELA_TAG: i64 = 7

// x86_64 Dynamic Relocation Type
const R_X86_64_JUMP_SLOT: i64 = 7

pub struct ElfLinkInput {
    pub asm: X64Asm,
    pub entry_fn: i64,
    pub init_fn: i64,
    pub rodata: Bytes,
    pub ro_offs: Vec[i64],
    pub glob_sizes: Vec[i64],
    pub glob_init_i64: Vec[i64],
    pub glob_ro_id: Vec[i64],
    pub ext_syms: StrVec,
    pub link_libs: StrVec,
    pub musl: bool,
    pub pthread_create_global: i64,
    pub pthread_join_global: i64,
}

fn elf_take_asm(take a: X64Asm) -> X64Asm { a }
fn elf_take_bytes(take b: Bytes) -> Bytes { b }
fn elf_take_strings(take v: StrVec) -> StrVec { v }

impl ElfLinkInput {
    pub fn __drop(mut self) {
        let _asm = elf_take_asm(take self.asm)
        let _rodata = elf_take_bytes(take self.rodata)
        let _ro_offs = x64_take_vec(take self.ro_offs)
        let _glob_sizes = x64_take_vec(take self.glob_sizes)
        let _glob_init_i64 = x64_take_vec(take self.glob_init_i64)
        let _glob_ro_id = x64_take_vec(take self.glob_ro_id)
        let _ext_syms = elf_take_strings(take self.ext_syms)
        let _link_libs = elf_take_strings(take self.link_libs)
    }
}

/// Allocates a fresh `ElfLinkInput` with all internal containers owned directly
/// by the struct (safe under Grace's non-lexical RAII drops).
pub fn elf_input_new(entry_fn: i64, init_fn: i64) -> ElfLinkInput {
    ElfLinkInput {
        asm: x64_new(),
        entry_fn: entry_fn,
        init_fn: init_fn,
        rodata: Bytes.with_capacity(256),
        ro_offs: Vec.with_capacity(16),
        glob_sizes: Vec.with_capacity(16),
        glob_init_i64: Vec.with_capacity(16),
        glob_ro_id: Vec.with_capacity(16),
        ext_syms: StrVec.with_capacity(16),
        link_libs: StrVec.new(),
        musl: false,
        pthread_create_global: -1,
        pthread_join_global: -1,
    }
}

fn align_up(v: i64, align: i64) -> i64 {
    if align <= 1 { return v }
    let rem = v % align
    if rem == 0 { return v }
    v + (align - rem)
}

fn pad_to(mut buf: Bytes, target_len: i64) {
    while buf.len() < target_len {
        buf.push(0)
    }
}

fn put_u32_le(mut buf: Bytes, pos: i64, val: i64) {
    buf[pos]     = val & 0xFF
    buf[pos + 1] = (val >> 8) & 0xFF
    buf[pos + 2] = (val >> 16) & 0xFF
    buf[pos + 3] = (val >> 24) & 0xFF
}

fn put_u64_le(mut buf: Bytes, pos: i64, val: i64) {
    buf[pos]     = val & 0xFF
    buf[pos + 1] = (val >> 8) & 0xFF
    buf[pos + 2] = (val >> 16) & 0xFF
    buf[pos + 3] = (val >> 24) & 0xFF
    buf[pos + 4] = (val >> 32) & 0xFF
    buf[pos + 5] = (val >> 40) & 0xFF
    buf[pos + 6] = (val >> 48) & 0xFF
    buf[pos + 7] = (val >> 56) & 0xFF
}

fn emit_phdr(
    mut elf: Bytes,
    p_type: i64,
    p_flags: i64,
    p_offset: i64,
    p_vaddr: i64,
    p_filesz: i64,
    p_memsz: i64,
    p_align: i64,
) {
    elf.push_u32_le(p_type)
    elf.push_u32_le(p_flags)
    elf.push_u64_le(p_offset)
    elf.push_u64_le(p_vaddr)
    elf.push_u64_le(p_vaddr)
    elf.push_u64_le(p_filesz)
    elf.push_u64_le(p_memsz)
    elf.push_u64_le(p_align)
}

fn emit_dyn_entry(mut elf: Bytes, tag: i64, val: i64) {
    elf.push_u64_le(tag)
    elf.push_u64_le(val)
}

// Standard ELF-64 SysV symbol hash function (`DT_HASH`).
pub fn elf_sysv_hash(name: str) -> i64 {
    var h: i64 = 0
    let n = str.len(name)
    var i: i64 = 0
    while i < n {
        h = ((h << 4) + str.byte_at(name, i)) & 0xFFFFFFFF
        let g = h & 0xF0000000
        if g != 0 {
            h = (h ^ (g >> 24)) & 0xFFFFFFFF
        }
        h = (h & (g ^ 0xFFFFFFFF)) & 0xFFFFFFFF
        i += 1
    }
    h
}

// Builds the Linux `_start` trampoline machine code using `X64Asm`.
// Returns an `X64Asm` whose `rel_pos`/`rel_sym` record the 1 or 2 `REL_PC32_FN` calls.
fn build_start_stub(entry_fn: i64, init_fn: i64, use_ret_as_exit: bool) -> X64Asm {
    var s = x64_new()
    // Mark deepest frame (SysV ABI convention)
    xor_rr(mut s, RBP, RBP)
    if init_fn < 0 {
        // Linux enters `_start` with 16-byte aligned RSP; `call` establishes SysV entry alignment.
        call_fn(mut s, entry_fn)
        if use_ret_as_exit {
            mov_rr(mut s, RDI, RAX)
        } else {
            xor_rr(mut s, RDI, RDI)
        }
        // SYS_exit_group = 231
        mov_ri64(mut s, RAX, 231)
        syscall(mut s)
        return s
    }
    // Extract Linux initial stack frame:
    //   rdi = argc = [rsp]
    //   rsi = argv = rsp + 8
    //   rdx = envp = argv + (argc + 1) * 8 = [rsi + rdi*8 + 8]
    mov_rm(mut s, RDI, RSP, 0)
    lea_rm(mut s, RSI, RSP, 8)
    lea_sib(mut s, RDX, RSI, RDI, 8, 8)
    // Align RSP down to 16-byte boundary before calling into compiled code
    and_ri(mut s, RSP, -16)

    // The main thread's reserved TLS record stays live until exit_group.
    // The runtime initializes it before publishing its address in GS.
    sub_ri(mut s, RSP, 64)
    mov_rr(mut s, RCX, RSP)
    call_fn(mut s, init_fn)
    call_fn(mut s, entry_fn)

    if use_ret_as_exit {
        mov_rr(mut s, RDI, RAX)
    } else {
        mov_ri64(mut s, RDI, 0)
    }
    // SYS_exit_group = 231
    mov_ri64(mut s, RAX, 231)
    syscall(mut s)
    ud2(mut s)
    s
}

// PLT slot zero is the resolver. All imported functions start at slot one.
fn thread_slot(mut imports: StrVec, name: str) -> i64 {
    var i = 0
    while i < imports.len() {
        if imports.get(i) == name { return i + 1 }
        i += 1
    }
    imports.push(name)
    imports.len()
}

fn add_library(mut names: Bytes, mut needed: Vec[i64], name: str) {
    needed.push(names.len())
    names.push_str(name)
    names.push(0)
}

fn elf_normalize_lib(name: str) -> str {
    if str.contains(name, "/") || str.contains(name, ".so") { return str.concat(name, "") }
    if str.starts_with(name, "lib") { return str.concat(name, ".so") }
    str.concat("lib", str.concat(name, ".so"))
}

fn add_library_uniq(mut names: Bytes, mut needed: Vec[i64], mut seen: StrVec, name: str) {
    if str.len(name) == 0 { return }
    var i: i64 = 0
    while i < seen.len() {
        if str.eq(seen.get(i), name) { return }
        i += 1
    }
    seen.push(name)
    add_library(mut names, mut needed, name)
}

fn elf_next_vdelta(prev_last_vpage: i64, prev_vdelta: i64, seg_off: i64) -> i64 {
    let cand_vpage = (ELF_BASE_VADDR + seg_off + prev_vdelta) & -ELF_PAGE_SIZE
    if cand_vpage <= prev_last_vpage { return prev_vdelta + ELF_PAGE_SIZE }
    prev_vdelta
}

/// Links `inp` into a complete Linux x86_64 ELF-64 executable byte buffer.
/// Returns empty `Bytes` on invalid function indices or out-of-range relocations.
pub fn elf_link_bytes(inp: ElfLinkInput, use_ret_as_exit: bool) -> Bytes {
    // 1. Validate function indices
    let num_fns = inp.asm.fn_offs.len()
    let text_len = inp.asm.code.len()
    if text_len == 0 || inp.asm.fix_pos.len() != 0 { return Bytes.new() }
    if inp.entry_fn < 0 || inp.entry_fn >= num_fns || inp.asm.fn_offs[inp.entry_fn] < 0 ||
       inp.asm.fn_offs[inp.entry_fn] >= text_len {
        return Bytes.new()
    }
    if inp.init_fn >= 0 {
        if inp.init_fn >= num_fns || inp.asm.fn_offs[inp.init_fn] < 0 ||
           inp.asm.fn_offs[inp.init_fn] >= text_len {
            return Bytes.new()
        }
    }

    let num_rels = inp.asm.rel_pos.len()
    if inp.asm.rel_kind.len() != num_rels || inp.asm.rel_sym.len() != num_rels ||
       inp.asm.rel_addend.len() != num_rels { return Bytes.new() }
    // Dead-code elimination can leave unreferenced names in the MIR table.
    // Only live relocations may introduce a dependency on a loader.
    var slots = Vec[i64].zeroed(inp.ext_syms.len())
    var imports = StrVec.new()
    var r = 0
    while r < num_rels {
        if inp.asm.rel_kind[r] == REL_PC32_EXT {
            let id = inp.asm.rel_sym[r]
            if id < 0 || id >= slots.len() || inp.asm.rel_addend[r] != 0 { return Bytes.new() }
            if slots[id] == 0 {
                let name = inp.ext_syms.get(id)
                if str.len(name) == 0 { return Bytes.new() }
                imports.push(name)
                slots[id] = imports.len()
            }
        }
        r += 1
    }
    let is_dyn = imports.len() > 0
    // Grace owns GS, libc owns FS. Raw clone would inherit the parent's FS
    // base, so workers in a dynamic process must start through pthread_create.
    var create_slot = 0
    var join_slot = 0
    if is_dyn && inp.pthread_create_global >= 0 { create_slot = thread_slot(mut imports, "pthread_create") }
    if is_dyn && inp.pthread_join_global >= 0 { join_slot = thread_slot(mut imports, "pthread_join") }
    let num_ext = imports.len()
    let start_asm = build_start_stub(inp.entry_fn, inp.init_fn, use_ret_as_exit)

    // 2. Partition live mutable globals into `.data` (initialized) and `.bss` (zero-init)
    let num_globs = inp.glob_sizes.len()
    var glob_live = Vec[i64].zeroed(num_globs)
    var ro_used = is_dyn
    if is_dyn {
        var gi0: i64 = 0
        while gi0 < num_globs { glob_live[gi0] = 1; gi0 += 1 }
    } else {
        var rl: i64 = 0
        while rl < num_rels {
            let rk = inp.asm.rel_kind[rl]
            let rs = inp.asm.rel_sym[rl]
            if rk == REL_PC32_GLOB && rs >= 0 && rs < num_globs {
                glob_live[rs] = 1
            } else if rk == REL_PC32_RO || rk == REL_ABS64_RO {
                ro_used = true
            }
            rl += 1
        }
    }
    var glob_is_data = Vec.with_capacity(num_globs)
    var glob_local_off = Vec.with_capacity(num_globs)
    var glob_eff_size = Vec.with_capacity(num_globs)
    var glob_init_val = Vec.with_capacity(num_globs)
    var glob_init_ro = Vec.with_capacity(num_globs)

    var data_sz: i64 = 0
    var bss_sz: i64 = 0
    var gid: i64 = 0
    while gid < num_globs {
        if glob_live[gid] == 0 {
            glob_is_data.push(0)
            glob_local_off.push(0)
            glob_eff_size.push(0)
            glob_init_val.push(0)
            glob_init_ro.push(-1)
            gid += 1
            continue
        }
        var sz = inp.glob_sizes[gid]
        if sz < 8 { sz = 8 }
        sz = align_up(sz, 8)
        let ga = if sz >= 16 { 16 } else { 8 }

        var ro_id: i64 = -1
        if gid < inp.glob_ro_id.len() {
            ro_id = inp.glob_ro_id[gid]
        }
        if ro_id >= 0 { ro_used = true }
        var ival: i64 = 0
        if gid < inp.glob_init_i64.len() {
            ival = inp.glob_init_i64[gid]
        }

        let hook = is_dyn && (gid == inp.pthread_create_global || gid == inp.pthread_join_global)
        if ro_id >= 0 || ival != 0 || hook {
            data_sz = align_up(data_sz, ga)
            glob_is_data.push(1)
            glob_local_off.push(data_sz)
            data_sz += sz
        } else {
            bss_sz = align_up(bss_sz, ga)
            glob_is_data.push(0)
            glob_local_off.push(bss_sz)
            bss_sz += sz
        }
        glob_eff_size.push(sz)
        glob_init_val.push(ival)
        glob_init_ro.push(ro_id)
        gid += 1
    }

    // 3. Build `.dynstr` and SysV `.hash` if dynamic
    var dynstr = Bytes.with_capacity(256)
    var needed = Vec[i64].new()
    var sym_str_offs = Vec.with_capacity(num_ext)
    var hash_nbucket: i64 = 0
    var hash_nchain: i64 = 0
    var hash_buckets = Vec.new()
    var hash_chains = Vec.new()

    if is_dyn {
        dynstr.push(0) // Index 0 = ""
        var seen_libs = StrVec.with_capacity(8)
        if inp.musl {
            add_library_uniq(mut dynstr, mut needed, mut seen_libs, "libc.so")
        } else {
            add_library_uniq(mut dynstr, mut needed, mut seen_libs, "libc.so.6")
            add_library_uniq(mut dynstr, mut needed, mut seen_libs, "libdl.so.2")
            for name in imports {
                if name.starts_with("pthread_") {
                    add_library_uniq(mut dynstr, mut needed, mut seen_libs, "libpthread.so.0")
                    break
                }
            }
        }
        var lli: i64 = 0
        while lli < inp.link_libs.len() {
            add_library_uniq(mut dynstr, mut needed, mut seen_libs, elf_normalize_lib(inp.link_libs.get(lli)))
            lli += 1
        }

        var ei: i64 = 0
        while ei < num_ext {
            sym_str_offs.push(dynstr.len())
            dynstr.push_str(imports.get(ei))
            dynstr.push(0)
            ei += 1
        }

        hash_nbucket = num_ext + 1
        hash_nchain = num_ext + 1
        var bi: i64 = 0
        while bi < hash_nbucket { hash_buckets.push(0); bi += 1 }
        var ci: i64 = 0
        while ci < hash_nchain { hash_chains.push(0); ci += 1 }

        ei = 0
        while ei < num_ext {
            let sym_idx = ei + 1
            let h = elf_sysv_hash(imports.get(ei))
            let b = h % hash_nbucket
            hash_chains[sym_idx] = hash_buckets[b]
            hash_buckets[b] = sym_idx
            ei += 1
        }
    }

    // 4. Determine active segments and program header count
    // Static executables pack `.rodata` directly into the RX PT_LOAD (32B aligned) to
    // avoid a 4 KiB page gap and cut disk + RSS overhead.
    let pack_ro_in_rx = !is_dyn && ro_used && inp.rodata.len() > 0
    let has_ro = is_dyn
    let has_rw = is_dyn || data_sz > 0 || bss_sz > 0
    var phnum: i64 = 2 // PT_LOAD(RX) + PT_GNU_STACK
    if is_dyn {
        phnum = 7 // PT_PHDR, PT_INTERP, PT_LOAD(RX), PT_LOAD(RO), PT_LOAD(RW), PT_DYNAMIC, PT_GNU_STACK
    } else {
        if has_rw { phnum += 1 }
    }

    // 5. Compute exact page-aligned segment layout (p_offset % 0x1000 == p_vaddr % 0x1000)
    // Segment 1 (RX): Ehdr + Phdrs + _start + .text + [.plt | packed .rodata]
    let ehdr_sz: i64 = 64
    let phdrs_sz: i64 = phnum * 56
    let start_off = align_up(ehdr_sz + phdrs_sz, 16)
    let start_vaddr = ELF_BASE_VADDR + start_off

    let compact_tiny = !is_dyn && !pack_ro_in_rx && !has_rw && text_len <= 64
    let text_off = if compact_tiny { start_off + start_asm.code.len() } else { align_up(start_off + start_asm.code.len(), 16) }
    let text_vaddr = ELF_BASE_VADDR + text_off
    let text_end = text_off + inp.asm.code.len()

    var plt_off: i64 = text_end
    var plt_vaddr: i64 = ELF_BASE_VADDR + plt_off
    var plt_sz: i64 = 0
    var rx_end: i64 = text_end
    if is_dyn {
        plt_off = align_up(text_end, 16)
        plt_vaddr = ELF_BASE_VADDR + plt_off
        plt_sz = 16 + num_ext * 16
        rx_end = plt_off + plt_sz
    }

    // Segment 2 (RO): [.interp + .hash + .dynsym + .dynstr + .rela.plt] + .rodata
    let interp_str = if inp.musl { "/lib/ld-musl-x86_64.so.1" } else { "/lib64/ld-linux-x86-64.so.2" }
    let interp_sz = str.len(interp_str) + 1

    var seg2_off: i64 = 0
    var seg2_vdelta: i64 = 0
    var seg2_vaddr: i64 = 0
    var seg2_sz: i64 = 0
    var interp_off: i64 = 0
    var interp_vaddr: i64 = 0
    var hash_off: i64 = 0
    var hash_vaddr: i64 = 0
    var dynsym_off: i64 = 0
    var dynsym_vaddr: i64 = 0
    var dynstr_off: i64 = 0
    var dynstr_vaddr: i64 = 0
    var rela_plt_off: i64 = 0
    var rela_plt_vaddr: i64 = 0
    var rela_plt_sz: i64 = 0
    var rodata_off: i64 = 0
    var rodata_vaddr: i64 = 0

    if pack_ro_in_rx {
        rodata_off = align_up(rx_end, 32)
        rodata_vaddr = ELF_BASE_VADDR + rodata_off
        rx_end = rodata_off + inp.rodata.len()
    }

    if has_ro {
        let rx_last_vpage = (ELF_BASE_VADDR + rx_end - 1) & -ELF_PAGE_SIZE
        seg2_off = rx_end
        seg2_vdelta = elf_next_vdelta(rx_last_vpage, 0, seg2_off)
        seg2_vaddr = ELF_BASE_VADDR + seg2_off + seg2_vdelta
        var cur = seg2_off
        if is_dyn {
            interp_off = cur
            interp_vaddr = ELF_BASE_VADDR + interp_off + seg2_vdelta
            cur += interp_sz

            cur = align_up(cur, 4)
            hash_off = cur
            hash_vaddr = ELF_BASE_VADDR + hash_off + seg2_vdelta
            cur += (2 + hash_nbucket + hash_nchain) * 4

            cur = align_up(cur, 8)
            dynsym_off = cur
            dynsym_vaddr = ELF_BASE_VADDR + dynsym_off + seg2_vdelta
            cur += (1 + num_ext) * 24

            dynstr_off = cur
            dynstr_vaddr = ELF_BASE_VADDR + dynstr_off + seg2_vdelta
            cur += dynstr.len()

            cur = align_up(cur, 8)
            rela_plt_off = cur
            rela_plt_vaddr = ELF_BASE_VADDR + rela_plt_off + seg2_vdelta
            rela_plt_sz = num_ext * 24
            cur += rela_plt_sz
        }
        if inp.rodata.len() > 0 {
            // 32-byte alignment guarantees AVX2 aligned loads from `.rodata`
            cur = align_up(cur, 32)
        }
        rodata_off = cur
        rodata_vaddr = ELF_BASE_VADDR + rodata_off + seg2_vdelta
        cur += inp.rodata.len()
        seg2_sz = cur - seg2_off
    }

    // Segment 3 (RW): [.dynamic + .got.plt] + .data + .bss (p_memsz > p_filesz)
    var seg3_off: i64 = 0
    var seg3_vdelta: i64 = 0
    var seg3_vaddr: i64 = 0
    var seg3_filesz: i64 = 0
    var seg3_memsz: i64 = 0
    var dyn_off: i64 = 0
    var dyn_vaddr: i64 = 0
    var dyn_sz: i64 = 0
    var got_plt_off: i64 = 0
    var got_plt_vaddr: i64 = 0
    var data_off: i64 = 0
    var data_vaddr: i64 = 0
    var bss_vaddr: i64 = 0

    if has_rw {
        let prev_end = if has_ro { seg2_off + seg2_sz } else { rx_end }
        let prev_vdelta = if has_ro { seg2_vdelta } else { 0 }
        let prev_last_vpage = (ELF_BASE_VADDR + prev_end - 1 + prev_vdelta) & -ELF_PAGE_SIZE
        seg3_off = align_up(prev_end, if is_dyn { 8 } else { 16 })
        seg3_vdelta = elf_next_vdelta(prev_last_vpage, prev_vdelta, seg3_off)
        seg3_vaddr = ELF_BASE_VADDR + seg3_off + seg3_vdelta
        var cur = seg3_off
        if is_dyn {
            dyn_off = cur
            dyn_vaddr = ELF_BASE_VADDR + dyn_off + seg3_vdelta
            dyn_sz = (needed.len() + 11) * 16 // DT_NEEDED entries, ten tags and DT_NULL
            cur += dyn_sz

            cur = align_up(cur, 8)
            got_plt_off = cur
            got_plt_vaddr = ELF_BASE_VADDR + got_plt_off + seg3_vdelta
            cur += (3 + num_ext) * 8
        }
        cur = align_up(cur, 16)
        data_off = cur
        data_vaddr = ELF_BASE_VADDR + data_off + seg3_vdelta
        cur += data_sz

        // Ensure at least 16 file-backed zero bytes in RW PT_LOAD when pure `.bss`
        // so Linux `load_elf_binary` always creates a clean VMA before `vm_brk`.
        if cur == seg3_off {
            cur += 16
        }
        seg3_filesz = cur - seg3_off
        let bss_off_virt = align_up(cur, 16)
        bss_vaddr = ELF_BASE_VADDR + bss_off_virt + seg3_vdelta
        seg3_memsz = (bss_vaddr - seg3_vaddr) + bss_sz
    }

    // 6. Resolve global virtual addresses
    var glob_vaddrs = Vec.with_capacity(num_globs)
    gid = 0
    while gid < num_globs {
        if glob_is_data[gid] != 0 {
            glob_vaddrs.push(data_vaddr + glob_local_off[gid])
        } else {
            glob_vaddrs.push(bss_vaddr + glob_local_off[gid])
        }
        gid += 1
    }

    // 7. Compute total file size and allocate output ELF buffer
    var total_file_sz = rx_end
    if has_rw {
        total_file_sz = seg3_off + seg3_filesz
    } else if has_ro {
        total_file_sz = seg2_off + seg2_sz
    }
    var elf = Bytes.with_capacity(total_file_sz)

    // 8. Emit Elf64_Ehdr (64 bytes)
    elf.push(0x7F); elf.push(0x45); elf.push(0x4C); elf.push(0x46) // \x7fELF
    elf.push(2)   // ELFCLASS64
    elf.push(1)   // ELFDATA2LSB
    elf.push(1)   // EV_CURRENT
    elf.push(0)   // ELFOSABI_NONE
    var z: i64 = 0
    while z < 8 { elf.push(0); z += 1 }
    elf.push_u16_le(2)           // e_type = ET_EXEC
    elf.push_u16_le(62)          // e_machine = EM_X86_64
    elf.push_u32_le(1)           // e_version = 1
    elf.push_u64_le(start_vaddr) // e_entry = _start
    elf.push_u64_le(64)          // e_phoff = 64
    elf.push_u64_le(0)           // e_shoff = 0
    elf.push_u32_le(0)           // e_flags = 0
    elf.push_u16_le(64)          // e_ehsize = 64
    elf.push_u16_le(56)          // e_phentsize = 56
    elf.push_u16_le(phnum)       // e_phnum
    elf.push_u16_le(0)           // e_shentsize = 0
    elf.push_u16_le(0)           // e_shnum = 0
    elf.push_u16_le(0)           // e_shstrndx = 0

    // 9. Emit Elf64_Phdr table (strict ELF spec ordering: PHDR, INTERP, LOADs, DYNAMIC, GNU_STACK)
    if is_dyn {
        emit_phdr(mut elf, PT_PHDR, PF_R, 64, ELF_BASE_VADDR + 64, phdrs_sz, phdrs_sz, 8)
        emit_phdr(mut elf, PT_INTERP, PF_R, interp_off, interp_vaddr, interp_sz, interp_sz, 1)
    }
    emit_phdr(mut elf, PT_LOAD, PF_R | PF_X, 0, ELF_BASE_VADDR, rx_end, rx_end, ELF_PAGE_SIZE)
    if has_ro {
        emit_phdr(mut elf, PT_LOAD, PF_R, seg2_off, seg2_vaddr, seg2_sz, seg2_sz, ELF_PAGE_SIZE)
    }
    if has_rw {
        emit_phdr(mut elf, PT_LOAD, PF_R | PF_W, seg3_off, seg3_vaddr, seg3_filesz, seg3_memsz, ELF_PAGE_SIZE)
    }
    if is_dyn {
        emit_phdr(mut elf, PT_DYNAMIC, PF_R | PF_W, dyn_off, dyn_vaddr, dyn_sz, dyn_sz, 8)
    }
    emit_phdr(mut elf, PT_GNU_STACK, PF_R | PF_W, 0, 0, 0, 0, 16)

    // 10. Emit `_start` trampoline and patch its `call init_fn` / `call entry_fn`
    pad_to(mut elf, start_off)
    elf.push_bytes(start_asm.code)
    var sr: i64 = 0
    while sr < start_asm.rel_pos.len() {
        let rpos = start_asm.rel_pos[sr]
        let rsym = start_asm.rel_sym[sr]
        let target = text_vaddr + inp.asm.fn_offs[rsym]
        let patch_vaddr = start_vaddr + rpos
        put_u32_le(mut elf, start_off + rpos, target - (patch_vaddr + 4))
        sr += 1
    }

    // 11. Emit `.text` (and packed `.rodata` for static executables)
    pad_to(mut elf, text_off)
    elf.push_bytes(inp.asm.code)
    if pack_ro_in_rx {
        pad_to(mut elf, rodata_off)
        elf.push_bytes(inp.rodata)
    }

    // 12. Emit `.plt` (if dynamic)
    if is_dyn {
        pad_to(mut elf, plt_off)
        // PLT[0] (16 bytes):
        //   ff 35 <disp32>  push qword ptr [rip + (got_plt[1] - next_rip)]
        //   ff 25 <disp32>  jmp  qword ptr [rip + (got_plt[2] - next_rip)]
        //   0f 1f 40 00     nop4
        let push_disp = (got_plt_vaddr + 8) - (plt_vaddr + 6)
        let jmp_disp  = (got_plt_vaddr + 16) - (plt_vaddr + 12)
        elf.push(0xFF); elf.push(0x35); elf.push_u32_le(push_disp)
        elf.push(0xFF); elf.push(0x25); elf.push_u32_le(jmp_disp)
        elf.push(0x0F); elf.push(0x1F); elf.push(0x40); elf.push(0x00)

        // PLT[1..num_ext] (16 bytes each):
        //   ff 25 <disp32>  jmp qword ptr [rip + (got_plt[3+i] - next_rip)]
        //   68 <u32 i>      push reloc_index
        //   e9 <disp32>     jmp PLT[0]
        var pi: i64 = 0
        while pi < num_ext {
            let entry_vaddr = plt_vaddr + 16 + pi * 16
            let slot_vaddr  = got_plt_vaddr + (3 + pi) * 8
            let d_got = slot_vaddr - (entry_vaddr + 6)
            let d_plt0 = plt_vaddr - (entry_vaddr + 16)
            elf.push(0xFF); elf.push(0x25); elf.push_u32_le(d_got)
            elf.push(0x68); elf.push_u32_le(pi)
            elf.push(0xE9); elf.push_u32_le(d_plt0)
            pi += 1
        }
    }

    // 13. Resolve and patch ALL relocations in `.text`
    var ri: i64 = 0
    while ri < num_rels {
        let pos    = inp.asm.rel_pos[ri]
        let kind   = inp.asm.rel_kind[ri]
        let sym    = inp.asm.rel_sym[ri]
        let addend = inp.asm.rel_addend[ri]
        let abs64 = kind == REL_ABS64_FN || kind == REL_ABS64_RO
        let width = if abs64 { 8 } else { 4 }
        if pos < 0 || pos > text_len - width { return Bytes.new() }
        var base: i64 = 0
        if kind == REL_PC32_FN || kind == REL_ABS64_FN {
            if sym < 0 || sym >= num_fns || inp.asm.fn_offs[sym] < 0 ||
               inp.asm.fn_offs[sym] >= text_len { return Bytes.new() }
            base = text_vaddr + inp.asm.fn_offs[sym]
        } else if kind == REL_PC32_RO || kind == REL_ABS64_RO {
            if sym < 0 || sym >= inp.ro_offs.len() || inp.ro_offs[sym] < 0 ||
               inp.ro_offs[sym] >= inp.rodata.len() { return Bytes.new() }
            base = rodata_vaddr + inp.ro_offs[sym]
        } else if kind == REL_PC32_GLOB {
            if sym < 0 || sym >= num_globs { return Bytes.new() }
            base = glob_vaddrs[sym]
        } else if kind == REL_PC32_EXT {
            base = plt_vaddr + slots[sym] * 16
        } else {
            return Bytes.new()
        }

        if abs64 {
            put_u64_le(mut elf, text_off + pos, base + addend)
        } else {
            // A PC-relative relocation must fit a signed displacement. Check
            // before adding the addend, even if that sum would overflow i64.
            let delta = base - (text_vaddr + pos + 4)
            if addend < -2147483648 - delta || addend > 2147483647 - delta {
                return Bytes.new()
            }
            put_u32_le(mut elf, text_off + pos, delta + addend)
        }
        ri += 1
    }

    // 14. Emit Segment 2 (RO)
    if has_ro {
        pad_to(mut elf, seg2_off)
        if is_dyn {
            // .interp
            pad_to(mut elf, interp_off)
            elf.push_str(interp_str)
            elf.push(0)

            // .hash (SysV ELF hash table)
            pad_to(mut elf, hash_off)
            elf.push_u32_le(hash_nbucket)
            elf.push_u32_le(hash_nchain)
            var hi: i64 = 0
            while hi < hash_nbucket {
                elf.push_u32_le(hash_buckets[hi])
                hi += 1
            }
            hi = 0
            while hi < hash_nchain {
                elf.push_u32_le(hash_chains[hi])
                hi += 1
            }

            // .dynsym (STN_UNDEF + external STB_GLOBAL/STT_FUNC symbols)
            pad_to(mut elf, dynsym_off)
            var z0: i64 = 0
            while z0 < 24 { elf.push(0); z0 += 1 }
            var si: i64 = 0
            while si < num_ext {
                elf.push_u32_le(sym_str_offs[si]) // st_name
                elf.push(0x12)                    // st_info = (STB_GLOBAL << 4) | STT_FUNC
                elf.push(0)                       // st_other = STV_DEFAULT
                elf.push_u16_le(0)                // st_shndx = SHN_UNDEF
                elf.push_u64_le(0)                // st_value
                elf.push_u64_le(0)                // st_size
                si += 1
            }

            // .dynstr
            pad_to(mut elf, dynstr_off)
            elf.push_bytes(dynstr)

            // .rela.plt (R_X86_64_JUMP_SLOT entries)
            pad_to(mut elf, rela_plt_off)
            var rpi: i64 = 0
            while rpi < num_ext {
                let slot_vaddr = got_plt_vaddr + (3 + rpi) * 8
                let sym_idx = rpi + 1
                let r_info = (sym_idx << 32) | R_X86_64_JUMP_SLOT
                elf.push_u64_le(slot_vaddr) // r_offset
                elf.push_u64_le(r_info)     // r_info
                elf.push_u64_le(0)          // r_addend
                rpi += 1
            }
        }

        // .rodata
        pad_to(mut elf, rodata_off)
        elf.push_bytes(inp.rodata)
    }

    // 15. Emit Segment 3 (RW): [.dynamic + .got.plt] + .data
    if has_rw {
        pad_to(mut elf, seg3_off)
        if is_dyn {
            // .dynamic
            pad_to(mut elf, dyn_off)
            for library in needed { emit_dyn_entry(mut elf, DT_NEEDED, library) }
            emit_dyn_entry(mut elf, DT_HASH,     hash_vaddr)
            emit_dyn_entry(mut elf, DT_STRTAB,   dynstr_vaddr)
            emit_dyn_entry(mut elf, DT_SYMTAB,   dynsym_vaddr)
            emit_dyn_entry(mut elf, DT_STRSZ,    dynstr.len())
            emit_dyn_entry(mut elf, DT_SYMENT,   24)
            emit_dyn_entry(mut elf, DT_RELAENT,  24)
            emit_dyn_entry(mut elf, DT_PLTGOT,   got_plt_vaddr)
            emit_dyn_entry(mut elf, DT_PLTRELSZ, rela_plt_sz)
            emit_dyn_entry(mut elf, DT_PLTREL,   DT_RELA_TAG)
            emit_dyn_entry(mut elf, DT_JMPREL,   rela_plt_vaddr)
            emit_dyn_entry(mut elf, DT_NULL,     0)

            // .got.plt
            pad_to(mut elf, got_plt_off)
            elf.push_u64_le(dyn_vaddr) // GOT[0] = address of _DYNAMIC
            elf.push_u64_le(0)         // GOT[1] = link_map* (filled by ld.so)
            elf.push_u64_le(0)         // GOT[2] = _dl_runtime_resolve (filled by ld.so)
            var gi: i64 = 0
            while gi < num_ext {
                // Lazy-binding stub pointer: PLT[gi + 1] + 6 (`push gi`)
                elf.push_u64_le(plt_vaddr + 16 + gi * 16 + 6)
                gi += 1
            }
        }

        // .data (initialized globals)
        pad_to(mut elf, data_off)
        gid = 0
        while gid < num_globs {
            if glob_live[gid] != 0 && glob_is_data[gid] != 0 {
                let target_off = data_off + glob_local_off[gid]
                pad_to(mut elf, target_off)
                let ro_id = glob_init_ro[gid]
                if create_slot > 0 && gid == inp.pthread_create_global {
                    elf.push_u64_le(plt_vaddr + create_slot * 16)
                } else if join_slot > 0 && gid == inp.pthread_join_global {
                    elf.push_u64_le(plt_vaddr + join_slot * 16)
                } else if ro_id >= 0 {
                    if ro_id >= inp.ro_offs.len() { return Bytes.new() }
                    elf.push_u64_le(rodata_vaddr + inp.ro_offs[ro_id])
                } else {
                    elf.push_u64_le(glob_init_val[gid])
                }
                pad_to(mut elf, target_off + glob_eff_size[gid])
            }
            gid += 1
        }
        pad_to(mut elf, seg3_off + seg3_filesz)
    }

    elf
}

/// Links `inp` and writes a runnable Linux x86_64 ELF-64 executable to `out_path`.
/// When `use_ret_as_exit` is `true`, the return value of `entry_fn()` in `RAX` is passed
/// as the exit code to `SYS_exit_group`; when `false`, the process exits with code `0`.
/// Returns total ELF file size in bytes on success, or `0` on failure.
pub fn elf_link_ex(inp: ElfLinkInput, out_path: str, use_ret_as_exit: bool) -> i64 with fs.Write {
    let elf = elf_link_bytes(inp, use_ret_as_exit)
    if elf.len() == 0 { return 0 }
    let parent = fs.path_parent(out_path)
    if str.len(parent) > 0 { let _ = fs.mkdir_all(parent) }
    if !fs.write_bytes(out_path, elf) { return 0 }
    if !fs.chmod_exec(out_path) { return 0 }
    elf.len()
}

/// Links `inp` to `out_path` with exit code `0` after `entry_fn()` returns.
/// Returns total ELF file size in bytes on success, or `0` on failure.
pub fn elf_link(inp: ElfLinkInput, out_path: str) -> i64 with fs.Write {
    elf_link_ex(inp, out_path, false)
}

/// Links `inp` to `out_path`, passing `entry_fn()`'s return value as the process exit code.
/// Returns total ELF file size in bytes on success, or `0` on failure.
pub fn elf_link_with_exit(inp: ElfLinkInput, out_path: str) -> i64 with fs.Write {
    elf_link_ex(inp, out_path, true)
}
