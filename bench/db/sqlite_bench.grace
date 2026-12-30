use std.str
use std.json
use std.time
use std.sqlite.{Sqlite}

fn main() with fs.Read + fs.Write {
    let N: i64 = 100000
    var db = Sqlite.open_memory()
    assert(db.exec(sql"
        CREATE TABLE bench_users (
            id INTEGER PRIMARY KEY,
            dept INTEGER NOT NULL,
            name TEXT NOT NULL,
            score REAL NOT NULL,
            active INTEGER NOT NULL
        );
        CREATE INDEX idx_bench_dept ON bench_users(dept);
    "), "schema")

    // Pre-build 500 user names
    var names = StrVec.with_capacity(500)
    var ni: i64 = 0
    while ni < 500 {
        names.push(str.concat("user_name_", str.from_i64(ni)))
        ni += 1
    }

    // 1. Bulk INSERT 100k rows in transaction
    var ins = db.prepare(sql"INSERT INTO bench_users (id, dept, name, score, active) VALUES (?, ?, ?, ?, ?)")
    let t0 = time.now_ns()
    assert(db.begin(), "begin")
    var i: i64 = 1
    while i <= N {
        let dept = i % 500
        let sc = ((i % 1000) as f64) * 0.1
        let act = if (i % 3) != 0 { 1 } else { 0 }
        assert(ins.reset().arg_i64(i).arg_i64(dept).arg_str(names.get(dept)).arg_f64(sc).arg_i64(act).exec() == 1, "insert")
        i += 1
    }
    assert(db.commit(), "commit")
    let t_insert_ms = ((time.now_ns() - t0) as f64) / 1000000.0

    // 2. Point SELECT by PK (100,000 lookups)
    var pk_q = db.prepare(sql"SELECT id, dept, score, active FROM bench_users WHERE id = ?")
    let t1 = time.now_ns()
    var pk_sum: i64 = 0
    i = 0
    while i < 100000 {
        let key = ((i * 7919) % N) + 1
        if pk_q.reset().arg_i64(key).step() {
            pk_sum += pk_q.col_i64(0) + pk_q.col_i64(1) + pk_q.col_i64(3)
        }
        i += 1
    }
    let t_pk_ms = ((time.now_ns() - t1) as f64) / 1000000.0

    // 3. Secondary Index SELECT (2,000 lookups x 200 rows = 400,000 matched rows)
    var idx_q = db.prepare(sql"SELECT id, score FROM bench_users WHERE dept = ?")
    let t2 = time.now_ns()
    var idx_sum: i64 = 0
    i = 0
    while i < 2000 {
        let d = i % 500
        let _ = idx_q.reset().arg_i64(d)
        while idx_q.step() {
            idx_sum += idx_q.col_i64(0)
        }
        i += 1
    }
    let t_idx_ms = ((time.now_ns() - t2) as f64) / 1000000.0

    // 4. Columnar Aggregation (200 iterations of SUM(dept) WHERE active = 1 over 100k rows)
    var agg_q = db.prepare(sql"SELECT SUM(dept) FROM bench_users WHERE active = 1")
    let t3 = time.now_ns()
    var agg_sum: i64 = 0
    i = 0
    while i < 200 {
        if agg_q.reset().step() {
            agg_sum += agg_q.col_i64(0)
        }
        i += 1
    }
    let t_agg_ms = ((time.now_ns() - t3) as f64) / 1000000.0

    // 5. Filtered Scan + ORDER BY score DESC, id ASC LIMIT 20 (500 iterations)
    var ord_q = db.prepare(sql"SELECT id, name, score FROM bench_users WHERE dept = ? ORDER BY score DESC, id ASC LIMIT 20")
    var top_ids = Vec.with_capacity(10000)
    let t4 = time.now_ns()
    var ord_sum: i64 = 0
    i = 0
    while i < 500 {
        let rows = ord_q.reset().arg_i64(i % 500).all()
        var r: i64 = 0
        while r < rows.len() {
            let id = rows.i64(r, 0)
            ord_sum += id
            top_ids.push(id)
            r += 1
        }
        i += 1
    }
    let t_ord_ms = ((time.now_ns() - t4) as f64) / 1000000.0

    // 6. Direct JSON export of 10,000 rows (10 iterations)
    var json_q = db.prepare(sql"SELECT id, dept, name, score, active FROM bench_users WHERE id <= 10000 ORDER BY id")
    var last_json = ""
    let t5 = time.now_ns()
    var json_bytes: i64 = 0
    i = 0
    while i < 10 {
        last_json = json_q.reset().to_json()
        json_bytes += str.len(last_json)
        i += 1
    }
    let t_json_ms = ((time.now_ns() - t5) as f64) / 1000000.0

    // Sparse primary keys exercise the non-sequential index.
    assert db.exec("CREATE TABLE sparse(id INTEGER PRIMARY KEY, v INTEGER)")
    var put = db.prepare("INSERT INTO sparse VALUES(?,?)")
    var get = db.prepare("SELECT v FROM sparse WHERE id=?")
    let t6 = time.now_ns()
    assert db.begin()
    for j in 1..(N+1) {
        let key = if j % 2 == 0 { j * 7919 } else { -j * 7919 }
        assert put.reset().arg_i64(key).arg_i64(j).exec() == 1
    }
    assert db.commit()
    let t7 = time.now_ns()
    var signed_sum = 0
    for j in 0..N {
        let id = (j * 7919) % N + 1
        let key = if id % 2 == 0 { id * 7919 } else { -id * 7919 }
        signed_sum += get.reset().arg_i64(key).query_i64() * (j + 1)
    }
    let t8 = time.now_ns()
    assert db.exec("CREATE TABLE pairs(a INTEGER,b INTEGER,v INTEGER,PRIMARY KEY(a,b))")
    var add_pair = db.prepare("INSERT INTO pairs VALUES(?,?,?)")
    var pair = db.prepare("SELECT v FROM pairs WHERE a=? AND b=?")
    let t9 = time.now_ns()
    assert db.begin()
    for j in 0..N {
        assert add_pair.reset().arg_i64(j%100).arg_i64(j/100).arg_i64(j).exec() == 1
    }
    assert db.commit()
    let t10 = time.now_ns()
    var pair_sum = 0
    for j in 0..N {
        let id = (j*7919)%N
        pair_sum += pair.reset().arg_i64(id%100).arg_i64(id/100).query_i64() * (j+1)
    }
    let t11 = time.now_ns()
    var sb = StringBuilder.with_capacity(320)
    sb.push_str("GRACE_SQLITE insert_ms="); sb.push_str(str.from_f64(t_insert_ms, 2))
    sb.push_str(" pk_ms="); sb.push_str(str.from_f64(t_pk_ms, 2))
    sb.push_str(" idx_ms="); sb.push_str(str.from_f64(t_idx_ms, 2))
    sb.push_str(" agg_ms="); sb.push_str(str.from_f64(t_agg_ms, 2))
    sb.push_str(" ord_ms="); sb.push_str(str.from_f64(t_ord_ms, 2))
    sb.push_str(" json_ms="); sb.push_str(str.from_f64(t_json_ms, 2))
    sb.push_str(" sparse_insert_ms="); sb.push_str(str.from_f64(((t7-t6) as f64) / 1000000.0, 2))
    sb.push_str(" sparse_lookup_ms="); sb.push_str(str.from_f64(((t8-t7) as f64) / 1000000.0, 2))
    sb.push_str(" pair_insert_ms="); sb.push_str(str.from_f64(((t10-t9) as f64) / 1000000.0, 2))
    sb.push_str(" pair_lookup_ms="); sb.push_str(str.from_f64(((t11-t10) as f64) / 1000000.0, 2))
    sb.push_str(" | chk="); sb.push_i64(pk_sum); sb.push_byte(44); sb.push_i64(idx_sum)
    sb.push_byte(44); sb.push_i64(agg_sum); sb.push_byte(44); sb.push_i64(ord_sum)
    sb.push_byte(44); sb.push_i64(json_bytes); sb.push_byte(44); sb.push_i64(signed_sum); sb.push_byte(44); sb.push_i64(pair_sum)
    println(sb.finish())
    println(json.stringify_i64_vec(top_ids))
    println(last_json)
}
