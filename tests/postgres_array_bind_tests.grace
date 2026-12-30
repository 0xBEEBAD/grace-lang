use std.math
use std.postgres.{PgConn, PgArray, OID_TEXT}
use std.rt_str.{rt_strvec_append_u32_be}
use std.str
use std.sys

test "StrVec big-endian length framing counts bytes and rolls back on failure" {
    var data = Bytes.from_str("head")
    var values = StrVec.new()
    assert rt_strvec_append_u32_be(mut data, values, 0)
    values.push("雪")
    values.push("")
    values.push(str.repeat("x", 4096))
    let size = 3 * 4 + 3 + 4096
    assert !rt_strvec_append_u32_be(mut data, values, size - 1)
    assert data.to_str() == "head"
    assert rt_strvec_append_u32_be(mut data, values, size)
    assert data.len() == size + 4 && data.read_u32_be(4) == 3 && data.slice_str(8, 3) == "雪"
    assert data.read_u32_be(11) == 0 && data.read_u32_be(15) == 4096
    assert data[19] == 120 && data[data.len() - 1] == 120
    var bad = Bytes.zeroed(2)
    bad[0] = 0xC0
    bad[1] = 0x80
    values.push(bad.to_str())
    assert !rt_strvec_append_u32_be(mut data, values, 20000)
    assert data.len() == size + 4 && data.read_u32_be(15) == 4096
}

test "postgres binary integer array ANY, snapshots and empty arrays" {
    let uri = sys.env("GRACE_DB_TEST_URL")
    if str.len(uri) == 0 { return }
    var db = PgConn.connect(uri)
    var q = db.prepare(sql"SELECT $1::bigint = ANY($2::bigint[]), cardinality($2),
                               array_lower($2, 1), array_upper($2, 1), $2[1], $2[2]")
    assert(q.is_valid(), db.last_error())
    var ids = Vec[i64].new()
    ids.push(0x8000000000000000)
    ids.push(0x7FFFFFFFFFFFFFFF)
    ids.push(71)
    let _ = q.arg_i64(71).arg_i64_array(ids)
    ids[2] = 1
    let row = q.all()
    assert(row.len() == 1 && row.bool(0, 0) && row.i64(0, 1) == 3, db.last_error())
    assert row.i64(0, 2) == 1 && row.i64(0, 3) == 3
    assert row.i64(0, 4) == 0x8000000000000000 && row.i64(0, 5) == 0x7FFFFFFFFFFFFFFF
    assert !q.bind_i64_array(2, ids).query_bool() && db.ok()
    let empty = q.bind_i64_array(2, Vec[i64].new()).all()
    assert !empty.bool(0, 0) && empty.i64(0, 1) == 0 && empty.is_null(0, 2)
    assert q.bind_null(2).all().is_null(0, 0)
    var sizes = db.prepare(sql"SELECT cardinality($1::text[]), cardinality($2::real[])")
    let zero = sizes.arg_str_array(StrVec.new()).arg_f64_array(Vec[f64].new()).all()
    assert(zero.len() == 1 && !zero.is_null(0, 0) && !zero.is_null(0, 1), db.last_error())
    assert zero.i64(0, 0) == 0 && zero.i64(0, 1) == 0
    db.close()
}

test "postgres UNNEST bulk inserts snapshot independent integer, UTF-8 and floating arrays" {
    let uri = sys.env("GRACE_DB_TEST_URL")
    if str.len(uri) == 0 { return }
    var db = PgConn.connect(uri)
    assert db.exec(sql"CREATE TEMP TABLE array_rows (id int, label text, amount double precision)")
    var insert = db.prepare(sql"INSERT INTO pg_temp.array_rows
        SELECT * FROM unnest($1::int[], $2::text[], $3::double precision[])")
    assert(insert.is_valid(), db.last_error())
    var ids = Vec[i64].new()
    var names = StrVec.new()
    var amounts = Vec[f64].new()
    names.push("NULL")
    names.push("")
    names.push("雪,{}\"\\\n")
    for i in 0..3 {
        ids.push(i - 1)
        amounts.push((i as f64) * 0.25 - 0.375)
    }
    let _ = insert.bind_str_array(2, names).bind_i64_array(1, ids).bind_f64_array(3, amounts)
    names.clear()
    amounts[0] = 999.0
    ids[0] = 99
    assert(insert.exec() == 3, db.last_error())
    let rows = db.query(sql"SELECT * FROM pg_temp.array_rows ORDER BY id")
    assert rows.len() == 3 && rows.i64(0, 0) == -1 && rows.f64(0, 2) == -0.375
    assert !rows.is_null(0, 1) && rows.str(0, 1) == "NULL"
    assert !rows.is_null(1, 1) && rows.str(1, 1) == ""
    assert rows.str(2, 1) == "雪,{}\"\\\n" && rows.f64(2, 2) == 0.125
    db.close()
}

test "postgres typed array widths, local overflow and binding recovery" {
    let uri = sys.env("GRACE_DB_TEST_URL")
    if str.len(uri) == 0 { return }
    var db = PgConn.connect(uri)
    var q = db.prepare(sql"SELECT ($1::smallint[])[1], ($2::int[])[1], ($3::oid[])[1], ($4::real[])[1]")
    assert(q.is_valid(), db.last_error())
    var ints = Vec[i64].zeroed(2)
    var floats = Vec[f64].zeroed(1)
    ints[0] = -32768
    let _ = q.arg_i64_array(ints)
    ints[0] = -2147483648
    let _ = q.arg_i64_array(ints)
    ints[0] = 4294967295
    floats[0] = -12.25
    let row = q.arg_i64_array(ints).arg_f64_array(floats).all()
    assert(row.len() == 1 && row.i64(0, 0) == -32768 && row.i64(0, 1) == -2147483648, db.last_error())
    assert row.i64(0, 2) == 4294967295 && row.f64(0, 3) == -12.25
    ints[0] = 1
    ints[1] = 32768
    assert q.bind_i64_array(1, ints).exec() == -1 && db.sqlstate() == ""
    assert q.bind_i64_array(1, Vec[i64].new()).exec() == -1
    ints[1] = -2147483649
    assert q.reset().bind_i64_array(2, ints).exec() == -1
    ints[1] = -1
    assert q.reset().bind_i64_array(3, ints).exec() == -1
    floats[0] = 1.0e100
    assert q.reset().bind_f64_array(4, floats).exec() == -1
    floats[0] = 1.0e-100
    assert q.reset().bind_f64_array(4, floats).exec() == -1
    floats[0] = math.f64_from_bits(0x7FF0000000000000)
    assert math.is_inf(q.reset().bind_f64_array(4, floats).all().f64(0, 3))
    assert q.reset().bind_str_array(1, StrVec.new()).exec() == -1
    assert q.reset().bind_f64_array(2, floats).exec() == -1
    assert q.reset().bind_i64_array(4, ints).exec() == -1
    assert q.reset().bind_str_array(0, StrVec.new()).exec() == -1
    assert q.reset().bind_i64_array(0x7FFFFFFFFFFFFFFF, ints).exec() == -1 && db.ping()
    assert q.reset().arg_i64_array(ints).query_i64() == 1 && db.ok()
    var text = db.prepare(sql"SELECT ($1::text[])[1]")
    var names = StrVec.new()
    names.push("ok")
    var invalid = Bytes.zeroed(1)
    invalid[0] = 0xFF
    names.push(invalid.to_str())
    assert text.arg_str_array(names).exec() == -1 && db.sqlstate() == ""
    names.set(1, "fixed")
    assert text.reset().arg_str_array(names).query_str() == "ok"
    db.close()
}

test "postgres large arrays survive pipeline snapshots, rebinding and compaction" {
    let uri = sys.env("GRACE_DB_TEST_URL")
    if str.len(uri) == 0 { return }
    var db = PgConn.connect(uri)
    var q = db.prepare(sql"SELECT sum(id) + sum(octet_length(label)) FROM unnest($1::int[], $2::varchar[]) t(id, label)")
    assert(q.is_valid(), db.last_error())
    var ids = Vec[i64].with_capacity(10000)
    var names = StrVec.with_capacity(10000)
    for i in 0..10000 {
        ids.push(i)
        names.push("雪")
    }
    var pipe = db.pipeline()
    let _ = pipe.push_stmt(q.reset().arg_i64_array(ids).arg_str_array(names))
    for i in 1..8 {
        ids[0] = i
        let _ = q.bind_i64_array(1, ids).bind_str_array(2, names)
    }
    let _ = pipe.push_stmt(q)
    let sums = pipe.query_all_i64()
    assert(sums.len() == 2 && sums[0] == 50025000 && sums[1] == 50025007, db.last_error())
    db.close()
}

test "owned PostgreSQL arrays preserve dimensions, nulls and escaped values across binds" {
    var a = PgArray.new(OID_TEXT)
    assert a.push_str("NULL") && a.push_null() && a.push_str("") && a.push_str("雪,{}\"\\")
    var shape = Vec.new()
    shape.push(2); shape.push(2)
    var bounds = Vec.new()
    bounds.push(-3); bounds.push(0)
    assert a.reshape(shape, bounds)
    bounds[1] = 2147483647
    assert !a.reshape(shape, bounds) && a.lower_bounds[1] == 0
    shape[0] = 3
    bounds[1] = 1
    assert !a.reshape(shape, bounds) && a.dimensions[0] == 2
    assert !a.push_null() && a.len() == 4
    let uri = sys.env("GRACE_DB_TEST_URL")
    if uri == "" { return }
    var pg = PgConn.connect(uri)
    assert(pg.is_valid(), pg.last_error())
    defer { pg.close() }
    var q = pg.prepare(sql"SELECT $1::text[], $2::int")
    let _ = q.arg_array(a).arg_i64(7)
    a.lower_bounds[0] = 2
    let result = q.all()
    assert(result.len() == 1 && result.i64(0,1) == 7, pg.last_error())
    let b = result.array(0,0)
    assert b.len() == 4 && b.lower_bounds[0] == -3 && b.lower_bounds[1] == 0
    assert b.str(0) == "NULL" && b.is_null(1) && !b.is_null(2) && b.str(2) == "" && b.str(3) == a.str(3)
    assert q.reset().bind_i64(2,8).bind_array(1,b).all().array(0,0).str(3) == a.str(3)
    let loaded = pg.query_simple("SELECT ARRAY['literal',NULL,'NULL',''], ARRAY[[1,2],[3,NULL]], ARRAY[decode('00ff','hex'),NULL]")
    let texts = q.reset().arg_array(loaded.array(0,0)).arg_null().all().array(0,0)
    assert texts.len() == 4 && texts.is_null(1) && texts.str(2) == "NULL" && !texts.is_null(3)
    var bytes_q = pg.prepare(sql"SELECT $1::bytea[]")
    let bytes = bytes_q.arg_array(loaded.array(0,2)).all().array(0,0)
    assert bytes.is_null(1) && bytes.bytes(0).len() == 2 && bytes.bytes(0)[1] == 255
    let ints = loaded.array(0,1)
    assert !q.reset().arg_array(ints).ok()
    var numeric = pg.prepare(sql"SELECT $1::int[]")
    let c = numeric.arg_array(ints).all().array(0,0)
    assert c.dimensions.len() == 2 && c.i64(2) == 3 && c.is_null(3)
    let empty = q.reset().arg_array(PgArray.new(OID_TEXT)).arg_null().all().array(0,0)
    assert empty.is_valid() && empty.len() == 0
}
