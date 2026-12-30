use std.postgres.{PgConn}
use std.net.{TcpStream, TcpListener}
use std.str
use std.sys

fn push_message(mut bytes: Bytes, kind: i64, data: Bytes) {
    bytes.push(kind)
    bytes.push_u32_be(4 + data.len())
    bytes.push_bytes(data)
}

fn send_copy(s: TcpStream, stream: Bytes) {
    var wire = Bytes.new()
    var meta = Bytes.new()
    meta.push(1); meta.push_u16_be(1); meta.push_u16_be(1)
    push_message(mut wire, 72, meta)
    // Fragment every header, field length, body and trailer.
    for i in 0..stream.len() {
        push_message(mut wire, 100, stream.slice_copy(i, 1))
    }
    push_message(mut wire, 99, Bytes.new())
    var tag = Bytes.from_str("COPY 1")
    tag.push(0)
    push_message(mut wire, 67, tag)
    push_message(mut wire, 90, Bytes.from_str("I"))
    assert s.write_all(wire)
}

fn binary_prefix(fields: i64) -> Bytes {
    var wire = Bytes.new()
    var meta = Bytes.new()
    meta.push(1)
    meta.push_u16_be(fields)
    for i in 0..fields { meta.push_u16_be(1) }
    push_message(mut wire, 72, meta)
    var header = Bytes.from_str("PGCOPY")
    header.push(10); header.push(255); header.push(13); header.push(10); header.push(0)
    header.push_u64_be(0)
    push_message(mut wire, 100, header)
    wire
}

test "binary COPY switches between direct frames, grouped rows and split fields without stale slots" {
    var listener = TcpListener.bind("127.0.0.1", 0)
    var pg = PgConn.connect("host=/dev/null sslmode=disable")
    pg.sock = TcpStream.connect("127.0.0.1", listener.port)
    var peer = listener.accept()
    pg.valid = true
    pg.closed = false
    var wire = binary_prefix(2)
    var data = Bytes.new()
    data.push_u16_be(2); data.push_u32_be(4); data.push_u32_be(-1)
    data.push_u32_be(3); data.push_str("one")
    push_message(mut wire, 100, data)
    data.clear()
    data.push_u16_be(2); data.push_u32_be(-1); data.push_u32_be(0)
    data.push_u16_be(2); data.push_u32_be(2); data.push_u16_be(1234); data.push_u32_be(-1)
    push_message(mut wire, 100, data)
    data.clear()
    data.push_u16_be(2); data.push_u32_be(8); data.push_u32_be(1)
    push_message(mut wire, 100, data)
    data.clear()
    data.push_u32_be(2); data.push_u32_be(1); data.push(1)
    data.push_u16_be(65535)
    push_message(mut wire, 100, data)
    push_message(mut wire, 99, Bytes.new())
    var tag = Bytes.from_str("COPY 4")
    tag.push(0)
    push_message(mut wire, 67, tag)
    push_message(mut wire, 90, Bytes.from_str("I"))
    assert peer.write_all(wire)
    var r = pg.copy_binary_out("COPY t TO STDOUT (FORMAT binary)")
    assert r.is_valid() && r.size(0) == -1 && r.is_null(1)
    assert r.next() && r.i64(0) == -1 && r.str(1) == "one"
    let held = r.bytes(1)
    assert r.is_null(-1) && r.is_null(2) && r.i64(2) == 0
    assert r.next() && r.is_null(0) && r.size(1) == 0 && !r.is_null(1)
    assert r.next() && r.i64(0) == 1234 && r.is_null(1)
    assert r.next() && r.i64(0) == 4294967298 && r.bool(1)
    assert !r.next() && r.finish() == 4 && r.is_null(0) && r.size(1) == -1
    assert held.to_str() == "one"
    pg.close()
    peer.close()
    listener.close()
}

test "binary COPY transport loss during a frame invalidates both stream and row" {
    var listener = TcpListener.bind("127.0.0.1", 0)
    var pg = PgConn.connect("host=/dev/null sslmode=disable")
    pg.sock = TcpStream.connect("127.0.0.1", listener.port)
    var peer = listener.accept()
    pg.valid = true
    pg.closed = false
    var wire = binary_prefix(1)
    var data = Bytes.new()
    data.push_u16_be(1); data.push_u32_be(4); data.push_u32_be(12)
    push_message(mut wire, 100, data)
    wire.push(100); wire.push_u32_be(140000); wire.push_u16_be(1)
    assert peer.write_all(wire)
    var r = pg.copy_binary_out("COPY t TO STDOUT (FORMAT binary)")
    assert r.next() && r.i64(0) == 12
    peer.close()
    assert !r.next() && r.finish() == -1 && !r.is_valid()
    assert !pg.valid && !pg.out_copy && !pg.ok() && r.is_null(0)
    pg.close()
    listener.close()
}

test "binary COPY handles fragmented payloads and rejects damaged rows" {
    var listener = TcpListener.bind("127.0.0.1", 0)
    var pg = PgConn.connect("host=/dev/null sslmode=disable")
    pg.sock = TcpStream.connect("127.0.0.1", listener.port)
    var peer = listener.accept()
    pg.valid = true
    pg.closed = false
    var stream = Bytes.from_str("PGCOPY")
    stream.push(10); stream.push(255); stream.push(13); stream.push(10); stream.push(0)
    stream.push_u32_be(0); stream.push_u32_be(3); stream.push_str("ext")
    stream.push_u16_be(1); stream.push_u32_be(4); stream.push_u32_be(-123)
    stream.push_u16_be(65535)
    send_copy(peer, stream)
    var r = pg.copy_binary_out("COPY t TO STDOUT (FORMAT binary)")
    assert r.is_valid() && r.next() && r.i64(0) == -123
    assert !r.next() && r.finish() == 1 && pg.ok()
    send_copy(peer, stream.slice_copy(0,stream.len()-4))
    var broken = pg.copy_binary_out("COPY t TO STDOUT (FORMAT binary)")
    assert !broken.next() && broken.finish() == -1 && !pg.ok()
    stream[0] = 0
    send_copy(peer, stream)
    var magic = pg.copy_binary_out("COPY t TO STDOUT (FORMAT binary)")
    assert !magic.is_valid() && !pg.out_copy && !pg.ok()
    pg.close()
    peer.close()
    listener.close()
}

test "binary COPY round trips signed numbers, UTF-8, large bytea and NULL fields" {
    let url = sys.env("GRACE_DB_TEST_URL")
    if url == "" { return }
    var pg = PgConn.connect(url)
    assert pg.exec("CREATE TEMP TABLE copy_types(a int2,b int4,c int8,d float4,e float8,f bool,g text,h bytea)")
    var writer = pg.copy_binary("COPY copy_types FROM STDIN (FORMAT binary)")
    let payload = Bytes.zeroed(140000)
    for i in 0..4 {
        let _ = writer.row().i16(-32768).i32(-23).i64(-9007199254740993).f32(0.25).f64(1.5).bool(true).str("雪").bytes(payload)
    }
    let _ = writer.row().null().null().null().null().null().null().str("").bytes(Bytes.new())
    assert(writer.finish() == 5, pg.last_error())
    var rows = pg.copy_binary_out("COPY copy_types TO STDOUT (FORMAT binary)")
    assert rows.is_valid() && rows.col_count() == 8
    for i in 0..4 {
        assert rows.next()
        assert rows.i64(0) == -32768 && rows.i64(1) == -23 && rows.i64(2) == -9007199254740993
        assert rows.f64(3) == 0.25 && rows.f64(4) == 1.5 && rows.bool(5)
        assert rows.str(6) == "雪" && rows.bytes(7).eq(payload)
    }
    assert rows.next() && rows.is_null(0) && rows.is_null(5)
    assert rows.size(6) == 0 && !rows.is_null(7) && rows.size(7) == 0
    assert !rows.next() && rows.finish() == 5 && pg.ok()
    assert pg.query_i64("SELECT count(*) FROM copy_types") == 5
    pg.close()
}

test "binary COPY drains early exits, refuses stale reads and preserves server errors" {
    let url = sys.env("GRACE_DB_TEST_URL")
    if url == "" { return }
    var pg = PgConn.connect(url)
    let query = "COPY (SELECT generate_series(1,50000)) TO STDOUT (FORMAT binary)"
    var early = pg.copy_binary_out(query)
    assert early.next() && early.i64(0) == 1
    assert early.finish() == 50000 && !early.next()
    var empty = pg.copy_binary_out("COPY (SELECT 1 WHERE FALSE) TO STDOUT (FORMAT binary)")
    assert !empty.next() && empty.finish() == 0
    assert !pg.copy_binary_out("COPY (SELECT 1) TO STDOUT").is_valid() && !pg.out_copy
    var stale = pg.copy_binary_out(query)
    assert pg.copy_out_end() == 50000
    var active = pg.copy_binary_out(query)
    assert !stale.next() && stale.finish() == -1
    assert active.next() && active.finish() == 50000
    var bad = pg.copy_binary_out("COPY (SELECT 1/(i-2) FROM generate_series(1,3) i) TO STDOUT (FORMAT binary)")
    while bad.next() {}
    assert bad.finish() == -1 && pg.sqlstate() == "22012"
    assert pg.query_i64("SELECT 7") == 7
    pg.close()
}

test "binary COPY crosses receive boundaries while borrowing full frames" {
    let url = sys.env("GRACE_DB_TEST_URL")
    if url == "" { return }
    var pg = PgConn.connect(url)
    var reader = pg.copy_binary_out("COPY (SELECT i, i::int8, i::text, i%2=0, NULL::text FROM generate_series(1,20000) i) TO STDOUT (FORMAT binary)")
    var i = 0
    while reader.next() {
        i += 1
        assert reader.i64(0) == i && reader.i64(1) == i && reader.bool(3) == (i%2 == 0)
        assert reader.is_null(4) && reader.str(2) == str.from_i64(i)
    }
    assert i == 20000 && reader.finish() == i
    pg.close()
}
