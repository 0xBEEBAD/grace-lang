use std.postgres.{PgConn, PgPool}
use std.sys
use std.str

test "suspended cursor rejects interleaved traffic and bounds initial allocation" {
    let uri = sys.env("GRACE_DB_TEST_URL")
    if str.len(uri) > 0 {
        var pg = PgConn.connect(uri)
        var q = pg.prepare("SELECT i FROM generate_series(1,4) i")
        var cur = q.open_cursor()
        assert cur.is_valid() && cur.fetch(1)
        assert !pg.exec("SELECT 42")
        q.close()
        assert q.is_valid()
        assert !cur.fetch(2147483648) && !pg.ok()
        assert cur.fetch(2147483647) && cur.rows().len() == 3
        assert cur.rows().i64(2,0) == 4 && pg.ok()
        assert !cur.fetch(1)
        assert pg.query_i64("SELECT 5") == 5
        pg.close()
    }
}

test "connection pool discards a suspended portal without blocking" {
    let uri = sys.env("GRACE_DB_TEST_URL")
    if str.len(uri) > 0 {
        var pool = PgPool.connect(uri, 1)
        var db = pool.acquire()
        var cur = db.prepare("SELECT generate_series(1,10)").open_cursor()
        assert cur.fetch(1)
        pool.release(mut db)
        assert !cur.is_valid() && pool.idle_count() == 0
        pool.close_all()
    }
}
