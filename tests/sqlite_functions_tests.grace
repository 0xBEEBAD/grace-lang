// SQLite built-in semantics for UTF-8 TEXT, length-delimited BLOBs, mixed
// aggregates, and prepared expressions. No external SQLite library required.
use std.str
use std.enc
use std.sqlite.{Sqlite, SQLITE_NULL, SQLITE_INT, SQLITE_REAL, SQLITE_TEXT, SQLITE_BLOB, SQLITE_ERROR}

test "SQLite text counts code points and blob counts bytes through statement reuse" {
    var db = Sqlite.open_memory()
    defer { db.close() }
    var q = db.prepare("SELECT length(?1), octet_length(?1), substr(?1,2,2), instr(?1,?2), substring(?1,-2), substr(?1,4,-2)")
    assert(q.is_valid(), q.last_error())
    let r = q.reset().arg_str("aé中🙂").arg_str("🙂").all()
    assert r.i64(0, 0) == 4 && r.i64(0, 1) == 10
    assert r.str(0, 2) == "é中" && r.i64(0, 3) == 4
    assert r.str(0, 4) == "中🙂" && r.str(0, 5) == "é中"
    let blob = enc.hex_decode("00c3a9e4b8ad00ff")
    let b = q.reset().arg_bytes(blob).arg_bytes(enc.hex_decode("00ff")).all()
    assert b.i64(0, 0) == 8 && b.i64(0, 1) == 8 && b.i64(0, 3) == 7
    assert b.col_type(0, 2) == SQLITE_BLOB && b.bytes(0, 2).eq(enc.hex_decode("c3a9"))
    assert b.bytes(0, 4).eq(enc.hex_decode("00ff"))
    let z = q.reset().arg_null().arg_str("").all()
    for i in 0..6 { assert z.is_null(0, i) }

    let row = db.query("SELECT substr('abcd',0,3),substr('abcd',-5,3),substr('abcd',6,-2),substr('abcd',-7),instr('abc',''),length('é')")
    assert row.str(0,0) == "ab" && row.str(0,1) == "ab" && row.str(0,2) == "d"
    assert row.str(0,3) == "abcd" && row.i64(0,4) == 1 && row.i64(0,5) == 2
    assert db.query_str("SELECT substr('abc',1,9223372036854775807)") == "abc"
    assert db.query_str("SELECT substr('abc',-9223372036854775807,3)") == ""
}

test "SQLite NUL bytes, Unicode conversion, case folding and custom trim sets" {
    var db = Sqlite.open_memory()
    defer { db.close() }
    let row = db.query("SELECT length(char(97,0,98)),octet_length(char(97,0,98)),hex(upper(char(97,0,98))),hex(char(97)||char(0)||'b'),instr(char(97,0,98),'b')")
    assert row.i64(0,0) == 1 && row.i64(0,1) == 3
    assert row.str(0,2) == "410042" && row.str(0,3) == "610062" && row.i64(0,4) == 3
    assert db.query_str("SELECT hex(CAST(x'610062' AS TEXT))") == "610062"
    assert db.query_str("SELECT hex(substr(CAST(x'610062' AS TEXT),2))") == ""
    assert db.query_str("SELECT char(65,233,20013,128578)") == "Aé中🙂"
    assert db.query_i64("SELECT unicode('🙂x')") == 128578
    assert db.query("SELECT unicode('')").is_null(0,0)
    assert db.query_str("SELECT lower('ÉCOLE')") == "École"
    assert db.query_str("SELECT trim('  ' || char(9) || ' hi  ')") == "\t hi"
    assert db.query_str("SELECT trim('雪🙂abc雪雪','🙂雪')") == "abc"
    assert db.query_str("SELECT ltrim('..a.b.', '.') || rtrim('.b.', '.')") == "a.b..b"
    assert db.query_str("SELECT replace('café café','é','e')") == "cafe cafe"
    assert db.query_str("SELECT unistr('\\0041\\u00e9\\+004e2d\\U0001f642')") == "Aé中🙂"
    assert db.query_str("SELECT unistr_quote(char(10))") == "unistr('\\u000a')"
}

test "SQLite function arity and unknown names fail even in unused branches and empty scans" {
    var db = Sqlite.open_memory()
    defer { db.close() }
    assert db.exec("CREATE TABLE t(x TEXT)")
    let bad = db.prepare("SELECT future_fn(x) FROM t")
    assert !bad.is_valid() && bad.last_error().contains("no such function")
    assert !db.exec("SELECT iif(0,unknown_scalar(1),2)") && db.last_code() == SQLITE_ERROR
    let calls = "length();instr('x');substr('x',2,3,4);ifnull(1,2,3);coalesce(1);round(1,0,2);min();sum(1,2);count(1,2);hex(1,2);random(1);replace(1,2);if(0);concat_ws('x')".split(";")
    for call in calls {
        let stmt = db.prepare("SELECT " + call)
        assert(!stmt.is_valid() && stmt.last_error().contains("wrong number of arguments"), call)
    }
    assert !db.exec("SELECT substr('x',1")
    assert !db.exec("SELECT likelihood(1,1.5)")
    assert !db.exec("SELECT unistr('\\xyz')")
    assert !db.exec("SELECT 'a' LIKE 'a' ESCAPE 'ab'")
    assert db.query_i64("SELECT 42") == 42 && db.ok()
}

test "SQLite core functions observe NULL propagation, lazy branches and storage classes" {
    var db = Sqlite.open_memory()
    defer { db.close() }
    let n = db.query("SELECT substr('abc',NULL), substr('ab',1,NULL), instr(NULL,1), instr(1,NULL), trim('a',NULL), replace('a','a',NULL), round(2,NULL), min(2,NULL), max(NULL,1),concat_ws(NULL,'a')")
    assert n.len() == 1 && n.col_count() == 10
    for i in 0..10 { assert n.col_type(0,i) == SQLITE_NULL }
    let row = db.query("SELECT iif(0,1,0,2,3), if(1,42),if(0,42),coalesce(NULL,5,abs(-9223372036854775808)),ifnull('kept',9),nullif('same','same')")
    assert db.ok() && row.i64(0,0) == 3 && row.i64(0,1) == 42 && row.is_null(0,2)
    assert row.i64(0,3) == 5 && row.str(0,4) == "kept" && row.is_null(0,5)
    assert db.query_str("SELECT concat(NULL,'a',2,'b')") == "a2b"
    assert db.query_str("SELECT concat_ws('-',NULL,'a','',NULL,'b')") == "a--b"
    assert db.query_str("SELECT typeof(likelihood('ok',0.25))") == "text"
    assert db.query_str("SELECT typeof(unlikely(12))") == "integer"
    let b = db.query("SELECT random(),randomblob(0),zeroblob(3),unhex('00-fF','-'),unhex('F-F','-'),hex(NULL),quote(NULL),quote(x'00ff'),quote('it''s')")
    assert b.col_type(0,0) == SQLITE_INT && b.bytes(0,1).len() == 1
    assert b.bytes(0,2).eq(Bytes.zeroed(3)) && b.bytes(0,3).eq(enc.hex_decode("00ff"))
    assert b.is_null(0,4) && b.col_type(0,5) == SQLITE_TEXT && b.str(0,5) == ""
    assert b.str(0,6) == "NULL" && b.str(0,7) == "X'00FF'" && b.str(0,8) == "'it''s'"
}

test "SQLite numeric, format and date functions" {
    var db = Sqlite.open_memory()
    defer { db.close() }
    let x = db.query("SELECT abs(-9),abs('-3.5'),abs('text'),sign(' +1.5 '),sign('x'),sign(0),sign(-5),round(1.25,1),round(-1.125,2),round(0.75,999999999)")
    assert x.col_type(0,0) == SQLITE_INT && x.i64(0,0) == 9
    assert x.col_type(0,1) == SQLITE_REAL && x.f64(0,1) == 3.5 && x.f64(0,2) == 0.0
    assert x.i64(0,3) == 1 && x.is_null(0,4) && x.i64(0,5) == 0 && x.i64(0,6) == -1
    assert x.f64(0,7) == 1.3 && x.f64(0,8) == -1.13 && x.f64(0,9) == 0.75
    assert !db.exec("SELECT abs(-9223372036854775808)") && db.last_error().contains("overflow")
    assert db.query_str("SELECT printf('%04d:%.2f:%02X:%s',-7,1.125,10,'ok')") == "-007:1.13:0A:ok"
    assert db.query_str("SELECT format('%Q %q %%', 'it''s', 'a''b')") == "'it''s' a''b %"
    assert db.query_str("SELECT printf('%.2e %g %.*s',12.355,1e6,2,'hello')") == "1.24e+01 1e+06 he"
    let dates = db.query("SELECT length(current_date),length(current_time),length(current_timestamp)")
    assert dates.i64(0,0) == 10 && dates.i64(0,1) == 8 && dates.i64(0,2) == 19
}

test "SQLite LIKE GLOB and ESCAPE match single Unicode characters" {
    var db = Sqlite.open_memory()
    defer { db.close() }
    let r = db.query("SELECT '🙂' LIKE '_', 'É' NOT LIKE 'é', '雪Ab' LIKE '_a%', '雪_' LIKE '_!_' ESCAPE '!', like('A!%','a%','!'), 'é' GLOB '[a-雪]', 'A中' GLOB '[^a-z]?', glob('*[0-9]','a2')")
    assert r.len() == 1 && r.col_count() == 8
    for i in 0..8 { assert r.i64(0,i) == 1 }
    assert !db.query_bool("SELECT 'a' GLOB '[^a-z]'")
    assert !db.query_bool("SELECT 'a' GLOB '['")
}

test "SQLite scalar min and max keep row cardinality and nested aggregates retain their group" {
    var db = Sqlite.open_memory()
    defer { db.close() }
    assert db.exec("CREATE TABLE t(id INTEGER PRIMARY KEY,label TEXT);INSERT INTO t VALUES(1,'é'),(2,'雪'),(3,'🙂')")
    let counts = db.query("SELECT changes(), total_changes(), last_insert_rowid()")
    assert counts.i64(0,0) == 3 && counts.i64(0,1) == 3 && counts.i64(0,2) == 3
    let r = db.query("SELECT min(id,2),max(id,2),length(label),octet_length(label) FROM t ORDER BY id")
    assert r.len() == 3 && r.i64(0,0) == 1 && r.i64(0,1) == 2 && r.i64(2,0) == 2 && r.i64(2,1) == 3
    assert r.i64(2,2) == 1 && r.i64(2,3) == 4
    let stats = db.query("SELECT round(avg(id),2),length(group_concat(label,'')),string_agg(label,'/'),sum(id)+1,min(max(id),2) FROM t")
    assert stats.len() == 1 && stats.f64(0,0) == 2.0 && stats.i64(0,1) == 3
    assert stats.str(0,2) == "é/雪/🙂" && stats.i64(0,3) == 7 && stats.i64(0,4) == 2
    assert db.query_i64("SELECT coalesce(sum(id),42) FROM t WHERE id > 10") == 42
    assert db.query_i64("SELECT count(*)") == 1
    assert db.query_i64("SELECT count() WHERE 0") == 0
}

test "SQLite large UTF-8 input stays byte-exact across slab boundaries" {
    var db = Sqlite.open_memory()
    defer { db.close() }
    let value = str.repeat("ABCDEF🙂", 16384) + "雪"
    var q = db.prepare("SELECT length(?), instr(?, '雪'), substring(?, -2), length(CAST(? AS BLOB))")
    let r = q.arg_str(value).arg_str(value).arg_str(value).arg_str(value).all()
    assert r.i64(0,0) == 114689 && r.i64(0,1) == 114689
    assert r.str(0,2) == "🙂雪" && r.i64(0,3) == 163843
}
