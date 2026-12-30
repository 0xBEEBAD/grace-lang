use std.sqlite.{Sqlite, SQLITE_BLOB, SQLITE_TEXT, SQLITE_TOOBIG, SQLITE_MAX_LENGTH}
use std.str

test "reset removes every prior parameter and positional binding restarts at one" {
    var db = Sqlite.open_memory()
    var q = db.prepare("SELECT ?1, ?2, ?3, ?4, ?5")
    let blob = Bytes.from_str("blob")
    assert q.param_count() == 5
    let first = q.arg_i64(42).arg_str("old").arg_f64(1.5).arg_bytes(blob).arg_bool(true).all()
    assert first.i64(0, 0) == 42 && first.str(0, 1) == "old"
    assert first.f64(0, 2) == 1.5 && first.bytes(0, 3).eq(blob) && first.bool(0, 4)

    let sparse = q.reset().bind_str(4, "replacement").bind_i64(2, 9).all()
    assert sparse.len() == 1 && sparse.is_null(0, 0) && sparse.is_null(0, 2) && sparse.is_null(0, 4)
    assert sparse.i64(0, 1) == 9 && sparse.str(0, 3) == "replacement"
    let empty = q.reset().all()
    for i in 0..5 { assert empty.is_null(0, i) }
    let replaced = q.arg_i64(1).arg_str("new").bind_i64(1, 7).arg_bool(true).all()
    assert replaced.i64(0, 0) == 7 && replaced.str(0, 1) == "new" && replaced.bool(0, 2)
    assert replaced.is_null(0, 3) && replaced.is_null(0, 4)
    let cleared = q.clear_bindings().arg_str("").arg_bytes(Bytes.new()).all()
    assert cleared.col_type(0, 0) == SQLITE_TEXT && cleared.col_type(0, 1) == SQLITE_BLOB
    for i in 2..5 { assert cleared.is_null(0, i) }
    assert first.str(0, 1) == "old" && first.bytes(0, 3).eq(blob)
}

test "named and sparse insert reuse never inherits an old row or cursor" {
    var db = Sqlite.open_memory()
    assert db.exec("CREATE TABLE changes(id INTEGER PRIMARY KEY, label TEXT, payload BLOB, score REAL)")
    var ins = db.prepare("INSERT INTO changes VALUES(:id, :label, :payload, :score)")
    assert ins.bind_named_i64("id", 1).bind_named_str("label", "alpha").bind_named_bytes("payload", Bytes.from_str("abc")).bind_named_f64("score", 2.5).exec() == 1
    assert ins.reset().bind_named_i64(":id", 2).bind_named_bytes("payload", Bytes.from_str("xyz")).exec() == 1
    assert ins.clear_bindings().arg_i64(3).exec() == 1

    var get = db.prepare("SELECT label, payload, score FROM changes WHERE id = ?")
    assert get.arg_i64(1).step() && get.col_str(0) == "alpha" && get.col_f64(2) == 2.5
    assert !get.reset().step()
    assert get.reset().arg_i64(2).step()
    assert get.col_is_null(0) && get.col_bytes(1).to_str() == "xyz" && get.col_is_null(2)
    assert get.clear_bindings().arg_i64(3).step()
    for i in 0..3 { assert get.col_is_null(i) }
    assert !get.step()
}

test "binary values crossing the 24-bit length boundary survive direct and detached rows" {
    let boundary = 16_777_216
    var db = Sqlite.open_memory()
    assert db.exec("CREATE TABLE payloads(id INTEGER PRIMARY KEY, data BLOB, label TEXT)")
    var bytes = Bytes.zeroed(boundary + 3)
    bytes[1] = 128
    bytes[boundary - 1] = 45
    bytes[boundary] = 255
    bytes[boundary + 2] = 171
    var ins = db.prepare("INSERT INTO payloads VALUES(?, ?, ?)")
    assert ins.arg_i64(1).arg_bytes(bytes).arg_str("tail").exec() == 1
    assert ins.reset().arg_i64(2).arg_bytes(Bytes.from_str("small")).arg_str("after").exec() == 1

    var q = db.prepare("SELECT data, label FROM payloads WHERE id = ?")
    assert q.arg_i64(1).step()
    assert q.col_type(0) == SQLITE_BLOB && q.col_bytes(0).eq(bytes)
    var output = Bytes.from_str("prefix")
    q.col_into_bytes(0, mut output)
    assert output.len() == 6 + bytes.len() && output.slice_eq(6, bytes.len(), bytes, 0)
    assert q.col_eq_str(1, "tail")
    let rows = q.reset().arg_i64(1).all()
    assert rows.len() == 1 && rows.bytes(0, 0).eq(bytes) && rows.str(0, 1) == "tail"
    assert q.reset().arg_i64(2).step() && q.col_bytes(0).to_str() == "small"
    assert db.query_i64("SELECT length(data) FROM payloads WHERE id=1") == bytes.len()
    var find = db.prepare("SELECT id FROM payloads WHERE data = ?")
    assert find.arg_bytes(bytes).step() && find.col_i64(0) == 1
    bytes[boundary + 2] = 172
    assert !find.reset().arg_bytes(bytes).step()

    var bind = db.prepare("SELECT ?1, length(?1), octet_length(?1), ?2")
    let detached = bind.arg_bytes(bytes).arg_str("last").all()
    assert detached.i64(0, 1) == bytes.len() && detached.i64(0, 2) == bytes.len()
    assert detached.str(0, 3) == "last" && detached.bytes(0, 0).eq(bytes)
}

test "large text survives bind, temporary expression and materialization at exactly 16 MiB" {
    let boundary = 16_777_216
    let text = str.repeat(str.repeat("z", 1024), 16384)
    assert str.len(text) == boundary
    var db = Sqlite.open_memory()
    assert db.exec("CREATE TABLE words(id INTEGER PRIMARY KEY, word TEXT)")
    var ins = db.prepare("INSERT INTO words VALUES(?, ?)")
    assert ins.arg_i64(1).arg_str(text).exec() == 1
    var q = db.prepare("SELECT word FROM words WHERE id = ?")
    assert q.arg_i64(1).step() && q.col_eq_str(0, text)
    assert q.reset().arg_i64(1).all().str_eq(0, 0, text)
    var expr = db.prepare("SELECT ?1 || '!' AS expanded, ?2")
    let rows = expr.arg_str(text).arg_i64(13).all()
    let expanded = rows.str(0, 0)
    assert str.len(expanded) == boundary + 1 && expanded[boundary] == 33
    assert expanded[0] == 122 && expanded[boundary - 1] == 122 && rows.i64(0, 1) == 13
}

test "oversized blobs return SQLITE_TOOBIG without partial writes or truncated rows" {
    var db = Sqlite.open_memory()
    var q = db.prepare("SELECT zeroblob(?)")
    assert q.arg_i64(SQLITE_MAX_LENGTH + 1).all().is_empty()
    assert !q.ok() && db.last_code() == SQLITE_TOOBIG
    assert q.reset().arg_i64(5).step() && q.col_bytes(0).len() == 5 && q.ok()
    assert db.exec("CREATE TABLE limited(id INTEGER PRIMARY KEY, data BLOB NOT NULL)")
    var ins = db.prepare("INSERT INTO limited VALUES(?, zeroblob(?))")
    assert ins.arg_i64(1).arg_i64(SQLITE_MAX_LENGTH + 1).exec() == -1
    assert db.last_code() == SQLITE_TOOBIG && db.row_count("limited") == 0
    assert ins.reset().arg_i64(1).arg_i64(4).exec() == 1
    assert db.query_i64("SELECT length(data) FROM limited") == 4
}


test "binary sort keys and predicates include all bytes after embedded zeros" {
    var db = Sqlite.open_memory()
    assert db.exec("CREATE TABLE bin(id INTEGER PRIMARY KEY, b BLOB)")
    var ins = db.prepare("INSERT INTO bin VALUES(?, ?)")
    var b = Bytes.zeroed(19)
    b[9] = 255
    assert ins.arg_i64(1).arg_bytes(b).exec() == 1
    b[9] = 127
    assert ins.reset().arg_i64(2).arg_bytes(b).exec() == 1
    let sorted = db.query("SELECT id, b FROM bin ORDER BY b")
    assert sorted.len() == 2 && sorted.i64(0, 0) == 2 && sorted.bytes(0, 1).eq(b)
    var compare = db.prepare("SELECT b = ? FROM bin WHERE id = 1")
    assert !compare.arg_bytes(b).query_bool()
    b[9] = 255
    assert compare.reset().arg_bytes(b).query_bool()
}

test "SQLite rejects undeclared slots and distinguishes prefixed parameter names" {
    var db = Sqlite.open_memory()
    assert db.exec("CREATE TABLE t(id INTEGER PRIMARY KEY, v TEXT)")
    var ins = db.prepare("INSERT INTO t(v) VALUES(:value)")
    assert ins.bind_named_str("typo","bad").exec() == -1 && db.last_code() == 25
    assert ins.bind_named_str("value","still invalid").exec() == -1
    assert ins.reset().bind_i64(9223372036854775807, 0).exec() == -1
    assert ins.reset().arg_str("ok").arg_null().exec() == -1
    assert ins.reset().bind_str(0,"bad").exec() == -1
    assert ins.reset().bind_named_str("value","ok").exec() == 1
    assert db.row_count("t") == 1
    var q = db.prepare("SELECT :x,@x,:X,:x")
    assert q.param_count() == 3 && q.parameter_index("x") == 0
    let r = q.bind_named_i64(":x",7).bind_named_i64("@x",8).bind_named_i64("X",9).all()
    assert r.i64(0,0) == 7 && r.i64(0,1) == 8 && r.i64(0,2) == 9 && r.i64(0,3) == 7
    assert !db.prepare("SELECT ?0").is_valid()
    assert !db.prepare("SELECT ?999999999999999999999").is_valid()
    assert db.prepare("SELECT ?32766").param_count() == 32766
}

test "rowid probes share numeric affinity across scans, scalar reads and mutations" {
    var db = Sqlite.open_memory()
    assert db.exec("CREATE TABLE nums(id INTEGER PRIMARY KEY, n REAL, s TEXT); INSERT INTO nums VALUES(7,3.5,'22')")
    var q = db.prepare("SELECT n,s FROM nums WHERE id=?")
    assert q.arg_str(" 7.0 ").query_i64() == 3
    assert q.reset().arg_f64(7.0).query_str() == "3.5"
    assert q.reset().arg_str("7e0").step() && q.col_str(1) == "22"
    assert q.reset().arg_f64(7.1).all().len() == 0
    assert q.reset().arg_str("7abc").all().len() == 0
    assert db.query_i64("SELECT s FROM nums WHERE id='7'") == 22
    assert db.query("SELECT id FROM nums WHERE id=7 LIMIT 0").len() == 0
    assert db.prepare("UPDATE nums SET n=5 WHERE id=?").arg_str("7").exec() == 1
    assert db.prepare("DELETE FROM nums WHERE id=?").arg_f64(7.0).exec() == 1
    db.close()
    assert !q.reset().arg_i64(7).step() && !q.ok()
}
