use std.crypto
use std.enc
use std.fs
use std.sqlite.{Sqlite}
use std.str
use std.sys

fn temp_db() -> str {
    fs.path_join(sys.temp_dir(), "grace-sqlite-ext-" + enc.hex_encode_bytes(crypto.random_bytes(16)) + ".db")
}

fn run_sqlite(path: str, sql: str) -> str {
    var argv = StrVec.new()
    argv.push(sys.find_in_path("sqlite3"))
    argv.push(path)
    argv.push(sql)
    let status = sys.exec_capture(argv)
    assert(status == 0, "SQLite CLI: " + sys.last_stderr())
    str.trim(sys.last_stdout())
}

test "SQLite ALTER TABLE DROP COLUMN validation, rollback and sqlite3 CLI interop" {
    var db = Sqlite.open_memory()
    assert(db.exec("CREATE TABLE t(id INTEGER PRIMARY KEY, drop_me TEXT, keep_me INT, idx_col TEXT, chk_col INT CHECK(chk_col > 0))"), "create")
    assert(db.exec("CREATE INDEX ix_t ON t(idx_col)"), "idx")
    assert(db.exec("INSERT INTO t VALUES(1, 'gone', 42, 'a', 5), (2, 'bye', 99, 'b', 7)"), "seed")

    // Reject dropping PK, indexed, CHECK-referenced, view-referenced or non-existent columns
    assert(!db.exec("ALTER TABLE t DROP COLUMN id"), "cannot drop PK")
    assert(!db.exec("ALTER TABLE t DROP COLUMN idx_col"), "cannot drop indexed col")
    assert(!db.exec("ALTER TABLE t DROP COLUMN chk_col"), "cannot drop checked col")
    assert(!db.exec("ALTER TABLE t DROP COLUMN nope"), "cannot drop missing col")
    assert(db.exec("CREATE VIEW v_keep AS SELECT keep_me FROM t"), "view")
    assert(!db.exec("ALTER TABLE t DROP COLUMN keep_me"), "cannot drop view-referenced col")
    assert(db.exec("DROP VIEW v_keep"), "drop view")

    // Rollback restores dropped column and its data + index column shifts cleanly
    assert(db.begin(), "begin")
    assert(db.exec("ALTER TABLE t DROP COLUMN drop_me"), "drop col in tx: " + db.last_error())
    assert(db.query_i64("SELECT keep_me FROM t WHERE id = 2") == 99, "keep_me readable after drop")
    assert(db.query_str("SELECT idx_col FROM t WHERE idx_col = 'b'") == "b", "shifted index still works")
    assert(db.rollback(), "rollback")
    assert(db.query_str("SELECT drop_me FROM t WHERE id = 1") == "gone", "rollback restored dropped column")

    // Commit DROP COLUMN and verify file interoperability with sqlite3 CLI
    if str.len(sys.find_in_path("sqlite3")) > 0 {
        let p = temp_db()
        defer { let _ = fs.remove(p) }
        var fdb = Sqlite.open(p)
        assert(fdb.is_valid(), fdb.last_error())
        assert(fdb.exec("CREATE TABLE items(id INTEGER PRIMARY KEY, old_c TEXT, name TEXT, score INT)"), "create file")
        assert(fdb.exec("CREATE INDEX ix_s ON items(score)"), "ix_s")
        assert(fdb.exec("INSERT INTO items VALUES(1, 'x', 'alpha', 10), (2, 'y', 'beta', 20)"), "seed file")
        assert(fdb.exec("ALTER TABLE items DROP COLUMN old_c"), "drop old_c: " + fdb.last_error())
        fdb.close()
        assert(run_sqlite(p, "PRAGMA integrity_check;") == "ok", "sqlite3 integrity_check after DROP COLUMN")
        assert(run_sqlite(p, "SELECT id, name, score FROM items ORDER BY score DESC LIMIT 1;") == "2|beta|20", "sqlite3 reads dropped-col table")
    }
}

test "SQLite UPDATE FROM, dynamic defaults, CREATE TEMP, REINDEX and ANALYZE" {
    var db = Sqlite.open_memory()
    assert(db.exec("CREATE TABLE accounts(id INTEGER PRIMARY KEY, bal INT, note TEXT DEFAULT ('init_' || 'ok'), ts TEXT DEFAULT CURRENT_TIMESTAMP, d TEXT DEFAULT CURRENT_DATE, tm TEXT DEFAULT CURRENT_TIME)"), "accounts: " + db.last_error())
    assert(db.exec("INSERT INTO accounts(id, bal) VALUES(1, 100), (2, 200), (3, 300)"), "insert dyn defaults: " + db.last_error())
    assert(db.query_str("SELECT note FROM accounts WHERE id = 1") == "init_ok", "expr default")
    assert(str.len(db.query_str("SELECT ts FROM accounts WHERE id = 1")) == 19, "CURRENT_TIMESTAMP default")
    assert(str.len(db.query_str("SELECT d FROM accounts WHERE id = 1")) == 10, "CURRENT_DATE default")
    assert(str.len(db.query_str("SELECT tm FROM accounts WHERE id = 1")) == 8, "CURRENT_TIME default")

    // UPDATE ... FROM ... JOIN ... RETURNING
    assert(db.exec("CREATE TEMP TABLE deltas(aid INT, delta INT, tag TEXT)"), "temp table: " + db.last_error())
    assert(db.exec("INSERT INTO deltas VALUES(1, 50, 'bonus'), (3, -75, 'fee')"), "seed deltas")
    let ret = db.query("UPDATE accounts SET bal = bal + d.delta, note = d.tag FROM deltas AS d WHERE accounts.id = d.aid RETURNING accounts.id, bal, note")
    assert(ret.len() == 2, "update from returning count: " + str.from_i64(ret.len()))
    assert(db.query_i64("SELECT bal FROM accounts WHERE id = 1") == 150 && db.query_str("SELECT note FROM accounts WHERE id = 1") == "bonus", "row 1 updated")
    assert(db.query_i64("SELECT bal FROM accounts WHERE id = 2") == 200, "row 2 untouched")
    assert(db.query_i64("SELECT bal FROM accounts WHERE id = 3") == 225 && db.query_str("SELECT note FROM accounts WHERE id = 3") == "fee", "row 3 updated")

    // REINDEX and ANALYZE
    assert(db.exec("CREATE INDEX ix_bal ON accounts(bal)"), "ix_bal")
    assert(db.exec("REINDEX accounts"), "reindex table: " + db.last_error())
    assert(db.exec("REINDEX ix_bal"), "reindex index: " + db.last_error())
    assert(db.exec("REINDEX"), "reindex all: " + db.last_error())
    assert(db.exec("ANALYZE"), "analyze: " + db.last_error())
    assert(db.query_i64("SELECT count(*) FROM sqlite_stat1 WHERE tbl = 'accounts'") >= 1, "sqlite_stat1 populated")
}

test "SQLite Date/Time and JSON1 functions and arrow operators" {
    var db = Sqlite.open_memory()
    // Date/Time functions + modifiers
    assert(db.query_str("SELECT date('2024-02-28', '+1 day')") == "2024-02-29", "leap year +1 day")
    assert(db.query_str("SELECT date('2024-01-31', '+1 month')") == "2024-02-29", "month clamp")
    assert(db.query_str("SELECT date('2024-05-19', 'start of month')") == "2024-05-01", "start of month")
    assert(db.query_str("SELECT datetime(0, 'unixepoch')") == "1970-01-01 00:00:00", "unixepoch 0")
    assert(db.query_str("SELECT time('2024-01-01 12:34:56', '+1 hour', '+5 minutes')") == "13:39:56", "time modifiers")
    assert(db.query_i64("SELECT unixepoch('2024-01-01 00:00:00')") == 1704067200, "unixepoch parse")
    assert(db.query_str("SELECT strftime('%Y/%m/%d w=%w j=%j', '2024-03-01')") == "2024/03/01 w=5 j=061", "strftime")
    let jd = db.query_f64("SELECT julianday('2000-01-01 12:00:00')")
    assert(jd > 2451544.99 && jd < 2451545.01, "julianday J2000")

    // JSON1 functions and -> / ->> operators
    assert(db.query_i64("SELECT json_valid('{\"a\":1}')") == 1, "json_valid true")
    assert(db.query_i64("SELECT json_valid('{bad}')") == 0, "json_valid false")
    assert(db.query_str("SELECT json(' { \"a\" : [ 1 , 2 ] } ')") == "{\"a\":[1,2]}", "json minify")
    assert(db.query_str("SELECT json_array(1, 'two', NULL, 3.5)") == "[1,\"two\",null,3.5]", "json_array")
    assert(db.query_str("SELECT json_object('k', 42, 's', 'hi')") == "{\"k\":42,\"s\":\"hi\"}", "json_object")
    assert(db.query_str("SELECT json_quote('hi')") == "\"hi\"" && db.query_str("SELECT json_quote(NULL)") == "null", "json_quote")
    assert(db.query_i64("SELECT json_array_length('[10,20,30]')") == 3, "json_array_length")
    assert(db.query_i64("SELECT json_array_length('{\"a\":[1,2]}', '$.a')") == 2, "json_array_length path")
    assert(db.query_str("SELECT json_type('{\"a\":123,\"b\":\"x\"}', '$.a')") == "integer", "json_type int")
    assert(db.query_str("SELECT json_type('{\"a\":123,\"b\":\"x\"}', '$.b')") == "text", "json_type text")
    assert(db.query_str("SELECT '{\"user\":{\"name\":\"Ada\",\"nums\":[10,20,30]}}' -> 'user' -> 'name'") == "\"Ada\"", "-> returns JSON")
    assert(db.query_str("SELECT '{\"user\":{\"name\":\"Ada\",\"nums\":[10,20,30]}}' -> 'user' ->> 'name'") == "Ada", "->> unwraps text")
    assert(db.query_i64("SELECT ('{\"n\":41}' ->> 'n') + 1") == 42, "->> precedence & integer decode")
    assert(db.query_i64("SELECT '{\"nums\":[10,20,30]}' -> 'nums' ->> 2") == 30, "->> integer index")
    assert(db.query_str("SELECT json_extract('{\"a\":1,\"b\":\"two\"}', '$.a', '$.b')") == "[1,\"two\"]", "multi-path json_extract")
}
