// Native whole-program pipeline. Parse and type-check before cache lookup.
// All supported executables are linked directly from verified MIR.

use std.fs
use std.io
use std.str
use std.sys
use std.crypto
use std.enc
use compiler.ast.*
use compiler.elf_direct.*
use compiler.checker.*
use compiler.mono.*
use compiler.parser.*
use compiler.derive.{expand_derives_and_comptime}
use compiler.effects_lower.*
use compiler.mir.*
use compiler.mir_lower.*
use compiler.mir_own.*
use compiler.mir_opt.*
use compiler.x64_isel.*

use compiler.native_target.*
use compiler.arm64_elf.*
use compiler.macho_linker.*
use compiler.pe_linker.*
use compiler.arm64_pe.*
use compiler.mir_wasm.*
use compiler.native_cache.*

pub fn native_supports_target(triple: str) -> bool {
    native_target(triple) != NATIVE_NONE
}

// The temporary file is adjacent to the destination for atomic publication.
// This also permits rebuilding a currently running executable.
pub fn native_tmp(dir: str) -> str {
    let suffix = enc.hex_encode_bytes(crypto.random_bytes(16))
    let filename = str.concat(".grace-", suffix)
    if target_windows(native_host()) { return fs.path_join(dir, str.concat(filename, ".exe")) }
    fs.path_join(dir, filename)
}

fn native_verify(m: MirMod, phase: str) -> bool {
    let problem = mir_verify(m)
    if str.len(problem) == 0 { return true }
    io.eprintln(str.concat("error: invalid MIR after ", str.concat(phase, str.concat(": ", problem))))
    false
}

static mut g_native_last_server_fns: i64 = 0

pub fn native_last_server_fn_count() -> i64 {
    g_native_last_server_fns
}

fn native_count_server_fns(mod_node: i64) -> i64 {
    if mod_node < 0 { return 0 }
    var cnt: i64 = 0
    let n = ast_clen(mod_node)
    var i: i64 = 0
    while i < n {
        let it = ast_child(mod_node, i)
        if g_n_kind[it] == NK_FN && (g_n_i0[it] & FN_SERVER) != 0 {
            cnt += 1
        }
        i += 1
    }
    cnt
}

pub fn native_compile(
    path: str, src: str, out: str, level: i64, checked: bool,
    tests: bool, emit_mir: bool, supercompile: bool, target: i64, triple: str,
) -> bool with fs.Read + fs.Write {
    g_native_last_server_fns = 0
    if !emit_mir && !supercompile && !str.eq(path, "<repl>") {
        var fast_hit = NativeFastHit { srv_fns: 0 }
        if native_cache_fast_restore(path, src, out, level, checked, tests, target, triple, mut fast_hit) {
            g_native_last_server_fns = fast_hit.srv_fns
            return true
        }
    }
    // .gmeta interfaces omit bodies, so they cannot be used for MIR lowering.
    let root = parse_program_for_target(path, src, false, "mir", target)
    if g_mod_by_key.contains("std.ui") && target_windows(target) {
        io.eprintln("error: Windows desktop UI is not supported")
        return false
    }
    let srv_fns = native_count_server_fns(root)
    g_native_last_server_fns = srv_fns
    // The key covers the compiler image and every parsed source, so a hit is
    // the output of an earlier successful check and needs no second check.
    var cache = ""
    if !emit_mir && !supercompile && !str.eq(path, "<repl>") && diag_error_count() == 0 {
        cache = native_cache_path(path, level, checked, tests, target, triple)
        if native_cache_restore_ex(cache, out, target != NATIVE_WEB) {
            native_cache_fast_store(path, level, checked, tests, target, triple, cache, srv_fns)
            return true
        }
    }
    expand_derives_and_comptime(root)
    let mono_errs = mono_module(root)
    effects_lower_module(root)
    let errs = if mono_errs > 0 { diag_error_count() } else { check_module(root) }
    let rendered = diag_render_all(src, path)
    if str.len(rendered) > 0 { io.eprint(rendered) }
    if errs > 0 { return false }
    diag_clear()
    effects_finalize_for_codegen()
    var m = mir_lower_module(root, checked, tests)
    if diag_error_count() > 0 {
        io.eprint(diag_render_all(src, path))
        return false
    }
    let own_errs = mir_check_ownership(m)
    if own_errs > 0 || diag_error_count() > 0 {
        io.eprint(diag_render_all(src, path))
        return false
    }
    let entry = mir_find_fn(m, "main")
    let init = mir_find_fn(m, "grace_rt_init")
    if entry < 0 || m.fn_entry_bb[entry] < 0 {
        io.eprintln("error: native executable requires a main function")
        return false
    }
    if init < 0 || m.fn_entry_bb[init] < 0 {
        io.eprintln("error: missing native runtime entry grace_rt_init")
        return false
    }
    if !native_verify(m, "lowering") { return false }
    mir_optimize(mut m, level)
    if !native_verify(m, "optimization") { return false }
    let dir = fs.path_parent(out)
    if str.len(dir) > 0 && !fs.mkdir_all(dir) {
        io.eprintln(str.concat("error: cannot create output directory ", dir))
        return false
    }
    let tmp = native_tmp(dir)
    var ok = false
    if emit_mir {
        ok = fs.write_text(tmp, mir_dump(m))
    } else if target == NATIVE_WEB {
        let wasm = wasm_codegen_mir(m, entry, init)
        if str.len(wasm_mir_error()) > 0 { io.eprintln(wasm_mir_error()); return false }
        ok = wasm.len() > 0 && fs.write_bytes(tmp, wasm)
    } else if target == NATIVE_WINDOWS_ARM64 {
        ok = arm64_pe_codegen_module(m, entry, init, tmp) > 0
    } else if target == NATIVE_WINDOWS_X64 {
        ok = pe_codegen_module(m, entry, init, tmp) > 0
    } else if target == NATIVE_MAC_X64 {
        ok = macho_x64_codegen_module(m, entry, init, tmp) > 0
    } else if target == NATIVE_MAC_ARM64 {
        ok = macho_codegen_module(m, entry, init, tmp) > 0
    } else if target == NATIVE_LINUX_ARM64 {
        ok = arm64_elf_codegen_module_ex(m, entry, init, tmp, str.ends_with(triple, "-musl")) > 0
    } else if target == NATIVE_LINUX_X64 {
        ok = x64_codegen_module_ex(m, entry, init, tmp, true, str.ends_with(triple, "-musl")) > 0
    }
    if ok && supercompile && target == NATIVE_LINUX_X64 && native_host() == target {
        if !sc_is_program_pure_closed(root) {
            io.eprintln(str.concat("note: --supercompile skipped (impure/open program: ", str.concat(sc_last_reject_reason(), ")")))
        } else {
            var eval_args = StrVec.with_capacity(1)
            eval_args.push(fs.abs_path(tmp))
            let rc = sys.exec_capture(eval_args)
            if rc >= 0 && rc <= 125 && str.len(sys.last_stderr()) == 0 {
                ok = elf_emit_x64_stdout(tmp, sys.last_stdout(), rc) > 0
            } else {
                io.eprintln("note: --supercompile evaluation failed, keeping the native executable")
            }
        }
    }
    if ok && str.len(cache) > 0 {
        native_cache_store(cache, tmp)
        native_cache_fast_store(path, level, checked, tests, target, triple, cache, srv_fns)
    }
    if !ok || !fs.rename(tmp, out) {
        let _ = fs.remove(tmp)
        io.eprintln(str.concat("error: cannot write native output ", out))
        return false
    }
    true
}

pub fn native_run(path: str, dir: str, level: i64, checked: bool, tests: bool, args: StrVec) -> i64 with fs.Read + fs.Write {
    if !native_supports_target("native") {
        io.eprintln("error: no native backend for this host")
        return 1
    }
    let bin = native_tmp(dir)
    if !native_compile(path, fs.read_text(path), bin, level, checked, tests, false, false, native_host(), "native") { return 1 }
    var argv = StrVec.with_capacity(args.len() + 1)
    argv.push(bin)
    var i = 0
    while i < args.len() { argv.push(args.get(i)); i += 1 }
    let status = sys.exec_argv(argv)
    let _ = fs.remove(bin)
    status
}

pub fn native_repl_eval(src: str, dir: str) with fs.Read + fs.Write {
    let bin = native_tmp(dir)
    if !native_compile("<repl>", src, bin, 0, false, false, false, false, native_host(), "native") { return }
    var argv = StrVec.with_capacity(1)
    argv.push(bin)
    let _ = sys.exec_argv(argv)
    let _ = fs.remove(bin)
}
