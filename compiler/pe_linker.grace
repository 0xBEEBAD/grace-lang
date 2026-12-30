//! Direct Windows x64 PE32+ linker. Grace functions use SysV throughout.
//! Only the executable entry, OS callbacks and import thunks cross ABIs.
//! Addresses in the image are RVAs except the explicit DIR64 fixups.

use std.fs
use std.io
use std.str
use compiler.mir.*
use compiler.x64_enc.*
use compiler.x64_regalloc.*
use compiler.x64_isel.{x64_codegen_to_asm_windows}

pub const IMAGE_BASE: i64 = 0x140000000
const FILE_ALIGN: i64 = 512
pub const PAGE: i64 = 4096
pub const MAX_IMAGE: i64 = 0x7ffff000
pub const REL_PC32_IAT: i64 = 100 // call [rip + disp32] from a thunk or startup

pub fn align_up(n: i64, alignment: i64) -> i64 {
    (n + alignment - 1) & -alignment
}

pub fn pad_to(mut buf: Bytes, end: i64) {
    while buf.len() < end { buf.push(0) }
}

// The MIR symbol is the exact spelling in the exporting DLL. Kernel32
// provides the default file, memory, time, console and process APIs.
fn import_dll(name: str) -> str {
    if str.eq(name, "WaitOnAddress") || str.eq(name, "WakeByAddressSingle") ||
       str.eq(name, "WakeByAddressAll") { return "api-ms-win-core-synch-l1-2-0.dll" }
    if str.starts_with(name, "Nt") || str.starts_with(name, "Zw") ||
       str.starts_with(name, "Rtl") || str.starts_with(name, "Ldr") { return "ntdll.dll" }
    if str.eq(name, "GetNetworkParams") || str.starts_with(name, "GetAdapters") ||
       str.eq(name, "if_nametoindex") {
        return "iphlpapi.dll"
    }
    if str.starts_with(name, "Cert") || str.starts_with(name, "CryptBinaryToString") ||
       str.starts_with(name, "CryptStringToBinary") { return "crypt32.dll" }
    if str.starts_with(name, "BCrypt") { return "bcrypt.dll" }
    if str.eq(name, "CommandLineToArgvW") || str.starts_with(name, "ShellExecute") ||
       str.starts_with(name, "SHGet") { return "shell32.dll" }
    if (str.starts_with(name, "Reg") && !str.starts_with(name, "Register")) ||
       str.starts_with(name, "GetUserName") || str.starts_with(name, "SystemFunction") ||
       str.starts_with(name, "CryptAcquireContext") || str.eq(name, "CryptGenRandom") ||
       str.eq(name, "CryptReleaseContext") { return "advapi32.dll" }
    if str.starts_with(name, "WinHttp") { return "winhttp.dll" }
    if str.starts_with(name, "MessageBox") { return "user32.dll" }
    if str.starts_with(name, "WSA") || str.starts_with(name, "WSC") ||
       str.starts_with(name, "GetAddrInfo") || str.starts_with(name, "FreeAddrInfo") ||
       str.starts_with(name, "SetAddrInfo") || str.starts_with(name, "InetNtop") ||
       str.starts_with(name, "InetPton") || str.eq(name, "GetHostNameW") ||
       str.eq(name, "GetNameInfoW") || str.eq(name, "__WSAFDIsSet") { return "ws2_32.dll" }
    let key = " " + name + " "
    if str.contains(" accept bind closesocket connect getpeername getsockname getsockopt htonl htons ioctlsocket listen ntohl ntohs recv recvfrom select send sendto setsockopt shutdown socket ", key) ||
       str.contains(" getaddrinfo freeaddrinfo getnameinfo gethostbyaddr gethostbyname gethostname getprotobyname getprotobynumber getservbyname getservbyport inet_addr inet_ntoa inet_ntop inet_pton ", key) {
        return "ws2_32.dll"
    }
    "kernel32.dll"
}

fn call_iat(mut a: X64Asm, id: i64) {
    a.code.push(0xff)
    a.code.push(0x15)
    let pos = a.code.len()
    x64_add_reloc(mut a, pos, REL_PC32_IAT, id, 0)
    a.code.push_u32_le(0)
}

// Store RCX in NT_TIB.ArbitraryUserPointer, leaving the OS's GS base intact.
fn set_thread_ptr(mut a: X64Asm) {
    a.code.push(0x65); a.code.push(0x48); a.code.push(0x89)
    a.code.push(0x0c); a.code.push(0x25); a.code.push_u32_le(0x28)
}

fn emit_start(mut a: X64Asm, entry: i64, init: i64, exit_id: i64) {
    xor_rr(mut a, RBP, RBP)
    and_ri(mut a, RSP, -64)
    sub_ri(mut a, RSP, 64)
    mov_ri64(mut a, RDI, 0)
    mov_ri64(mut a, RSI, 0)
    mov_ri64(mut a, RDX, 0)
    var off = 0
    while off < 64 {
        mov_mr(mut a, RSP, off, RDX)
        off += 8
    }
    mov_rr(mut a, RCX, RSP)
    set_thread_ptr(mut a)
    if init >= 0 { call_fn(mut a, init) }
    call_fn(mut a, entry)
    mov_rr32(mut a, RCX, RAX)
    sub_ri(mut a, RSP, 32)
    call_iat(mut a, exit_id)
    ud2(mut a)
}

// MOVAPS [rsp+disp32], xmmN (or the reverse). The callback frame is aligned
// and even a scalar Grace program must preserve these registers on a Windows
// thread. Use baseline SSE here so spawning a thread doesn't require AVX.
fn callback_xmm(mut a: X64Asm, restore: bool) {
    let opcode = if restore { 0x28 } else { 0x29 }
    var reg = 6
    while reg <= 15 {
        if reg >= 8 { a.code.push(0x44) } // REX.R
        a.code.push(0x0f)
        a.code.push(opcode)
        a.code.push(0x84 | ((reg & 7) << 3))
        a.code.push(0x24)
        a.code.push_u32_le((reg - 6) * 16)
        reg += 1
    }
}

// The getter returns the address immediately after its RET. On entry from
// Windows preserve RDI/RSI and the low 128 bits of XMM6..15, which SysV
// considers volatile. The spare eight bytes align the stack for CALL.
fn callback_start(mut a: X64Asm) {
    a.code.push(0x48); a.code.push(0x8d); a.code.push(0x05)
    a.code.push_u32_le(1) // lea rax, [rip+1]
    ret(mut a)
    push_r(mut a, RDI)
    push_r(mut a, RSI)
    sub_ri(mut a, RSP, 168)
    callback_xmm(mut a, false)
}

fn callback_end(mut a: X64Asm) {
    callback_xmm(mut a, true)
    add_ri(mut a, RSP, 168)
    pop_r(mut a, RSI)
    pop_r(mut a, RDI)
    ret(mut a)
}

// CreateThread invokes this callback with the join record in RCX.
fn emit_thread_start(mut a: X64Asm) {
    callback_start(mut a)
    mov_gs_disp(mut a, RAX, 0x28)
    mov_mr(mut a, RSP, 160, RAX)
    mov_rr(mut a, RDI, RCX)
    lea_rm(mut a, RCX, RDI, 40)
    set_thread_ptr(mut a)
    mov_rm(mut a, RAX, RDI, 32)
    call_r(mut a, RAX)
    mov_rm(mut a, RCX, RSP, 160)
    set_thread_ptr(mut a)
    callback_end(mut a)
}

fn win_reg(i: i64) -> i64 {
    if i == 0 { return RCX }
    if i == 1 { return RDX }
    if i == 2 { return R8 }
    R9
}

fn arg_type(m: MirMod, call: i64, i: i64) -> i64 {
    m.vreg_ty[m.aux_a[m.in_aux_start[call] + i]]
}

// Keep one signature per referenced symbol. Unlinked/dead call instructions
// may still be present in the module-wide pools after MIR optimization.
pub fn collect_calls(m: MirMod, mut sites: Vec[i64]) -> bool {
    var call = 0
    while call < m.in_op.len() {
        if m.in_op[call] == MOP_CALL_EXT && m.in_dead[call] == 0 &&
           m.in_bb[call] >= 0 && m.bb_dead[m.in_bb[call]] == 0 {
            let id = m.in_imm[call]
            if id < 0 || id >= m.ext_syms.len() { return false }
            let old = sites[id] - 1
            let n = m.in_aux_len[call]
            if old >= 0 && m.in_aux_len[old] != n { return false }
            var i = 0
            while i < n {
                let ty = arg_type(m, call, i)
                // Windows passes large vectors indirectly. The runtime
                // exposes such parameters as explicit pointers instead.
                if ty == MT_V128 || ty == MT_V256 { return false }
                if old >= 0 && x64_ty_is_xmm(ty) != x64_ty_is_xmm(arg_type(m, old, i)) {
                    return false
                }
                i += 1
            }
            sites[id] = call + 1
        }
        call += 1
    }
    true
}

// At thunk entry RSP%16 == 8. Reserve four home slots plus exactly the
// outgoing stack slots, rounded so RSP%16 == 0 immediately before CALL.
// SysV independently counts GPR and XMM arguments. Win64 uses their absolute
// position, so save outgoing stack arguments before moving any registers.
fn emit_thunk(mut a: X64Asm, m: MirMod, call: i64, id: i64) {
    let n = m.in_aux_len[call]
    let bytes = if n > 4 { n * 8 } else { 32 }
    let frame = align_up(bytes + 8, 16) - 8
    var left = frame
    while left >= PAGE {
        sub_ri(mut a, RSP, PAGE)
        mov_mr(mut a, RSP, 0, RAX)
        left -= PAGE
    }
    sub_ri(mut a, RSP, left)
    var pc = pc_new()
    var gp = 0
    var fp = 0
    var stack = frame + 8 // skip the return address
    var i = 0
    while i < n {
        let floating = x64_ty_is_xmm(arg_type(m, call, i))
        if (floating && fp >= 8) || (!floating && gp >= 6) {
            mov_rm(mut a, R11, RSP, stack)
            mov_mr(mut a, RSP, i * 8, R11)
            stack += 8
        } else if floating {
            if i < 4 { pc_add(mut pc, PC_XMM64, i, PC_XMM64, fp) }
            else { movsd_mx(mut a, RSP, i * 8, fp) }
            fp += 1
        } else {
            let src = x64_sysv_int_reg(gp)
            if i < 4 { pc_add(mut pc, PC_GPR, win_reg(i), PC_GPR, src) }
            else { mov_mr(mut a, RSP, i * 8, src) }
            gp += 1
        }
        i += 1
    }
    x64_emit_parallel_copies(mut a, pc)
    call_iat(mut a, id)
    add_ri(mut a, RSP, frame)
    ret(mut a)
}

pub struct ImportDirectory {
    pub rva: i64,
    pub size: i64,
    pub iat_rva: i64,
    pub iat_size: i64,
}

// One optional extra symbol at the end of the module's symbol space belongs
// to startup. Reuse an existing ExitProcess import when the runtime calls it.
fn import_name(names: StrVec, id: i64) -> str {
    if id == names.len() { return "ExitProcess" }
    names.get(id)
}

// Put the descriptors, lookup tables, contiguous IAT and hint/name records
// after the immutable constants. The loader temporarily unprotects the IAT
// while resolving imports. The image needs no permanently writable code.
pub fn emit_imports(names: StrVec, rel_kind: Vec[i64], rel_sym: Vec[i64], first: i64, mut ro: Bytes, base: i64,
                mut slots: Vec[i64]) -> ImportDirectory {
    var dlls = StrVec.new()
    var count = 0
    var i = first
    while i < rel_kind.len() {
        if rel_kind[i] == REL_PC32_IAT {
            let id = rel_sym[i]
            if slots[id] == 0 {
                let name = import_dll(import_name(names, id))
                var d = 0
                while d < dlls.len() && !str.eq(dlls.get(d), name) { d += 1 }
                if d == dlls.len() { dlls.push(name) }
                slots[id] = d + 1
                count += 1
            }
        }
        i += 1
    }
    let dir = align_up(ro.len(), 8)
    let size = (dlls.len() + 1) * 20
    let lookup = align_up(dir + size, 8)
    let table_size = (count + dlls.len()) * 8 // one null terminator per DLL
    let iat = lookup + table_size
    pad_to(mut ro, iat + table_size)
    var d = 0
    var offset = 0
    while d < dlls.len() {
        let desc = dir + d * 20
        ro.write_u32_le(desc, base + lookup + offset)
        let dll_rva = base + ro.len()
        ro.write_u32_le(desc + 12, dll_rva)
        ro.write_u32_le(desc + 16, base + iat + offset)
        ro.push_str(dlls.get(d))
        ro.push(0)
        i = 0
        while i < slots.len() {
            if slots[i] == d + 1 {
                if ro.len() % 2 != 0 { ro.push(0) }
                let hint_rva = base + ro.len()
                ro.write_u32_le(lookup + offset, hint_rva)
                ro.write_u32_le(iat + offset, hint_rva)
                ro.push_u16_le(0)
                ro.push_str(import_name(names, i))
                ro.push(0)
                slots[i] = base + iat + offset
                offset += 8
            }
            i += 1
        }
        offset += 8
        d += 1
    }
    ImportDirectory { rva: base + dir, size: size, iat_rva: base + iat, iat_size: table_size }
}

fn valid_fn(a: X64Asm, id: i64, text_len: i64) -> bool {
    id >= 0 && id < a.fn_offs.len() && a.fn_offs[id] >= 0 && a.fn_offs[id] < text_len
}

pub fn valid_ro(m: MirMod, id: i64) -> bool {
    id >= 0 && id < m.ro_offs.len() && m.ro_offs[id] >= 0 && m.ro_offs[id] < m.rodata.len()
}

// Place all zero-initialized objects in the virtual tail of .data, so even
// very large zeroed globals consume no file space.
pub fn layout_globals(m: MirMod, base: i64, mut globals: Vec[i64]) -> i64 {
    if m.glob_sizes.len() != m.glob_init_i64.len() || m.glob_sizes.len() != m.glob_ro_id.len() {
        return -1
    }
    var end = base
    var pass = 0
    while pass < 2 {
        var i = 0
        while i < globals.len() {
            let initialized = m.glob_ro_id[i] >= 0 || m.glob_init_i64[i] != 0
            if initialized == (pass == 0) {
                let size = m.glob_sizes[i]
                if size < 0 || size > MAX_IMAGE { return -1 }
                let bytes = if size < 8 { 8 } else { align_up(size, 8) }
                let alignment = if bytes >= 16 { 16 } else { 8 }
                end = align_up(end, alignment)
                globals[i] = end
                end += bytes
                if end > MAX_IMAGE { return -1 }
            }
            i += 1
        }
        pass += 1
    }
    end - base
}

fn patch_code(mut a: X64Asm, m: MirMod, text_len: i64, ro_rva: i64,
              globals: Vec[i64], thunks: Vec[i64], slots: Vec[i64], mut fixes: Vec[i64]) -> bool {
    var i = 0
    while i < a.rel_pos.len() {
        let pos = a.rel_pos[i]
        let kind = a.rel_kind[i]
        let id = a.rel_sym[i]
        let addend = a.rel_addend[i]
        let absolute = kind == REL_ABS64_FN || kind == REL_ABS64_RO
        let width = if absolute { 8 } else { 4 }
        if pos < 0 || pos > a.code.len() - width || id < 0 { return false }
        var target = 0
        if kind == REL_PC32_FN || kind == REL_ABS64_FN {
            if !valid_fn(a, id, text_len) { return false }
            target = PAGE + a.fn_offs[id]
        } else if kind == REL_PC32_RO || kind == REL_ABS64_RO {
            if !valid_ro(m, id) { return false }
            target = ro_rva + m.ro_offs[id]
        } else if kind == REL_PC32_GLOB {
            if id >= globals.len() { return false }
            target = globals[id]
        } else if kind == REL_PC32_EXT {
            if id >= thunks.len() || thunks[id] <= 0 { return false }
            target = thunks[id]
        } else if kind == REL_PC32_IAT {
            if id >= slots.len() || slots[id] == 0 { return false }
            target = slots[id]
        } else { return false }
        let rva = PAGE + pos
        if absolute {
            let address = IMAGE_BASE + target + addend
            a.code.write_u64_le(pos, address)
            fixes.push(rva)
        } else {
            let delta = target - (rva + 4)
            if addend < -2147483648 - delta || addend > 2147483647 - delta { return false }
            a.code.write_u32_le(pos, delta + addend)
        }
        i += 1
    }
    true
}

pub fn emit_data(m: MirMod, globals: Vec[i64], ro_rva: i64, data_rva: i64,
                 mut data: Bytes, mut fixes: Vec[i64]) -> bool {
    var i = 0
    while i < globals.len() {
        let id = m.glob_ro_id[i]
        if id >= 0 || m.glob_init_i64[i] != 0 {
            pad_to(mut data, globals[i] - data_rva)
            if id >= 0 {
                if !valid_ro(m, id) { return false }
                data.push_u64_le(IMAGE_BASE + ro_rva + m.ro_offs[id])
                fixes.push(globals[i])
            } else {
                data.push_u64_le(m.glob_init_i64[i])
            }
        }
        i += 1
    }
    true
}

// x64_enc emits fixups in instruction order, followed by initialized globals
// in address order. Each IMAGE_BASE_RELOCATION block covers a single page.
pub fn emit_relocs(fixes: Vec[i64]) -> Bytes {
    var relocs = Bytes.new()
    if fixes.len() == 0 {
        // A fully RIP-relative image can still be rebased. Include a valid
        // block with two IMAGE_REL_BASED_ABSOLUTE (no-op) padding entries.
        relocs.push_u32_le(PAGE)
        relocs.push_u32_le(12)
        relocs.push_u32_le(0)
    }
    var i = 0
    while i < fixes.len() {
        let page = fixes[i] & -PAGE
        let begin = relocs.len()
        relocs.push_u32_le(page)
        relocs.push_u32_le(0)
        while i < fixes.len() && (fixes[i] & -PAGE) == page {
            relocs.push_u16_le(0xa000 | (fixes[i] - page)) // IMAGE_REL_BASED_DIR64
            i += 1
        }
        if relocs.len() % 4 != 0 { relocs.push_u16_le(0) }
        let size = relocs.len() - begin
        relocs.write_u32_le(begin + 4, size)
    }
    relocs
}

fn section(mut exe: Bytes, name: str, rva: i64, virtual_size: i64,
           file_off: i64, raw_size: i64, flags: i64) {
    let end = exe.len() + 8
    exe.push_str(name)
    pad_to(mut exe, end)
    exe.push_u32_le(virtual_size)
    exe.push_u32_le(rva)
    exe.push_u32_le(raw_size)
    exe.push_u32_le(file_off)
    exe.push_u64_le(0) // no COFF relocations or line numbers
    exe.push_u32_le(0)
    exe.push_u32_le(flags)
}

// The DOS header, PE signature, COFF header, 240-byte PE32+ optional header
// and at most four section headers fit in one 512-byte file alignment unit.
pub fn image(text: Bytes, entry: i64, ro: Bytes, ro_rva: i64, imports: ImportDirectory,
         data: Bytes, data_rva: i64, data_size: i64, relocs: Bytes, machine: i64) -> Bytes {
    let text_raw = align_up(text.len(), FILE_ALIGN)
    let ro_raw = align_up(ro.len(), FILE_ALIGN)
    let data_raw = align_up(data.len(), FILE_ALIGN)
    let reloc_raw = align_up(relocs.len(), FILE_ALIGN)
    let ro_off = FILE_ALIGN + text_raw
    let data_off = ro_off + ro_raw
    let reloc_off = data_off + data_raw
    let reloc_rva = align_up(data_rva + data_size, PAGE)
    let image_size = align_up(reloc_rva + relocs.len(), PAGE)
    if image_size > MAX_IMAGE { return Bytes.new() }
    var exe = Bytes.with_capacity(reloc_off + reloc_raw)
    exe.push_u16_le(0x5a4d) // MZ
    pad_to(mut exe, 60)
    exe.push_u32_le(64)
    exe.push_u32_le(0x4550)
    exe.push_u16_le(machine)
    let sections = if data_size == 0 { 3 } else { 4 }
    exe.push_u16_le(sections)
    exe.push_u32_le(0) // deterministic TimeDateStamp
    exe.push_u64_le(0)
    exe.push_u16_le(240)
    exe.push_u16_le(0x22) // EXECUTABLE_IMAGE | LARGE_ADDRESS_AWARE

    exe.push_u16_le(0x20b)
    exe.push_u16_le(1)
    exe.push_u32_le(text_raw)
    exe.push_u32_le(ro_raw + data_raw + reloc_raw)
    let zero_fill = if data_size > data_raw { data_size - data_raw } else { 0 }
    exe.push_u32_le(zero_fill)
    exe.push_u32_le(entry)
    exe.push_u32_le(PAGE)
    exe.push_u64_le(IMAGE_BASE)
    exe.push_u32_le(PAGE)
    exe.push_u32_le(FILE_ALIGN)
    exe.push_u32_le(6) // minimum OS 6.0
    exe.push_u32_le(0)
    exe.push_u32_le(6) // subsystem version 6.0
    exe.push_u32_le(0)
    exe.push_u32_le(image_size)
    exe.push_u32_le(FILE_ALIGN)
    exe.push_u32_le(0)
    exe.push_u16_le(3) // Windows console
    exe.push_u16_le(0x8160) // HIGH_ENTROPY_VA | DYNAMIC_BASE | NX_COMPAT | TERMINAL_SERVER_AWARE
    exe.push_u64_le(16 * 1024 * 1024) // stack reserve
    exe.push_u64_le(64 * 1024)        // stack commit
    exe.push_u64_le(1024 * 1024)      // heap reserve
    exe.push_u64_le(PAGE)             // heap commit
    exe.push_u32_le(0)
    exe.push_u32_le(16)
    var i = 0
    while i < 16 {
        if i == 1 {
            exe.push_u32_le(imports.rva)
            exe.push_u32_le(imports.size)
        } else if i == 5 {
            exe.push_u32_le(reloc_rva)
            exe.push_u32_le(relocs.len())
        } else if i == 12 {
            exe.push_u32_le(imports.iat_rva)
            exe.push_u32_le(imports.iat_size)
        } else { exe.push_u64_le(0) }
        i += 1
    }
    section(mut exe, ".text", PAGE, text.len(), FILE_ALIGN, text_raw, 0x60000020)
    section(mut exe, ".rdata", ro_rva, ro.len(), ro_off, ro_raw, 0x40000040)
    if data_size > 0 {
        let off = if data_raw == 0 { 0 } else { data_off }
        let flags = if data_raw == 0 { 0xc0000080 } else { 0xc0000040 }
        section(mut exe, ".data", data_rva, data_size, off, data_raw, flags)
    }
    section(mut exe, ".reloc", reloc_rva, relocs.len(), reloc_off, reloc_raw, 0x42000040)
    pad_to(mut exe, FILE_ALIGN)
    exe.push_bytes(text)
    pad_to(mut exe, ro_off)
    exe.push_bytes(ro)
    pad_to(mut exe, data_off)
    exe.push_bytes(data)
    pad_to(mut exe, reloc_off)
    exe.push_bytes(relocs)
    pad_to(mut exe, reloc_off + reloc_raw)
    exe
}

/// Append startup and thunks, resolve the assembled module in place and
/// return its complete PE image. A failed link produces an empty buffer.
pub fn pe_link_bytes(m: MirMod, mut a: X64Asm, entry_fn: i64, init_fn: i64) -> Bytes {
    let text_len = a.code.len()
    if str.len(a.error) > 0 || a.fix_pos.len() != 0 || !valid_fn(a, entry_fn, text_len) ||
       (init_fn >= 0 && !valid_fn(a, init_fn, text_len)) { return Bytes.new() }
    let nrel = a.rel_pos.len()
    if a.rel_kind.len() != nrel || a.rel_sym.len() != nrel || a.rel_addend.len() != nrel {
        return Bytes.new()
    }
    let n = m.ext_syms.len()
    let exit_id = m.ext_sym_map.get_or("ExitProcess", n)
    var sites = Vec[i64].zeroed(n)
    var thunks = Vec[i64].zeroed(n)
    if n > 0 && !collect_calls(m, mut sites) { return Bytes.new() }
    var i = 0
    while i < nrel {
        let pos = a.rel_pos[i]
        let kind = a.rel_kind[i]
        let width = if kind == REL_ABS64_FN || kind == REL_ABS64_RO { 8 } else { 4 }
        if pos < 0 || pos > text_len - width || kind == REL_PC32_IAT { return Bytes.new() }
        if kind == REL_PC32_EXT {
            let id = a.rel_sym[i]
            if id < 0 || id >= n || sites[id] == 0 { return Bytes.new() }
            thunks[id] = -1
        }
        i += 1
    }

    x64_align(mut a, 16)
    let start = PAGE + a.code.len()
    emit_start(mut a, entry_fn, init_fn, exit_id)
    i = 0
    while i < n {
        if thunks[i] == -1 {
            let name = m.ext_syms.get(i)
            if str.len(name) == 0 || str.count_byte(name, 0) != 0 { return Bytes.new() }
            x64_align(mut a, 16)
            thunks[i] = PAGE + a.code.len()
            if str.eq(name, "grace_win_thread_start") {
                if m.in_aux_len[sites[i] - 1] != 0 { return Bytes.new() }
                emit_thread_start(mut a)
            } else {
                emit_thunk(mut a, m, sites[i] - 1, i)
            }
        }
        i += 1
    }

    let ro_rva = align_up(PAGE + a.code.len(), PAGE)
    if ro_rva + m.rodata.len() > MAX_IMAGE { return Bytes.new() }
    var ro = Bytes.with_capacity(m.rodata.len() + 128 + n * 64)
    ro.push_bytes(m.rodata)
    var slots = Vec[i64].zeroed(n + 1)
    let imports = emit_imports(m.ext_syms, a.rel_kind, a.rel_sym, nrel, mut ro, ro_rva, mut slots)
    let data_rva = align_up(ro_rva + ro.len(), PAGE)
    var globals = Vec[i64].zeroed(m.glob_sizes.len())
    let data_size = layout_globals(m, data_rva, mut globals)
    if data_size < 0 { return Bytes.new() }
    var fixes = Vec[i64].new()
    if !patch_code(mut a, m, text_len, ro_rva, globals, thunks, slots, mut fixes) {
        return Bytes.new()
    }
    var data = Bytes.new()
    if !emit_data(m, globals, ro_rva, data_rva, mut data, mut fixes) { return Bytes.new() }
    let relocs = emit_relocs(fixes)
    image(a.code, start, ro, ro_rva, imports, data, data_rva, data_size, relocs, 0x8664)
}

/// Generate a standalone Windows x64 console executable. Returns the number
/// of bytes written, or zero on code generation, link or filesystem errors.
pub fn pe_codegen_module(m: MirMod, entry_fn: i64, init_fn: i64, out_path: str) -> i64 with fs.Write {
    var a = x64_codegen_to_asm_windows(m)
    if str.len(a.error) > 0 {
        io.eprintln("error: " + a.error)
        return 0
    }
    let exe = pe_link_bytes(m, mut a, entry_fn, init_fn)
    if exe.len() == 0 { return 0 }
    let parent = fs.path_parent(out_path)
    if str.len(parent) > 0 && !fs.mkdir_all(parent) { return 0 }
    if !fs.write_bytes(out_path, exe) { return 0 }
    exe.len()
}
