use std.str
use std.fs
use std.sys
use std.time
use std.crypto
use compiler.ast.*
use compiler.native_cache.*
use compiler.native_target.{native_host, target_label, NATIVE_WEB}
use compiler.parser.{parse_program_cached, parse_program_for_target}
use compiler.checker.{check_module}
use compiler.gmeta.{gmeta_meta_path, gmeta_escape, GMETA_SCHEMA}
use compiler.embedded.{GRACE_VERSION}

fn cache_key(path: str) -> str with fs.Read {
    native_cache_path(path, 0, false, false, native_host(), "native")
}

test "native entries bind runtime and std snapshots and reject damaged or misplaced artifacts" {
    let base = fs.path_join(sys.temp_dir(), "grace_cache_unit_" + str.from_i64(time.now_ns()))
    let old = sys.env("GRACE_CACHE_DIR")
    let had = sys.has_env("GRACE_CACHE_DIR")
    let disabled = sys.has_env("GRACE_NO_CACHE")
    let setting = sys.env("GRACE_NO_CACHE")
    defer {
        if had { let _ = sys.set_env("GRACE_CACHE_DIR", old) }
        else { let _ = sys.unset_env("GRACE_CACHE_DIR") }
        if disabled { let _ = sys.set_env("GRACE_NO_CACHE", setting) }
        let _ = fs.remove_all(base)
    }
    assert fs.mkdir_all(base)
    assert sys.set_env("GRACE_CACHE_DIR", base)
    let _ = sys.unset_env("GRACE_NO_CACHE")
    let path = fs.path_join(base, "app.grace")
    let src = "use std.str\nfn main() { println(str.len(\"ok\")) }\n"
    assert fs.write_text(path, src)
    let node = parse_program_for_target(path, src, false, "mir", native_host())
    assert check_module(node) == 0
    let key = cache_key(path)
    assert key.starts_with(fs.path_join(base, "native"))
    assert key.ends_with(".gexe")
    assert key == cache_key(path)
    assert key != native_cache_path(path, 0, false, true, native_host(), "native")
    assert key != native_cache_path(path, 0, true, false, native_host(), "native")
    assert key != native_cache_path(path, 1, false, false, native_host(), "native")
    assert cache_key("<repl>") == ""
    let library = g_mod_by_key.get_or("std.str", -1)
    let runtime = g_mod_by_key.get_or("std.rt_core", -1)
    assert library > 0 && runtime > 0
    let original = g_mod_src_hash.get(library)
    g_mod_src_hash.set(library, crypto.sha256_str("replacement library"))
    let replaced = cache_key(path)
    assert replaced != "" && replaced != key
    g_mod_src_hash.set(library, original)
    assert cache_key(path) == key
    g_mod_src_hash.set(runtime, crypto.sha256_str("replacement runtime"))
    assert cache_key(path) != key

    let out = fs.path_join(base, "out")
    native_cache_store(key, path)
    assert native_cache_restore(key, out)
    assert fs.read_text(out) == src
    assert fs.write_text(out, "keep this")
    assert fs.copy_file(key, replaced)
    assert !native_cache_restore(replaced, out)
    var bytes = fs.read_bytes(key)
    bytes[0] = bytes[0] ^ 1
    assert fs.write_bytes(key, bytes)
    assert !native_cache_restore(key, out)
    assert fs.write_text(key, "incomplete")
    assert !native_cache_restore(key, out)
    assert fs.read_text(out) == "keep this"
    assert sys.set_env("GRACE_NO_CACHE", "1")
    assert cache_key(path) == ""
    let _ = sys.unset_env("GRACE_NO_CACHE")
}

test "checker metadata respects private items and includes and cannot supply a native body" {
    let base = fs.path_join(sys.temp_dir(), "grace_cache_check_" + str.from_i64(time.now_ns()))
    let old = sys.env("GRACE_CACHE_DIR")
    let had = sys.has_env("GRACE_CACHE_DIR")
    let disabled = sys.has_env("GRACE_NO_CACHE")
    let setting = sys.env("GRACE_NO_CACHE")
    defer {
        if had { let _ = sys.set_env("GRACE_CACHE_DIR", old) }
        else { let _ = sys.unset_env("GRACE_CACHE_DIR") }
        if disabled { let _ = sys.set_env("GRACE_NO_CACHE", setting) }
        let _ = fs.remove_all(base)
    }
    assert fs.mkdir_all(base)
    assert sys.set_env("GRACE_CACHE_DIR", base)
    let _ = sys.unset_env("GRACE_NO_CACHE")
    let path = fs.path_join(base, "main.grace")
    let src = "use leaf\nfn main() -> i64 { leaf.hidden() }\n"
    let leaf = "fn hidden() -> i64 { 123 }\npub fn data() -> str { include_str(\"asset.txt\") }\n"
    let data = fs.path_join(base, "asset.txt")
    assert fs.write_text(path, src)
    assert fs.write_text(fs.path_join(base, "leaf.grace"), leaf)
    assert fs.write_text(data, "one")
    let hash = crypto.sha256_str(leaf)
    let meta = "GMETA\t" + GMETA_SCHEMA + "\t" + GRACE_VERSION +
        "\nKEY\tleaf\nSRC\t" + hash + "\nABI\t" + hash +
        "\nINC\t" + gmeta_escape(data) + "\t" + crypto.sha256_str("one") +
        "\nPRIV\thidden\n---BODY---\n"
    assert fs.write_text(gmeta_meta_path("leaf", hash), meta)
    let root = parse_program_cached(path, src, "check")
    let mid = g_mod_by_key.get_or("leaf", -1)
    assert mid > 0 && g_mod_from_gmeta[mid] == 1
    assert check_cache_path(path, native_host()) == ""
    assert check_module(root) > 0
    assert diag_render_all(src, path).contains("private_item")
    assert cache_key(path) == ""
    let mode = "check-" + target_label(native_host())
    let full = parse_program_for_target(path, src, true, mode, native_host())
    assert g_mod_from_gmeta[g_mod_by_key.get_or("leaf", -1)] == 0
    assert check_module(full) > 0 && diag_render_all(src, path).contains("private_item")
    assert fs.write_text(data, "two")
    let _ = parse_program_cached(path, src, "check")
    assert g_mod_from_gmeta[g_mod_by_key.get_or("leaf", -1)] == 0
}

test "check entries bind the parsed snapshot and cannot hide warnings or survive corruption" {
    let base = fs.path_join(sys.temp_dir(), "grace_check_entry_" + str.from_i64(time.now_ns()))
    let old = sys.env("GRACE_CACHE_DIR")
    let had = sys.has_env("GRACE_CACHE_DIR")
    let disabled = sys.has_env("GRACE_NO_CACHE")
    let setting = sys.env("GRACE_NO_CACHE")
    defer {
        if had { let _ = sys.set_env("GRACE_CACHE_DIR", old) }
        else { let _ = sys.unset_env("GRACE_CACHE_DIR") }
        if disabled { let _ = sys.set_env("GRACE_NO_CACHE", setting) }
        let _ = fs.remove_all(base)
    }
    assert fs.mkdir_all(base)
    assert sys.set_env("GRACE_CACHE_DIR", base)
    let _ = sys.unset_env("GRACE_NO_CACHE")
    let path = fs.path_join(base, "app.grace")
    let src = "fn main() { println(42) }\n"
    let target = native_host()
    let root = parse_program_for_target(path, src, false, "check-" + target_label(target), target)
    let key = check_cache_path(path, target)
    assert key.starts_with(fs.path_join(base, "check")) && key.ends_with(".gcheck")
    assert check_module(root) == 0
    let stats = CheckStats { checked: 1, bounds: 2, div0: 3, preconds: 4, refines: 5 }
    var restored = CheckStats { checked: 0, bounds: 0, div0: 0, preconds: 0, refines: 0 }
    check_cache_store(key, stats)
    assert check_cache_restore(key, mut restored)
    assert restored.checked == 1 && restored.bounds == 2 && restored.div0 == 3
    assert restored.preconds == 4 && restored.refines == 5
    let other = check_cache_path(path, NATIVE_WEB)
    assert other != "" && other != key
    assert fs.copy_file(key, other)
    assert !check_cache_restore(other, mut restored)
    assert fs.remove(other)
    diag_warn("example", "check emitted a warning", 0, 1, "")
    assert check_cache_path(path, target) == ""
    assert !check_cache_restore(key, mut restored)
    check_cache_store(other, stats)
    assert !fs.exists(other)
    diag_clear()
    var entry = fs.read_bytes(key)
    entry[0] = entry[0] ^ 1
    assert fs.write_bytes(key, entry)
    assert !check_cache_restore(key, mut restored)
    assert fs.write_text(key, "incomplete")
    assert !check_cache_restore(key, mut restored)
    assert sys.set_env("GRACE_NO_CACHE", "1")
    assert check_cache_path(path, target) == ""
    let _ = sys.unset_env("GRACE_NO_CACHE")
}

fn cli_check(path: str, target: str) -> i64 {
    var args = StrVec.new()
    args.push(sys.env("GRACE_TEST_BIN") ?? "./build/grace")
    args.push("check")
    args.push(path)
    if target.len() > 0 {
        args.push("--target")
        args.push(target)
    }
    sys.exec_capture(args)
}

test "check CLI reuses only clean full programs and ignores legacy stubs" {
    let base = fs.path_join(sys.temp_dir(), "grace_check_cli_" + str.from_i64(time.now_ns()))
    let old = sys.env("GRACE_CACHE_DIR")
    let had = sys.has_env("GRACE_CACHE_DIR")
    let disabled = sys.has_env("GRACE_NO_CACHE")
    let setting = sys.env("GRACE_NO_CACHE")
    let trace = sys.has_env("GRACE_CACHE_TRACE")
    let tracing = sys.env("GRACE_CACHE_TRACE")
    defer {
        if had { let _ = sys.set_env("GRACE_CACHE_DIR", old) }
        else { let _ = sys.unset_env("GRACE_CACHE_DIR") }
        if disabled { let _ = sys.set_env("GRACE_NO_CACHE", setting) }
        else { let _ = sys.unset_env("GRACE_NO_CACHE") }
        if trace { let _ = sys.set_env("GRACE_CACHE_TRACE", tracing) }
        else { let _ = sys.unset_env("GRACE_CACHE_TRACE") }
        let _ = fs.remove_all(base)
    }
    assert fs.mkdir_all(base)
    assert sys.set_env("GRACE_CACHE_DIR", base)
    assert sys.set_env("GRACE_CACHE_TRACE", "1")
    let _ = sys.unset_env("GRACE_NO_CACHE")
    let main = fs.path_join(base, "main.grace")
    let leaf = fs.path_join(base, "leaf.grace")
    let data = fs.path_join(base, "asset.txt")
    let entries = fs.path_join(base, "check")
    let src = "use mid\nfn main() { println(mid.summary()) }\n"
    let lib = "fn hidden() -> str { \"a\" }\npub fn msg() -> str { hidden() + include_str(\"asset.txt\") }\n"
    assert fs.write_text(main, src)
    assert fs.write_text(fs.path_join(base, "mid.grace"), "use leaf\npub fn summary() -> str { leaf.msg() }\n")
    assert fs.write_text(leaf, lib)
    assert fs.write_text(data, "one")
    let hit = "check cache hit "
    assert cli_check(main, "") == 0 && !sys.last_stderr().contains(hit)
    let summary = sys.last_stdout().split("ms (").get(1)
    assert summary.contains("4 checked")
    assert cli_check(main, "") == 0 && sys.last_stderr().contains(hit)
    assert sys.last_stdout().ends_with(summary)
    assert cli_check(main, "web") == 0 && !sys.last_stderr().contains(hit)
    assert fs.write_text(data, "two")
    assert cli_check(main, "") == 0 && !sys.last_stderr().contains(hit)
    assert fs.write_text(leaf, lib.replace_all("\"a\"", "\"b\""))
    assert cli_check(main, "") == 0 && !sys.last_stderr().contains(hit)
    assert fs.list_dir(entries).len() == 4

    // A stale interface claiming the right source hash must never skip an invalid body.
    let bad = lib.replace_all("\"a\"", "123")
    assert fs.write_text(leaf, bad)
    let hash = crypto.sha256_str(bad)
    let stub = "GMETA\t" + GMETA_SCHEMA + "\t" + GRACE_VERSION +
        "\nKEY\tleaf\nSRC\t" + hash + "\nABI\t" + hash + "\n---BODY---\n"
    assert fs.write_text(gmeta_meta_path("leaf", hash), stub)
    for i in 0..2 {
        assert cli_check(main, "") != 0 && !sys.last_stderr().contains(hit)
        assert sys.last_stderr().contains("type_mismatch") && sys.last_stderr().contains("leaf.grace")
    }
    assert fs.write_text(leaf, lib)
    assert fs.remove(data)
    assert cli_check(main, "") != 0 && sys.last_stderr().contains("include_str_missing")
    assert fs.write_text(data, "one")
    assert fs.write_text(main, "use leaf\nfn main() { println(leaf.hidden()) }\n")
    assert cli_check(main, "") != 0 && sys.last_stderr().contains("private_item")
    assert fs.list_dir(entries).len() == 4
    assert fs.write_text(main, src)
    assert cli_check(main, "") == 0 && sys.last_stderr().contains(hit)
    assert sys.set_env("GRACE_NO_CACHE", "1")
    assert cli_check(main, "") == 0 && !sys.last_stderr().contains(hit)
}
