// Test the browser boundary before MIR optimization and linking. Unreachable
// server code and data must never enter the client module in the first place.
use std.fs
use std.str
use std.sys
use std.time
use compiler.ast.*
use compiler.parser.*
use compiler.checker.*
use compiler.mir.*
use compiler.mir_lower.*
use compiler.native_target.{NATIVE_WEB}

test "qualified signal listeners reject a value of the wrong type" {
    let path = "native_ui_listener.grace"
    let src = "use std.ui\nuse std.str\nfn main(){\n" +
        " let count=ui.Signal.new(0)\n let title=ui.StrSignal.new(\"\")\n" +
        " count.on_change(|n| { println(str.len(n)) })\n" +
        " title.on_change(|s| { println(str.from_i64(s)) })\n}\n"
    let root = parse_program_for_target(path, src, false, "mir", NATIVE_WEB)
    let errors = check_module(root)
    let text = diag_render_all(src, path)
    diag_clear()
    assert(errors == 2, text)
    assert str.contains(text, "expected `str`, found `i64`")
    assert str.contains(text, "expected `i64`, found `str`")
}

fn count_calls(m: MirMod, function: str, suffix: str) -> i64 {
    let fid = mir_find_fn(m, function)
    assert fid >= 0
    var count = 0
    var bb = m.fn_bb_first[fid]
    while bb >= 0 {
        var iid = m.bb_first[bb]
        while iid >= 0 {
            if m.in_op[iid] == MOP_CALL && str.ends_with(m.fn_names.get(m.in_imm[iid]), suffix) { count += 1 }
            iid = m.in_next[iid]
        }
        bb = m.bb_fn_next[bb]
    }
    count
}

test "rendering releases copied bytes and fresh components while preserving borrowed results" {
    let path = "native_ui_ownership.grace"
    let src = "use std.str\nuse std.web.{UiNode}\n" +
        "struct Label { value: str }\n" +
        "impl Label { fn slice_str(self) -> ref str of(self) { self.value } }\n" +
        "fn read(buf:Bytes)->str { if buf.len()==0 {return str.concat(\"\",\"\")}; buf.slice_str(0,buf.len()) }\n" +
        "fn copied(buf:Bytes)->str { read(buf) }\n" +
        "fn borrowed(label:Label)->ref str of(label) { label.slice_str() }\n" +
        "fn show(buf:Bytes,label:Label){ println(copied(buf)); println(borrowed(label)) }\n" +
        "fn fresh()->UiNode { ui { Text { \"fresh\" } } }\n" +
        "fn alias(node:UiNode)->UiNode of(node) { node }\n" +
        "fn render(node:UiNode)->UiNode { ui { VStack { @fresh() @alias(node) } } }\n" +
        "fn main(){ let buf=Bytes.from_str(\"txt\"); show(buf, Label{value:\"label\"}); let v=render(fresh()); println(v.text()) }\n"
    let root = parse_program_for_target(path, src, false, "mir", NATIVE_WEB)
    let errors = check_module(root)
    assert(errors == 0, diag_render_all(src, path))
    diag_clear()
    let m = mir_lower_module(root, false, false)
    assert(diag_error_count() == 0, diag_render_all(src, path))
    let err = mir_verify(m)
    assert(err == "", err)
    assert count_calls(m, "show", "grace_str_free") == 1
    assert count_calls(m, "render", "PureUiNode_append_child") == 2
    assert count_calls(m, "render", "PureUiNode___drop") == 1
}

test "browser lowering roots imported exports and omits server bodies, callbacks and data" {
    let dir = fs.path_join(sys.temp_dir(), "grace_web_lower_" + str.from_i64(sys.pid()) + "_" + str.from_i64(time.now_ns()))
    assert fs.mkdir_all(dir)
    defer { let _ = fs.remove_all(dir) }
    let path = fs.path_join(dir, "main.grace")
    let lib = "pub static mut title: str = \"client title\"\n" +
        "static mut private_data: str = \"unreferenced initializer\"\n" +
        "@export\npub fn client_event(x:i64) -> i64 { x + 1 }\n"
    assert fs.write_text(fs.path_join(dir, "handlers.grace"), lib)
    let src = "use handlers\nuse std.ui.{App}\n" +
        "static mut credentials: str = \"server initializer\"\n" +
        "@server\nfn lookup() -> str { \"server literal\" + credentials }\n" +
        "@export\nfn install(app:App) { app.on_ssr(|url| { println(\"server callback\") }) }\n" +
        "@export\nfn direct() -> str { lookup() }\n" +
        "fn main() { println(handlers.title) }\n"
    let root = parse_program_for_target(path, src, false, "mir", NATIVE_WEB)
    let errors = check_module(root)
    assert(errors == 0, diag_render_all(src, path))
    diag_clear()
    let m = mir_lower_module(root, false, false)
    assert(diag_error_count() == 0, diag_render_all(src, path))
    let err = mir_verify(m)
    assert(err == "", err)
    let exported = mir_find_fn(m, "client_event")
    assert exported >= 0
    assert ((m.fn_flags[exported] & MF_EXPORT) != 0)
    assert m.fn_names.get(exported) == "client_event"
    assert m.ro_str_map.contains("client title")
    assert !m.ro_str_map.contains("unreferenced initializer")
    assert !m.ro_str_map.contains("server initializer")
    assert !m.ro_str_map.contains("server literal")
    assert !m.ro_str_map.contains("server callback")
    assert mir_find_fn(m, "grace_nui_rpc_register") < 0
}
