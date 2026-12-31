// Run offline with `grace test tests/db_tests.grace` or use
// `python3 bench/db/run.py --tests-only` for SQLite CLI and live PostgreSQL.

use std.str
use std.math
use std.fs
use std.sys
use std.crypto
use std.enc
use std.sync.{RawMutex}
use std.net
use std.net.{TcpListener, TcpStream}
use std.tls.{TlsStream, TlsConfig}
use std.collections.{Dict, StrMap}
use std.json
use std.json.{JsonDoc}
use std.sqlite
use std.sqlite.{Sqlite, SqliteStmt, SqliteRows}
use std.postgres
use std.postgres.{PgConfig, PgConn, PgStmt, PgRows, PgPipeline, PgCursor, PgPool, PgNotify}

// ===========================================================================
// 1. Core Stdlib Additions (`std.crypto` MD5/PBKDF2, `std.sync.RawMutex`, `std.net`)
// ===========================================================================

test "std.crypto: RFC 1321 MD5 & PBKDF2-HMAC-SHA256 vectors" {
    assert(crypto.md5_str("") == "d41d8cd98f00b204e9800998ecf8427e", "MD5 empty")
    assert(crypto.md5_str("a") == "0cc175b9c0f1b6a831c399e269772661", "MD5 'a'")
    assert(crypto.md5_str("abc") == "900150983cd24fb0d6963f7d28e17f72", "MD5 'abc'")
    assert(crypto.md5_str("message digest") == "f96b697d7cb7938d525a2f31aaf161d0", "MD5 'message digest'")
    assert(crypto.md5_str("abcdefghijklmnopqrstuvwxyz") == "c3fcd3d76192e4007dfb496cca67e13b", "MD5 alpha")

    // PBKDF2-HMAC-SHA256("password", "salt", 1, 32)
    let dk1 = crypto.pbkdf2_hmac_sha256(Bytes.from_str("password"), Bytes.from_str("salt"), 1, 32)
    assert(
        enc.hex_encode_bytes(dk1) == "120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b",
        "PBKDF2-HMAC-SHA256 c=1"
    )
    let dk2 = crypto.pbkdf2_hmac_sha256(Bytes.from_str("password"), Bytes.from_str("salt"), 2, 32)
    assert(
        enc.hex_encode_bytes(dk2) == "ae4d0c95af6b46d32d0adff928f06dd02a303f8ef3c251dfd6e2d85a95474c43",
        "PBKDF2-HMAC-SHA256 c=2"
    )
}

test "std.sync.RawMutex & std.net.TcpStream.poll_readable" {
    let mu = RawMutex.new()
    assert(mu.try_lock(), "RawMutex try_lock uncontended")
    mu.unlock()
    mu.lock()
    mu.unlock()

    var ln = TcpListener.bind("127.0.0.1", 0)
    assert(ln.is_valid(), "loopback listener")
    var c = TcpStream.connect("127.0.0.1", ln.port)
    var s = ln.accept()
    assert(!s.poll_readable(10), "idle socket not readable")
    assert(c.write_all(Bytes.from_str("ping")), "write ping")
    assert(s.poll_readable(200), "socket readable after write")
    c.close(); s.close(); ln.close()
}

// ===========================================================================
// 2. Pure-Grace `std.sqlite` Tests
// ===========================================================================

test "std.sqlite: CRUD, fluent bindings, streaming cursor, flat-arena rows & JSON" {
    var db = Sqlite.open_memory()
    assert(db.is_valid(), "open_memory valid")

    assert(db.exec(sql"
        CREATE TABLE users (
            id INTEGER PRIMARY KEY,
            name TEXT NOT NULL,
            email TEXT UNIQUE,
            score REAL DEFAULT 0.0,
            active INTEGER DEFAULT 1,
            raw BLOB
        );
        CREATE INDEX idx_users_name ON users(name);
    "), "create schema & index")
    assert(db.has_table("users"), "has_table users")

    // Fluent prepared statement with auto-positional `.arg_*`
    var ins = db.prepare(sql"INSERT INTO users (name, email, score, active, raw) VALUES (?, ?, ?, ?, ?)")
    assert(ins.is_valid(), "ins prepared valid")

    assert(db.begin(), "begin tx")
    assert(ins.reset().arg_str("Alice").arg_str("alice@grace.dev").arg_f64(98.5).arg_bool(true).arg_bytes(Bytes.from_str("A1")).exec() == 1, "ins 1")
    assert(db.last_insert_rowid() == 1, "rowid 1")
    assert(ins.reset().arg_str("Bob").arg_str("bob@grace.dev").arg_f64(82.0).arg_bool(true).arg_null().exec() == 1, "ins 2")
    assert(ins.reset().arg_str("Charlie").arg_str("charlie@grace.dev").arg_f64(91.25).arg_bool(false).arg_bytes(Bytes.from_str("C3")).exec() == 1, "ins 3")
    assert(db.commit(), "commit tx")
    assert(db.row_count("users") == 3, "row_count == 3")

    // UNIQUE constraint enforcement
    assert(ins.reset().arg_str("Dup").arg_str("alice@grace.dev").arg_f64(10.0).arg_bool(true).arg_null().exec() == -1, "unique violation fails")
    assert(db.last_code() == sqlite.SQLITE_CONSTRAINT, "constraint code 19")

    // O(1) PK point lookup via zero-alloc streaming cursor
    var by_id = db.prepare(sql"SELECT id, name, score, active, raw FROM users WHERE id = $1")
    assert(by_id.reset().arg_i64(1).step(), "pk step found")
    assert(by_id.col_i64(0) == 1, "col 0 id")
    assert(by_id.col_eq_str(1, "Alice"), "zero-alloc col_eq_str")
    assert(by_id.get_str("name") == "Alice", "get_str by name")
    assert(by_id.col_f64(2) > 98.4 && by_id.col_f64(2) < 98.6, "col_f64")
    assert(by_id.col_bool(3), "col_bool")
    assert(by_id.col_bytes(4).to_str() == "A1", "col_bytes")
    assert(!by_id.step(), "only 1 row")

    // Named bindings `:name` & secondary index lookup
    var by_name = db.prepare(sql"SELECT id, email FROM users WHERE name = :who")
    let r_bob = by_name.reset().bind_named_str(":who", "Bob").all()
    assert(r_bob.len() == 1, "idx lookup 1 row")
    assert(r_bob.i64(0, 0) == 2 && r_bob.get_str(0, "email") == "bob@grace.dev", "idx lookup values")

    // Columnar fast aggregations
    assert(db.query_i64(sql"SELECT COUNT(*) FROM users") == 3, "COUNT(*)")
    assert(db.query_i64(sql"SELECT COUNT(*) FROM users WHERE active = 1") == 2, "COUNT WHERE")
    let avg_s = db.query_f64(sql"SELECT AVG(score) FROM users")
    assert(avg_s > 90.5 && avg_s < 90.7, "AVG(score)")
    assert(db.query_str(sql"SELECT name FROM users ORDER BY score DESC LIMIT 1") == "Alice", "ORDER BY DESC LIMIT 1")

    // Direct streaming JSON export
    let j = db.query_json(sql"SELECT id, name, active FROM users ORDER BY id ASC")
    let jdoc = JsonDoc.parse(j)
    assert(jdoc.is_valid(), "valid JSON export")
    assert(jdoc.len() == 3, "3 json objects")
    assert(jdoc.get_path("0.name") == "Alice" && jdoc.get_path_i64("2.id") == 3, "json content")

    // Vectorized bulk column fetch
    var q_ids = db.prepare(sql"SELECT id FROM users")
    let ids = q_ids.fetch_all_i64(0)
    assert(ids.len() == 3 && ids[0] == 1 && ids[2] == 3, "fetch_all_i64")
}

test "std.sqlite: JOINs, GROUP BY/HAVING, UPSERT, RETURNING, UNION, ALTER TABLE, transactions & savepoints" {
    var db = Sqlite.open_memory()
    assert(db.exec(sql"
        CREATE TABLE depts (id INTEGER PRIMARY KEY, title TEXT NOT NULL);
        CREATE TABLE emps (id INTEGER PRIMARY KEY, dept_id INTEGER, name TEXT, salary INTEGER);
        INSERT INTO depts (id, title) VALUES (1, 'Eng'), (2, 'Design'), (3, 'Ops');
        INSERT INTO emps (id, dept_id, name, salary) VALUES
            (1, 1, 'Ada', 200),
            (2, 1, 'Grace', 250),
            (3, 2, 'Alan', 180);
    "), "seed join tables")

    // Hash INNER JOIN + ORDER BY
    let jr = db.query(sql"
        SELECT e.name, d.title, e.salary
        FROM emps e
        INNER JOIN depts d ON e.dept_id = d.id
        ORDER BY e.salary DESC
    ")
    assert(jr.len() == 3, "inner join 3 rows")
    assert(jr.str(0, 0) == "Grace" && jr.str(0, 1) == "Eng" && jr.i64(0, 2) == 250, "join row 0")

    // LEFT JOIN preserving unmatched department ('Ops' -> NULL emp)
    let lj = db.query(sql"
        SELECT d.title, e.name
        FROM depts d
        LEFT JOIN emps e ON d.id = e.dept_id
        ORDER BY d.id ASC, e.id ASC
    ")
    assert(lj.len() == 4, "left join 4 rows")
    assert(lj.str(3, 0) == "Ops" && lj.is_null(3, 1), "left join NULL unmatched")

    // GROUP BY + HAVING + aggregate expressions
    let gr = db.query(sql"
        SELECT dept_id, COUNT(*) AS cnt, SUM(salary) AS tot
        FROM emps
        GROUP BY dept_id
        HAVING SUM(salary) > 200
    ")
    assert(gr.len() == 1, "group by having 1 row")
    assert(gr.get_i64(0, "dept_id") == 1 && gr.get_i64(0, "cnt") == 2 && gr.get_i64(0, "tot") == 450, "group agg values")

    // UPSERT (ON CONFLICT DO UPDATE SET ... excluded.*) + RETURNING
    let ur = db.query(sql"
        INSERT INTO emps (id, dept_id, name, salary) VALUES (2, 1, 'Grace', 300)
        ON CONFLICT (id) DO UPDATE SET salary = excluded.salary
        RETURNING id, salary
    ")
    assert(ur.len() == 1 && ur.i64(0, 0) == 2 && ur.i64(0, 1) == 300, "upsert returning")

    // UNION & UNION ALL
    let u1 = db.query(sql"SELECT id FROM depts WHERE id <= 2 UNION SELECT id FROM depts WHERE id >= 2")
    assert(u1.len() == 3, "UNION deduplicates")
    let u2 = db.query(sql"SELECT id FROM depts WHERE id <= 2 UNION ALL SELECT id FROM depts WHERE id >= 2")
    assert(u2.len() == 4, "UNION ALL keeps duplicates")

    // ALTER TABLE ADD COLUMN with DEFAULT + INSERT INTO ... SELECT + CREATE TABLE AS SELECT
    assert(db.exec(sql"ALTER TABLE depts ADD COLUMN active INTEGER DEFAULT 1"), "alter add column")
    assert(db.query_i64(sql"SELECT SUM(active) FROM depts") == 3, "default populated on existing rows")
    assert(db.exec(sql"CREATE TABLE top_emps AS SELECT id, name, salary FROM emps WHERE salary >= 200"), "CTAS")
    assert(db.row_count("top_emps") == 2, "CTAS rows")
    assert(db.exec(sql"INSERT INTO top_emps SELECT id, name, salary FROM emps WHERE salary < 200"), "INSERT SELECT")
    assert(db.row_count("top_emps") == 3, "INSERT SELECT rows")

    // Scalar functions, CASE, CAST, LIKE, GLOB, IN (SELECT ...)
    assert(db.query_str(sql"SELECT UPPER(SUBSTR('grace-db', 1, 5))") == "GRACE", "UPPER+SUBSTR")
    assert(db.query_i64(sql"SELECT COUNT(*) FROM emps WHERE name LIKE 'g%'") == 1, "LIKE case-insensitive")
    assert(db.query_i64(sql"SELECT COUNT(*) FROM emps WHERE dept_id IN (SELECT id FROM depts WHERE title = 'Eng')") == 2, "IN subquery")
    assert(db.query_str(sql"SELECT CASE WHEN 10 > 5 THEN 'big' ELSE 'small' END") == "big", "CASE WHEN")
    assert(db.query_i64(sql"SELECT CAST('123' AS INTEGER) + 7") == 130, "CAST")

    // EXPLAIN QUERY PLAN
    let eqp = db.query(sql"EXPLAIN QUERY PLAN SELECT name FROM emps WHERE id = 1")
    assert(eqp.len() == 1 && str.contains(eqp.str(0, 1), "PRIMARY KEY"), "EXPLAIN reports O(1) PK")

    // Savepoints & Closure Transactions (rollback + commit!)
    let rolled_back = db.transaction(|| {
        let _ = db.exec(sql"DELETE FROM emps WHERE id = 1")
        assert(db.row_count("emps") == 2, "deleted inside tx")
        false // trigger automatic rollback!
    })
    assert(!rolled_back, "tx returned false")
    assert(db.row_count("emps") == 3, "rollback restored deleted row!")

    assert(db.begin(), "begin for savepoints")
    assert(db.exec(sql"UPDATE emps SET salary = 999 WHERE id = 1"), "upd before sp")
    assert(db.savepoint("sp1"), "savepoint sp1")
    assert(db.exec(sql"UPDATE emps SET salary = 1 WHERE id = 1"), "upd after sp")
    assert(db.query_i64(sql"SELECT salary FROM emps WHERE id = 1") == 1, "sees inner upd")
    assert(db.rollback_to("sp1"), "rollback to sp1")
    assert(db.query_i64(sql"SELECT salary FROM emps WHERE id = 1") == 999, "restored to sp1")
    assert(db.release("sp1"), "release sp1")
    assert(db.commit(), "commit outer tx")
    assert(db.query_i64(sql"SELECT salary FROM emps WHERE id = 1") == 999, "committed outer upd")
}

test "std.sqlite: indexed Top-K resolves ties at the cutoff by INTEGER PRIMARY KEY" {
    var db = Sqlite.open_memory()
    assert(db.exec(sql"
        CREATE TABLE scores (id INTEGER PRIMARY KEY, dept INTEGER, score REAL);
        CREATE INDEX scores_dept ON scores(dept);
        INSERT INTO scores VALUES (1001, 2, 999);
    "), "indexed scores")
    var ins = db.prepare(sql"INSERT INTO scores VALUES (?, 1, ?)")
    // Deliberately insert out of rowid order. 130 rows tie for the top score.
    var i: i64 = 0
    while i < 260 {
        let id = (i * 73) % 260 + 1
        assert(ins.reset().arg_i64(id).arg_f64(if id % 2 == 0 { 9.5 } else { 2.5 }).exec() == 1, "score inserted")
        i += 1
    }
    let plan = db.query(sql"EXPLAIN QUERY PLAN SELECT id FROM scores WHERE dept = 1 ORDER BY score DESC, id ASC LIMIT 20")
    assert(str.contains(plan.str(0, 1), "USING INDEX"), "explicit tiebreaker uses the index")
    var top = db.prepare(sql"SELECT id, score FROM scores WHERE dept = ? ORDER BY score DESC, id ASC LIMIT ?")
    let small = top.reset().arg_i64(1).arg_i64(20).all()
    let large = top.reset().arg_i64(1).arg_i64(129).all()
    assert(small.len() == 20 && large.len() == 129, "bounded and full sort lengths")
    i = 0
    while i < large.len() {
        let expected = 2 * (i + 1)
        assert(large.i64(i, 0) == expected && large.f64(i, 1) == 9.5, "full sort tie order")
        if i < small.len() { assert(small.i64(i, 0) == expected, "bounded tie order") }
        i += 1
    }
    assert(top.reset().arg_i64(1).arg_i64(0).all().len() == 0, "limit zero")
    assert(top.reset().arg_i64(2).arg_i64(20).all().i64(0, 0) == 1001, "rebound department")
    let rev = db.query(sql"SELECT id FROM scores WHERE dept = 1 ORDER BY score ASC, id DESC LIMIT 2")
    assert(rev.i64(0, 0) == 259 && rev.i64(1, 0) == 257, "opposite key directions")
    assert(db.query_i64(sql"SELECT id FROM scores WHERE dept = 1 ORDER BY score DESC LIMIT 1") == 2, "single-key ties follow rowid order")
    let aliased = db.query(sql"SELECT id AS k FROM scores WHERE dept = 1 ORDER BY score DESC, k LIMIT 1 + 1")
    assert(aliased.len() == 2 && aliased.i64(1, 0) == 4, "expression limit uses general executor")
}

test "std.sqlite: ordered JSON preserves binary64 values and respects changes to rowid order" {
    var db = Sqlite.open_memory()
    assert(db.exec(sql"CREATE TABLE items (id INTEGER PRIMARY KEY, score REAL, name TEXT)"), "items schema")
    var ins = db.prepare(sql"INSERT INTO items VALUES (?, ?, ?)")
    assert(ins.reset().arg_i64(1).arg_f64(3.0 * 0.1).arg_str("a\"b").exec() == 1, "inexact decimal")
    assert(ins.reset().arg_i64(2).arg_f64(-0.125).arg_str("x\ny").exec() == 1, "negative")
    assert(ins.reset().arg_i64(3).arg_f64(math.f64_from_bits(0x7ff0000000000000)).arg_null().exec() == 1, "infinity")
    var q = db.prepare(sql"SELECT id, score, name FROM items WHERE id <= ? ORDER BY id")
    let direct = q.reset().arg_i64(3).to_json()
    assert(direct == "[{\"id\":1,\"score\":0.30000000000000004,\"name\":\"a\\\"b\"},{\"id\":2,\"score\":-0.125,\"name\":\"x\\ny\"},{\"id\":3,\"score\":null,\"name\":null}]", direct)
    assert(q.reset().arg_i64(3).all().to_json() == direct, "materialized JSON agrees with direct export")
    assert(ins.reset().arg_i64(0).arg_f64(1.0).arg_str("first").exec() == 1, "out-of-order insert")
    let reordered = q.reset().arg_i64(1).to_json()
    assert(str.starts_with(reordered, "[{\"id\":0,") && JsonDoc.parse(reordered).len() == 2, "ordered scan plan invalidated")

    // Exercise both sides of the single-word conversion and IEEE extremes.
    var values = Vec.new()
    values.push(1); values.push(0x0010000000000000); values.push(0x3f7fffffffffffff)
    values.push(0x3f80000000000000); values.push(0x3ff0000000000001)
    values.push(0x4340000000000001); values.push(0x7fefffffffffffff)
    var i: i64 = 0
    while i < values.len() {
        var sb = StringBuilder.new()
        json.write_f64(mut sb, math.f64_from_bits(values[i]))
        let number = sb.finish()
        assert(math.f64_to_bits(str.parse_f64_or(number, 0.0)) == values[i], number)
        i += 1
    }
}

test "std.sqlite: binary file format and bidirectional interop when sqlite3 is installed" {
    let prefix = fs.path_join(sys.temp_dir(), "grace-sqlite-" + enc.hex_encode_bytes(crypto.random_bytes(16)))
    let p_grace = prefix + "-write.db"
    let p_cli = prefix + "-cli.db"

    // 1. Write a multi-page database (> 250 rows + negative/64-bit ints + floats + text + blob + NULL + secondary index) in pure Grace!
    var db = Sqlite.open_fast(p_grace)
    assert(db.exec(sql"
        CREATE TABLE items (id INTEGER PRIMARY KEY, code TEXT, qty INTEGER, price REAL, note TEXT, raw BLOB);
        CREATE INDEX idx_items_code ON items(code);
    "), "create interop table")
    var ins = db.prepare(sql"INSERT INTO items (id, code, qty, price, note, raw) VALUES (?, ?, ?, ?, ?, ?)")
    assert(db.begin(), "begin bulk")
    var i: i64 = 1
    while i <= 250 {
        let code = str.concat("ITEM-", str.from_i64(i))
        let qty = if (i % 2) == 0 { i * 1000000 } else { 0 - i }
        let price = (i as f64) * 1.25
        let note = str.concat("Description payload for row #", str.from_i64(i))
        if i == 5 {
            assert(ins.reset().arg_i64(i).arg_str(code).arg_i64(qty).arg_f64(price).arg_null().arg_null().exec() == 1, "ins null row")
        } else {
            assert(ins.reset().arg_i64(i).arg_str(code).arg_i64(qty).arg_f64(price).arg_str(note).arg_bytes(Bytes.from_str("OK")).exec() == 1, "ins row")
        }
        i += 1
    }
    assert(db.commit(), "commit bulk")
    assert(db.save(), "save SQLite 3 .db file")

    // Reload from disk in pure Grace read-only mode
    let db2 = Sqlite.open_readonly(p_grace)
    assert(db2.is_valid(), "reopen readonly")
    assert(db2.row_count("items") == 250, "reloaded 250 rows")
    var db2m = db2
    assert(db2m.query_str(sql"SELECT code FROM items WHERE id = 200") == "ITEM-200", "reloaded row 200")
    assert(db2m.query_i64(sql"SELECT qty FROM items WHERE id = 3") == -3, "reloaded negative int")
    assert(db2m.query_i64(sql"SELECT qty FROM items WHERE id = 200") == 200000000, "reloaded large int")

    // Verify with REAL `/usr/bin/sqlite3` CLI if installed!
    let sq_cli = sys.find_in_path("sqlite3")
    if str.len(sq_cli) > 0 {
        var av1 = StrVec.with_capacity(3)
        av1.push(sq_cli); av1.push(p_grace); av1.push("PRAGMA integrity_check;")
        assert(sys.exec_capture(av1) == 0, "sqlite3 CLI opened Grace .db")
        assert(str.trim(sys.last_stdout()) == "ok", "sqlite3 PRAGMA integrity_check == ok!")

        var av2 = StrVec.with_capacity(3)
        av2.push(sq_cli); av2.push(p_grace); av2.push("SELECT COUNT(*), SUM(qty), MIN(qty) FROM items;")
        assert(sys.exec_capture(av2) == 0, "sqlite3 CLI queried Grace .db")
        let out2 = str.trim(sys.last_stdout())
        assert(str.starts_with(out2, "250|"), "sqlite3 CLI saw all 250 rows")

        // 2. Now create a multi-page `.db` file with REAL `/usr/bin/sqlite3` CLI and read it in pure Grace!
        var seed = StringBuilder.with_capacity(8192)
        seed.push_str("CREATE TABLE logs (id INTEGER PRIMARY KEY, tag TEXT, val INTEGER, ratio REAL, data BLOB);\n")
        seed.push_str("CREATE INDEX idx_logs_tag ON logs(tag);\nBEGIN;\n")
        var k: i64 = 1
        while k <= 300 {
            seed.push_str("INSERT INTO logs VALUES (")
            seed.push_i64(k); seed.push_str(", 'tag_")
            seed.push_i64(k % 10); seed.push_str("', ")
            seed.push_i64(k * 7 - 500); seed.push_str(", ")
            seed.push_f64((k as f64) * 0.5); seed.push_str(", X'CAFEBABE');\n")
            k += 1
        }
        seed.push_str("COMMIT;\n")
        var av3 = StrVec.with_capacity(2)
        av3.push(sq_cli); av3.push(p_cli)
        assert(sys.exec_capture_stdin(av3, seed.finish()) == 0, "sqlite3 CLI built test db")

        var from_cli = Sqlite.open_readonly(p_cli)
        assert(from_cli.is_valid(), "Grace opened real sqlite3 .db")
        assert(from_cli.row_count("logs") == 300, "Grace read all 300 rows from real multi-page sqlite3 B-tree!")
        assert(from_cli.query_i64(sql"SELECT val FROM logs WHERE id = 1") == -493, "negative int from sqlite3")
        assert(from_cli.query_i64(sql"SELECT val FROM logs WHERE id = 300") == 1600, "positive int from sqlite3")
        assert(from_cli.query_i64(sql"SELECT COUNT(*) FROM logs WHERE tag = 'tag_7'") == 30, "index query on sqlite3 db")
        let r1 = from_cli.query(sql"SELECT ratio, data FROM logs WHERE id = 10")
        assert(r1.f64(0, 0) > 4.9 && r1.f64(0, 0) < 5.1, "float from sqlite3")
        assert(enc.hex_encode_bytes(r1.bytes(0, 1)) == "cafebabe", "blob from sqlite3")
        println("  verified sqlite3 interoperability")
    } else {
        println("  skipped sqlite3 interoperability (sqlite3 not installed)")
    }

    let _ = fs.remove(p_grace)
    let _ = fs.remove(p_cli)
}

// ===========================================================================
// 3. Pure-Grace `std.postgres` Config & Wire Protocol v3.0 Tests
// ===========================================================================

test "std.postgres: URI, libpq conninfo & Unix socket config parsing" {
    let c1 = PgConfig.parse("postgres://alice:p%40ss%3A1@db.example.com:5433/prod?sslmode=verify-full&connect_timeout=7&application_name=api&sslnegotiation=direct")
    assert(c1.user == "alice", "uri user")
    assert(c1.password == "p@ss:1", "uri percent-decoded password")
    assert(c1.host == "db.example.com", "uri host")
    assert(c1.port == 5433, "uri port")
    assert(c1.database == "prod", "uri db")
    assert(c1.sslmode == postgres.SSL_VERIFY_FULL, "uri sslmode")
    assert(c1.ssl_direct, "uri sslnegotiation=direct")
    assert(c1.timeout_ms == 7000, "uri timeout")
    assert(c1.app_name == "api", "uri app_name")

    let c2 = PgConfig.parse("host=127.0.0.1 port=5544 user=bob password='secret' dbname=testdb sslmode=disable")
    assert(c2.host == "127.0.0.1" && c2.port == 5544 && c2.user == "bob" && c2.password == "secret" && c2.database == "testdb", "kv conninfo")
    assert(c2.sslmode == postgres.SSL_DISABLE, "kv sslmode disable")

    let c3 = PgConfig.parse("postgres:///mydb?host=/var/run/postgresql&port=5432")
    assert(c3.host == "/var/run/postgresql" && c3.database == "mydb", "unix socket uri")
}

// Self-contained pure-Grace PostgreSQL v3.0 loopback wire-protocol harness
// Queue responses before reading them so the test needs no PostgreSQL daemon.
fn mock_pg_send_msg(s: TcpStream, mtype: i64, body: Bytes) {
    var frame = Bytes.with_capacity(5 + body.len())
    frame.push(mtype)
    frame.push_u32_be(4 + body.len())
    if body.len() > 0 { frame.push_bytes(body) }
    let _ = s.write_all(frame)
}

test "std.postgres: loopback binary codecs, direct JSON, PgPipeline and NOTIFY" {
    // Test connection error cleanly on closed port
    let bad = PgConn.connect_timeout("postgres://postgres@127.0.0.1:1/db?sslmode=disable", 200)
    assert(!bad.is_valid() && str.len(bad.last_error()) > 0, "unreachable port fails cleanly")

    // Verify wire-level binary decoding & framing against a real loopback socket pair!
    var ln = TcpListener.bind("127.0.0.1", 0)
    assert(ln.is_valid(), "mock pg listen")
    let port = ln.port

    // Pre-populate server responses on loopback kernel buffer for single-thread deterministic protocol test!
    // Step 1: test PgConn handshake (AuthenticationOk + ParameterStatus + BackendKeyData + ReadyForQuery)
    var cli_sock = TcpStream.connect("127.0.0.1", port)
    var srv_sock = ln.accept()
    assert(cli_sock.is_valid() && srv_sock.is_valid(), "loopback pair")

    // Queue server Startup responses: AuthOk + ParameterStatus + BackendKeyData + ReadyForQuery
    var b_auth = Bytes.zeroed(4)
    mock_pg_send_msg(srv_sock, 82, b_auth) // 'R' AuthOk (0)

    var b_ps = Bytes.new()
    b_ps.push_str("server_version"); b_ps.push(0); b_ps.push_str("17.2"); b_ps.push(0)
    mock_pg_send_msg(srv_sock, 83, b_ps) // 'S' ParameterStatus

    var b_bk = Bytes.with_capacity(8)
    b_bk.push_u32_be(4242); b_bk.push_u32_be(998877)
    mock_pg_send_msg(srv_sock, 75, b_bk) // 'K' BackendKeyData

    var b_rfq = Bytes.with_capacity(1); b_rfq.push(73) // 'I'
    mock_pg_send_msg(srv_sock, 90, b_rfq) // 'Z' ReadyForQuery

    // Queue ParseComplete + ParameterDescription(1x INT8) + RowDescription(id INT8, name TEXT, score FLOAT8, ok BOOL, raw BYTEA, uid UUID, doc JSONB) + ReadyForQuery
    mock_pg_send_msg(srv_sock, 49, Bytes.new()) // '1' ParseComplete
    var b_pd = Bytes.with_capacity(6); b_pd.push_u16_be(1); b_pd.push_u32_be(postgres.OID_INT8)
    mock_pg_send_msg(srv_sock, 116, b_pd) // 't' ParameterDescription

    var b_rd = Bytes.with_capacity(160)
    b_rd.push_u16_be(7)
    // Helper inline for 7 column descriptions
    b_rd.push_str("id"); b_rd.push(0); b_rd.push_u32_be(0); b_rd.push_u16_be(0); b_rd.push_u32_be(postgres.OID_INT8); b_rd.push_u16_be(8); b_rd.push_u32_be(-1); b_rd.push_u16_be(1)
    b_rd.push_str("name"); b_rd.push(0); b_rd.push_u32_be(0); b_rd.push_u16_be(0); b_rd.push_u32_be(postgres.OID_TEXT); b_rd.push_u16_be(-1); b_rd.push_u32_be(-1); b_rd.push_u16_be(1)
    b_rd.push_str("score"); b_rd.push(0); b_rd.push_u32_be(0); b_rd.push_u16_be(0); b_rd.push_u32_be(postgres.OID_FLOAT8); b_rd.push_u16_be(8); b_rd.push_u32_be(-1); b_rd.push_u16_be(1)
    b_rd.push_str("ok"); b_rd.push(0); b_rd.push_u32_be(0); b_rd.push_u16_be(0); b_rd.push_u32_be(postgres.OID_BOOL); b_rd.push_u16_be(1); b_rd.push_u32_be(-1); b_rd.push_u16_be(1)
    b_rd.push_str("raw"); b_rd.push(0); b_rd.push_u32_be(0); b_rd.push_u16_be(0); b_rd.push_u32_be(postgres.OID_BYTEA); b_rd.push_u16_be(-1); b_rd.push_u32_be(-1); b_rd.push_u16_be(1)
    b_rd.push_str("uid"); b_rd.push(0); b_rd.push_u32_be(0); b_rd.push_u16_be(0); b_rd.push_u32_be(postgres.OID_UUID); b_rd.push_u16_be(16); b_rd.push_u32_be(-1); b_rd.push_u16_be(1)
    b_rd.push_str("doc"); b_rd.push(0); b_rd.push_u32_be(0); b_rd.push_u16_be(0); b_rd.push_u32_be(postgres.OID_JSONB); b_rd.push_u16_be(-1); b_rd.push_u32_be(-1); b_rd.push_u16_be(1)
    mock_pg_send_msg(srv_sock, 84, b_rd) // 'T' RowDescription
    mock_pg_send_msg(srv_sock, 90, b_rfq) // 'Z' ReadyForQuery

    // Queue BindComplete + NotificationResponse ('A') + Binary DataRow ('D') + CommandComplete ('C') + ReadyForQuery ('Z')
    mock_pg_send_msg(srv_sock, 50, Bytes.new()) // '2' BindComplete
    var b_not = Bytes.with_capacity(32)
    b_not.push_u32_be(777); b_not.push_str("events"); b_not.push(0); b_not.push_str("hello_pg"); b_not.push(0)
    mock_pg_send_msg(srv_sock, 65, b_not) // 'A' NotificationResponse

    var b_dr = Bytes.with_capacity(128)
    b_dr.push_u16_be(7)
    b_dr.push_u32_be(8); b_dr.push_u64_be(42)                       // id = 42 (INT8 BE)
    b_dr.push_u32_be(5); b_dr.push_str("Grace")                     // name = "Grace"
    b_dr.push_u32_be(8); b_dr.push_u64_be(0x3fd3333333333334)       // score = 3 * 0.1 (FLOAT8 BE)
    b_dr.push_u32_be(1); b_dr.push(1)                               // ok = true (BOOL)
    b_dr.push_u32_be(2); b_dr.push(0xCA); b_dr.push(0xFE)           // raw = \xcafe (BYTEA)
    b_dr.push_u32_be(16); b_dr.push_bytes(enc.hex_decode("550e8400e29b41d4a716446655440000")) // UUID
    b_dr.push_u32_be(8); b_dr.push(1); b_dr.push_str("{\"a\":1}")   // JSONB v1 + {"a":1}
    mock_pg_send_msg(srv_sock, 68, b_dr) // 'D' DataRow
    var b_cc = Bytes.new(); b_cc.push_str("SELECT 1"); b_cc.push(0)
    mock_pg_send_msg(srv_sock, 67, b_cc) // 'C' CommandComplete
    mock_pg_send_msg(srv_sock, 90, b_rfq) // 'Z' ReadyForQuery

    // Replay the row for the independent streaming JSON decoder.
    mock_pg_send_msg(srv_sock, 50, Bytes.new())
    mock_pg_send_msg(srv_sock, 68, b_dr)
    mock_pg_send_msg(srv_sock, 67, b_cc)
    mock_pg_send_msg(srv_sock, 90, b_rfq)

    // Queue Pipelined 3x scalar INT8 responses!
    var pi: i64 = 1
    while pi <= 3 {
        mock_pg_send_msg(srv_sock, 50, Bytes.new())
        var pdr = Bytes.with_capacity(16)
        pdr.push_u16_be(1); pdr.push_u32_be(8); pdr.push_u64_be(pi * 100)
        mock_pg_send_msg(srv_sock, 68, pdr)
        mock_pg_send_msg(srv_sock, 67, b_cc)
        pi += 1
    }
    mock_pg_send_msg(srv_sock, 90, b_rfq)

    // Wire `cli_sock` directly into a `PgConn` to exercise the full parser/decoder!
    var pg = PgConn.connect("host=/dev/null sslmode=disable")
    pg.valid = true
    pg.closed = false
    pg.sock = cli_sock
    pg.cfg = PgConfig.parse("postgres://postgres@127.0.0.1:5432/test?sslmode=disable")
    pg.last_ok = true
    pg.last_err = ""
    let _ = pg.exec("") // drains AuthOk+ParamStatus+BackendKeyData+ReadyForQuery!
    assert(pg.server_param("server_version") == "17.2", "ParameterStatus parsed")

    // Prepare statement (consumes ParseComplete + ParamDesc + RowDesc + ReadyForQuery)
    var st = pg.prepare(sql"SELECT id, name, score, ok, raw, uid, doc FROM users WHERE id = $1")
    assert(st.is_valid() && st.param_count() == 1 && st.col_count() == 7, "prepared binary stmt")

    // Execute statement (consumes BindComplete + NotificationResponse + Binary DataRow + CommandComplete + ReadyForQuery)
    let rows = st.reset().arg_i64(42).query()
    assert(rows.len() == 1 && rows.col_count() == 7, "1 binary row decoded")
    assert(rows.col_index("ID") == 0 && rows.col_index("Doc") == 6, "prepared column indices")
    assert(rows.col_index("missing") == -1 && rows.get_is_null(0, "missing"), "unknown column")
    assert(rows.i64(0, 0) == 42, "binary INT8")
    assert(rows.get_str(0, "name") == "Grace" && rows.str_eq(0, 1, "Grace"), "binary TEXT")
    assert(rows.get_f64(0, "score") == 3.0 * 0.1, "binary FLOAT8")
    assert(rows.get_bool(0, "ok"), "binary BOOL")
    assert(enc.hex_encode_bytes(rows.get_bytes(0, "raw")) == "cafe", "binary BYTEA")
    assert(rows.get_str(0, "uid") == "550e8400-e29b-41d4-a716-446655440000", "binary UUID")
    assert(rows.get_str(0, "doc") == "{\"a\":1}", "binary JSONB v1 stripped")

    // Verify JSON serialization embeds JSONB cleanly without double-quoting!
    let pj = rows.to_json()
    assert(str.contains(pj, "\"score\":0.30000000000000004"), "FLOAT8 JSON precision")
    assert(st.reset().arg_i64(42).to_json() == pj, "wire and materialized JSON agree")
    let pjdoc = JsonDoc.parse(pj)
    assert(pjdoc.is_valid() && pjdoc.get_path_i64("0.doc.a") == 1 && pjdoc.get_path("0.name") == "Grace", "PgRows to_json")

    // Verify async NotificationResponse ('A') captured during query!
    assert(pg.has_pending_notify(), "async NOTIFY queued")
    let note = pg.pop_notify()
    assert(note.is_valid() && note.pid() == 777 && note.channel() == "events" && note.payload() == "hello_pg", "PgNotify decoded")

    // Verify PgPipeline wire-level batching (3 queries in 1 syscall!)
    var pipe = pg.pipeline()
    let _ = pipe.push_stmt(st.reset().arg_i64(1))
    let _ = pipe.push_stmt(st.reset().arg_i64(2))
    let _ = pipe.push_stmt(st.reset().arg_i64(3))
    let vals = pipe.query_all_i64()
    assert(vals.len() == 3 && vals[0] == 100 && vals[1] == 200 && vals[2] == 300, "PgPipeline 3x binary INT8")

    // A malformed row must not publish a row count without matching cells.
    var truncated = Bytes.new()
    truncated.push_u16_be(7); truncated.push_u32_be(8); truncated.push(42)
    mock_pg_send_msg(srv_sock, 68, truncated)
    let broken = st.reset().arg_i64(1).query()
    assert broken.len() == 0 && !pg.is_valid() && pg.last_error() == "pg_malformed_data_row"
    pg.close()
    srv_sock.close()
    ln.close()
}

// Compare the prepared scan (16 columns) and name map (17 columns) with the
// simple query protocol. A later exact match must not shadow the first alias.
fn check_pg_column_names(rows: PgRows, count: i64) {
    assert(rows.len() == 1 && rows.col_count() == count, "column lookup result shape")
    assert(rows.col_name(0) == "Item" && rows.col_name(1) == "item", "original alias case")
    assert(rows.col_index("item") == 0 && rows.get_i64(0, "ITEM") == 1, "first matching alias wins")
    assert(rows.col_index("") == -1 && rows.col_index("item2") == -1, "unknown aliases")
    var i: i64 = 2
    while i < count {
        let name = str.concat("C", str.from_i64(i))
        assert(rows.col_index(name) == i && rows.get_i64(0, name) == i, name)
        i += 1
    }
}

// The runner in bench/db supplies a fresh local server. Use only a session-local
// table so even an explicitly configured test URL needs no preexisting schema.
test "std.postgres: live server when GRACE_DB_TEST_URL is configured" {
    let uri = sys.env("GRACE_DB_TEST_URL")
    if str.len(uri) == 0 {
        println("  skipped live PostgreSQL (run python3 bench/db/run.py --tests-only)")
    } else {
        var pg = PgConn.connect(uri)
        assert(pg.is_valid(), pg.last_error())
        assert(pg.ping(), "live PostgreSQL ping")
        assert(pg.exec(sql"CREATE TEMP TABLE grace_scores (id INT PRIMARY KEY, score FLOAT8, active BOOL, name TEXT)"), pg.last_error())
        assert(pg.copy_begin("COPY pg_temp.grace_scores FROM STDIN"), pg.last_error())
        assert(pg.copy_write_str("1\t0.30000000000000004\tt\tAlice\n2\t9.5\tf\tBob\n3\tNaN\tt\tCarol\n"), pg.last_error())
        assert(pg.copy_end() == 3, "three rows copied")
        var q = pg.prepare(sql"SELECT id, score, active, name FROM pg_temp.grace_scores WHERE id <= $1 ORDER BY id")
        assert(q.is_valid(), pg.last_error())
        let rows = q.reset().arg_i64(3).all()
        assert(rows.len() == 3 && rows.f64(0, 1) == 3.0 * 0.1 && rows.bool(0, 2), "binary values")
        let js = q.reset().arg_i64(3).to_json()
        assert(js == "[{\"id\":1,\"score\":0.30000000000000004,\"active\":true,\"name\":\"Alice\"},{\"id\":2,\"score\":9.5,\"active\":false,\"name\":\"Bob\"},{\"id\":3,\"score\":null,\"active\":true,\"name\":\"Carol\"}]", js)
        assert(js == rows.to_json(), "direct and materialized PostgreSQL exports agree")
        assert(q.reset().arg_i64(0).to_json() == "[]", "rebound query is empty")
        let empty = q.reset().arg_i64(0).all()
        assert(empty.is_empty() && empty.col_index("NaMe") == 3, "empty results retain column names")
        let single = pg.query(sql"SELECT NULL::int AS \"Unit Price\"")
        assert(single.col_index("unit PRICE") == 0 && single.get_is_null(0, "Unit Price"), "single NULL column")

        var escaped = pg.prepare(sql"SELECT ('snow ' || chr(10) || '雪')::text AS \"line\nname\", 7::int AS \"tab\tname\"")
        assert(escaped.is_valid(), pg.last_error())
        let quoted = escaped.reset().to_json()
        assert(quoted == "[{\"line\\nname\":\"snow \\n雪\",\"tab\\tname\":7}]", quoted)
        assert(escaped.reset().all().to_json() == quoted, "column names use the same escaping as text values")

        var nullable = pg.prepare(sql"SELECT $1::int, $2::text, $3::bool")
        assert(nullable.is_valid(), pg.last_error())
        let prev = nullable.reset().arg_i64(42).arg_str("old").arg_bool(true).all()
        assert(prev.i64(0, 0) == 42 && prev.str(0, 1) == "old", "full bind")
        let sparse = nullable.reset().bind_bool(3, false).all()
        assert(sparse.is_null(0, 0) && sparse.is_null(0, 1) && !sparse.bool(0, 2), "reset clears unbound slots")
        let all_null = nullable.clear_bindings().all()
        assert(all_null.is_null(0, 2), "clear_bindings also rewinds arguments")

        var small = pg.prepare(sql"SELECT $1::smallint")
        let _ = small.reset().arg_i64(32768).all()
        assert(!small.ok(), "INT2 overflow must not wrap")
        assert(small.reset().arg_i64(-32768).query_i64() == -32768, "INT2 minimum")
        var large = pg.prepare(sql"SELECT $1::bytea")
        var payload = Bytes.zeroed(16777217)
        payload[16777216] = 73
        let value = large.reset().arg_bytes(payload).all().bytes(0, 0)
        assert(value.len() == payload.len() && value[16777216] == 73, "lengths above 24 bits survive bind and decode")

        let cols = sql"SELECT 1 AS \"Item\", 99 AS item, 2 AS c2, 3 AS c3, 4 AS c4, 5 AS c5,
            6 AS c6, 7 AS c7, 8 AS c8, 9 AS c9, 10 AS c10, 11 AS c11, 12 AS c12,
            13 AS c13, 14 AS c14, 15 AS c15"
        check_pg_column_names(pg.query(cols), 16)
        check_pg_column_names(pg.query(str.concat(cols, ", 16 AS c16")), 17)
        check_pg_column_names(pg.query_simple(cols), 16)

        var key = pg.prepare(sql"SELECT id FROM pg_temp.grace_scores WHERE id = $1")
        var pipe = pg.pipeline()
        let _ = pipe.push_stmt(key.reset().arg_i64(3))
        let _ = pipe.push_stmt(key.reset().arg_i64(1))
        let ids = pipe.query_all_i64()
        assert(ids.len() == 2 && ids[0] == 3 && ids[1] == 1, "pipeline response order")

        var batch = pg.pipeline()
        let _ = batch.push_stmt(key.reset().arg_i64(2))
        assert(batch.next() && batch.rows().col_index("ID") == 0 && batch.rows().get_i64(0, "id") == 2, "pipeline column lookup")

        assert(pg.begin(), "cursor transaction")
        var cursor = q.reset().arg_i64(3).open_cursor()
        assert(cursor.is_valid(), pg.last_error())
        assert(cursor.fetch(2) && cursor.rows().len() == 2, "first batch")
        assert(cursor.rows().col_index("NAME") == 3 && cursor.rows().get_str(0, "Name") == "Alice", "cursor column lookup")
        assert(cursor.fetch(2) && cursor.rows().i64(0, 0) == 3, "final batch")
        assert(!cursor.fetch(2), "cursor exhausted")
        cursor.close()
        assert(pg.commit(), "commit cursor transaction")

        assert(!pg.exec(sql"INSERT INTO pg_temp.grace_scores (id) VALUES (1)"), "duplicate rejected")
        assert(pg.sqlstate() == "23505" && pg.ping(), "SQLSTATE and recovery")
        pg.close()
        println("  verified live PostgreSQL")
    }
}
