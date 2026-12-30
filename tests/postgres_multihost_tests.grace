use std.postgres.{PgConfig, PgConn, PgPool}
use std.str
use std.sys

test "postgres host pairs retain URI boundaries, socket paths and aligned defaults" {
    let cfg = PgConfig.parse("postgresql://user:p%2C%40%3A@db1:5433,[::1],%2Ftmp%2Fpg%20dir:6543/data?target_session_attrs=primary")
    assert(cfg.is_valid(), cfg.validation_error())
    assert cfg.host_count() == 3 && cfg.host == "db1" && cfg.port == 5433
    assert cfg.host_at(1) == "::1" && cfg.port_at(1) == 5432
    assert cfg.host_at(2) == "/tmp/pg dir" && cfg.port_at(2) == 6543
    assert cfg.host_at(-1) == "" && cfg.host_at(3) == "" && cfg.port_at(3) == 0
    assert cfg.password == "p,@:" && cfg.database == "data" && cfg.target_session_attrs == "primary"
    let shared = PgConfig.parse("host='a,b,c' port=6543 target_session_attrs=read-write")
    assert shared.is_valid() && shared.port_at(0) == 6543 && shared.port_at(2) == 6543
    let pairs = PgConfig.parse("port=5433,,5434 hostaddr=192.0.2.1,,192.0.2.3 host=a,b,c")
    assert(pairs.is_valid(), pairs.validation_error())
    assert pairs.hostaddr_at(0) == "192.0.2.1" && pairs.hostaddr_at(1) == ""
    assert pairs.hostaddr_at(2) == "192.0.2.3" && pairs.port_at(1) == 5432 && pairs.port_at(2) == 5434
    let query = PgConfig.parse("postgres:///data?host=a,b&port=40,50&hostaddr=127.0.0.1,127.0.0.2")
    assert query.is_valid() && query.host_at(1) == "b" && query.port_at(1) == 50
    let override = PgConfig.parse("postgres://a:1,b:2/db?port=5432")
    assert override.is_valid() && override.port == 5432 && override.port_at(1) == 5432
}

fn reject_peer(input: str, why: str) {
    let cfg = PgConfig.parse(input)
    assert(!cfg.is_valid() && cfg.validation_error() == why, cfg.validation_error())
    let bad = PgConn.connect_timeout(input, 1)
    assert(!bad.is_valid() && bad.closed && bad.last_error() == why, "validate before any dial")
}

test "postgres validates all peers before opening a socket and keeps credentials out of errors" {
    reject_peer("postgres://127.0.0.1:1,host:0/db", "pg_invalid_port")
    reject_peer("postgres://a,b:5432,c:9999999999999999999/db", "pg_invalid_port")
    reject_peer("postgres://a,[::1]oops/db", "pg_invalid_uri")
    reject_peer("postgres://a,b%2Cc/db", "pg_invalid_uri")
    reject_peer("postgres://a,b%00bad/db", "pg_invalid_url_encoding")
    reject_peer("host=a,b port=1,2,3", "pg_port_count_mismatch")
    reject_peer("host=a,b port=1,bad", "pg_invalid_port")
    reject_peer("host=a,b hostaddr=127.0.0.1", "pg_hostaddr_count_mismatch")
    reject_peer("host=a,b hostaddr=127.0.0.1,host", "pg_invalid_hostaddr")
    reject_peer("host=a,b hostaddr=127.0.0.1,127.0.0.999", "pg_invalid_hostaddr")
    reject_peer("host=one,two:5432 user=me password=secret", "pg_invalid_host")
    reject_peer("host=a,b target_session_attrs=anything password=secret", "pg_invalid_target_session_attrs")
    let failed = PgConn.connect_timeout("postgres://me:secret@127.0.0.1:1,127.0.0.1:2/db?sslmode=disable", 10)
    assert !failed.is_valid() && failed.closed && !str.contains(failed.last_error(), "secret")
}

test "postgres live failover supports URI and keyword lists without mutating the caller's config" {
    let url = sys.env("GRACE_DB_TEST_URL")
    if url == "" { return }
    let original = PgConfig.parse(url)
    let authority = original.host + ":" + str.from_i64(original.port)
    let multi = str.replace_all(url, "@" + authority, "@127.0.0.1:1," + authority)
    var cfg = PgConfig.parse(multi + "&target_session_attrs=read-write")
    assert(cfg.is_valid() && cfg.host_count() == 2, cfg.validation_error())
    var db = PgConn.connect_config(cfg)
    assert(db.is_valid() && db.query_i64("SELECT 42") == 42, db.last_error())
    assert db.cfg.host_count() == 1 && db.cfg.port == original.port
    assert cfg.port == 1 && cfg.port_at(1) == original.port
    db.close()
    var kw = PgConfig.parse("host=first.invalid,second.invalid hostaddr=127.0.0.1,127.0.0.1 port=1," +
        str.from_i64(original.port) + " sslmode=disable target_session_attrs=primary")
    kw.database = original.database
    kw.user = original.user
    kw.password = original.password
    var numbered = PgConn.connect_config(kw)
    assert(numbered.is_valid() && numbered.cfg.host == "second.invalid" && numbered.ping(), numbered.last_error())
    numbered.close()
    var pool = PgPool.connect(multi, 1)
    var lease = pool.acquire()
    assert(lease.is_valid() && lease.cfg.port == original.port, lease.last_error())
    pool.release(mut lease)
    var reused = pool.acquire()
    assert reused.ping() && reused.cfg.port == original.port
    pool.release(mut reused)
    pool.close_all()
}

test "postgres live role filters distinguish primary, writable and read-only sessions" {
    let url = sys.env("GRACE_DB_TEST_URL")
    if url == "" { return }
    let original = PgConfig.parse(url)
    var replica = PgConn.connect(url + "&target_session_attrs=standby")
    assert !replica.is_valid() && replica.closed && str.contains(replica.last_error(), "target_session_attrs")
    var readonly = PgConn.connect(url + "&target_session_attrs=read-only")
    assert !readonly.is_valid() && readonly.closed
    let authority = original.host + ":" + str.from_i64(original.port)
    let multi = str.replace_all(url, "@" + authority, "@" + authority + "," + authority)
    var preferred = PgConn.connect(multi + "&target_session_attrs=prefer-standby")
    assert(preferred.is_valid() && preferred.ping(), preferred.last_error())
    preferred.close()
    // A wrong password must stop here. The last peer is deliberately unreachable.
    var wrong = PgConfig.parse(str.replace_all(url, "@" + authority, "@" + authority + ",127.0.0.1:1"))
    wrong.password = "never-echo-this-test-password"
    var denied = PgConn.connect_config(wrong)
    assert !denied.is_valid() && denied.closed && denied.sqlstate() == "28P01"
    assert !str.contains(denied.last_error(), wrong.password) && denied.error_detail() == ""
}

test "postgres failover validates the chosen TLS hostname independently of hostaddr" {
    let url = sys.env("GRACE_DB_TEST_TLS_URL")
    if url == "" { return }
    let multi = str.replace_all(url, "@localhost:", "@first.invalid:1,localhost:") +
        "&hostaddr=127.0.0.1,127.0.0.1&target_session_attrs=primary"
    var verified = PgConn.connect(multi)
    assert(verified.is_valid() && verified.is_tls() && verified.ping(), verified.last_error())
    assert verified.cfg.host == "localhost" && verified.cfg.hostaddr == "127.0.0.1"
    verified.close()
    var mismatch = PgConn.connect(str.replace_all(multi, ",localhost:", ",wrong.invalid:"))
    assert !mismatch.is_valid() && mismatch.closed
}

test "postgres IPv6 loopback supports bracketed hosts, numeric addresses and failover" {
    let url = sys.env("GRACE_DB_TEST_IPV6_URL")
    if url == "" { return }
    var direct = PgConn.connect_timeout(url, 3000)
    assert(direct.is_valid(), direct.last_error())
    assert direct.cfg.host == "::1" && direct.query_i64("SELECT 61") == 61
    assert str.starts_with(direct.sock.peer_addr(), "[::1]:")
    direct.close()
    let multi = str.replace_all(url, "@[::1]:", "@[::1]:1,[::1]:")
    var failover = PgConn.connect(multi)
    assert(failover.is_valid() && failover.ping(), failover.last_error())
    failover.close()
    let name = str.replace_all(url, "@[::1]:", "@localhost:")
    let secured = sys.env("GRACE_DB_TEST_TLS_URL") != ""
    let selected = if secured { str.replace_all(name, "sslmode=disable", "sslmode=verify-full") } else { name }
    var by_address = PgConn.connect(selected + "&hostaddr=%3A%3A1")
    assert(by_address.is_valid() && by_address.is_tls() == secured, by_address.last_error())
    assert by_address.query_i64("SELECT 62") == 62
    by_address.close()
    println("  verified PostgreSQL IPv6")
}
