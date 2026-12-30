// Exercise implicit runtime loading without importing std.ui or std.rt_ui_rpc.
use std.str
use compiler.ast.{diag_error_count}
use compiler.parser.{parse_program_for_target}
use compiler.checker.{check_module}
use compiler.mir.{mir_find_fn, mir_dump, mir_verify}
use compiler.mir_lower.{mir_lower_module}
use compiler.native_target.{native_host, NATIVE_WEB}

fn rpc_program() -> str {
    "@server\nfn message(s: str) -> str { \"private payload\" + s }\n" +
    "fn main() { message.rpc(\"arg\", |s| { println(s) }) }"
}

test "an ordinary native entry point registers its server adapters without an explicit UI import" {
    let root = parse_program_for_target("entry.grace", rpc_program(), false, "mir", native_host())
    assert check_module(root) == 0
    let m = mir_lower_module(root, false, false)
    assert diag_error_count() == 0
    assert str.is_empty(mir_verify(m))
    assert mir_find_fn(m, "grace_nui_rpc_register") >= 0
    assert mir_find_fn(m, "message") >= 0
}

test "browser RPC excludes native HTTP, local dispatch and server-only literals" {
    let root = parse_program_for_target("entry.grace", rpc_program(), false, "mir", NATIVE_WEB)
    assert check_module(root) == 0
    let m = mir_lower_module(root, false, false)
    assert diag_error_count() == 0
    assert str.is_empty(mir_verify(m))
    assert mir_find_fn(m, "grace_nui_rpc_call_web") >= 0
    assert mir_find_fn(m, "grace_nui_rpc_register") < 0
    assert mir_find_fn(m, "grace_http_client_request") < 0
    assert mir_find_fn(m, "message") < 0
    assert !str.contains(mir_dump(m), "private payload")
}

test "programs with no server declarations do not need any RPC runtime symbols" {
    let root = parse_program_for_target("entry.grace", "fn main() { println(1) }", false, "mir", native_host())
    assert check_module(root) == 0
    let m = mir_lower_module(root, false, false)
    assert diag_error_count() == 0
    assert str.is_empty(mir_verify(m))
    assert mir_find_fn(m, "grace_nui_rpc_register") < 0
    assert mir_find_fn(m, "grace_nui_rpc_call") < 0
}
