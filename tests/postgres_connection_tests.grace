use std.postgres.{PgConn, PgPool}
use std.sys
use std.str

test "cached statements cannot alias a replacement after close or deallocation" {
    let uri = sys.env("GRACE_DB_TEST_URL")
    if str.len(uri) > 0 {
        var pg = PgConn.connect(uri)
        assert(pg.is_valid(), pg.last_error())
        var old = pg.prepare("SELECT 41")
        var alias = pg.prepare("SELECT 41")
        assert old.query_i64() == 41
        old.close()
        assert !alias.is_valid()
        assert alias.query_i64() == 0 && !pg.last_ok
        var second = pg.prepare("SELECT 42")
        assert pg.deallocate_all()
        var newer = pg.prepare("SELECT 43")
        assert !second.is_valid() && second.col_count() == 0
        second.close()
        assert newer.query_i64() == 43
        assert pg.exec("DISCARD ALL")
        assert !newer.is_valid()
        assert pg.query_i64("SELECT 43") == 43
        pg.close()
    }
}

test "pool rejects duplicate and foreign releases and resets sessions" {
    let uri = sys.env("GRACE_DB_TEST_URL")
    if str.len(uri) > 0 {
        var pool = PgPool.connect(uri, 1)
        var other = PgPool.connect(uri, 1)
        var one = pool.acquire()
        assert(one.is_valid(), one.last_error())
        var stmt = one.prepare("SELECT 5")
        assert one.begin()
        other.release(mut one)
        assert one.in_transaction() && other.idle_count() == 0
        assert !pool.try_acquire().is_valid()
        pool.release(mut one)
        pool.release(mut one)
        assert pool.idle_count() == 1 && pool.active_count() == 0
        var two = pool.acquire()
        assert !two.in_transaction() && !stmt.is_valid()
        assert two.query_i64("SELECT 5") == 5
        assert two.copy_out_begin("COPY (SELECT 4) TO STDOUT")
        pool.release(mut two)
        assert pool.idle_count() == 0 && pool.active_count() == 0
        pool.close_all()
    }
}

test "a returned pool handle stays invalid after its session is borrowed again" {
    let uri = sys.env("GRACE_DB_TEST_URL")
    if str.len(uri) == 0 { return }
    var pool = PgPool.connect(uri, 1)
    var first = pool.acquire()
    assert(first.is_valid(), first.last_error())
    var alias = first
    let pid = first.backend_pid()
    let version = first.server_version()
    let timeout = first.cfg.timeout_ms
    let sql_text = sql"SELECT $1::int + 1"
    var original = first.prepare(sql_text)
    assert original.arg_i64(20).query_i64() == 21
    let sequence = first.stmt_seq
    assert first.begin()
    pool.release(mut first)
    assert !first.is_valid() && !alias.is_valid() && !original.is_valid()
    assert !first.sock.is_valid() && first.backend_pid() == 0 && !first.cancel()
    var current = pool.acquire()
    assert(current.is_valid() && current.backend_pid() == pid, "reuse the authenticated session")
    assert current.server_version() == version && !current.in_transaction()
    assert current.begin()
    pool.release(mut alias)
    pool.release(mut first)
    assert(pool.active_count() == 1 && pool.idle_count() == 0, "duplicate release cannot return the live lease")
    var failed = pool.try_acquire()
    assert !failed.is_valid() && str.contains(failed.last_error(), "pg_pool_exhausted")
    assert failed.cfg.password == "" && alias.cfg.password == ""
    failed.cfg.timeout_ms = 4
    alias.cfg.timeout_ms = 3
    assert current.cfg.timeout_ms == timeout && pool.cfg.timeout_ms == timeout
    assert !alias.rollback() && !alias.deallocate_all() && !alias.cancel()
    assert alias.server_version() == "" && alias.server_version_num() == 0
    alias.close()
    original.close()
    assert current.in_transaction() && current.is_valid()
    var cached = current.prepare(sql_text)
    assert(cached.is_valid() && current.stmt_seq == sequence, "reuse the prepared statement without a new Parse")
    assert cached.arg_i64(41).query_i64() == 42
    assert current.commit()
    pool.release(mut current)
    assert !current.is_valid() && !cached.is_valid()
    assert pool.active_count() == 0 && pool.idle_count() == 1
    pool.close_all()
}

test "stale handles cannot drain notifications queued for a reused session" {
    let uri = sys.env("GRACE_DB_TEST_URL")
    if str.len(uri) == 0 { return }
    var pool = PgPool.connect(uri, 1)
    var old = pool.acquire()
    let channel = "grace_lease_" + str.from_i64(old.backend_pid())
    assert old.listen(channel) && old.notify(channel, "pending") && old.has_pending_notify()
    pool.release(mut old)
    var active = pool.acquire()
    assert !old.has_pending_notify() && !old.pop_notify().is_valid() && !old.poll_notify(0).is_valid()
    let queued = active.pop_notify()
    assert queued.is_valid() && queued.channel() == channel && queued.payload() == "pending"
    assert active.notify(channel, "fresh")
    assert !old.pop_notify().is_valid() && active.pop_notify().payload() == "fresh"
    assert active.unlisten(channel)
    pool.release(mut active)
    pool.close_all()
}

test "nested transaction rollback retains server error and outer transaction" {
    let uri = sys.env("GRACE_DB_TEST_URL")
    if str.len(uri) > 0 {
        var pg = PgConn.connect(uri)
        assert !pg.begin_isolation("serializable; COMMIT")
        assert pg.begin_isolation("repeatable read")
        let ok = pg.transaction(|| { pg.exec("SELECT 1/0") })
        assert !ok && pg.sqlstate() == "22012" && pg.in_transaction()
        assert pg.query_i64("SELECT 6") == 6
        assert pg.transaction(|| { pg.exec("SELECT 1") })
        assert pg.in_transaction() && pg.rollback()
        pg.close()
    }
}

test "query detects SQL batches outside comments and quoted tokens" {
    let uri = sys.env("GRACE_DB_TEST_URL")
    if str.len(uri) > 0 {
        var pg = PgConn.connect(uri)
        let sql_text = "SELECT length(\$tag$;a\$tag$) + length(';') AS \";\"; /* ; /* ; */ */ -- ;"
        assert pg.query(sql_text).i64(0, 0) == 3
        assert pg.stmt_sql_map.contains(sql_text)
        assert pg.query("SELECT ';'; /* ; */ SELECT 7;").i64(0, 0) == 7
        assert pg.query_simple("SELECT 9").i64(0, 0) == 9
        pg.close()
    }
}
