use std.crypto
use std.enc
use std.fs
use std.sqlite.{Sqlite}
use std.str
use std.sys

fn temp_db() -> str {
    fs.path_join(sys.temp_dir(), "grace-sqlite-gen-" + enc.hex_encode_bytes(crypto.random_bytes(16)) + ".db")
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

test "SQLite generated columns validate syntax, cycles, constraints and write restrictions" {
    var db = Sqlite.open_memory()
    assert(!db.exec("CREATE TABLE bad1(a INT AS (1))"), "must have non-generated column")
    assert(!db.exec("CREATE TABLE bad2(a INT, b INT AS (a+1) PRIMARY KEY)"), "cannot be PK")
    assert(!db.exec("CREATE TABLE bad3(a INT, b INT AS (a+1), PRIMARY KEY(a, b))"), "cannot be in composite PK")
    assert(!db.exec("CREATE TABLE bad4(a INT, b INT DEFAULT 1 AS (a+1))"), "cannot have DEFAULT")
    assert(!db.exec("CREATE TABLE bad5(x INT, a INT AS (b+1), b INT AS (a+1))"), "cycle rejected")
    assert(!db.exec("CREATE TABLE bad6(x INT, a INT AS (a+1))"), "self cycle rejected")
    assert(!db.exec("CREATE TABLE bad7(a INT, b INT AS (rowid+1))"), "implicit rowid rejected")
    assert(!db.exec("CREATE TABLE bad8(a INT, b INT AS (random()))"), "nondeterministic rejected")
    assert(!db.exec("CREATE TABLE bad9(a INT, b INT AS ((SELECT 1)))"), "subquery rejected")

    // Forward references and multi-hop chains work cleanly
    assert(db.exec("CREATE TABLE t(
        id INTEGER PRIMARY KEY,
        z INT GENERATED ALWAYS AS (y * 10) STORED,
        y INT AS (a + id) VIRTUAL,
        a INT NOT NULL,
        tag TEXT AS (upper(name)) STORED UNIQUE,
        name TEXT NOT NULL
    )"), "create forward-ref generated table: " + db.last_error())

    // Positional INSERT skips generated columns (id, a, name)
    assert(db.exec("INSERT INTO t VALUES (1, 5, 'alpha'), (NULL, 7, 'beta')"), "positional insert: " + db.last_error())
    let rows = db.query("SELECT id, z, y, a, tag, name FROM t ORDER BY id")
    assert(rows.len() == 2, "row count")
    assert(rows.i64(0, 0) == 1 && rows.i64(0, 1) == 60 && rows.i64(0, 2) == 6 && rows.str(0, 4) == "ALPHA", "row 0")
    assert(rows.i64(1, 0) == 2 && rows.i64(1, 1) == 90 && rows.i64(1, 2) == 9 && rows.str(1, 4) == "BETA", "row 1")

    // Reject direct writes into generated columns
    assert(!db.exec("INSERT INTO t(id, a, name, y) VALUES (3, 1, 'g', 4)"), "cannot insert into virtual")
    assert(!db.exec("INSERT INTO t(id, a, name, z) VALUES (3, 1, 'g', 4)"), "cannot insert into stored")
    assert(!db.exec("UPDATE t SET y = 99 WHERE id = 1"), "cannot update virtual")
    assert(!db.exec("UPDATE t SET z = 99 WHERE id = 1"), "cannot update stored")
    assert(!db.exec("INSERT INTO t(id, a, name) VALUES (1, 2, 'gamma') ON CONFLICT(id) DO UPDATE SET z = 0"), "cannot upsert set generated")

    // UNIQUE constraint on generated column enforced on INSERT and UPDATE
    assert(!db.exec("INSERT INTO t(id, a, name) VALUES (3, 1, 'Alpha')"), "unique generated insert")
    assert(!db.exec("UPDATE t SET name = 'Beta' WHERE id = 1"), "unique generated update")

    // UPDATE recomputes dependent generated columns and updates indexes
    assert(db.exec("UPDATE t SET a = 10, name = 'omega' WHERE id = 1"), "update base cols: " + db.last_error())
    assert(db.query_i64("SELECT z FROM t WHERE tag = 'OMEGA'") == 110, "recomputed z and tag index")

    // UPSERT DO UPDATE recomputes generated columns and exposes EXCLUDED.<gen>
    assert(db.exec("INSERT INTO t(id, a, name) VALUES (1, 20, 'delta') ON CONFLICT(id) DO UPDATE SET a = EXCLUDED.y, name = EXCLUDED.name"), "upsert: " + db.last_error())
    // EXCLUDED.y = 20 + 1 = 21 -> new a = 21, new y = 21 + 1 = 22, new z = 220
    assert(db.query_i64("SELECT z FROM t WHERE id = 1") == 220, "upsert excluded gen: " + str.from_i64(db.query_i64("SELECT z FROM t WHERE id = 1")))
    assert(db.query_str("SELECT tag FROM t WHERE id = 1") == "DELTA", "upsert tag")
}

test "SQLite generated columns table_info, table_xinfo, triggers, STRICT, FK and ALTER TABLE" {
    var db = Sqlite.open_memory()
    assert(db.exec("PRAGMA foreign_keys = ON"), "fk on")
    assert(db.exec("CREATE TABLE t(x INTEGER PRIMARY KEY, y INT AS (x + 1) VIRTUAL, z INT AS (y + 1) STORED, a INT, b INT AS (a * 2) VIRTUAL)"), "schema")

    let info = db.query("PRAGMA table_info(t)")
    assert(info.len() == 2 && info.i64(0, 0) == 0 && info.str(0, 1) == "x" && info.i64(1, 0) == 1 && info.str(1, 1) == "a", "table_info omits generated")
    let xinfo = db.query("PRAGMA table_xinfo(t)")
    assert(xinfo.len() == 5, "table_xinfo includes all")
    assert(xinfo.i64(0, 6) == 0 && xinfo.i64(1, 6) == 2 && xinfo.i64(2, 6) == 3 && xinfo.i64(3, 6) == 0 && xinfo.i64(4, 6) == 2, "hidden flags 0/2/3")

    // Triggers see -1 rowid in BEFORE INSERT and final rowid in AFTER INSERT; UPDATE OF gen does not fire on base update
    assert(db.exec("CREATE TABLE log(ev TEXT, x INT, y INT, z INT, a INT, b INT)"), "log")
    assert(db.exec("CREATE TRIGGER bi BEFORE INSERT ON t BEGIN INSERT INTO log VALUES('bi', NEW.x, NEW.y, NEW.z, NEW.a, NEW.b); END"), "bi")
    assert(db.exec("CREATE TRIGGER ai AFTER INSERT ON t BEGIN INSERT INTO log VALUES('ai', NEW.x, NEW.y, NEW.z, NEW.a, NEW.b); END"), "ai")
    assert(db.exec("CREATE TRIGGER ub AFTER UPDATE OF b ON t BEGIN INSERT INTO log VALUES('ub', NEW.x, NEW.y, NEW.z, NEW.a, NEW.b); END"), "ub")
    assert(db.exec("CREATE TRIGGER ua AFTER UPDATE OF a ON t BEGIN INSERT INTO log VALUES('ua', NEW.x, NEW.y, NEW.z, NEW.a, NEW.b); END"), "ua")
    assert(db.exec("INSERT INTO t(a) VALUES (2)"), "ins auto")
    assert(db.exec("INSERT INTO t(x, a) VALUES (5, 3)"), "ins explicit")
    assert(db.exec("UPDATE t SET a = 4 WHERE x = 1"), "upd a")

    let logs = db.query("SELECT ev, x, y, z, a, b FROM log")
    assert(logs.len() == 5, "log count (no ub): " + str.from_i64(logs.len()))
    assert(logs.str(0, 0) == "bi" && logs.i64(0, 1) == -1 && logs.i64(0, 2) == 0 && logs.i64(0, 3) == 1 && logs.i64(0, 5) == 4, "bi auto")
    assert(logs.str(1, 0) == "ai" && logs.i64(1, 1) == 1 && logs.i64(1, 2) == 2 && logs.i64(1, 3) == 3 && logs.i64(1, 5) == 4, "ai auto")
    assert(logs.str(2, 0) == "bi" && logs.i64(2, 1) == 5 && logs.i64(2, 2) == 6 && logs.i64(2, 3) == 7 && logs.i64(2, 5) == 6, "bi explicit")
    assert(logs.str(3, 0) == "ai" && logs.i64(3, 1) == 5 && logs.i64(3, 2) == 6 && logs.i64(3, 3) == 7 && logs.i64(3, 5) == 6, "ai explicit")
    assert(logs.str(4, 0) == "ua" && logs.i64(4, 1) == 1 && logs.i64(4, 4) == 4 && logs.i64(4, 5) == 8, "ua updated gen")

    // ALTER TABLE ADD COLUMN: STORED rejected on non-empty, VIRTUAL allowed, RENAME COLUMN rewrites expression
    assert(!db.exec("ALTER TABLE t ADD COLUMN s INT AS (a + 3) STORED"), "cannot add STORED to non-empty")
    assert(db.exec("ALTER TABLE t ADD COLUMN v INT AS (a + 2) VIRTUAL NOT NULL"), "add VIRTUAL: " + db.last_error())
    assert(db.query_i64("SELECT v FROM t WHERE x = 1") == 6, "existing row computed for added virtual")
    assert(db.exec("ALTER TABLE t RENAME COLUMN a TO amount"), "rename base col: " + db.last_error())
    assert(db.exec("UPDATE t SET amount = 10 WHERE x = 1"), "update renamed col: " + db.last_error())
    assert(db.query_i64("SELECT b FROM t WHERE x = 1") == 20 && db.query_i64("SELECT v FROM t WHERE x = 1") == 12, "renamed expr works")
    assert(db.exec("DELETE FROM t; ALTER TABLE t ADD COLUMN s INT AS (amount + 3) STORED"), "add STORED when empty: " + db.last_error())
    assert(db.exec("INSERT INTO t(x, amount) VALUES (1, 7)"), "insert after stored add")
    assert(db.query_i64("SELECT s FROM t WHERE x = 1") == 10, "added stored value")

    // STRICT table checks generated column result type
    assert(db.exec("CREATE TABLE st(a INT, b INT AS ('not_an_int') VIRTUAL) STRICT"), "strict schema")
    assert(!db.exec("INSERT INTO st VALUES (1)"), "strict rejects wrong generated type")

    // Foreign key cascade updates generated column in child table
    assert(db.exec("CREATE TABLE parent(id INT PRIMARY KEY)"), "parent")
    assert(db.exec("CREATE TABLE child(id INT PRIMARY KEY, pid INT REFERENCES parent(id) ON UPDATE CASCADE, doubled INT AS (pid * 2) STORED)"), "child")
    assert(db.exec("INSERT INTO parent VALUES (10); INSERT INTO child VALUES (1, 10)"), "seed fk")
    assert(db.exec("UPDATE parent SET id = 25 WHERE id = 10"), "cascade update")
    assert(db.query_i64("SELECT doubled FROM child WHERE id = 1") == 50, "child generated column updated by FK cascade")
}

test "SQLite generated columns CLI bidirectional file interoperability" {
    if str.len(sys.find_in_path("sqlite3")) > 0 {
        // 1. SQLite CLI creates table with VIRTUAL + STORED + indexes -> Grace reads, mutates, saves -> CLI verifies
        let p1 = temp_db()
        let _ = run_sqlite(p1, "
            CREATE TABLE items(
                id INTEGER PRIMARY KEY,
                price INT NOT NULL,
                qty INT NOT NULL,
                total INT GENERATED ALWAYS AS (price * qty) VIRTUAL,
                label TEXT GENERATED ALWAYS AS (printf('item-%d=%d', id, total)) STORED
            );
            CREATE INDEX idx_total ON items(total);
            CREATE INDEX idx_label ON items(label);
            INSERT INTO items(id, price, qty) VALUES (1, 10, 3), (2, 25, 4);
        ")
        var db = Sqlite.open(p1)
        assert(db.is_valid(), "open cli generated db: " + db.last_error())
        assert(db.query_i64("SELECT total FROM items WHERE id = 2") == 100, "read virtual")
        assert(db.query_str("SELECT label FROM items WHERE total = 30") == "item-1=30", "read stored via virtual index")
        assert(db.exec("INSERT INTO items(price, qty) VALUES (7, 6); UPDATE items SET qty = 10 WHERE id = 1"), "mutate")
        db.close()
        let out = run_sqlite(p1, "PRAGMA integrity_check; SELECT id, price, qty, total, label FROM items ORDER BY id")
        assert(out == "ok\n1|10|10|100|item-1=100\n2|25|4|100|item-2=100\n3|7|6|42|item-3=42", "cli check after grace edit: " + out)
        assert(fs.remove(p1), "cleanup p1")

        // 2. Grace creates table with VIRTUAL + STORED + ALTER TABLE ADD COLUMN -> SQLite CLI reads & verifies
        let p2 = temp_db()
        var db2 = Sqlite.open(p2)
        assert(db2.exec("CREATE TABLE orders(id INTEGER PRIMARY KEY, a INT, v INT AS (a + 1) VIRTUAL, s INT AS (v * 3) STORED);
            CREATE INDEX idx_v ON orders(v);
            INSERT INTO orders(id, a) VALUES (1, 4), (2, 9);
            ALTER TABLE orders ADD COLUMN extra INT DEFAULT 5;
            ALTER TABLE orders ADD COLUMN sum_all INT AS (a + extra + s) VIRTUAL;"), "create p2: " + db2.last_error())
        db2.close()
        let out2 = run_sqlite(p2, "PRAGMA integrity_check; SELECT id, a, v, s, extra, sum_all FROM orders ORDER BY id")
        assert(out2 == "ok\n1|4|5|15|5|24\n2|9|10|30|5|44", "cli check grace-created gen db: " + out2)
        assert(fs.remove(p2), "cleanup p2")
    }
}
