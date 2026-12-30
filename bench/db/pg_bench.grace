use std.str
use std.sys
use std.time
use std.postgres.{PgConn}

fn main() with net.Connect + net.Dns + fs.Read + env.Read {
    let uri = sys.env("GRACE_DB_TEST_URL")
    assert(str.len(uri) > 0, "use bench/db/run.py")
    var pg = PgConn.connect(uri)
    assert(pg.is_valid(), pg.last_error())

    // 1. Serial Point SELECT by PK (10,000 queries)
    var pk_q = pg.prepare(sql"SELECT id, dept, score, active FROM pg_bench WHERE id = $1")
    // Warmup
    let _ = pk_q.reset().arg_i64(1).all()
    let t0 = time.now_ns()
    var pk_sum: i64 = 0
    var i: i64 = 0
    while i < 10000 {
        let key = ((i * 7919) % 50000) + 1
        let r = pk_q.reset().arg_i64(key).all()
        pk_sum += r.i64(0, 0) + r.i64(0, 1) + (if r.bool(0, 3) { 1 } else { 0 })
        i += 1
    }
    let t_serial_ms = ((time.now_ns() - t0) as f64) / 1000000.0

    // 2. Pipelined Point SELECT by PK (10,000 queries in batches of 100 via PgPipeline)
    var pk_i64_q = pg.prepare(sql"SELECT id + dept + (CASE WHEN active THEN 1 ELSE 0 END) FROM pg_bench WHERE id = $1")
    let _ = pk_i64_q.reset().arg_i64(1).query_i64()
    let t1 = time.now_ns()
    var pipe_sum: i64 = 0
    i = 0
    while i < 10000 {
        var pipe = pg.pipeline()
        var j: i64 = 0
        while j < 100 {
            let key = (((i + j) * 7919) % 50000) + 1
            let _ = pk_i64_q.reset().arg_i64(key)
            let _ = pipe.push_stmt(pk_i64_q)
            j += 1
        }
        let vals = pipe.query_all_i64()
        j = 0
        while j < vals.len() {
            pipe_sum += vals[j]
            j += 1
        }
        i += 100
    }
    let t_pipe_ms = ((time.now_ns() - t1) as f64) / 1000000.0

    // 2b. Full multi-column Pipelined Point SELECT (10,000 queries in batches of 100)
    let t1b = time.now_ns()
    var pipe4_sum: i64 = 0
    i = 0
    while i < 10000 {
        var pipe = pg.pipeline()
        var j: i64 = 0
        while j < 100 {
            let key = (((i + j) * 7919) % 50000) + 1
            let _ = pk_q.reset().arg_i64(key)
            let _ = pipe.push_stmt(pk_q)
            j += 1
        }
        assert(pipe.sync(), pg.last_error())
        while pipe.next() {
            let r = pipe.rows()
            pipe4_sum += r.i64(0, 0) + r.i64(0, 1) + (if r.bool(0, 3) { 1 } else { 0 })
        }
        i += 100
    }
    let t_pipe4_ms = ((time.now_ns() - t1b) as f64) / 1000000.0

    // 3. Wide Multi-Row SELECT + Decode (50,000 rows x 5 iters = 250,000 rows decoded)
    var wide_q = pg.prepare(sql"SELECT id, dept, name, score, active FROM pg_bench")
    let _ = wide_q.reset().all() // warmup
    let t2 = time.now_ns()
    var wide_sum: i64 = 0
    i = 0
    while i < 5 {
        let rows = wide_q.reset().all()
        let nr = rows.len()
        var r: i64 = 0
        while r < nr {
            wide_sum += rows.i64(r, 0) + rows.i64(r, 1) + (if rows.bool(r, 4) { 1 } else { 0 })
            r += 1
        }
        i += 1
    }
    let t_wide_ms = ((time.now_ns() - t2) as f64) / 1000000.0

    // 4. Wide Multi-Row SELECT -> Direct JSON (10,000 rows x 5 iters)
    var json_q = pg.prepare(sql"SELECT id, dept, name, score, active FROM pg_bench WHERE id <= 10000 ORDER BY id")
    let _ = json_q.reset().to_json()
    var last_json = ""
    let t3 = time.now_ns()
    var json_bytes: i64 = 0
    i = 0
    while i < 5 {
        last_json = json_q.reset().to_json()
        json_bytes += str.len(last_json)
        i += 1
    }
    let t_json_ms = ((time.now_ns() - t3) as f64) / 1000000.0

    // 5. The same 100 batches of 500 bound rows as the other clients.
    assert(pg.exec(sql"CREATE TEMP TABLE pg_bench_copy (LIKE pg_bench INCLUDING ALL)"), pg.last_error())
    var sql_text = StringBuilder.with_capacity(16384)
    sql_text.push_str("INSERT INTO pg_temp.pg_bench_copy (id, dept, name, score, active) VALUES ")
    i = 1
    while i <= 2500 {
        if i > 1 { sql_text.push_byte(44) }
        if i % 5 == 1 { sql_text.push_byte(40) }
        sql_text.push_byte(36); sql_text.push_i64(i)
        if i % 5 == 0 { sql_text.push_byte(41) }
        i += 1
    }
    var insert = pg.prepare(sql_text.finish())
    assert(insert.is_valid(), pg.last_error())
    let t4 = time.now_ns()
    i = 1
    while i <= 50000 {
        let _ = insert.reset()
        var j: i64 = 0
        while j < 500 {
            let dept = i % 500
            let name = "user_name_" + str.from_i64(dept)
            let _ = insert.arg_i64(i).arg_i64(dept).arg_str(name).arg_f64(((i % 1000) as f64) * 0.1).arg_bool(i % 3 != 0)
            i += 1
            j += 1
        }
        assert(insert.exec() == 500, pg.last_error())
    }
    let t_insert_ms = ((time.now_ns() - t4) as f64) / 1000000.0
    let matched = pg.query_i64(sql"SELECT count(*)::int FROM pg_temp.pg_bench_copy JOIN pg_bench USING (id, dept, name, score, active)")
    assert(matched == 50000, "bulk inserted values differ from fixture")

    // Compare the same binary COPY protocol on clients with typed writers.
    assert pg.exec("TRUNCATE pg_temp.pg_bench_copy")
    let t5 = time.now_ns()
    var writer = pg.copy_binary("COPY pg_temp.pg_bench_copy (id,dept,name,score,active) FROM STDIN (FORMAT binary)")
    assert(writer.is_valid(), pg.last_error())
    i = 1
    while i <= 50000 {
        let dept = i % 500
        let name = "user_name_" + str.from_i64(dept)
        let _ = writer.row().i32(i).i32(dept).str(name).f64(((i % 1000) as f64) * 0.1).bool(i % 3 != 0)
        i += 1
    }
    assert(writer.finish() == 50000, pg.last_error())
    let t_copy_ms = ((time.now_ns() - t5) as f64) / 1000000.0
    assert pg.query_i64(sql"SELECT count(*)::int FROM pg_temp.pg_bench_copy JOIN pg_bench USING (id, dept, name, score, active)") == 50000

    let t6 = time.now_ns()
    var streamed = pg.copy_binary_out("COPY pg_temp.pg_bench_copy (id,dept,name,score,active) TO STDOUT (FORMAT binary)")
    var total: i64 = 0
    while streamed.next() {
        total += streamed.i64(0) + streamed.i64(1) + (if streamed.bool(4) { 1 } else { 0 })
    }
    assert(streamed.finish() == 50000, pg.last_error())
    let t_out_ms = ((time.now_ns() - t6) as f64) / 1000000.0
    assert total * 5 == wide_sum
    pg.close()
    var out = StringBuilder.with_capacity(256)
    out.push_str("GRACE_PG serial_ms="); out.push_str(str.from_f64(t_serial_ms, 2))
    out.push_str(" pipe1_ms="); out.push_str(str.from_f64(t_pipe_ms, 2))
    out.push_str(" pipe4_ms="); out.push_str(str.from_f64(t_pipe4_ms, 2))
    out.push_str(" wide_ms="); out.push_str(str.from_f64(t_wide_ms, 2))
    out.push_str(" json_ms="); out.push_str(str.from_f64(t_json_ms, 2))
    out.push_str(" insert_ms="); out.push_str(str.from_f64(t_insert_ms, 2))
    out.push_str(" copy_ms="); out.push_str(str.from_f64(t_copy_ms, 2))
    out.push_str(" copy_out_ms="); out.push_str(str.from_f64(t_out_ms, 2))
    out.push_str(" | chk="); out.push_i64(pk_sum); out.push_byte(44); out.push_i64(pipe_sum)
    out.push_byte(44); out.push_i64(pipe4_sum); out.push_byte(44); out.push_i64(wide_sum)
    out.push_byte(44); out.push_i64(json_bytes)
    println(out.finish())
    println(last_json)
}
