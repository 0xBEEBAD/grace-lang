use std.postgres
use std.postgres.{PgConfig, PgConn}
use std.str
use std.sys

fn reject_config(s: str, expected: str) {
    let cfg = PgConfig.parse(s)
    assert(!cfg.is_valid() && cfg.validation_error() == expected, "unexpected config validation result")
    let conn = PgConn.connect_timeout(s, 1)
    assert(!conn.is_valid() && conn.last_error() == expected, "configuration error before dial")
}

test "postgres config: libpq quoting, escaping and whitespace" {
    let cfg = PgConfig.parse("  host = '/tmp/pg dir'\tport = 5433\nuser='O\\'Neil' password='a b\\\\c=xyz' dbname=demo\\ db sslmode=disable application_name=client\\ ")
    assert(cfg.is_valid(), cfg.validation_error())
    assert(cfg.host == "/tmp/pg dir" && cfg.port == 5433, "socket directory and port")
    assert(cfg.user == "O'Neil" && cfg.password == "a b\\c=xyz", "quoted escapes")
    assert(cfg.database == "demo db" && cfg.app_name == "client ", "escaped spaces")
    let empty = PgConfig.parse("password='old' password='' application_name='  雪  '")
    assert(empty.is_valid() && empty.password == "" && empty.app_name == "  雪  ", "empty override and preserved whitespace")
    reject_config("password='unterminated", "pg_invalid_conninfo")
    reject_config("password='closed'junk", "pg_invalid_conninfo")
    reject_config("user=broken\\", "pg_invalid_conninfo")
    reject_config("host=host port", "pg_invalid_conninfo")
    reject_config("sslmdoe=require", "pg_unknown_conninfo_option")
}

test "postgres config: component decoding and URI syntax" {
    let cfg = PgConfig.parse("postgresql://a%40b:p%3A%2F%3F+%26@[::1]:%35%34%33%32/db%2Fname?application%5Fname=%E9%9B%AA%20%26%3D&sslmode=verify-full")
    assert(cfg.is_valid(), cfg.validation_error())
    assert(cfg.host == "::1" && cfg.port == 5432, "bracketed host and escaped port")
    assert(cfg.user == "a@b" && cfg.password == "p:/?+&", "userinfo separators")
    assert(cfg.database == "db/name" && cfg.app_name == "雪 &=", "path and query")
    assert(cfg.sslmode == postgres.SSL_VERIFY_FULL, "TLS mode")
    let sock = PgConfig.parse("postgres://%2Ftmp%2Fpg%20server/db?port=65535&password=%2520")
    assert(sock.is_valid() && sock.host == "/tmp/pg server" && sock.password == "%20", "decode once")
    reject_config("postgres://a:p%4@host/db", "pg_invalid_url_encoding")
    reject_config("postgres://a%GG@host/db", "pg_invalid_url_encoding")
    reject_config("postgres://foo%00bar/db", "pg_invalid_url_encoding")
    reject_config("postgres://host/db%", "pg_invalid_url_encoding")
    reject_config("postgres://host/db?password=%FF", "pg_invalid_url_encoding")
    reject_config("postgres://host/db?bad%XZ=1", "pg_invalid_url_encoding")
    reject_config("postgres://[::1/db", "pg_invalid_uri")
    reject_config("postgres://[::1]bad/db", "pg_invalid_uri")
    reject_config("postgres://host/db?sslmode", "pg_invalid_uri")
}

test "postgres config: invalid ports and TLS options fail before transport" {
    reject_config("postgres://host:/db", "pg_invalid_port")
    reject_config("postgres://[::1]:65536/db", "pg_invalid_port")
    reject_config("postgres://host/db?port=1x", "pg_invalid_port")
    reject_config("port=0", "pg_invalid_port")
    reject_config("port=-1", "pg_invalid_port")
    reject_config("port=18446744073709557048", "pg_invalid_port")
    reject_config("sslmode=verify-ful", "pg_invalid_sslmode")
    reject_config("postgres://host/db?sslmode=", "pg_invalid_sslmode")
    reject_config("sslnegotiation=other", "pg_invalid_sslnegotiation")
    reject_config("connect_timeout=2147484", "pg_invalid_connect_timeout")
    var cfg = PgConfig.parse("host=127.0.0.1 port=1 sslmode=disable")
    cfg.port = 65536
    assert(PgConn.connect_config(cfg).last_error() == "pg_invalid_port", "manual port")
    cfg.port = 1
    cfg.sslmode = 999
    assert(PgConn.connect_config(cfg).last_error() == "pg_invalid_sslmode", "manual mode")
}

test "postgres config: live quoted conninfo" {
    let url = sys.env("GRACE_DB_TEST_URL")
    if str.len(url) > 0 {
        let parsed = PgConfig.parse(url)
        assert(parsed.is_valid(), parsed.validation_error())
        let cfg = PgConfig.parse("application_name='Grace test \\'one\\''")
        var conn = parsed
        conn.app_name = cfg.app_name
        var db = PgConn.connect_config(conn)
        assert(db.is_valid(), db.last_error())
        assert(db.query(sql"SHOW application_name").str(0, 0) == "Grace test 'one'", "server sees unescaped application name")
        db.close()
    }
}
