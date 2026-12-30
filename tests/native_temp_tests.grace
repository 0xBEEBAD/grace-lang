use std.fs
use std.str

test "temporary directories are private to each call and reject path traversal" {
    let first = fs.make_temp_dir("grace check ")
    assert str.len(first) > 0 && fs.is_dir(first)
    defer { assert fs.remove_all(first) }
    let second = fs.make_temp_dir("grace check ")
    assert str.len(second) > 0 && fs.is_dir(second) && first != second
    defer { assert fs.remove_all(second) }
    assert fs.make_temp_dir("../escape-") == ""
    assert fs.write_text(fs.path_join(first, "file"), "one")
    assert !fs.is_file(fs.path_join(second, "file"))
}
