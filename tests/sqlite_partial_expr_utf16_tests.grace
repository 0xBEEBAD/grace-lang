use std.crypto
use std.enc
use std.fs
use std.sqlite.{Sqlite}
use std.str
use std.sys

fn temp_db() -> str {
    fs.path_join(sys.temp_dir(), "grace-sqlite-peu-" + enc.hex_encode_bytes(crypto.random_bytes(16)) + ".db")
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

test "SQLite partial indexes and expression indexes: uniqueness, metadata, UPSERT, UPDATE and RENAME" {
    var db = Sqlite.open_memory()
    assert(db.exec("CREATE TABLE items(id INTEGER PRIMARY KEY, code TEXT, active INT, qty INT)"), "create: " + db.last_error())
    // Reject nondeterministic, subquery, parameter and implicit rowid in index
    assert(!db.exec("CREATE INDEX bad1 ON items(random())"), "nondeterministic rejected")
    assert(!db.exec("CREATE INDEX bad2 ON items(rowid)"), "rowid rejected")
    assert(!db.exec("CREATE INDEX bad3 ON items((SELECT 1))"), "subquery rejected")
    assert(!db.exec("CREATE INDEX bad4 ON items(code) WHERE random() > 0"), "nondeterministic WHERE rejected")

    assert(db.exec("CREATE UNIQUE INDEX idx_active_code ON items(lower(code) COLLATE NOCASE DESC) WHERE active = 1"), "create partial expr idx: " + db.last_error())
    assert(db.exec("CREATE INDEX idx_total ON items(qty * 2, code COLLATE RTRIM)"), "create mixed expr idx: " + db.last_error())

    // PRAGMA index_list reports partial=1 for partial index, 0 for full index
    let il = db.query("PRAGMA index_list(items)")
    assert(il.len() == 2, "index_list len")
    var saw_partial = false
    var saw_full = false
    for r in 0..il.len() {
        if il.str(r, 1) == "idx_active_code" { assert(il.i64(r, 2) == 1 && il.i64(r, 4) == 1, "partial unique"); saw_partial = true }
        if il.str(r, 1) == "idx_total" { assert(il.i64(r, 2) == 0 && il.i64(r, 4) == 0, "full non-unique"); saw_full = true }
    }
    assert(saw_partial && saw_full, "both indexes listed")

    // PRAGMA index_xinfo reports cid=-2, name=NULL for expression columns
    let xi = db.query("PRAGMA index_xinfo(idx_active_code)")
    assert(xi.len() == 2, "xinfo len")
    assert(xi.i64(0, 1) == -2 && xi.is_null(0, 2) && xi.i64(0, 3) == 1 && xi.str(0, 4) == "NOCASE" && xi.i64(0, 5) == 1, "expr col xinfo")
    assert(xi.i64(1, 1) == -1 && xi.is_null(1, 2) && xi.i64(1, 5) == 0, "rowid xinfo")

    // Partial uniqueness allows duplicates when predicate is false, rejects when true
    assert(db.exec("INSERT INTO items VALUES(1, 'Alpha', 1, 10), (2, 'ALPHA', 0, 20), (3, 'alpha', 0, 30)"), "partial inserts: " + db.last_error())
    assert(!db.exec("INSERT INTO items VALUES(4, 'ALPHA', 1, 40)"), "partial unique rejects active duplicate")
    assert(!db.exec("UPDATE items SET active = 1 WHERE id = 2"), "UPDATE moving row into partial index rejects conflict")
    assert(db.exec("UPDATE items SET active = 0 WHERE id = 1"), "UPDATE removing row from partial index succeeds")
    assert(db.exec("UPDATE items SET active = 1 WHERE id = 2"), "UPDATE now succeeds: " + db.last_error())

    // UPSERT targeting partial expression index
    assert(db.exec("INSERT INTO items VALUES(5, 'alpha', 1, 99) ON CONFLICT(lower(code) COLLATE NOCASE) WHERE active = 1 DO UPDATE SET qty = EXCLUDED.qty"), "upsert partial expr: " + db.last_error())
    assert(db.query_i64("SELECT qty FROM items WHERE id = 2") == 99, "upsert updated row 2")
    assert(!db.exec("INSERT INTO items VALUES(6, 'alpha', 1, 50) ON CONFLICT(lower(code)) DO NOTHING"), "missing WHERE does not match partial index")

    // ALTER TABLE RENAME COLUMN rewrites expression & partial WHERE clause
    assert(db.exec("ALTER TABLE items RENAME COLUMN code TO sku"), "rename code->sku: " + db.last_error())
    assert(!db.exec("INSERT INTO items VALUES(6, 'ALPHA', 1, 50)"), "partial expr index still enforces after rename")
    let ic = db.query("PRAGMA integrity_check")
    assert(ic.len() == 1 && ic.str(0, 0) == "ok", "integrity_check ok: " + ic.str(0, 0))
}

test "SQLite partial/expression indexes and UTF-16le/UTF-16be bidirectional sqlite3 CLI interop" {
    if str.len(sys.find_in_path("sqlite3")) > 0 {
        // 1. Grace writes partial + expression indexes -> sqlite3 verifies & modifies -> Grace reopens
        let p1 = temp_db()
        defer { let _ = fs.remove(p1) }
        var db = Sqlite.open(p1)
        assert(db.is_valid(), db.last_error())
        assert(db.exec("CREATE TABLE docs(id INTEGER PRIMARY KEY, title TEXT, tag TEXT, published INT)"), "docs")
        assert(db.exec("CREATE UNIQUE INDEX u_pub ON docs(lower(title)) WHERE published = 1"), "u_pub: " + db.last_error())
        assert(db.exec("CREATE INDEX i_expr ON docs(length(title) DESC, tag COLLATE NOCASE)"), "i_expr: " + db.last_error())
        assert(db.exec("INSERT INTO docs VALUES(1, 'Hello', 'A', 1), (2, 'HELLO', 'b', 0), (3, 'World!', 'a', 1)"), "seed: " + db.last_error())
        db.close()

        assert(run_sqlite(p1, "PRAGMA integrity_check;") == "ok", "sqlite3 integrity_check on partial+expr indexes")
        let _ = run_sqlite(p1, "INSERT INTO docs VALUES(4, 'Beta', 'C', 1);")
        var db2 = Sqlite.open(p1)
        assert(db2.is_valid(), "Grace opens sqlite3-updated partial+expr DB: " + db2.last_error())
        assert(db2.query_i64("SELECT count(*) FROM docs") == 4, "row count 4")
        assert(!db2.exec("INSERT INTO docs VALUES(5, 'BETA', 'd', 1)"), "partial unique still enforced after reload")
        db2.close()

        // 2. UTF-16le and UTF-16be round-trips (including non-ASCII & astral emoji!)
        let p_le = temp_db()
        defer { let _ = fs.remove(p_le) }
        let _ = run_sqlite(p_le, "PRAGMA encoding='UTF-16le'; CREATE TABLE u(id INTEGER PRIMARY KEY, txt TEXT UNIQUE); INSERT INTO u VALUES(1, 'café 🚀'), (2, '日本語');")
        var dble = Sqlite.open(p_le)
        assert(dble.is_valid(), "Grace opens UTF-16le DB: " + dble.last_error())
        assert(dble.query_str("PRAGMA encoding") == "UTF-16le", "encoding pragma UTF-16le")
        assert(dble.query_str("SELECT txt FROM u WHERE id = 1") == "café 🚀", "UTF-16le surrogate pair decoded")
        assert(dble.query_str("SELECT txt FROM u WHERE id = 2") == "日本語", "UTF-16le BMP decoded")
        assert(dble.exec("INSERT INTO u VALUES(3, 'Ελληνικά 🦀')"), "Grace inserts into UTF-16le DB: " + dble.last_error())
        dble.close()
        assert(run_sqlite(p_le, "PRAGMA integrity_check;") == "ok", "sqlite3 integrity_check on Grace-written UTF-16le DB")
        assert(run_sqlite(p_le, "SELECT txt FROM u WHERE id = 3;") == "Ελληνικά 🦀", "sqlite3 reads Grace-written UTF-16le row")

        let p_be = temp_db()
        defer { let _ = fs.remove(p_be) }
        var dbbe = Sqlite.open(p_be)
        assert(dbbe.is_valid() && dbbe.exec("PRAGMA encoding='UTF-16be'; CREATE TABLE u(id INTEGER PRIMARY KEY, txt TEXT UNIQUE); INSERT INTO u VALUES(1, 'hello 🌍');"), "Grace creates UTF-16be DB: " + dbbe.last_error())
        dbbe.close()
        assert(run_sqlite(p_be, "PRAGMA encoding;") == "UTF-16be", "sqlite3 sees UTF-16be")
        assert(run_sqlite(p_be, "PRAGMA integrity_check;") == "ok", "sqlite3 integrity_check on Grace UTF-16be DB")
        assert(run_sqlite(p_be, "SELECT txt FROM u WHERE id = 1;") == "hello 🌍", "sqlite3 reads Grace UTF-16be row")
    }
}
