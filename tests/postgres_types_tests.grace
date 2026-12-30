use std.datetime.{DateTime}
use std.postgres
use std.postgres.{PgConn}
use std.sys
use std.str

test "postgres: array dimensions, escaping, exact decimals and JSON" {
    let url = sys.env("GRACE_DB_TEST_URL")
    if str.len(url) > 0 {
        var db = PgConn.connect(url)
        assert(db.is_valid(), db.last_error())
        let query = sql"SELECT '[-2:-1][3:4]={{1,NULL},{-3,4}}'::int[] AS ids,
            ARRAY['NULL', NULL, '', 'a,b', '{}', chr(92) || chr(34), '雪' || chr(10)] AS labels,
            ARRAY[]::text[] AS empty, NULL::int[] AS absent,
            ARRAY[true,false,NULL] AS flags, 123456789012345678901234567890.001200::numeric AS price,
            ARRAY[0.0000100, -2.30, 'NaN'::numeric, 'Infinity'::numeric, '-Infinity'::numeric] AS amounts,
            ARRAY[jsonb_build_object('a', 1), NULL] AS docs, 'NaN'::numeric AS special,
            ARRAY[decode('00ff','hex')] AS blobs, ARRAY[-1.25, 'Infinity'::float8] AS floats"
        var stmt = db.prepare(query)
        assert(stmt.is_valid(), db.last_error())
        let rows = stmt.reset().all()
        assert(rows.len() == 1, db.last_error())
        let ids = rows.get_array(0, "IDS")
        assert(ids.is_valid() && ids.element_oid == postgres.OID_INT4 && ids.len() == 4, "typed integer array")
        assert(ids.dimensions.len() == 2 && ids.dimensions[0] == 2 && ids.dimensions[1] == 2, "matrix")
        assert(ids.lower_bounds[0] == -2 && ids.lower_bounds[1] == 3, "nonstandard lower bounds")
        assert(ids.i64(0) == 1 && ids.is_null(1) && ids.i64(2) == -3 && ids.i64(3) == 4, "flat values")
        let labels = rows.array(0, 1)
        assert(labels.str(0) == "NULL" && !labels.is_null(0) && labels.is_null(1), "literal and SQL NULL")
        assert(!labels.is_null(2) && labels.str(2) == "" && labels.str(5) == "\\\"", "quoted strings")
        assert(labels.is_null(-1) && labels.is_null(7), "bounds")
        let empty = rows.array(0, 2)
        assert(empty.is_valid() && empty.len() == 0 && empty.dimensions.len() == 0, "empty")
        assert(!rows.array(0, 3).is_valid() && !rows.array(0, 5).is_valid(), "null and non-array")
        assert(rows.array(0, 4).bool(0) && !rows.array(0, 4).bool(1), "bool")
        assert(rows.get_numeric(0, "Price") == "123456789012345678901234567890.001200", "exact scale")
        assert(rows.array(0, 6).str(0) == "0.0000100" && rows.numeric(0, 8) == "NaN", "numeric text")
        assert(rows.array(0, 10).f64(0) == -1.25, "float")
        let expected = "[{\"ids\":[[1,null],[-3,4]],\"labels\":[\"NULL\",null,\"\",\"a,b\",\"{}\",\"\\\\\\\"\",\"雪\\n\"],\"empty\":[],\"absent\":null,\"flags\":[true,false,null],\"price\":123456789012345678901234567890.001200,\"amounts\":[0.0000100,-2.30,null,null,null],\"docs\":[{\"a\": 1},null],\"special\":null,\"blobs\":[\"AP8=\"],\"floats\":[-1.25,null]}]"
        let actual = rows.to_json()
        assert(actual == expected, actual)
        let direct = stmt.reset().to_json()
        assert(direct == expected, direct)
        let simple = db.query_simple(query).to_json()
        assert(simple == expected, simple)
        db.close()
    }
}

test "postgres: dates and timestamps through both protocols" {
    let url = sys.env("GRACE_DB_TEST_URL")
    if str.len(url) > 0 {
        var db = PgConn.connect(url)
        assert(db.is_valid(), db.last_error())
        assert(db.exec(sql"SET TIME ZONE 'Asia/Kolkata'"), db.last_error())
        let query = sql"SELECT DATE '1968-02-29' AS day, TIMESTAMP '1999-12-31 23:59:59.999999' AS wall,
            TIMESTAMPTZ '2025-03-01 01:30:00.123456+05:30' AS instant, DATE 'infinity', TIMESTAMP '-infinity', NULL::date"
        var stmt = db.prepare(query)
        assert(stmt.is_valid(), db.last_error())
        var i: i64 = 0
        while i < 2 {
            let r = if i == 0 { stmt.reset().all() } else { db.query_simple(query) }
            let day = r.get_datetime(0, "day")
            assert(day.year == 1968 && day.month == 2 && day.day == 29, "leap day")
            let wall = r.datetime(0, 1)
            assert(wall.year == 1999 && wall.second == 59 && wall.nanos == 999999000, "before PostgreSQL epoch")
            let instant = r.datetime(0, 2)
            assert(instant.month == 2 && instant.day == 28 && instant.hour == 20 && instant.nanos == 123456000, "UTC")
            assert(!r.datetime(0, 3).is_valid() && !r.datetime(0, 4).is_valid() && !r.datetime(0, 5).is_valid(), "sentinels")
            i += 1
        }
        db.close()
    }
}

test "postgres: bytea escape output and bytea array elements" {
    let url = sys.env("GRACE_DB_TEST_URL")
    if str.len(url) > 0 {
        var db = PgConn.connect(url)
        assert(db.is_valid(), db.last_error())
        assert(db.exec(sql"SET bytea_output = 'escape'"), db.last_error())
        let query = sql"SELECT decode('005cff41','hex') AS raw, ARRAY[decode('005cff41','hex'), NULL, ''::bytea] AS items"
        let rows = db.query_simple(query)
        let raw = rows.bytes(0, 0)
        let items = rows.array(0, 1)
        let first = items.bytes(0)
        assert(raw.len() == 4 && raw[1] == 92 && first.len() == 4 && first[2] == 255, "escape decoding")
        assert(items.is_null(1) && !items.is_null(2) && items.bytes(2).len() == 0, "null vs empty bytes")
        let expected = "[{\"raw\":\"AFz/QQ==\",\"items\":[\"AFz/QQ==\",null,\"\"]}]"
        let simple = rows.to_json()
        assert(simple == expected, simple)
        var q = db.prepare(query)
        let direct = q.reset().to_json()
        assert(direct == expected, direct)
        db.close()
    }
}

test "postgres datetime binding keeps date and wall time distinct from instants" {
    let url = sys.env("GRACE_DB_TEST_URL")
    if str.len(url) > 0 {
        var pg = PgConn.connect(url)
        var stmt = pg.prepare("SELECT $1::date, $2::timestamp, $3::timestamptz")
        let dt = DateTime.parse_iso8601("1999-12-31T23:59:59.999999999-02:00")
        assert dt.is_valid()
        let rows = stmt.arg_datetime(dt).arg_datetime(dt).arg_datetime(dt).all()
        assert(pg.ok(), pg.last_error())
        assert rows.i64(0,0) == -1 && rows.i64(0,1) == -1 && rows.i64(0,2) == 7199999999
        assert rows.datetime(0,2).year == 2000
        assert !stmt.reset().bind_datetime(1, DateTime.invalid()).ok()
        assert !pg.prepare("SELECT $1::int").arg_datetime(dt).run()
        assert stmt.reset().arg_datetime(dt).query_i64() == -1
        pg.close()
    }
}
