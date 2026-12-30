use compiler.docgen.{doc_generate_md_dir}
use std.fs
use std.str
use std.time

fn doc_test_dir() -> str {
    fs.path_join("build", "docgen_test_" + str.from_i64(time.now_ns()))
}

test "Markdown keeps exact source lines and signatures across CRLF, UTF-8 and attributes" {
    let base = doc_test_dir()
    defer { let _ = fs.remove_all(base) }
    let src = fs.path_join(base, "src")
    let out = fs.path_join(base, "out")
    assert fs.mkdir_all(src)
    let text = "//! # Widget π\r\n//!\r\n//! More details.\r\n\r\n" +
        "/// A record.\r\n@packed\r\npub struct Widget { pub x: i64 }\r\n" +
        "impl Widget {\r\n    /// Return π.\r\n    /// Next line.\r\n    @inline\r\n" +
        "    pub fn read(self) -> i64 { self.x }\r\n}\r\n" +
        "//// Divider\r\npub const VALUE: i64 = 3\r\n" +
        "/// Public function.\r\npub fn work(\r\n    x: i64\r\n) -> i64 with fs.Read = x\r\n" +
        "fn hidden() -> i64 { 0 }"
    assert fs.write_text(fs.path_join(src, "widget.grace"), text)
    assert doc_generate_md_dir(src, out, "pkg.", "Package", "repo") == 0
    let index = fs.read_text(fs.path_join(out, "INDEX.md"))
    assert index.contains("| [`pkg.widget`](widget.md) | 4 | Widget π |")
    let md = fs.read_text(fs.path_join(out, "widget.md"))
    assert md.contains("# Widget π\n\nMore details.")
    assert md.contains("`Widget` · [L7](repo/widget.grace#L7)")
    assert md.contains("pub struct Widget { pub x: i64 }\n```\n\nA record.")
    assert md.contains("`Widget.read` · [L12](repo/widget.grace#L12)")
    assert md.contains("pub fn read(self) -> i64\n```\n\nReturn π.\nNext line.")
    assert md.contains("`VALUE` · [L15](repo/widget.grace#L15)")
    assert md.contains("`work` · [L17](repo/widget.grace#L17)")
    assert md.contains("pub fn work(\r\n    x: i64\r\n) -> i64 with fs.Read\n```")
    assert md.contains("**Effects:** `with fs.Read`\n\nPublic function.")
    assert !md.contains("Divider") && !md.contains("hidden")
}

test "public std docs skip top-level runtime and implementation files without hiding user APIs" {
    let base = doc_test_dir()
    defer { let _ = fs.remove_all(base) }
    let std_dir = fs.path_join(base, "std")
    let nested = fs.path_join(std_dir, "nested")
    let out = fs.path_join(base, "out")
    assert fs.mkdir_all(nested)
    assert fs.write_text(fs.path_join(std_dir, "rt_core.grace"), "pub fn internal() {}")
    assert fs.write_text(fs.path_join(std_dir, "api_pure.grace"), "pub fn implementation() {}")
    assert fs.write_text(fs.path_join(std_dir, "api.grace"), "pub fn rt_user() {}\npub fn user_pure() {}")
    assert fs.write_text(fs.path_join(nested, "rt_user.grace"), "pub fn hello() {}")
    assert doc_generate_md_dir(std_dir + "/", out, "std.", "Library", "repo") == 0
    let index = fs.read_text(fs.path_join(out, "INDEX.md"))
    assert !index.contains("rt_core") && !index.contains("api_pure")
    assert !fs.exists(fs.path_join(out, "rt_core.md"))
    assert !fs.exists(fs.path_join(out, "api_pure.md"))
    assert index.contains("std.nested.rt_user")
    let api = fs.read_text(fs.path_join(out, "api.md"))
    assert api.contains("`rt_user` · [L1](repo/api.grace#L1)")
    assert api.contains("`user_pure` · [L2](repo/api.grace#L2)")

    let src = fs.path_join(base, "user")
    assert fs.mkdir_all(src)
    assert fs.write_text(fs.path_join(src, "rt_core.grace"), "pub fn user_defined() {}")
    assert fs.write_text(fs.path_join(src, "api_pure.grace"), "pub fn custom() {}")
    assert doc_generate_md_dir(src, out, "user.", "User", "") == 0
    assert fs.read_text(fs.path_join(out, "rt_core.md")).contains("pub fn user_defined()")
    assert fs.read_text(fs.path_join(out, "api_pure.md")).contains("pub fn custom()")
}

test "source links across a large module include the final unterminated line" {
    let base = doc_test_dir()
    defer { let _ = fs.remove_all(base) }
    let src = fs.path_join(base, "src")
    let out = fs.path_join(base, "out")
    assert fs.mkdir_all(src)
    var text = StringBuilder.new()
    let padding = str.repeat("// padding\n", 16)
    for i in 0..256 {
        text.push_str(padding)
        text.push_str("pub fn f")
        text.push_i64(i)
        text.push_str("() -> i64 = 42\n")
    }
    text.push_str("pub fn last() {}")
    assert fs.write_text(fs.path_join(src, "many.grace"), text.finish())
    assert doc_generate_md_dir(src, out, "", "Many", "repo") == 0
    let md = fs.read_text(fs.path_join(out, "many.md"))
    assert md.contains("`f0` · [L17](repo/many.grace#L17)")
    assert md.contains("`f255` · [L4352](repo/many.grace#L4352)")
    assert md.contains("`last` · [L4353](repo/many.grace#L4353)")
}

test "long Markdown prefixes and summary truncation preserve UTF-8" {
    let base = doc_test_dir()
    defer { let _ = fs.remove_all(base) }
    let src = fs.path_join(base, "src")
    let out = fs.path_join(base, "out")
    assert fs.mkdir_all(src)
    let prefix = str.repeat("a", 156)
    let title = "//! " + str.repeat("# ", 1024) + prefix + "π and more"
    assert fs.write_text(fs.path_join(src, "heading.grace"), title)
    assert doc_generate_md_dir(src, out, "", "Headings", "") == 0
    let index = fs.read_text(fs.path_join(out, "INDEX.md"))
    assert str.is_valid_utf8(index)
    assert index.contains("| 0 | " + prefix + "... |")
}
