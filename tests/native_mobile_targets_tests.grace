// Verify iOS ARM64, iOS Simulator (ARM64) and Android ARM64 target resolution,
// codegen invariants, Mach-O headers/signing, and Android static/dynamic PIE ELFs.
use std.crypto
use std.str
use compiler.build_pipe.*
use compiler.native_target.*
use compiler.mir.*
use compiler.arm64_enc.*
use compiler.arm64_isel.*
use compiler.macho_linker.*
use compiler.arm64_elf.*

fn macho_cmd(b: Bytes, kind: i64, segment: str) -> i64 {
    var pos = 32
    let end = pos + b.read_u32_le(20)
    while pos < end {
        if b.read_u32_le(pos) == kind && (kind != 0x19 ||
           (b.slice_eq_str(pos + 8, str.len(segment), segment) && b[pos + 8 + str.len(segment)] == 0)) {
            return pos
        }
        let size = b.read_u32_le(pos + 4)
        assert size >= 8 && (size & 7) == 0 && pos + size <= end
        pos += size
    }
    -1
}

fn macho_section(b: Bytes, segment: str, name: str) -> i64 {
    let cmd = macho_cmd(b, 0x19, segment)
    assert cmd >= 0
    var i = 0
    while i < b.read_u32_le(cmd + 64) {
        let at = cmd + 72 + i * 80
        if b.slice_eq_str(at, str.len(name), name) && b[at + str.len(name)] == 0 { return at }
        i += 1
    }
    -1
}

fn check_macho_sig_16k(b: Bytes) {
    let cmd = macho_cmd(b, 0x1d, "")
    assert cmd >= 0
    let off = b.read_u32_le(cmd + 8)
    let size = b.read_u32_le(cmd + 12)
    assert((off & 15) == 0 && off + size == b.len())
    assert b.read_u32_be(off) == 0xfade0cc0 && b.read_u32_be(off + 4) == size
    let cd = off + b.read_u32_be(off + 16)
    assert b.read_u32_be(cd) == 0xfade0c02 && b.read_u32_be(cd + 36) == (0x20020000 | 14)
    let hashes = cd + b.read_u32_be(cd + 16)
    let count = b.read_u32_be(cd + 28)
    let page_size = 16384
    assert count == (off + page_size - 1) / page_size && hashes + count * 32 == b.len()
    var i = 0
    while i < count {
        let start = i * page_size
        let n = if off - start < page_size { off - start } else { page_size }
        let digest = crypto.sha256_raw(b.slice_copy(start, n))
        assert b.slice_eq(hashes + i * 32, 32, digest, 0)
        i += 1
    }
}

fn val(mut m: MirMod, bb: i64, op: i64, ty: i64, sub: i64, src: i64, imm: i64) -> i64 {
    let dst = mir_new_vreg(mut m, ty)
    let _ = mir_emit(mut m, bb, op, ty, sub, dst, src, -1, -1, imm)
    dst
}

test "Mobile target aliases, canonical triples and platform module routing" {
    assert str.eq(bp_normalize_target("ios-arm64"), "aarch64-apple-ios")
    assert str.eq(bp_normalize_target("ios"), "aarch64-apple-ios")
    assert str.eq(bp_normalize_target("arm64-apple-ios"), "aarch64-apple-ios")
    assert str.eq(bp_normalize_target("aarch64-apple-ios"), "aarch64-apple-ios")
    assert str.eq(bp_normalize_target("ios-sim"), "aarch64-apple-ios-simulator")
    assert str.eq(bp_normalize_target("ios-simulator"), "aarch64-apple-ios-simulator")
    assert str.eq(bp_normalize_target("ios-sim-arm64"), "aarch64-apple-ios-simulator")
    assert str.eq(bp_normalize_target("arm64-apple-ios-simulator"), "aarch64-apple-ios-simulator")
    assert str.eq(bp_normalize_target("aarch64-apple-ios-simulator"), "aarch64-apple-ios-simulator")
    assert str.eq(bp_normalize_target("android-arm64"), "aarch64-linux-android")
    assert str.eq(bp_normalize_target("android"), "aarch64-linux-android")
    assert str.eq(bp_normalize_target("aarch64-linux-android"), "aarch64-linux-android")
    assert str.eq(bp_normalize_target("arm64-linux-android"), "aarch64-linux-android")
    // x86_64 iOS simulator is intentionally unsupported.
    assert str.eq(bp_normalize_target("x86_64-apple-ios-simulator"), "")
    assert str.eq(bp_normalize_target("ios-sim-x64"), "")

    assert native_target("aarch64-apple-ios") == NATIVE_IOS_ARM64
    assert native_target("aarch64-apple-ios-simulator") == NATIVE_IOS_SIM
    assert native_target("aarch64-linux-android") == NATIVE_ANDROID_ARM64
    assert str.eq(target_label(NATIVE_IOS_ARM64), "ios-arm64")
    assert str.eq(target_label(NATIVE_IOS_SIM), "ios-sim")
    assert str.eq(target_label(NATIVE_ANDROID_ARM64), "android-arm64")

    assert target_ios(NATIVE_IOS_ARM64) && target_ios(NATIVE_IOS_SIM) && !target_ios(NATIVE_MAC_ARM64)
    assert target_darwin(NATIVE_IOS_ARM64) && target_darwin(NATIVE_IOS_SIM) && target_darwin(NATIVE_MAC_ARM64)
    assert target_android(NATIVE_ANDROID_ARM64) && !target_android(NATIVE_LINUX_ARM64)
    assert target_arm64(NATIVE_IOS_ARM64) && target_arm64(NATIVE_IOS_SIM) && target_arm64(NATIVE_ANDROID_ARM64)
    assert target_ui_unsupported(NATIVE_IOS_ARM64) && target_ui_unsupported(NATIVE_IOS_SIM) && target_ui_unsupported(NATIVE_ANDROID_ARM64)

    assert str.eq(platform_module(NATIVE_IOS_ARM64, "std.rt_arch"), "std.rt_arch_arm64")
    assert str.eq(platform_module(NATIVE_IOS_ARM64, "std.rt_os"), "std.rt_darwin")
    assert str.eq(platform_module(NATIVE_IOS_ARM64, "std.rt_darwin_abi"), "std.rt_darwin_ios")
    assert str.eq(platform_module(NATIVE_MAC_ARM64, "std.rt_darwin_abi"), "std.rt_darwin_abi")
    assert str.eq(platform_module(NATIVE_IOS_SIM, "std.rt_fs_sys_time"), "std.rt_darwin_fs")
    assert str.eq(platform_module(NATIVE_IOS_SIM, "std.rt_net_os"), "std.rt_net_darwin")
    assert str.eq(platform_module(NATIVE_ANDROID_ARM64, "std.rt_arch"), "std.rt_arch_arm64")
    assert str.eq(platform_module(NATIVE_ANDROID_ARM64, "std.rt_os"), "std.rt_linux")
    assert str.eq(platform_module(NATIVE_ANDROID_ARM64, "std.rt_linux_abi"), "std.rt_android_arm64")
    assert str.eq(platform_module(NATIVE_ANDROID_ARM64, "std.rt_net_os"), "std.rt_net_linux")
    assert str.eq(platform_module(NATIVE_ANDROID_ARM64, "std.rt_fs_sys_time"), "std.rt_fs_sys_time")
}

test "iOS ARM64 Mach-O emits PLATFORM_IOS, LC_ENCRYPTION_INFO_64, page-aligned __text and signed 16K pages" {
    var m = mir_new()
    let ro = mir_intern_str(mut m, "ios_device")
    let _ = mir_add_global_ro(mut m, "g", 8, ro)
    let entry = mir_add_fn(mut m, "main", 0, MT_I64, 0)
    var a = arm64_new()
    a.ios = true
    a.fn_offs.push(0)
    a64_mov_imm(mut a, 0, 7)
    a64_emit(mut a, 0xd65f03c0)

    let b = macho_link_bytes_for(m, mut a, entry, -1, MACH_PLATFORM_IOS)
    assert(b.len() > 0, a.error)
    assert b.read_u32_le(0) == 0xfeedfacf && b.read_u32_le(4) == 0x0100000c
    let bv = macho_cmd(b, 0x32, "")
    assert bv >= 0
    assert b.read_u32_le(bv + 8) == MACH_PLATFORM_IOS
    assert b.read_u32_le(bv + 12) == 0x000f0000 && b.read_u32_le(bv + 16) == 0x000f0000

    let main_cmd = macho_cmd(b, 0x80000028, "")
    assert main_cmd >= 0
    assert b.read_u64_le(main_cmd + 8) == 16384 && b.read_u64_le(main_cmd + 16) == 0

    let text_sec = macho_section(b, "__TEXT", "__text")
    assert text_sec >= 0 && b.read_u32_le(text_sec + 48) == 16384

    let enc = macho_cmd(b, 0x2c, "")
    assert enc >= 0
    let text_seg = macho_cmd(b, 0x19, "__TEXT")
    assert b.read_u32_le(enc + 8) == 16384
    assert b.read_u32_le(enc + 12) == b.read_u64_le(text_seg + 48) - 16384
    assert b.read_u32_le(enc + 16) == 0 && b.read_u32_le(enc + 20) == 0

    check_macho_sig_16k(b)
    assert macho_link_bytes_for(m, mut a, entry, -1, MACH_PLATFORM_IOS).eq(b)
}

test "iOS Simulator Mach-O emits PLATFORM_IOSSIMULATOR without encryption info and iOS traps avoid raw svc" {
    var m = mir_new()
    let msg = mir_intern_str(mut m, "boom")
    let f = mir_add_fn(mut m, "main", 0, MT_VOID, 0)
    let bb = mir_add_bb(mut m, f)
    let _ = mir_emit(mut m, bb, MOP_TRAP, MT_VOID, 0, -1, -1, -1, -1, msg)

    var a = arm64_new()
    a.ios = true
    assert(arm64_codegen(mut a, m, true), a.error)
    // Verify zero `svc` instructions were emitted in the generated machine code.
    var off = 0
    while off + 4 <= a.code.len() {
        let w = a.code.read_u32_le(off)
        assert((w & 0xFFE0001F) != 0xD4000001, "raw svc emitted for iOS target")
        off += 4
    }

    let b = macho_link_bytes_for(m, mut a, f, -1, MACH_PLATFORM_IOSSIMULATOR)
    assert(b.len() > 0, a.error)
    let bv = macho_cmd(b, 0x32, "")
    assert bv >= 0 && b.read_u32_le(bv + 8) == MACH_PLATFORM_IOSSIMULATOR
    assert macho_cmd(b, 0x2c, "") == -1
    let main_cmd = macho_cmd(b, 0x80000028, "")
    assert main_cmd >= 0 && b.read_u64_le(main_cmd + 8) == 2048 && b.read_u64_le(main_cmd + 16) == 0
    // Both _write and __exit must be bound via __got / __stubs.
    let got = macho_section(b, "__DATA_CONST", "__got")
    assert got >= 0 && b.read_u64_le(got + 40) == 16
    check_macho_sig_16k(b)

    // Raw MOP_SYSCALL must be rejected on iOS targets.
    var m2 = mir_new()
    let g = mir_add_fn(mut m2, "bad_sys", 0, MT_I64, 0)
    let gbb = mir_add_bb(mut m2, g)
    let rv = mir_new_vreg(mut m2, MT_I64)
    let _ = mir_emit_call(mut m2, gbb, MOP_SYSCALL, MT_I64, rv, -1, 20, Vec[i64].new())
    let _ = mir_emit(mut m2, gbb, MOP_RET, MT_VOID, 0, -1, rv, -1, -1, 0)
    var a2 = arm64_new()
    a2.ios = true
    assert !arm64_codegen(mut a2, m2, true)
    assert str.contains(a2.error, "iOS")
}

test "Android ARM64 static PIE emits ET_DYN, 64K-aligned segments, x28 TLS and self-relocation table" {
    var m = mir_new()
    let ro = mir_intern_str(mut m, "android_static")
    let g = mir_add_global_ro(mut m, "banner", 8, ro)
    let f = mir_add_fn(mut m, "main", 0, MT_I64, 0)
    let bb = mir_add_bb(mut m, f)
    let tp = val(mut m, bb, MOP_THREAD_PTR, MT_PTR, 0, -1, 0)
    let _ = mir_emit(mut m, bb, MOP_SET_THREAD_PTR, MT_VOID, 0, -1, tp, -1, -1, 0)
    let ga = val(mut m, bb, MOP_CONST_GLOBAL, MT_PTR, 0, -1, g)
    let gp = val(mut m, bb, MOP_LOAD, MT_PTR, MW_I64, ga, 0)
    let ch = val(mut m, bb, MOP_LOAD, MT_I64, MW_U8, gp, 0)
    let _ = mir_emit(mut m, bb, MOP_RET, MT_VOID, 0, -1, ch, -1, -1, 0)

    var a = arm64_new()
    a.android = true
    assert(arm64_codegen(mut a, m, false), a.error)
    // Verify Android uses x28 for TLS, never mrs/msr tpidr_el0.
    var off = 0
    while off + 4 <= a.code.len() {
        let w = a.code.read_u32_le(off)
        assert((w & 0xFFFFFFE0) != 0xD53BD040 && (w & 0xFFFFFFE0) != 0xD51BD040, "tpidr_el0 emitted for Android")
        off += 4
    }

    let elf = arm64_elf_link_bytes_android(m, mut a, f, -1)
    assert(elf.len() > 0, a.error)
    assert elf.read_u32_le(0) == 0x464C457F
    assert elf.read_u16_le(16) == 3 // ET_DYN (PIE)
    assert elf.read_u16_le(18) == 183 // EM_AARCH64
    let phnum = elf.read_u16_le(56)
    assert phnum == 4 // RX, RO, RW, PT_GNU_STACK (no PT_INTERP, no PT_TLS)
    var i = 0
    var loads = 0
    while i < phnum {
        let ph = 64 + i * 56
        let ptype = elf.read_u32_le(ph)
        assert ptype != 3 && ptype != 7 // no PT_INTERP or PT_TLS
        if ptype == 1 {
            let pflags = elf.read_u32_le(ph + 4)
            assert((pflags & 6) != 6 || (pflags & 1) == 0) // no W+X
            assert elf.read_u64_le(ph + 48) == 65536 // 64K alignment satisfies 16K pages
            assert((elf.read_u64_le(ph + 8) & 65535) == (elf.read_u64_le(ph + 16) & 65535))
            loads += 1
        }
        i += 1
    }
    assert loads == 3
    assert arm64_elf_link_bytes_android(m, mut a, f, -1).eq(elf)
}

test "Android ARM64 dynamic PIE emits linker64, libc.so/libdl.so, BIND_NOW/PIE flags and R_AARCH64_RELATIVE" {
    var m = mir_new()
    mir_add_link_lib(mut m, "m")
    let ro = mir_intern_str(mut m, "hello_bionic")
    let g_str = mir_add_global_ro(mut m, "g_str", 8, ro)
    let _ = mir_add_global(mut m, "gm_std_rt_ulinux__g_linux_pthread_create", 8, 0)
    let _ = mir_add_global(mut m, "gm_std_rt_ulinux__g_linux_pthread_join", 8, 0)
    let sym_strlen = mir_add_ext_sym(mut m, "strlen")

    let f = mir_add_fn(mut m, "main", 0, MT_I64, 0)
    let bb = mir_add_bb(mut m, f)
    let ga = val(mut m, bb, MOP_CONST_GLOBAL, MT_PTR, 0, -1, g_str)
    let gp = val(mut m, bb, MOP_LOAD, MT_PTR, MW_I64, ga, 0)
    var args = Vec[i64].new()
    args.push(gp)
    let rv = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit_call(mut m, bb, MOP_CALL_EXT, MT_I64, rv, -1, sym_strlen, args)
    let _ = mir_emit(mut m, bb, MOP_RET, MT_VOID, 0, -1, rv, -1, -1, 0)

    var a = arm64_new()
    a.android = true
    assert(arm64_codegen(mut a, m, false), a.error)
    let elf = arm64_elf_link_bytes_android(m, mut a, f, -1)
    assert(elf.len() > 0, a.error)
    assert elf.read_u16_le(16) == 3 // ET_DYN
    let phnum = elf.read_u16_le(56)
    assert phnum == 7 // PHDR, INTERP, RX, RO, RW, DYNAMIC, GNU_STACK (no PT_TLS)

    var interp_off = -1
    var interp_sz = 0
    var dyn_off = -1
    var dyn_sz = 0
    var rx_filesz = 0
    var ro_off = -1
    var ro_vaddr = -1
    var i = 0
    while i < phnum {
        let ph = 64 + i * 56
        let ptype = elf.read_u32_le(ph)
        assert ptype != 7 // no PT_TLS
        if ptype == 3 {
            interp_off = elf.read_u64_le(ph + 8)
            interp_sz = elf.read_u64_le(ph + 32)
        } else if ptype == 2 {
            dyn_off = elf.read_u64_le(ph + 8)
            dyn_sz = elf.read_u64_le(ph + 32)
        } else if ptype == 1 && elf.read_u32_le(ph + 4) == 5 {
            rx_filesz = elf.read_u64_le(ph + 32)
        } else if ptype == 1 && elf.read_u32_le(ph + 4) == 4 {
            ro_off = elf.read_u64_le(ph + 8)
            ro_vaddr = elf.read_u64_le(ph + 16)
        }
        i += 1
    }
    assert interp_off > 0 && interp_sz == 21
    assert elf.slice_eq_str(interp_off, 20, "/system/bin/linker64")
    assert dyn_off > 0 && dyn_sz > 0
    // Verify 3 direct 12-byte GOT stubs (no dead 32-byte PLT0): adrp x16; ldr x16, [x16, #lo]; br x16.
    let plt_start = rx_filesz - 3 * 12
    assert((elf.read_u32_le(plt_start) & 0x9F00001F) == 0x90000010)
    assert((elf.read_u32_le(plt_start + 4) & 0xFFC003FF) == 0xF9400210)
    assert elf.read_u32_le(plt_start + 8) == 0xD61F0200
    assert elf.read_u32_le(plt_start + 20) == 0xD61F0200
    assert elf.read_u32_le(plt_start + 32) == 0xD61F0200

    var flags_val = 0
    var flags1_val = 0
    var relasz = 0
    var relacount = 0
    var pltrelsz = 0
    var strtab_va = 0
    var needed_offs = Vec[i64].new()
    var pos = dyn_off
    while pos + 16 <= dyn_off + dyn_sz {
        let tag = elf.read_u64_le(pos)
        let dv = elf.read_u64_le(pos + 8)
        if tag == 0 { break }
        if tag == 1 { needed_offs.push(dv) }
        else if tag == 30 { flags_val = dv }
        else if tag == 0x6FFFFFFB { flags1_val = dv }
        else if tag == 8 { relasz = dv }
        else if tag == 0x6FFFFFF9 { relacount = dv }
        else if tag == 2 { pltrelsz = dv }
        else if tag == 5 { strtab_va = dv }
        pos += 16
    }
    assert flags_val == 8 // DF_BIND_NOW
    assert flags1_val == 1 // DF_1_NOW (warning-free on API 21+)
    // 3 R_AARCH64_RELATIVE entries: g_str + pthread_create + pthread_join
    assert relacount == 3 && relasz == 72
    // 3 R_AARCH64_JUMP_SLOT entries: strlen + pthread_create + pthread_join
    assert pltrelsz == 72
    assert needed_offs.len() == 3
    let strtab_foff = ro_off + (strtab_va - ro_vaddr)
    assert elf.slice_eq_str(strtab_foff + needed_offs[0], 7, "libc.so")
    assert elf.slice_eq_str(strtab_foff + needed_offs[1], 8, "libdl.so")
    assert elf.slice_eq_str(strtab_foff + needed_offs[2], 7, "libm.so")
    assert arm64_elf_link_bytes_android(m, mut a, f, -1).eq(elf)
}

test "Android ARM64 dynamic PIE handles link-lib with zero live external calls" {
    var m = mir_new()
    mir_add_link_lib(mut m, "z")
    let f = mir_add_fn(mut m, "main", 0, MT_I64, 0)
    let bb = mir_add_bb(mut m, f)
    let c = val(mut m, bb, MOP_CONST_I64, MT_I64, 0, -1, 9)
    let _ = mir_emit(mut m, bb, MOP_RET, MT_VOID, 0, -1, c, -1, -1, 0)
    var a = arm64_new()
    a.android = true
    assert(arm64_codegen(mut a, m, false), a.error)
    let elf = arm64_elf_link_bytes_android(m, mut a, f, -1)
    assert(elf.len() > 0, a.error)
    assert elf.read_u16_le(16) == 3
    assert elf.read_u16_le(56) == 7
}
