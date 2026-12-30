use futures_util::future::try_join_all;
use serde::Serialize;
use std::time::Instant;
use tokio_postgres::types::ToSql;
use tokio_postgres::NoTls;

#[derive(Serialize)]
struct PgRowOut {
    id: i32,
    dept: i32,
    name: String,
    #[serde(serialize_with = "rust_db_bench::serialize_score")]
    score: f64,
    active: bool,
}

#[tokio::main(flavor = "current_thread")]
async fn main() {
    let uri = std::env::var("GRACE_DB_TEST_URL").expect("use bench/db/run.py");
    let (client, connection) = tokio_postgres::connect(&uri, NoTls).await.unwrap();
    tokio::spawn(async move {
        if let Err(e) = connection.await {
            eprintln!("pg conn err: {}", e);
        }
    });

    // 1. Serial Point SELECT by PK (10,000 queries)
    let pk_stmt = client
        .prepare("SELECT id, dept, score, active FROM pg_bench WHERE id = $1")
        .await
        .unwrap();
    let _ = client.query_one(&pk_stmt, &[&1i32]).await.unwrap();
    let t0 = Instant::now();
    let mut pk_sum: i64 = 0;
    for i in 0..10_000_i32 {
        let key = ((i * 7919) % 50_000) + 1;
        let row = client.query_one(&pk_stmt, &[&key]).await.unwrap();
        let id: i32 = row.get(0);
        let dept: i32 = row.get(1);
        let act: bool = row.get(3);
        pk_sum += id as i64 + dept as i64 + if act { 1 } else { 0 };
    }
    let t_serial_ms = t0.elapsed().as_secs_f64() * 1000.0;

    // 2. Pipelined Point SELECT (10,000 queries in batches of 100, 1 col)
    let pk1_stmt = client
        .prepare(
            "SELECT id + dept + (CASE WHEN active THEN 1 ELSE 0 END) FROM pg_bench WHERE id = $1",
        )
        .await
        .unwrap();
    let _ = client.query_one(&pk1_stmt, &[&1i32]).await.unwrap();
    let t1 = Instant::now();
    let mut pipe_sum: i64 = 0;
    for base in (0..10_000_i32).step_by(100) {
        let mut futs = Vec::with_capacity(100);
        for j in 0..100_i32 {
            let key = (((base + j) * 7919) % 50_000) + 1;
            let st = &pk1_stmt;
            let cl = &client;
            futs.push(async move { cl.query_one(st, &[&key]).await });
        }
        let rows = try_join_all(futs).await.unwrap();
        for row in rows {
            let v: i32 = row.get(0);
            pipe_sum += v as i64;
        }
    }
    let t_pipe_ms = t1.elapsed().as_secs_f64() * 1000.0;

    // 2b. Full 4-column Pipelined Point SELECT (10,000 queries in batches of 100)
    let t1b = Instant::now();
    let mut pipe4_sum: i64 = 0;
    for base in (0..10_000_i32).step_by(100) {
        let mut futs = Vec::with_capacity(100);
        for j in 0..100_i32 {
            let key = (((base + j) * 7919) % 50_000) + 1;
            let st = &pk_stmt;
            let cl = &client;
            futs.push(async move { cl.query_one(st, &[&key]).await });
        }
        let rows = try_join_all(futs).await.unwrap();
        for row in rows {
            let id: i32 = row.get(0);
            let dept: i32 = row.get(1);
            let act: bool = row.get(3);
            pipe4_sum += id as i64 + dept as i64 + if act { 1 } else { 0 };
        }
    }
    let t_pipe4_ms = t1b.elapsed().as_secs_f64() * 1000.0;

    // 3. Wide Multi-Row SELECT + Decode (50,000 rows x 5 iters = 250,000 rows)
    let wide_stmt = client
        .prepare("SELECT id, dept, name, score, active FROM pg_bench")
        .await
        .unwrap();
    let _ = client.query(&wide_stmt, &[]).await.unwrap();
    let t2 = Instant::now();
    let mut wide_sum: i64 = 0;
    for _ in 0..5 {
        let rows = client.query(&wide_stmt, &[]).await.unwrap();
        for row in rows {
            let id: i32 = row.get(0);
            let dept: i32 = row.get(1);
            let act: bool = row.get(4);
            wide_sum += id as i64 + dept as i64 + if act { 1 } else { 0 };
        }
    }
    let t_wide_ms = t2.elapsed().as_secs_f64() * 1000.0;

    // 4. Wide Multi-Row SELECT -> JSON (10,000 rows x 5 iters)
    let json_stmt = client
        .prepare("SELECT id, dept, name, score, active FROM pg_bench WHERE id <= 10000 ORDER BY id")
        .await
        .unwrap();
    let export = || async {
        let rows = client.query(&json_stmt, &[]).await.unwrap();
        let mut out = Vec::with_capacity(10_000);
        for row in rows {
            out.push(PgRowOut {
                id: row.get(0),
                dept: row.get(1),
                name: row.get(2),
                score: row.get(3),
                active: row.get(4),
            });
        }
        serde_json::to_string(&out).unwrap()
    };
    let mut last_json = export().await;
    let t3 = Instant::now();
    let mut json_bytes: usize = 0;
    for _ in 0..5 {
        last_json = export().await;
        json_bytes += last_json.len();
    }
    let t_json_ms = t3.elapsed().as_secs_f64() * 1000.0;

    // 5. The same 100 batches of 500 bound rows as the other clients.
    client
        .batch_execute("CREATE TEMP TABLE pg_bench_copy (LIKE pg_bench INCLUDING ALL)")
        .await
        .unwrap();
    let values = (0..500)
        .map(|row| {
            let params = (1..=5)
                .map(|j| format!("${}", row * 5 + j))
                .collect::<Vec<_>>();
            format!("({})", params.join(","))
        })
        .collect::<Vec<_>>();
    let insert = client
        .prepare(&format!(
            "INSERT INTO pg_temp.pg_bench_copy (id, dept, name, score, active) VALUES {}",
            values.join(",")
        ))
        .await
        .unwrap();
    let t4 = Instant::now();
    for base in (1..=50_000_i32).step_by(500) {
        let rows = (base..base + 500)
            .map(|id| {
                let dept = id % 500;
                (
                    id,
                    dept,
                    format!("user_name_{}", dept),
                    (id % 1000) as f64 * 0.1,
                    id % 3 != 0,
                )
            })
            .collect::<Vec<_>>();
        let mut params: Vec<&(dyn ToSql + Sync)> = Vec::with_capacity(2500);
        for (id, dept, name, score, active) in &rows {
            params.push(id);
            params.push(dept);
            params.push(name);
            params.push(score);
            params.push(active);
        }
        assert_eq!(client.execute(&insert, &params).await.unwrap(), 500);
    }
    let t_insert_ms = t4.elapsed().as_secs_f64() * 1000.0;
    let matched: i32 = client.query_one("SELECT count(*)::int FROM pg_temp.pg_bench_copy JOIN pg_bench USING (id, dept, name, score, active)", &[]).await.unwrap().get(0);
    assert_eq!(matched, 50_000);

    client
        .batch_execute("TRUNCATE pg_temp.pg_bench_copy")
        .await
        .unwrap();
    let t5 = Instant::now();
    use tokio_postgres::{binary_copy::BinaryCopyInWriter, types::Type};
    let sink = client
        .copy_in(
            "COPY pg_temp.pg_bench_copy (id,dept,name,score,active) FROM STDIN (FORMAT binary)",
        )
        .await
        .unwrap();
    let writer = BinaryCopyInWriter::new(
        sink,
        &[Type::INT4, Type::INT4, Type::TEXT, Type::FLOAT8, Type::BOOL],
    );
    tokio::pin!(writer);
    for id in 1..=50_000_i32 {
        let dept = id % 500;
        let name = format!("user_name_{}", dept);
        let score = (id % 1000) as f64 * 0.1;
        let active = id % 3 != 0;
        writer
            .as_mut()
            .write(&[&id, &dept, &name, &score, &active])
            .await
            .unwrap();
    }
    assert_eq!(writer.as_mut().finish().await.unwrap(), 50_000);
    let t_copy_ms = t5.elapsed().as_secs_f64() * 1000.0;
    let matched: i32 = client.query_one("SELECT count(*)::int FROM pg_temp.pg_bench_copy JOIN pg_bench USING (id, dept, name, score, active)", &[]).await.unwrap().get(0);
    assert_eq!(matched, 50_000);

    use futures_util::TryStreamExt;
    use tokio_postgres::binary_copy::BinaryCopyOutStream;
    let t6 = Instant::now();
    let stream = client
        .copy_out(
            "COPY pg_temp.pg_bench_copy (id,dept,name,score,active) TO STDOUT (FORMAT binary)",
        )
        .await
        .unwrap();
    let reader = BinaryCopyOutStream::new(
        stream,
        &[Type::INT4, Type::INT4, Type::TEXT, Type::FLOAT8, Type::BOOL],
    );
    tokio::pin!(reader);
    let mut streamed = 0i64;
    let mut count = 0;
    while let Some(row) = reader.as_mut().try_next().await.unwrap() {
        streamed += row.get::<i32>(0) as i64 + row.get::<i32>(1) as i64 + row.get::<bool>(4) as i64;
        count += 1;
    }
    let t_out_ms = t6.elapsed().as_secs_f64() * 1000.0;
    assert_eq!(count, 50_000);
    assert_eq!(streamed * 5, wide_sum);

    println!(
        "RUST_PG  serial_ms={:.2} pipe1_ms={:.2} pipe4_ms={:.2} wide_ms={:.2} json_ms={:.2} insert_ms={:.2} copy_ms={:.2} copy_out_ms={:.2} | chk={},{},{},{},{}",
        t_serial_ms, t_pipe_ms, t_pipe4_ms, t_wide_ms, t_json_ms, t_insert_ms, t_copy_ms, t_out_ms,
        pk_sum, pipe_sum, pipe4_sum, wide_sum, json_bytes
    );
    println!("{}", last_json);
}
