use rusqlite::{params, Connection};
use serde::Serialize;
use std::time::Instant;

#[derive(Serialize)]
struct UserRow {
    id: i64,
    dept: i64,
    name: String,
    #[serde(serialize_with = "rust_db_bench::serialize_score")]
    score: f64,
    active: i64,
}

fn main() {
    let n: i64 = 100_000;
    let conn = Connection::open_in_memory().unwrap();
    conn.execute_batch(
        "CREATE TABLE bench_users (
            id INTEGER PRIMARY KEY,
            dept INTEGER NOT NULL,
            name TEXT NOT NULL,
            score REAL NOT NULL,
            active INTEGER NOT NULL
        );
        CREATE INDEX idx_bench_dept ON bench_users(dept);",
    )
    .unwrap();

    let names: Vec<String> = (0..500).map(|i| format!("user_name_{}", i)).collect();

    // 1. Bulk INSERT 100k rows
    let mut ins = conn
        .prepare("INSERT INTO bench_users (id, dept, name, score, active) VALUES (?, ?, ?, ?, ?)")
        .unwrap();
    let t0 = Instant::now();
    conn.execute_batch("BEGIN").unwrap();
    for i in 1..=n {
        let dept = i % 500;
        let sc = (i % 1000) as f64 * 0.1;
        let act: i64 = if i % 3 != 0 { 1 } else { 0 };
        ins.execute(params![i, dept, &names[dept as usize], sc, act])
            .unwrap();
    }
    conn.execute_batch("COMMIT").unwrap();
    let t_insert_ms = t0.elapsed().as_secs_f64() * 1000.0;

    // 2. Point SELECT by PK (100k lookups)
    let mut pk_q = conn
        .prepare("SELECT id, dept, score, active FROM bench_users WHERE id = ?")
        .unwrap();
    let t1 = Instant::now();
    let mut pk_sum: i64 = 0;
    for i in 0..100_000_i64 {
        let key = ((i * 7919) % n) + 1;
        let mut rows = pk_q.query(params![key]).unwrap();
        if let Some(row) = rows.next().unwrap() {
            let a: i64 = row.get(0).unwrap();
            let b: i64 = row.get(1).unwrap();
            let d: i64 = row.get(3).unwrap();
            pk_sum += a + b + d;
        }
    }
    let t_pk_ms = t1.elapsed().as_secs_f64() * 1000.0;

    // 3. Secondary Index SELECT (2,000 lookups x 200 rows = 400k rows)
    let mut idx_q = conn
        .prepare("SELECT id, score FROM bench_users WHERE dept = ?")
        .unwrap();
    let t2 = Instant::now();
    let mut idx_sum: i64 = 0;
    for i in 0..2000_i64 {
        let mut rows = idx_q.query(params![i % 500]).unwrap();
        while let Some(row) = rows.next().unwrap() {
            let id: i64 = row.get(0).unwrap();
            idx_sum += id;
        }
    }
    let t_idx_ms = t2.elapsed().as_secs_f64() * 1000.0;

    // 4. Aggregation (200 iters of SUM(dept) WHERE active = 1)
    let mut agg_q = conn
        .prepare("SELECT SUM(dept) FROM bench_users WHERE active = 1")
        .unwrap();
    let t3 = Instant::now();
    let mut agg_sum: i64 = 0;
    for _ in 0..200 {
        let v: i64 = agg_q.query_row([], |r| r.get(0)).unwrap();
        agg_sum += v;
    }
    let t_agg_ms = t3.elapsed().as_secs_f64() * 1000.0;

    // 5. Filtered Scan + ORDER BY score DESC, id ASC LIMIT 20 (500 iters)
    let mut ord_q = conn
        .prepare("SELECT id, name, score FROM bench_users WHERE dept = ? ORDER BY score DESC, id ASC LIMIT 20")
        .unwrap();
    let mut top_ids = Vec::with_capacity(10_000);
    let t4 = Instant::now();
    let mut ord_sum: i64 = 0;
    for i in 0..500_i64 {
        let mut rows = ord_q.query(params![i % 500]).unwrap();
        while let Some(row) = rows.next().unwrap() {
            let id: i64 = row.get(0).unwrap();
            ord_sum += id;
            top_ids.push(id);
        }
    }
    let t_ord_ms = t4.elapsed().as_secs_f64() * 1000.0;

    // 6. JSON export of 10k rows (10 iters)
    let mut json_q = conn
        .prepare(
            "SELECT id, dept, name, score, active FROM bench_users WHERE id <= 10000 ORDER BY id",
        )
        .unwrap();
    let mut last_json = String::new();
    let t5 = Instant::now();
    let mut json_bytes: usize = 0;
    for _ in 0..10 {
        let mut rows = json_q.query([]).unwrap();
        let mut out = Vec::with_capacity(10_000);
        while let Some(row) = rows.next().unwrap() {
            out.push(UserRow {
                id: row.get(0).unwrap(),
                dept: row.get(1).unwrap(),
                name: row.get(2).unwrap(),
                score: row.get(3).unwrap(),
                active: row.get(4).unwrap(),
            });
        }
        last_json = serde_json::to_string(&out).unwrap();
        json_bytes += last_json.len();
    }
    let t_json_ms = t5.elapsed().as_secs_f64() * 1000.0;

    conn.execute_batch("CREATE TABLE sparse(id INTEGER PRIMARY KEY, v INTEGER)")
        .unwrap();
    let mut put = conn.prepare("INSERT INTO sparse VALUES(?,?)").unwrap();
    let mut get = conn.prepare("SELECT v FROM sparse WHERE id=?").unwrap();
    let t6 = Instant::now();
    conn.execute_batch("BEGIN").unwrap();
    for j in 1..=n {
        let key = if j % 2 == 0 { j * 7919 } else { -j * 7919 };
        assert_eq!(put.execute([key, j]).unwrap(), 1);
    }
    conn.execute_batch("COMMIT").unwrap();
    let t7 = Instant::now();
    let mut signed_sum = 0i64;
    for j in 0..n {
        let id = (j * 7919) % n + 1;
        let key = if id % 2 == 0 { id * 7919 } else { -id * 7919 };
        signed_sum += get.query_row([key], |r| r.get::<_, i64>(0)).unwrap() * (j + 1);
    }
    let t8 = Instant::now();

    conn.execute_batch("CREATE TABLE pairs(a INTEGER,b INTEGER,v INTEGER,PRIMARY KEY(a,b))")
        .unwrap();
    let mut add_pair = conn.prepare("INSERT INTO pairs VALUES(?,?,?)").unwrap();
    let mut pair = conn
        .prepare("SELECT v FROM pairs WHERE a=? AND b=?")
        .unwrap();
    let t9 = Instant::now();
    conn.execute_batch("BEGIN").unwrap();
    for j in 0..n {
        assert_eq!(add_pair.execute([j % 100, j / 100, j]).unwrap(), 1);
    }
    conn.execute_batch("COMMIT").unwrap();
    let t10 = Instant::now();
    let mut pair_sum = 0i64;
    for j in 0..n {
        let id = (j * 7919) % n;
        pair_sum += pair
            .query_row([id % 100, id / 100], |r| r.get::<_, i64>(0))
            .unwrap()
            * (j + 1);
    }
    let t11 = Instant::now();

    println!(
        "RUST_SQLITE  insert_ms={:.2} pk_ms={:.2} idx_ms={:.2} agg_ms={:.2} ord_ms={:.2} json_ms={:.2} sparse_insert_ms={:.2} sparse_lookup_ms={:.2} pair_insert_ms={:.2} pair_lookup_ms={:.2} | chk={},{},{},{},{},{},{}",
        t_insert_ms, t_pk_ms, t_idx_ms, t_agg_ms, t_ord_ms, t_json_ms,
        (t7-t6).as_secs_f64()*1000.0, (t8-t7).as_secs_f64()*1000.0,
        (t10-t9).as_secs_f64()*1000.0, (t11-t10).as_secs_f64()*1000.0,
        pk_sum, idx_sum, agg_sum, ord_sum, json_bytes, signed_sum, pair_sum
    );
    println!("{}", serde_json::to_string(&top_ids).unwrap());
    println!("{}", last_json);
}
