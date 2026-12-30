// Set GRACE_DB_TEST_URL to exercise prepared bindings against PostgreSQL.
use std.postgres.{PgConn, PgPool}
use std.sys
use std.str

test "postgres rejects invalid parameter positions before executing any command" {
    let uri = sys.env("GRACE_DB_TEST_URL")
    if str.len(uri) == 0 { return }
    var db = PgConn.connect(uri)
    assert(db.exec(sql"CREATE TEMP TABLE bind_log (v int)"), db.last_error())
    var insert = db.prepare(sql"INSERT INTO pg_temp.bind_log VALUES ($1)")
    assert(insert.is_valid() && insert.param_count() == 1, db.last_error())
    assert(insert.bind_i64(0, 42).exec() == -1 && !insert.ok(), "zero is not a parameter")
    assert(str.contains(insert.last_error(), "parameter") && db.sqlstate() == "", "local error")
    assert(db.ping() && !insert.ok() && str.contains(insert.last_error(), "parameter"), "statement retains error")
    assert(insert.bind_i64(1, 3).exec() == -1, "failure persists until reset")
    assert(insert.reset().bind_bytes(0x7fffffffffffffff, Bytes.new()).exec() == -1, "oversized index")
    assert(insert.reset().bind_str(-1, "bad").all().is_empty() && !db.ok(), "negative index")
    assert(insert.reset().bind_f64(2, 1.5).query_i64() == 0 && !db.ok(), "invalid scalar")
    assert(insert.reset().bind_bool(2, true).to_json() == "[]" && !db.ok(), "invalid JSON")
    var cursor = insert.reset().bind_null(2).open_cursor()
    assert(!cursor.is_valid() && !db.ok(), "invalid cursor")
    var plain = db.prepare(sql"INSERT INTO pg_temp.bind_log VALUES (0)")
    assert(plain.arg_null().exec() == -1, "statement has no parameters")
    var pipe = db.pipeline()
    let _ = pipe.push_stmt(insert.reset().arg_i64(1))
    let _ = pipe.push_stmt(insert.reset().arg_i64(2).arg_i64(3))
    assert(pipe.exec_all() == -1, "a failed bind cancels pending pipeline commands")
    assert(db.query_i64(sql"SELECT count(*) FROM pg_temp.bind_log") == 0 && db.ok(), "no partial writes")
    assert(insert.clear_bindings().arg_i64(5).exec() == 1 && db.ok(), "reuse after failure")
    assert(db.query_i64(sql"SELECT v FROM pg_temp.bind_log") == 5, "only valid insert executed")
    db.close()
}

test "postgres binary and text formats survive sparse, repeated and mixed binds" {
    let uri = sys.env("GRACE_DB_TEST_URL")
    if str.len(uri) == 0 { return }
    var db = PgConn.connect(uri)
    var q = db.prepare(sql"SELECT $1::int, $2::text, $3::real, $4::bool, $5::bytea, $6::int2, $7::bigint")
    assert(q.is_valid() && q.param_count() == 7, db.last_error())
    var bytes = Bytes.zeroed(3)
    bytes[1] = 255
    let _ = q.arg_i64(-2147483648).arg_str("雪").arg_f64(-1.25).arg_bool(true).arg_bytes(bytes)
    bytes[1] = 0
    let row = q.arg_i64(-32768).arg_i64(0x7fffffffffffffff).all()
    assert(row.len() == 1 && row.i64(0, 0) == -2147483648 && row.str(0, 1) == "雪", db.last_error())
    assert(row.f64(0, 2) == -1.25 && row.bool(0, 3) && row.bytes(0, 4)[1] == 255, "snapshot inputs")
    assert(row.i64(0, 5) == -32768 && row.i64(0, 6) == 0x7fffffffffffffff, "integer widths")
    let mixed = q.bind_str(1, "42").bind_bool(2, false).bind_null(4).bind_i64(7, -99).all()
    assert(mixed.i64(0, 0) == 42 && mixed.str(0, 1) == "f" && mixed.is_null(0, 3), db.last_error())
    assert(mixed.bytes(0, 4)[1] == 255 && mixed.i64(0, 6) == -99, "other slots retained")
    let sparse = q.reset().bind_i64(6, 9).bind_str(2, "").all()
    assert(sparse.is_null(0, 0) && !sparse.is_null(0, 1) && sparse.str(0, 1) == "", "empty text")
    assert(sparse.is_null(0, 4) && sparse.i64(0, 5) == 9 && sparse.is_null(0, 6), "holes are NULL")
    let trailing = q.reset().arg_null().arg_str("a").all()
    assert(trailing.is_null(0, 0) && trailing.str(0, 1) == "a" && trailing.is_null(0, 2), "omitted suffix")
    let _ = q.reset().arg_i64(2147483648).all()
    assert(!q.ok() && db.sqlstate() == "22003", "INT4 overflow preserves server diagnostics")
    assert(q.reset().arg_i64(7).query_i64() == 7 && db.ok(), "recover after overflow")
    db.close()
}

test "postgres repeated binary parameters retain only the latest values" {
    let uri = sys.env("GRACE_DB_TEST_URL")
    if str.len(uri) == 0 { return }
    var db = PgConn.connect(uri)
    var q = db.prepare(sql"SELECT $1::bytea, $2::integer, $3::text, $4::bytea")
    assert(q.is_valid(), db.last_error())
    var blob = Bytes.zeroed(8192)
    let _ = q.arg_bytes(blob).arg_null().arg_str("keep").arg_bytes(Bytes.new())
    for i in 1..32 {
        blob[8191] = i
        let _ = q.bind_bytes(1, blob).bind_i64(2, -i)
    }
    let row = q.all()
    assert(row.len() == 1 && row.bytes(0, 0)[8191] == 31 && row.i64(0, 1) == -31, db.last_error())
    assert(row.str(0, 2) == "keep" && !row.is_null(0, 3) && row.bytes(0, 3).len() == 0, "empty bytea")
    assert(q.bind_null(1).bind_null(1).all().is_null(0, 0), "rebind explicit NULL")
    db.close()
}

test "postgres flushed pipeline keeps its results until fully drained" {
    let uri = sys.env("GRACE_DB_TEST_URL")
    if str.len(uri) == 0 { return }
    var db = PgConn.connect(uri)
    var q = db.prepare(sql"SELECT $1::int")
    var pipe = db.pipeline()
    let _ = pipe.push_stmt(q.reset().arg_i64(17))
    let _ = pipe.push_stmt(q.reset().arg_i64(29))
    assert(pipe.sync(), db.last_error())
    assert(!db.deallocate_all() && q.is_valid(), "refuse interleaved deallocation")
    q.close()
    assert(!db.ok() && q.is_valid(), "refused close preserves the cache")
    assert(!db.poll_notify(0).is_valid(), "notification polling leaves result frames intact")
    assert(pipe.next() && pipe.rows().i64(0, 0) == 17, "first response")
    var other = db.pipeline()
    let _ = other.push_stmt(q.reset().arg_i64(99))
    assert(!other.sync() && !db.ok(), "a second pipeline cannot steal results")
    let rest = pipe.query_all_i64()
    assert(rest.len() == 1 && rest[0] == 29 && db.ok(), "remaining response")
    assert(q.reset().arg_i64(11).query_i64() == 11, "reusable after drain")
    db.close()
}

test "postgres deallocation invalidates older prepared and queued handles at ReadyForQuery" {
    let uri = sys.env("GRACE_DB_TEST_URL")
    if str.len(uri) == 0 { return }
    var db = PgConn.connect(uri)
    var old = db.prepare(sql"SELECT $1::int")
    var queued = db.pipeline()
    var old_empty = db.pipeline()
    let _ = queued.push_stmt(old.reset().arg_i64(1))
    var clear = db.prepare("DEALLOCATE ALL")
    let _ = clear.query()
    assert(db.ok() && !old.is_valid() && !clear.is_valid(), "prepared DEALLOCATE ALL")
    var fresh = db.prepare(sql"SELECT $1::int + 1")
    assert(!queued.sync() && !queued.next(), "old queued statement cannot alias a reused slot")
    let _ = old_empty.push_stmt(fresh.reset().arg_i64(19))
    assert(!old_empty.sync(), "pipeline created under a previous lease cannot queue fresh statements")
    assert(fresh.reset().arg_i64(20).query_i64() == 21, "replacement usable")
    var discard = db.prepare("DISCARD ALL")
    assert(discard.to_json() == "[]" && db.ok() && !fresh.is_valid(), "JSON DISCARD ALL")
    var value = db.prepare(sql"SELECT 12")
    var dealloc = db.prepare("DEALLOCATE ALL")
    var pipe = db.pipeline()
    let _ = pipe.push_stmt(value)
    let _ = pipe.push_stmt(dealloc)
    assert(pipe.next() && pipe.rows().i64(0, 0) == 12, "decode before invalidation")
    assert(pipe.next() && !value.is_valid() && !dealloc.is_valid(), "pipeline invalidation")
    assert(db.query_i64("SELECT 99") == 99, "reprepare after pipeline")
    db.close()
}

test "postgres pool never reuses a connection with unread pipeline results" {
    let uri = sys.env("GRACE_DB_TEST_URL")
    if str.len(uri) == 0 { return }
    var pool = PgPool.connect(uri, 1)
    var db = pool.acquire()
    var q = db.prepare(sql"SELECT 42")
    var pipe = db.pipeline()
    let _ = pipe.push_stmt(q)
    assert(pipe.sync(), db.last_error())
    pool.release(mut db)
    assert(pool.idle_count() == 0 && !pipe.next() && pipe.exec_all() == -1, "abandoned results discarded")
    var fresh = pool.acquire()
    assert(fresh.query_i64("SELECT 19") == 19, fresh.last_error())
    pool.release(mut fresh)
    pool.close_all()
}

test "postgres bulk parameters retain 16-bit counts across ordered and indexed executions" {
    let uri = sys.env("GRACE_DB_TEST_URL")
    if str.len(uri) == 0 { return }
    var db = PgConn.connect(uri)
    var sql_text = StringBuilder.with_capacity(8192)
    sql_text.push_str("SELECT sum(v) FROM (VALUES ")
    for i in 1..513 {
        if i > 1 { sql_text.push_byte(44) }
        sql_text.push_str("($")
        sql_text.push_i64(i)
        sql_text.push_str("::int)")
    }
    sql_text.push_str(") t(v)")
    var batch = db.prepare(sql_text.finish())
    assert(batch.param_count() == 512, db.last_error())
    for i in 1..513 { let _ = batch.arg_i64(i) }
    assert(batch.query_i64() == 131328, "dense values")
    assert(batch.bind_null(512).bind_str(256, "1").query_i64() == 130561, "mixed formats")
    assert(batch.reset().bind_i64(512, 123).query_i64() == 123, "sparse after reset")
    assert(batch.reset().bind_i64(513, 1).exec() == -1 && db.ping(), "one past the last parameter")
    db.close()
}
