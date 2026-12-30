use std.postgres.{PgConn}
use std.sys

test "reused PostgreSQL statement IDs never revive stale binds or aliases" {
    let uri = sys.env("GRACE_DB_TEST_URL")
    if uri == "" { return }
    var pg = PgConn.connect(uri)
    assert(pg.is_valid(), pg.last_error())
    defer { pg.close() }
    var keep = pg.prepare(sql"SELECT $1::int + 1")
    var a = pg.prepare(sql"SELECT $1::int, 'old' AS label")
    var alias = pg.prepare(sql"SELECT $1::int, 'old' AS label")
    var queued = pg.pipeline()
    let _ = queued.push_stmt(alias.arg_i64(9))
    let slot = a.sid
    a.close()
    assert pg.cached_statements() == 1 && !alias.is_valid()
    for i in 0..32 {
        var next = pg.prepare(sql"SELECT $1::bigint + $2::bigint")
        assert next.sid == slot && !alias.is_valid()
        assert next.arg_i64(i).arg_i64(3).query_i64() == i + 3
        if i == 0 { assert !queued.sync() }
        next.close()
    }
    assert pg.stmt_col_names.len() == 1 && pg.stmt_param_oids.len() == 1
    assert keep.arg_i64(41).query_i64() == 42
}

test "batch statement close preserves SQL PREPARE and respects an active pipeline" {
    let uri = sys.env("GRACE_DB_TEST_URL")
    if uri == "" { return }
    var pg = PgConn.connect(uri)
    assert(pg.is_valid(), pg.last_error())
    defer { pg.close() }
    assert pg.exec("PREPARE app_owned AS SELECT 42")
    var a = pg.prepare("SELECT 11")
    var b = pg.prepare("SELECT 22")
    var c = pg.prepare("SELECT 33")
    b.close()
    assert pg.cached_statements() == 2
    var pipe = pg.pipeline()
    let _ = pipe.push_stmt(c)
    assert pipe.sync()
    assert !pg.clear_statement_cache() && c.is_valid()
    let values = pipe.query_all_i64()
    assert values.len() == 1 && values[0] == 33
    assert(pg.clear_statement_cache(), pg.last_error())
    assert pg.cached_statements() == 0 && pg.clear_statement_cache()
    assert !a.is_valid() && !c.is_valid()
    assert pg.query_simple("SELECT count(*) FROM pg_prepared_statements").i64(0,0) == 1
    assert pg.query_simple("EXECUTE app_owned").i64(0,0) == 42
}

test "cached PostgreSQL result formats handle all-text, binary and mixed projections" {
    let uri = sys.env("GRACE_DB_TEST_URL")
    if uri == "" { return }
    var pg = PgConn.connect(uri)
    assert(pg.is_valid(), pg.last_error())
    defer { pg.close() }
    var decimals = pg.prepare("SELECT 12.34::numeric, 56.78::numeric")
    var binary = pg.prepare("SELECT -13::int4, true, -42::bigint")
    var mixed = pg.prepare("SELECT 1.23::numeric, 42::bigint, 4.56::numeric")
    var pipe = pg.pipeline()
    let _ = pipe.push_stmt(decimals).push_stmt(binary).push_stmt(mixed)
    assert pipe.next() && pipe.rows().str(0,0) == "12.34" && pipe.rows().str(0,1) == "56.78"
    assert pipe.next() && pipe.rows().i64(0,0) == -13 && pipe.rows().bool(0,1) && pipe.rows().i64(0,2) == -42
    assert pipe.next() && pipe.rows().str(0,0) == "1.23" && pipe.rows().i64(0,1) == 42 && pipe.rows().str(0,2) == "4.56"
    assert !pipe.next() && pg.ok()
}
