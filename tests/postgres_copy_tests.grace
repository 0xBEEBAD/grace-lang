use std.postgres.{PgConn}
use std.sys
use std.str

test "COPY text streams large rows, reports EOF and drains unread output" {
    let uri = sys.env("GRACE_DB_TEST_URL")
    if str.len(uri) > 0 {
        var pg = PgConn.connect(uri)
        assert(pg.is_valid(), pg.last_error())
        assert pg.copy_out_begin("COPY (SELECT repeat('x', 100000) UNION ALL SELECT 'last') TO STDOUT")
        var chunk = Bytes.new()
        assert pg.copy_read_into(mut chunk) == 100001
        assert chunk[0] == 120 && chunk[100000] == 10
        assert pg.copy_read_str() == "last\n"
        assert pg.copy_read_into(mut chunk) == 0 && chunk.len() == 0
        assert pg.last_ok && !pg.out_copy && pg.copy_out_end() == 2
        assert pg.copy_out_begin("COPY (SELECT generate_series(1, 50000)) TO STDOUT")
        assert pg.copy_read_str() == "1\n"
        assert pg.copy_out_end() == 50000
        assert pg.copy_out_begin("COPY (SELECT 1 WHERE false) TO STDOUT")
        assert pg.copy_read_bytes().len() == 0 && pg.copy_out_end() == 0
        assert pg.query_i64("SELECT 7") == 7
        pg.close()
    }
}

test "COPY binary payloads round trip with nulls and embedded zero bytes" {
    let uri = sys.env("GRACE_DB_TEST_URL")
    if str.len(uri) > 0 {
        var pg = PgConn.connect(uri)
        assert(pg.is_valid(), pg.last_error())
        assert pg.exec("CREATE TEMP TABLE copy_data (id int, data bytea)")
        assert pg.copy_out_begin("COPY (VALUES (1, decode('00ff00', 'hex')), (2, NULL::bytea)) TO STDOUT (FORMAT binary)")
        var stream = pg.copy_read_bytes()
        assert stream.len() > 19 && stream[0] == 80 && stream[10] == 0
        var chunk = Bytes.new()
        while pg.copy_read_into(mut chunk) > 0 { stream.push_bytes(chunk) }
        assert pg.copy_out_end() == 2
        assert pg.copy_begin("COPY copy_data FROM STDIN (FORMAT binary)")
        assert pg.copy_write_bytes(stream)
        assert pg.copy_end() == 2
        assert pg.query_i64("SELECT count(*) FROM copy_data WHERE (id=1 AND data=decode('00ff00','hex')) OR (id=2 AND data IS NULL)") == 2
        pg.close()
    }
}

test "COPY failures preserve diagnostics and restore query protocol" {
    let uri = sys.env("GRACE_DB_TEST_URL")
    if str.len(uri) > 0 {
        var pg = PgConn.connect(uri)
        assert(pg.is_valid(), pg.last_error())
        assert pg.exec("CREATE TEMP TABLE copy_target (id int)")
        let input = "COPY copy_target FROM STDIN"
        let output = "COPY (SELECT 42) TO STDOUT"
        assert !pg.copy_begin("COPY pg_temp.missing_target FROM STDIN")
        assert pg.last_sqlstate == "42P01" && !pg.in_copy
        assert !pg.copy_out_begin("SELECT 1") && !pg.last_ok
        assert !pg.copy_out_begin(input) && !pg.in_copy
        assert !pg.copy_begin(output) && !pg.out_copy
        assert pg.copy_begin(input)
        assert !pg.copy_out_begin(output) && !pg.exec("SELECT 1")
        assert pg.copy_write_str("wrong\n")
        assert pg.copy_end() == -1 && pg.last_sqlstate == "22P02"
        assert pg.copy_begin(input)
        pg.copy_abort("cancel")
        assert !pg.in_copy && !pg.last_ok
        assert pg.copy_out_begin(output)
        assert !pg.copy_write_str("1\n") && !pg.exec("SELECT 1")
        assert pg.copy_out_end() == 1 && pg.last_ok
        assert pg.exec("BEGIN")
        assert pg.copy_out_begin("COPY (SELECT 1 / (i-3) FROM generate_series(1,4) i) TO STDOUT")
        var buf = Bytes.new()
        while pg.copy_read_into(mut buf) > 0 {}
        assert pg.sqlstate() == "22012" && !pg.out_copy && pg.tx_state == 69
        assert pg.copy_out_end() == -1
        assert pg.exec("ROLLBACK") && pg.tx_state == 73
        assert !pg.exec(input)
        assert pg.query_i64("SELECT 11") == 11
        assert !pg.exec(output)
        assert pg.query_i64("SELECT 12") == 12
        let _ = pg.query(input)
        assert !pg.last_ok && pg.query_i64("SELECT 13") == 13
        let _ = pg.query(output)
        assert !pg.last_ok && pg.query_i64("SELECT 14") == 14
        assert pg.copy_begin("COPY copy_target FROM STDIN; COPY copy_target FROM STDIN")
        assert pg.copy_end() == -1
        assert pg.query_i64("SELECT 15") == 15
        pg.close()
    }
}

test "COPY wire reader skips empty chunks and rejects premature ReadyForQuery" {
    // Obtain empty buffers without an external service and replay buffered frames.
    var pg = PgConn.connect("host=/dev/null sslmode=disable")
    assert !pg.is_valid()
    pg.valid = true
    pg.last_ok = true
    pg.out_copy = true
    pg.rx_buf.push(100); pg.rx_buf.push_u32_be(4)
    pg.rx_buf.push(100); pg.rx_buf.push_u32_be(6)
    pg.rx_buf.push(0); pg.rx_buf.push(255)
    pg.rx_buf.push(90); pg.rx_buf.push_u32_be(5); pg.rx_buf.push(84)
    var chunk = Bytes.new()
    assert pg.copy_read_into(mut chunk) == 2
    assert chunk[0] == 0 && chunk[1] == 255
    assert pg.copy_read_into(mut chunk) == -1
    assert !pg.out_copy && !pg.last_ok && pg.tx_state == 84
    pg.out_copy = true
    pg.rx_buf.push(100); pg.rx_buf.push_u32_be(3)
    assert pg.copy_read_into(mut chunk) == -1
    assert !pg.valid && !pg.out_copy && pg.last_error() == "pg_malformed_frame"
}

test "typed binary COPY streams buffers, NULLs and exact signed widths" {
    let uri = sys.env("GRACE_DB_TEST_URL")
    if str.len(uri) > 0 {
        var pg = PgConn.connect(uri)
        assert pg.exec("CREATE TEMP TABLE bin(a smallint, b integer, c bigint, d double precision, e boolean, f text, g bytea)")
        let sql_text = "COPY bin FROM STDIN (FORMAT binary)"
        var writer = pg.copy_binary(sql_text)
        assert(writer.is_valid(), pg.last_error())
        var blob = Bytes.new()
        blob.push(0); blob.push(255)
        for i in 0..4096 {
            let _ = writer.row().i16(-32768).i32(-2147483648).i64(i).f64(1.25).bool(true).str("雪").bytes(blob)
        }
        let _ = writer.row().null().null().null().null().null().null().null()
        assert(writer.finish() == 4097, pg.last_error())
        assert pg.query_i64("SELECT count(*) FROM bin WHERE a=-32768 AND b=-2147483648 AND c>=0 AND d=1.25 AND e AND f='雪' AND g=decode('00ff','hex')") == 4096
        assert pg.query_i64("SELECT count(*) FROM bin WHERE g IS NULL") == 1
        assert pg.copy_binary(sql_text).finish() == 0
        pg.close()
    }
}

test "typed binary COPY aborts malformed rows and stale writers cannot finish later streams" {
    let uri = sys.env("GRACE_DB_TEST_URL")
    if str.len(uri) > 0 {
        var pg = PgConn.connect(uri)
        assert pg.exec("CREATE TEMP TABLE bin(v smallint)")
        let sql_text = "COPY bin FROM STDIN (FORMAT binary)"
        assert !pg.copy_binary("COPY bin FROM STDIN").is_valid()
        var bad = pg.copy_binary(sql_text)
        for i in 0..12000 { let _ = bad.row().i16(i) }
        assert bad.row().i16(32768).finish() == -1
        assert pg.query_i64("SELECT count(*) FROM bin") == 0
        assert pg.copy_binary(sql_text).row().finish() == -1
        assert pg.copy_binary(sql_text).row().i16(1).i16(2).finish() == -1
        var stale = pg.copy_binary(sql_text)
        pg.copy_abort("cancel")
        var next = pg.copy_binary(sql_text)
        assert stale.finish() == -1
        assert next.row().i16(11).finish() == 1
        assert pg.query_i64("SELECT v FROM bin") == 11
        pg.close()
    }
}

test "binary COPY preserves partial rows and returns reusable storage only to the owning session" {
    let uri = sys.env("GRACE_DB_TEST_URL")
    if uri == "" { return }
    var pg = PgConn.connect(uri)
    assert pg.exec("CREATE TEMP TABLE frames(id int, payload bytea)")
    let command = "COPY frames FROM STDIN (FORMAT binary)"
    var writer = pg.copy_binary(command)
    let _ = writer.row().i32(-2147483648)
    assert !pg.exec("SELECT 1") && pg.in_copy
    let bytes = Bytes.from_str("retained")
    assert(writer.bytes(bytes).finish() == 1, pg.last_error())
    assert pg.query_i64("SELECT count(*) FROM frames WHERE id=-2147483648 AND payload='retained'::bytea") == 1
    var cancelled = pg.copy_binary(command)
    let _ = cancelled.row().i32(9)
    cancelled.abort()
    assert !cancelled.is_valid() && cancelled.finish() == -1

    var interrupted = pg.copy_binary(command)
    let _ = interrupted.row().i32(2)
    pg.copy_abort("stop")
    var next = pg.copy_binary(command)
    let _ = next.row().i32(2147483647)
    writer.abort()
    assert interrupted.finish() == -1
    assert next.bytes(Bytes.zeroed(350000)).finish() == 1
    assert pg.tx_buf.cap() < 350000
    assert pg.query_i64("SELECT octet_length(payload) FROM frames WHERE id=2147483647") == 350000
    for i in 0..32 {
        var small = pg.copy_binary(command)
        assert small.row().i32(i).null().finish() == 1
    }
    assert pg.query_i64("SELECT count(*) FROM frames") == 34
    assert pg.query_i64("SELECT count(*) FROM frames WHERE payload IS NULL") == 32
    pg.close()
}
