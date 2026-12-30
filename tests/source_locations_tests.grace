// Exercise compiler source spans independently of the parser. Offsets are
// byte positions in a shared address space across the entry file and imports.
use compiler.ast.{ast_init, ast_register_source, ast_format_loc, diag_error, diag_warn, diag_render_all}
use std.str

test "source locations resolve newline bytes, gaps, EOF and independently indexed imports" {
    ast_init()
    ast_register_source(0, 5, "entry.grace", "a\n\nb\n")
    ast_register_source(21, 26, "lib.grace", "x\r\nyz")
    ast_register_source(42, 42, "empty.grace", "")
    // Request files in a different order from registration.
    assert str.eq(ast_format_loc(24), "lib.grace:2")
    assert str.eq(ast_format_loc(42), "empty.grace:1")
    assert str.eq(ast_format_loc(0), "entry.grace:1")
    assert str.eq(ast_format_loc(1), "entry.grace:1")
    assert str.eq(ast_format_loc(2), "entry.grace:2")
    assert str.eq(ast_format_loc(3), "entry.grace:3")
    assert str.eq(ast_format_loc(5), "entry.grace:4")
    assert str.eq(ast_format_loc(6), "")
    assert str.eq(ast_format_loc(23), "lib.grace:1")
    assert str.eq(ast_format_loc(26), "lib.grace:2")
    assert str.eq(ast_format_loc(-1), "")
    assert str.eq(ast_format_loc(43), "")
    ast_init()
    ast_register_source(0, 5, "new.grace", "abcde")
    assert str.eq(ast_format_loc(5), "new.grace:1")
}

test "diagnostics preserve byte columns and source slices across multiple files" {
    ast_init()
    let lib = "abc\nπ=42"
    ast_register_source(0, 4, "entry.grace", "abc\n")
    ast_register_source(20, 20 + str.len(lib), "lib.grace", lib)
    diag_error("bad", "wrong value", 27, 29, "change it")
    diag_warn("end", "at EOF", 4, 4, "")
    let text = diag_render_all("", "fallback.grace")
    assert str.contains(text, "  --> lib.grace:2:4\n   |\n2 | π=42\n   |    ^^\n  = help: change it")
    assert str.contains(text, "  --> entry.grace:2:1\n   |\n2 | \n   | ^\n")
    ast_init()
    diag_error("bad", "out of range", 100, 101, "")
    diag_warn("bad", "negative", -1, 0, "")
    let fallback = diag_render_all("a\nbc", "adhoc.grace")
    assert str.contains(fallback, "  --> adhoc.grace:2:3\n   |\n2 | bc\n   |   ^")
    assert str.contains(fallback, "  --> adhoc.grace:1:1\n   |\n1 | a\n   | ^")
}

test "many out-of-order offsets in a large source map to the same indexed lines" {
    ast_init()
    var source = StringBuilder.new()
    for i in 0..8192 { source.push_str("line\n") }
    let text = source.finish()
    ast_register_source(0, str.len(text), "large.grace", text)
    for i in 0..512 {
        let row = (i * 7919) % 8192
        assert str.eq(ast_format_loc(row * 5 + 4), "large.grace:" + str.from_i64(row + 1))
    }
    assert str.eq(ast_format_loc(str.len(text)), "large.grace:8193")
}
