use std.json
use std.math
use std.sqlite.{Sqlite}
use std.str

// A sequential INTEGER PRIMARY KEY allows a direct scan. Ordering by an
// expression forces the general executor to produce the same row order.
fn check_exports(mut db: Sqlite, select_sql: str, expected: str) {
    var scan = db.prepare(select_sql + " ORDER BY id")
    let direct = scan.to_json()
    assert(direct == expected, direct)
    assert(json.validate(direct), "valid JSON")
    assert(scan.reset().all().to_json() == expected, "materialized scan")
    var general = db.prepare(select_sql + " ORDER BY id + 0")
    assert(general.to_json() == expected, "general query")
}

test "SQLite JSON escapes control bytes in text and quoted column names" {
    var source = Sqlite.open_memory()
    assert(source.exec("CREATE TABLE t(id INTEGER PRIMARY KEY, s TEXT)"), "schema")
    var ins = source.prepare("INSERT INTO t VALUES (1, ?)")
    let marker = str.repeat("x", 32)
    assert(ins.arg_str("漢🙂" + marker).exec() == 1, "text fixture")

    // SQLite TEXT can contain NUL even though Grace str bindings cannot.
    // Replace the final 32 payload bytes in the single-row database image.
    var image = source.to_bytes()
    let off = image.len() - 32
    assert(image.slice_eq_str(off, 32, marker), "text payload")
    var i: i64 = 0
    while i < 32 { image[off + i] = i; i += 1 }
    var db = Sqlite.from_bytes(image)
    assert(db.is_valid(), db.last_error())
    let escaped = "\\u0000\\u0001\\u0002\\u0003\\u0004\\u0005\\u0006\\u0007" +
        "\\b\\t\\n\\u000b\\f\\r\\u000e\\u000f" +
        "\\u0010\\u0011\\u0012\\u0013\\u0014\\u0015\\u0016\\u0017" +
        "\\u0018\\u0019\\u001a\\u001b\\u001c\\u001d\\u001e\\u001f"
    check_exports(mut db, "SELECT s AS [名\"\\\n\t\r] FROM t",
        "[{\"名\\\"\\\\\\n\\t\\r\":\"漢🙂" + escaped + "\"}]")
}

test "SQLite JSON handles word boundaries, UTF-8, escaped tails and output growth" {
    var db = Sqlite.open_memory()
    assert(db.exec("CREATE TABLE t(id INTEGER PRIMARY KEY, s TEXT)"), "schema")
    var ins = db.prepare("INSERT INTO t(s) VALUES (?)")
    var expected = StringBuilder.new()
    expected.push_byte(91)
    var i: i64 = 0
    while i <= 32 {
        let prefix = str.repeat("a", i)
        let text = prefix + "é漢🙂\"\\\n #\t"
        assert(ins.reset().arg_str(prefix).exec() == 1, "plain")
        assert(ins.reset().arg_str(text).exec() == 1, "escaped")
        if i > 0 { expected.push_byte(44) }
        expected.push_str("{\"s\":\"" + prefix + "\"},{\"s\":\"" + prefix + "é漢🙂\\\"\\\\\\n #\\t\"}")
        i += 1
    }
    assert(ins.reset().arg_str("é漢🙂").exec() == 1, "unescaped multibyte tail")
    expected.push_str(",{\"s\":\"é漢🙂\"}")
    let long = str.repeat("é漢🙂", 4096)
    assert(ins.reset().arg_str(long + "\"").exec() == 1, "long escaped tail")
    expected.push_str(",{\"s\":\"" + long + "\\\"\"}]")
    check_exports(mut db, "SELECT s FROM t", expected.finish())
}

test "SQLite JSON formats integer limits, rowids, blobs and nullable fields" {
    var db = Sqlite.open_memory()
    assert(db.exec("CREATE TABLE t(id INTEGER PRIMARY KEY, v INTEGER, b BLOB)"), "schema")
    check_exports(mut db, "SELECT * FROM t", "[]")
    var ins = db.prepare("INSERT INTO t(v,b) VALUES (?,?)")
    assert(ins.arg_i64(0x8000000000000000).arg_bytes(Bytes.from_str("foo")).exec() == 1, "minimum")
    assert(ins.reset().arg_i64(0x7fffffffffffffff).arg_null().exec() == 1, "maximum")
    assert(ins.reset().arg_i64(9).arg_bytes(Bytes.new()).exec() == 1, "single digit")
    assert(ins.reset().arg_i64(10).arg_null().exec() == 1, "two digits")
    check_exports(mut db, "SELECT rowid AS r, v AS abcdefghijkl, b AS abcdefghijklm FROM t",
        "[{\"r\":1,\"abcdefghijkl\":-9223372036854775808,\"abcdefghijklm\":\"Zm9v\"}," +
        "{\"r\":2,\"abcdefghijkl\":9223372036854775807,\"abcdefghijklm\":null}," +
        "{\"r\":3,\"abcdefghijkl\":9,\"abcdefghijklm\":\"\"}," +
        "{\"r\":4,\"abcdefghijkl\":10,\"abcdefghijklm\":null}]")
}

test "SQLite JSON preserves the canonical round-trip binary64 representation" {
    var db = Sqlite.open_memory()
    assert(db.exec("CREATE TABLE t(id INTEGER PRIMARY KEY, v REAL)"), "schema")
    var ins = db.prepare("INSERT INTO t(v) VALUES (?)")
    var values = Vec.new()
    values.push(0); values.push(0x8000000000000000)
    values.push(1); values.push(0x000fffffffffffff); values.push(0x0010000000000000)
    values.push(0x3f7fffffffffffff); values.push(0x3f80000000000000)
    values.push(math.f64_to_bits(3.0 * 0.1)); values.push(math.f64_to_bits(-0.125))
    values.push(0x3fefffffffffffff); values.push(0x3ff0000000000000); values.push(0x3ff0000000000001)
    values.push(0x4340000000000001); values.push(0x7fefffffffffffff); values.push(0xffefffffffffffff)
    values.push(0x7ff0000000000000); values.push(0xfff0000000000000); values.push(0x7ff8000000000001)
    var expected = StringBuilder.new()
    expected.push_byte(91)
    var i: i64 = 0
    while i < values.len() {
        let bits = values[i]
        let value = math.f64_from_bits(bits)
        assert(ins.reset().arg_f64(value).exec() == 1, "insert real")
        if i > 0 { expected.push_byte(44) }
        expected.push_str("{\"v\":")
        if ((bits >> 52) & 2047) == 2047 {
            expected.push_str("null")
        } else {
            var number = StringBuilder.new()
            json.write_f64(mut number, value)
            let token = number.finish()
            assert(str.parse_f64_bits(token) == bits, token)
            expected.push_str(token)
        }
        expected.push_byte(125)
        i += 1
    }
    expected.push_byte(93)
    check_exports(mut db, "SELECT v FROM t", expected.finish())
}
