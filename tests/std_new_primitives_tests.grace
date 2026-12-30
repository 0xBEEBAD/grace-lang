// tests/std_new_primitives_tests.grace — Exhaustive Pure-Grace Stdlib Suite:
// - `std.compress`: CRC-32 (slicing-by-4), Adler-32, xxHash32, RFC 1951 DEFLATE
//   (LZ77 lazy matcher + Stored/Fixed/Dynamic Huffman + full decoder), RFC 1950 Zlib,
//   RFC 1952 Gzip (with FEXTRA/FNAME/FCOMMENT/FHCRC + multi-member), LZ4 Block &
//   Standard Frame, plus REAL bidirectional interop with Python `zlib`/`gzip` & `lz4` CLI!
// - `std.uuid`: RFC 9562 UUIDv4, monotonic sortable UUIDv7, Nil/Max, parsers, and ULID!
// - `std.csv`: SIMD flat-arena RFC 4180 CSV/TSV parser, headers, and streaming `CsvWriter`!
// - `std.log`: Structured text/ANSI/RFC-8259-JSON logger, level filtering, and globals!

use std.str
use std.bits
use std.bytes
use std.crypto
use std.enc
use std.time
use std.sys
use std.json.{JsonDoc}
use std.compress
use std.uuid
use std.uuid.{Uuid, Ulid}
use std.csv
use std.csv.{CsvDoc, CsvWriter}
use std.log
use std.log.{Logger, LogRecord}

// ===========================================================================
// Helpers for test payload generation & external interop verification
// ===========================================================================

fn make_pseudo_random_bytes(n: i64) -> Bytes {
    var out = Bytes.with_capacity(n)
    var state: i64 = 12345678901234567
    var i: i64 = 0
    while i < n {
        // xorshift64*
        state = state ^ bits.lshr(state, 12)
        state = state ^ (state << 25)
        state = state ^ bits.lshr(state, 27)
        let r = bits.mul_wrap(state, 2685821657736338717)
        out.push(bits.lshr(r, 56) & 255)
        i += 1
    }
    out
}

fn make_realistic_json_payload(records: i64) -> Bytes {
    var out = Bytes.with_capacity(records * 120)
    out.push_str("{\"service\":\"grace-edge\",\"version\":\"0.2.17\",\"events\":[")
    var i: i64 = 0
    while i < records {
        if i > 0 { out.push(44) }
        out.push_str("{\"id\":")
        out.push_str(str.from_i64(10000 + i))
        out.push_str(",\"kind\":\"http.request\",\"method\":\"GET\",\"path\":\"/api/v1/items/")
        out.push_str(str.from_i64(i % 17))
        out.push_str("\",\"status\":200,\"latency_us\":")
        out.push_str(str.from_i64(120 + (i * 37) % 900))
        out.push_str(",\"region\":\"us-east-1\",\"cached\":true}")
        i += 1
    }
    out.push_str("]}")
    out
}

// ===========================================================================
// 1. `std.compress`: Checksums (CRC-32, Adler-32, xxHash32)
// ===========================================================================

test "std.compress: IEEE CRC-32, Adler-32 & xxHash32 canonical vectors" {
    // IEEE 802.3 CRC-32 vectors
    assert compress.crc32_str("") == 0
    assert compress.crc32_str("123456789") == 3421780262       // 0xCBF43926
    assert compress.crc32_str("The quick brown fox jumps over the lazy dog") == 1095738169 // 0x414FA339
    assert compress.crc32_bytes(Bytes.from_str("123456789")) == 3421780262

    // Incremental slicing-by-4 CRC-32 across odd chunk sizes
    let big = make_realistic_json_payload(120)
    let crc_full = compress.crc32_bytes(big)
    var crc_inc: i64 = 0
    var pos: i64 = 0
    while pos < big.len() {
        var step = 137
        if pos + step > big.len() { step = big.len() - pos }
        crc_inc = compress.crc32_update(crc_inc, big, pos, step)
        pos += step
    }
    assert crc_inc == crc_full

    // RFC 1950 Adler-32 vectors
    assert compress.adler32_str("") == 1
    assert compress.adler32_str("Wikipedia") == 300286872      // 0x11E60398
    assert compress.adler32_str("123456789") == 152961502      // 0x091E01DE
    assert compress.adler32_bytes(Bytes.from_str("Wikipedia")) == 300286872

    // Incremental Adler-32 across > 5552 byte NMAX boundaries
    let adler_full = compress.adler32_bytes(big)
    var adler_inc: i64 = 1
    pos = 0
    while pos < big.len() {
        var step = 1009
        if pos + step > big.len() { step = big.len() - pos }
        adler_inc = compress.adler32_update(adler_inc, big, pos, step)
        pos += step
    }
    assert adler_inc == adler_full

    // xxHash32 official test vectors
    assert compress.xxh32_bytes(Bytes.new(), 0) == 46947589    // 0x02CC5D05
    assert compress.xxh32_bytes(Bytes.from_str("a"), 0) == 1426945110 // 0x550D7456
    assert compress.xxh32_bytes(Bytes.from_str("123456789"), 0) == 2474356071 // 0x937BAD67
}

// ===========================================================================
// 2. `std.compress`: RFC 1951 DEFLATE (Empty, RLE, JSON, Random, Multi-Block)
// ===========================================================================

test "std.compress: RFC 1951 DEFLATE round-trips, ratios & corruption checks" {
    // Empty input -> canonical 2-byte final Fixed block [0x03, 0x00]
    let empty_def = compress.deflate_compress(Bytes.new())
    assert empty_def.len() == 2
    assert empty_def[0] == 3 && empty_def[1] == 0
    let empty_dec = compress.deflate_decompress_checked(empty_def)
    assert empty_dec.is_valid()
    assert empty_dec.data.len() == 0

    // Short inputs
    let s1 = Bytes.from_str("a")
    assert bytes.eq(compress.deflate_decompress(compress.deflate_compress(s1)), s1)
    let s2 = Bytes.from_str("Hello, Grace Compression World!")
    assert bytes.eq(compress.deflate_decompress(compress.deflate_compress(s2)), s2)

    // Extreme RLE (overlapping distance=1 & distance=4 matches)
    var rle = Bytes.with_capacity(40000)
    var i: i64 = 0
    while i < 20000 { rle.push(65); i += 1 }
    i = 0
    while i < 5000 { rle.push(66); rle.push(67); rle.push(68); rle.push(69); i += 1 }
    let rle_comp = compress.deflate_compress(rle)
    assert rle_comp.len() < 400 // > 100x compression ratio!
    let rle_dec = compress.deflate_decompress(rle_comp)
    assert bytes.eq(rle_dec, rle)

    // Realistic structured JSON (~45 KiB, exercises LZ77 lazy matching + Dynamic Huffman)
    let json_raw = make_realistic_json_payload(350)
    let json_comp = compress.deflate_compress(json_raw)
    assert json_comp.len() * 6 < json_raw.len() // > 6x compression ratio!
    let json_dec = compress.deflate_decompress(json_comp)
    assert bytes.eq(json_dec, json_raw)

    // Incompressible high-entropy data -> Stored block fallback (no expansion bloat!)
    let rnd = make_pseudo_random_bytes(10000)
    let rnd_comp = compress.deflate_compress(rnd)
    assert rnd_comp.len() <= rnd.len() + 16
    assert bytes.eq(compress.deflate_decompress(rnd_comp), rnd)

    // Multi-block stream (> 90 KiB crossing 32 KiB window & 32768-token flush)
    let multi = make_realistic_json_payload(800)
    assert multi.len() > 90000
    let multi_comp = compress.deflate_compress(multi)
    assert multi_comp.len() * 8 < multi.len()
    assert bytes.eq(compress.deflate_decompress(multi_comp), multi)

    // Corrupt DEFLATE detection
    var bad = Bytes.new()
    bad.push(7) // BFINAL=1, BTYPE=11 (reserved!)
    let bad_res = compress.deflate_decompress_checked(bad)
    assert !bad_res.is_valid()
    assert compress.deflate_decompress(bad).len() == 0
}

// ===========================================================================
// 3. `std.compress`: RFC 1950 Zlib & RFC 1952 Gzip + Optional Headers + Multi-Member
// ===========================================================================

test "std.compress: Zlib & Gzip round-trips, checksum errors, optional headers & multi-member" {
    let payload = make_realistic_json_payload(180)

    // Zlib round-trip + empty
    let z_empty = compress.zlib_compress(Bytes.new())
    let z_empty_dec = compress.zlib_decompress_checked(z_empty)
    assert z_empty_dec.is_valid() && z_empty_dec.data.len() == 0

    let z_comp = compress.zlib_compress(payload)
    assert z_comp.len() * 5 < payload.len()
    let z_dec = compress.zlib_decompress_checked(z_comp)
    assert z_dec.is_valid()
    assert bytes.eq(z_dec.data, payload)

    // Corrupt Zlib Adler-32 trailer must fail
    var z_bad_crc = z_comp.slice_copy(0, z_comp.len())
    z_bad_crc[z_bad_crc.len() - 1] = z_bad_crc[z_bad_crc.len() - 1] ^ 1
    assert !compress.zlib_decompress_checked(z_bad_crc).is_valid()
    assert compress.zlib_decompress(z_bad_crc).len() == 0

    // Corrupt Zlib FCHECK header must fail
    var z_bad_hdr = z_comp.slice_copy(0, z_comp.len())
    z_bad_hdr[1] = z_bad_hdr[1] ^ 1
    assert !compress.zlib_decompress_checked(z_bad_hdr).is_valid()

    // Gzip round-trip + empty
    let g_empty = compress.gzip_compress(Bytes.new())
    let g_empty_dec = compress.gzip_decompress_checked(g_empty)
    assert g_empty_dec.is_valid() && g_empty_dec.data.len() == 0

    let g_comp = compress.gzip_compress(payload)
    assert g_comp[0] == 31 && g_comp[1] == 139 && g_comp[2] == 8
    assert g_comp.len() * 5 < payload.len()
    assert bytes.eq(compress.gzip_decompress(g_comp), payload)

    // Corrupt Gzip CRC-32 trailer must fail
    var g_bad_crc = g_comp.slice_copy(0, g_comp.len())
    g_bad_crc[g_bad_crc.len() - 6] = g_bad_crc[g_bad_crc.len() - 6] ^ 1
    assert !compress.gzip_decompress_checked(g_bad_crc).is_valid()

    // Corrupt Gzip ISIZE trailer must fail
    var g_bad_sz = g_comp.slice_copy(0, g_comp.len())
    g_bad_sz[g_bad_sz.len() - 1] = g_bad_sz[g_bad_sz.len() - 1] ^ 1
    assert !compress.gzip_decompress_checked(g_bad_sz).is_valid()

    // Gzip with ALL optional header flags: FEXTRA(4) + FNAME(8) + FCOMMENT(16) + FHCRC(2) = 30
    let msg = Bytes.from_str("Gzip header flags FEXTRA + FNAME + FCOMMENT + FHCRC work!")
    let raw_def = compress.deflate_compress(msg)
    var g_flags = Bytes.with_capacity(128)
    g_flags.push(31); g_flags.push(139); g_flags.push(8); g_flags.push(30) // FLG = 2|4|8|16
    g_flags.push_u32_le(1735500000) // MTIME
    g_flags.push(2); g_flags.push(3) // XFL, OS=Unix
    // FEXTRA: 6 bytes
    g_flags.push_u16_le(6)
    g_flags.push_str("GRACE!")
    // FNAME: NUL-terminated
    g_flags.push_str("hello.txt")
    g_flags.push(0)
    // FCOMMENT: NUL-terminated
    g_flags.push_str("pure-grace RFC 1952 test")
    g_flags.push(0)
    // FHCRC: low 16 bits of CRC-32 of header bytes so far
    let hcrc = compress.crc32_bytes(g_flags) & 65535
    g_flags.push_u16_le(hcrc)
    // Payload + CRC32 + ISIZE
    g_flags.push_bytes(raw_def)
    g_flags.push_u32_le(compress.crc32_bytes(msg))
    g_flags.push_u32_le(msg.len())

    let g_flags_res = compress.gzip_decompress_checked(g_flags)
    assert g_flags_res.is_valid()
    assert bytes.eq(g_flags_res.data, msg)

    // Corrupt FHCRC must fail!
    var g_bad_hcrc = g_flags.slice_copy(0, g_flags.len())
    g_bad_hcrc[g_flags.len() - raw_def.len() - 9] = g_bad_hcrc[g_flags.len() - raw_def.len() - 9] ^ 1
    assert !compress.gzip_decompress_checked(g_bad_hcrc).is_valid()

    // Concatenated multi-member Gzip stream
    let p1 = Bytes.from_str("first gzip member -- ")
    let p2 = Bytes.from_str("second gzip member!")
    var multi_gz = compress.gzip_compress(p1)
    multi_gz.push_bytes(compress.gzip_compress(p2))
    let multi_res = compress.gzip_decompress_checked(multi_gz)
    assert multi_res.is_valid()
    assert str.eq(multi_res.data.to_str(), "first gzip member -- second gzip member!")
}

// ===========================================================================
// 4. `std.compress`: REAL Bidirectional Python `zlib` / `gzip` Interoperability!
// ===========================================================================

// Python is an optional, independent decoder for the live round-trip tests.
// Avoid Windows App Execution Aliases, which can open the Microsoft Store.
fn python3_path() -> str {
    var path = sys.find_in_path("python3")
    if sys.os() == "windows" {
        if path == "" || str.contains(str.to_lower(path), "windowsapps") { path = sys.find_in_path("python") }
        if str.contains(str.to_lower(path), "windowsapps") { return "" }
    }
    path
}

test "std.compress: bidirectional interop with real Python zlib & gzip (all RFC 1951 block types)" {
    let py = python3_path()
    // Independent fixtures also exercise the decoder on hosts without Python.
    let phrase = Bytes.from_str(str.repeat("Grace interoperability\n", 512))
    let stored = enc.hex_decode("7801011700e8ff477261636520696e7465726f7065726162696c6974790a69e508d3")
    assert bytes.eq(compress.zlib_decompress(stored), phrase.slice_copy(0, 23))
    let fixed = enc.hex_decode("732f4a4c4e55c8cc2b492dca2f482d4a4ccaccc92ca9e4721f151e151e151e151e151e151e151e151e151e151e151e151e151e151e151e151e151e151e151e151e151e151e151e151e151e151e151e151e151e151e151e151e151e151e151e151e151e151e151e151e151e151e151e151e151e5cc200")
    assert bytes.eq(compress.deflate_decompress(fixed), phrase)
    let dynamic = enc.hex_decode("78daedc8b10d80300c00b09d2bf8a677b42843244451d485ef79a3833dba55bfe2cc6745cd37aa8fbc737d47d35a6badb5d65a6badb5d65a6badb5d65a6badb5d65a6badb5d65a6bbd57ffb3e4a500")
    assert bytes.eq(compress.zlib_decompress(dynamic), phrase)
    let gz = enc.hex_decode("1f8b08000000000002ffedc8b10d80300c00b09d2bf8a677b42843244451d485ef79a3833dba55bfe2cc6745cd37aa8fbc737d47d35a6badb5d65a6badb5d65a6badb5d65a6badb5d65a6badb5d65a6bbd57ff101c8810002e0000")
    assert bytes.eq(compress.gzip_decompress(gz), phrase)
    if str.len(py) == 0 {
        println("  skipped live Python interop (Python 3 unavailable), checked all block types from fixtures")
        return
    }

    // Part A: Python -> Grace (Stored, Fixed Huffman, Dynamic Huffman, Gzip with FNAME)
    let py_gen = "import zlib, gzip, sys\n" +
        "data = ('{\"grace\":\"fast\",\"seq\":' + ','.join(str(i*i) for i in range(400)) + '}\\n') * 6\n" +
        "raw = data.encode('utf-8')\n" +
        "# 1. Zlib level 0 (Stored blocks)\n" +
        "z0 = zlib.compress(raw, 0)\n" +
        "# 2. Raw DEFLATE Fixed Huffman (BTYPE=01)\n" +
        "co_fix = zlib.compressobj(6, zlib.DEFLATED, -15, 8, zlib.Z_FIXED)\n" +
        "d_fix = co_fix.compress(raw) + co_fix.flush()\n" +
        "# 3. Zlib level 9 (Dynamic Huffman BTYPE=10)\n" +
        "z9 = zlib.compress(raw, 9)\n" +
        "# 4. Gzip level 9 (RFC 1952 with mtime & headers)\n" +
        "g9 = gzip.compress(raw, compresslevel=9)\n" +
        "# 5. Skewed alphabet forcing >9-bit dynamic Huffman codes (tests slow canonical path!)\n" +
        "skew = b''.join(bytes([i]) * (1 + (i % 13) + (1200 if i == 65 else (400 if i == 66 else 0))) for i in range(256))\n" +
        "z_skew = zlib.compress(skew, 9)\n" +
        "print(raw.hex())\n" +
        "print(z0.hex())\n" +
        "print(d_fix.hex())\n" +
        "print(z9.hex())\n" +
        "print(g9.hex())\n" +
        "print(skew.hex())\n" +
        "print(z_skew.hex())\n"

    var argv = StrVec.new()
    argv.push(py); argv.push("-c"); argv.push(py_gen)
    let rc1 = sys.exec_capture(argv)
    assert rc1 == 0
    let lines = str.lines(sys.last_stdout())
    assert lines.len() >= 7

    let expected_raw = enc.hex_decode(lines.get(0))
    let py_z0 = enc.hex_decode(lines.get(1))
    let py_dfix = enc.hex_decode(lines.get(2))
    let py_z9 = enc.hex_decode(lines.get(3))
    let py_g9 = enc.hex_decode(lines.get(4))
    let expected_skew = enc.hex_decode(lines.get(5))
    let py_zskew = enc.hex_decode(lines.get(6))

    // Verify Grace decompresses ALL 5 Python outputs bit-for-bit identically!
    assert bytes.eq(compress.zlib_decompress(py_z0), expected_raw)
    assert bytes.eq(compress.deflate_decompress(py_dfix), expected_raw)
    assert bytes.eq(compress.zlib_decompress(py_z9), expected_raw)
    assert bytes.eq(compress.gzip_decompress(py_g9), expected_raw)
    assert bytes.eq(compress.zlib_decompress(py_zskew), expected_skew)

    // Part B: Grace -> Python (verify Python decompresses Grace gzip, zlib, raw deflate on
    // empty, realistic JSON, skewed dynamic-code, and incompressible random payloads!)
    let g_empty = compress.gzip_compress(Bytes.new())
    let g_json = compress.gzip_compress(expected_raw)
    let z_json = compress.zlib_compress(expected_raw)
    let d_skew = compress.deflate_compress(expected_skew)
    let rnd = make_pseudo_random_bytes(4096)
    let g_rnd = compress.gzip_compress(rnd)

    var stdin_sb = StringBuilder.with_capacity(65536)
    stdin_sb.push_str(enc.hex_encode_bytes(expected_raw)); stdin_sb.push_byte(10)
    stdin_sb.push_str(enc.hex_encode_bytes(g_empty));      stdin_sb.push_byte(10)
    stdin_sb.push_str(enc.hex_encode_bytes(g_json));       stdin_sb.push_byte(10)
    stdin_sb.push_str(enc.hex_encode_bytes(z_json));       stdin_sb.push_byte(10)
    stdin_sb.push_str(enc.hex_encode_bytes(expected_skew)); stdin_sb.push_byte(10)
    stdin_sb.push_str(enc.hex_encode_bytes(d_skew));       stdin_sb.push_byte(10)
    stdin_sb.push_str(enc.hex_encode_bytes(rnd));          stdin_sb.push_byte(10)
    stdin_sb.push_str(enc.hex_encode_bytes(g_rnd));        stdin_sb.push_byte(10)

    let py_verify = "import sys, zlib, gzip\n" +
        "ls = [l.strip() for l in sys.stdin.read().splitlines()]\n" +
        "exp_raw, g_emp, g_js, z_js, exp_sk, d_sk, exp_rnd, g_rnd = [bytes.fromhex(x) for x in ls]\n" +
        "assert gzip.decompress(g_emp) == b'', 'empty gzip'\n" +
        "assert gzip.decompress(g_js) == exp_raw, 'grace gzip json'\n" +
        "assert zlib.decompress(z_js) == exp_raw, 'grace zlib json'\n" +
        "assert zlib.decompress(d_sk, -15) == exp_sk, 'grace raw deflate skew'\n" +
        "assert gzip.decompress(g_rnd) == exp_rnd, 'grace gzip random'\n" +
        "print('OK')\n"

    var argv2 = StrVec.new()
    argv2.push(py); argv2.push("-c"); argv2.push(py_verify)
    let rc2 = sys.exec_capture_stdin(argv2, stdin_sb.finish())
    assert rc2 == 0
    assert str.eq(str.trim(sys.last_stdout()), "OK")
}

// ===========================================================================
// 5. `std.compress`: LZ4 Block & Standard Frame + Official `lz4` CLI Interop
// ===========================================================================

test "std.compress: LZ4 block & standard frame + official lz4 CLI interop" {
    // Raw LZ4 block: empty, short (< 13B), RLE (offset=1), JSON, incompressible random
    assert compress.lz4_decompress_block(compress.lz4_compress_block(Bytes.new())).len() == 0
    let tiny = Bytes.from_str("hello!")
    assert bytes.eq(compress.lz4_decompress_block(compress.lz4_compress_block(tiny)), tiny)

    var rle = Bytes.with_capacity(20000)
    var i: i64 = 0
    while i < 20000 { rle.push(90); i += 1 }
    let rle_blk = compress.lz4_compress_block(rle)
    assert rle_blk.len() < 120
    assert bytes.eq(compress.lz4_decompress_block(rle_blk), rle)

    let json_raw = make_realistic_json_payload(300)
    let json_blk = compress.lz4_compress_block(json_raw)
    assert json_blk.len() * 3 < json_raw.len()
    assert bytes.eq(compress.lz4_decompress_block(json_blk), json_raw)

    let rnd = make_pseudo_random_bytes(8192)
    assert bytes.eq(compress.lz4_decompress_block(compress.lz4_compress_block(rnd)), rnd)

    // Standard LZ4 Frame: empty, multi-block (> 140 KiB), incompressible random
    let f_empty = compress.lz4_compress(Bytes.new())
    let f_empty_res = compress.lz4_decompress_checked(f_empty)
    assert f_empty_res.is_valid() && f_empty_res.data.len() == 0

    let big = make_realistic_json_payload(1200)
    assert big.len() > 140000
    let f_big = compress.lz4_compress(big)
    assert f_big.len() * 4 < big.len()
    assert bytes.eq(compress.lz4_decompress(f_big), big)

    // Incompressible frame triggers uncompressed block flag (bit 31)
    let f_rnd = compress.lz4_compress(rnd)
    assert bytes.eq(compress.lz4_decompress(f_rnd), rnd)

    // Corrupt LZ4 frame checksums / header must fail
    var f_bad_hc = f_big.slice_copy(0, f_big.len())
    f_bad_hc[6] = f_bad_hc[6] ^ 1
    assert !compress.lz4_decompress_checked(f_bad_hc).is_valid()

    var f_bad_cc = f_big.slice_copy(0, f_big.len())
    f_bad_cc[f_bad_cc.len() - 1] = f_bad_cc[f_bad_cc.len() - 1] ^ 1
    assert !compress.lz4_decompress_checked(f_bad_cc).is_valid()

    // Bidirectional interop with official `lz4` CLI if installed
    let lz4_bin = sys.find_in_path("lz4")
    let py = python3_path()
    if str.len(lz4_bin) > 0 && str.len(py) > 0 {
        let py_lz4 = "import subprocess, sys\n" +
            "ls = [l.strip() for l in sys.stdin.read().splitlines()]\n" +
            "raw = bytes.fromhex(ls[0])\n" +
            "grace_frame = bytes.fromhex(ls[1])\n" +
            "# 1. Official lz4 -d decodes Grace lz4_compress frame!\n" +
            "dec = subprocess.check_output(['lz4', '-d', '-c'], input=grace_frame)\n" +
            "assert dec == raw, f'lz4 -d mismatch: {len(dec)} vs {len(raw)}'\n" +
            "# 2. Produce official lz4 dependent (-BD) & independent+content-size+block-crc (-BI -BX --content-size) frames!\n" +
            "f_dep = subprocess.check_output(['lz4', '-1', '-BD', '-c'], input=raw)\n" +
            "f_ind = subprocess.check_output(['lz4', '-9', '-BI', '-BX', '--content-size', '-c'], input=raw)\n" +
            "print(f_dep.hex())\n" +
            "print(f_ind.hex())\n"

        var in_sb = StringBuilder.with_capacity(big.len() * 3)
        in_sb.push_str(enc.hex_encode_bytes(big)); in_sb.push_byte(10)
        in_sb.push_str(enc.hex_encode_bytes(f_big)); in_sb.push_byte(10)

        var argv = StrVec.new()
        argv.push(py); argv.push("-c"); argv.push(py_lz4)
        let rc = sys.exec_capture_stdin(argv, in_sb.finish())
        assert rc == 0
        let out_lines = str.lines(sys.last_stdout())
        assert out_lines.len() >= 2
        let cli_dep = enc.hex_decode(out_lines.get(0))
        let cli_ind = enc.hex_decode(out_lines.get(1))
        assert bytes.eq(compress.lz4_decompress(cli_dep), big)
        assert bytes.eq(compress.lz4_decompress(cli_ind), big)
    }
}

// ===========================================================================
// 6. `std.uuid`: RFC 9562 UUIDv4, Monotonic UUIDv7, Parsing & ULID
// ===========================================================================

test "std.uuid: UUIDv4, monotonic sortable UUIDv7, Nil/Max, parsing & ULID" {
    // Nil & Max UUIDs
    let nil_u = Uuid.nil()
    let max_u = Uuid.max()
    assert nil_u.is_valid() && nil_u.is_nil() && !nil_u.is_max()
    assert max_u.is_valid() && max_u.is_max() && !max_u.is_nil()
    assert str.eq(nil_u.to_str(), "00000000-0000-0000-0000-000000000000")
    assert str.eq(max_u.to_str(), "ffffffff-ffff-ffff-ffff-ffffffffffff")
    assert str.eq(max_u.to_simple(), "ffffffffffffffffffffffffffffffff")
    assert nil_u.cmp(max_u) < 0
    assert max_u.cmp(nil_u) > 0
    assert nil_u.cmp(nil_u) == 0

    // UUIDv4: RFC 9562 version=4, variant=10xx (2), format & round-trip
    let u4a = Uuid.v4()
    let u4b = uuid.v4()
    assert u4a.is_valid() && u4b.is_valid()
    assert u4a.version() == 4 && u4b.version() == 4
    assert u4a.variant() == uuid.UUID_VARIANT_RFC
    assert u4b.variant() == uuid.UUID_VARIANT_RFC
    assert !u4a.eq(u4b)
    assert u4a.timestamp_ms() == -1
    let u4s = u4a.to_str()
    assert str.len(u4s) == 36
    assert u4s[8] == 45 && u4s[13] == 45 && u4s[18] == 45 && u4s[23] == 45
    assert u4s[14] == 52 // '4'
    assert Uuid.from_bytes(u4a.to_bytes()).eq(u4a)
    assert Uuid.parse(u4s).eq(u4a)
    assert Uuid.parse(u4a.to_simple()).eq(u4a)
    assert Uuid.parse(u4a.to_urn()).eq(u4a)

    // Flexible parsing: canonical, uppercase, simple 32-hex, {braced}, urn:uuid:
    let canonical = "550e8400-e29b-41d4-a716-446655440000"
    let p_can = Uuid.parse(canonical)
    let p_up = Uuid.parse("550E8400-E29B-41D4-A716-446655440000")
    let p_sim = Uuid.parse("550e8400e29b41d4a716446655440000")
    let p_brc = Uuid.parse("{550e8400-e29b-41d4-a716-446655440000}")
    let p_urn = Uuid.parse("urn:uuid:550e8400-e29b-41d4-a716-446655440000")
    let p_urn_up = Uuid.parse("URN:UUID:550E8400-E29B-41D4-A716-446655440000")
    assert p_can.is_valid() && p_can.eq(p_up) && p_can.eq(p_sim) && p_can.eq(p_brc)
    assert p_can.eq(p_urn) && p_can.eq(p_urn_up)
    assert str.eq(p_can.to_str(), canonical)
    assert p_can.version() == 4 && p_can.variant() == uuid.UUID_VARIANT_RFC

    // Invalid UUID parse inputs rejected
    assert !Uuid.parse("").is_valid()
    assert !Uuid.parse("550e8400-e29b-41d4-a716-44665544000").is_valid()
    assert !Uuid.parse("550e8400e29b-41d4-a716-446655440000").is_valid()
    assert !Uuid.parse("550e8400-e29b-41d4-a716-44665544000g").is_valid()
    assert !Uuid.from_bytes(Bytes.from_str("short")).is_valid()

    // UUIDv7: timestamp extraction + strict monotonicity & lexicographical sortability!
    let now_before = time.unix_ms()
    var prev_v7 = Uuid.v7()
    let now_after = time.unix_ms()
    assert prev_v7.is_valid() && prev_v7.version() == 7 && prev_v7.variant() == uuid.UUID_VARIANT_RFC
    let ts7 = prev_v7.timestamp_ms()
    assert ts7 >= now_before - 10 && ts7 <= now_after + 5000
    assert nil_u.cmp(prev_v7) < 0 && prev_v7.cmp(max_u) < 0

    var prev_v7_str = prev_v7.to_str()
    var i: i64 = 0
    while i < 200 {
        let cur = Uuid.v7()
        let cur_str = cur.to_str()
        assert cur.version() == 7 && cur.variant() == uuid.UUID_VARIANT_RFC
        assert prev_v7.cmp(cur) < 0
        assert str.cmp(prev_v7_str, cur_str) < 0
        assert Uuid.parse(cur_str).eq(cur)
        prev_v7 = cur
        prev_v7_str = cur_str
        i += 1
    }

    // ULID: 26-char Crockford Base32, strict monotonicity, alias parsing & UUID conversion!
    var prev_ulid = Ulid.new()
    assert prev_ulid.is_valid()
    var prev_ulid_str = prev_ulid.to_str()
    assert str.len(prev_ulid_str) == 26
    let uts = prev_ulid.timestamp_ms()
    assert uts >= now_before - 10 && uts <= time.unix_ms() + 5000

    i = 0
    while i < 200 {
        let cur = Ulid.new()
        let cur_str = cur.to_str()
        assert cur.is_valid() && str.len(cur_str) == 26
        assert prev_ulid.cmp(cur) < 0
        assert str.cmp(prev_ulid_str, cur_str) < 0
        assert Ulid.parse(cur_str).eq(cur)
        assert Ulid.from_bytes(cur.to_bytes()).eq(cur)
        // Lossless 128-bit Ulid <-> Uuid conversion
        let as_u = cur.to_uuid()
        assert as_u.is_valid() && as_u.to_ulid().eq(cur)
        prev_ulid = cur
        prev_ulid_str = cur_str
        i += 1
    }

    // ULID edge vectors: min, max, Crockford case-insensitive + I/L/O aliases, overflow reject
    let u_zero = Ulid.parse("00000000000000000000000000")
    assert u_zero.is_valid() && u_zero.timestamp_ms() == 0 && u_zero.to_uuid().is_nil()
    let u_max = Ulid.parse("7ZZZZZZZZZZZZZZZZZZZZZZZZZ")
    assert u_max.is_valid() && u_max.to_uuid().is_max()
    assert u_zero.cmp(u_max) < 0

    // Aliases: o/O -> 0, i/I/l/L -> 1
    let u_alias = Ulid.parse("0oOoIiLl000000000000000000")
    assert u_alias.is_valid()
    assert str.eq(u_alias.to_str(), "00001111000000000000000000")

    // Invalid ULIDs rejected
    assert !Ulid.parse("80000000000000000000000000").is_valid() // 128-bit overflow!
    assert !Ulid.parse("01ARZ3NDEKTSV4RRFFQ69G5FAU").is_valid() // 'U' invalid in Crockford
    assert !Ulid.parse("too_short").is_valid()
}

// ===========================================================================
// 7. `std.csv`: RFC 4180 CSV & TSV Parser, Headers & Streaming CsvWriter
// ===========================================================================

test "std.csv: RFC 4180 parsing, quoted multiline fields, headers, TSV & CsvWriter" {
    // Full RFC 4180 edge cases: BOM, CRLF & LF, quoted commas, "" escapes, multiline quotes, trailing empty
    let raw_csv = "\xEF\xBB\xBFname,city,bio,age,score\r\n" +
        "Alice,\"San Francisco, CA\",\"Likes \"\"Grace\"\"\r\nand systems\",31,98.5\r\n" +
        "Bob,NYC,\"Line1\nLine2\",27,84.25\n" +
        "\"Carol, Jr.\",\"\",,42,-12.5\n"

    let doc = CsvDoc.parse_with_headers(raw_csv)
    assert doc.is_valid()
    assert doc.header_count() == 5
    assert str.eq(doc.header(0), "name")
    assert str.eq(doc.header(1), "city")
    assert str.eq(doc.header(4), "score")
    assert doc.row_count() == 3
    assert doc.col_count(0) == 5
    assert doc.col_count(2) == 5

    // Cell values & header lookup
    assert str.eq(doc.get(0, 0), "Alice")
    assert str.eq(doc.get(0, 1), "San Francisco, CA")
    assert str.eq(doc.get(0, 2), "Likes \"Grace\"\r\nand systems")
    assert doc.get_i64(0, 3) == 31
    assert doc.get_f64(0, 4) > 98.4 && doc.get_f64(0, 4) < 98.6
    assert str.eq(doc.get_by_header(1, "name"), "Bob")
    assert str.eq(doc.get_by_header(1, "bio"), "Line1\nLine2")
    assert doc.get_i64_by_header(1, "age") == 27
    assert str.eq(doc.get_by_header(2, "name"), "Carol, Jr.")
    assert str.eq(doc.get_by_header(2, "city"), "")
    assert str.eq(doc.get_by_header(2, "bio"), "")
    assert doc.get_f64_by_header(2, "score") < -12.4 && doc.get_f64_by_header(2, "score") > -12.6
    assert str.eq(doc.get_by_header(0, "nonexistent"), "")

    // TSV & custom semicolon delimiter
    let tsv = CsvDoc.parse_tsv("k1\tv1\t100\nk2\t\"v2\twith\ttab\"\t200\n")
    assert tsv.is_valid() && tsv.row_count() == 2
    assert str.eq(tsv.get(0, 1), "v1")
    assert tsv.get_i64(0, 2) == 100
    assert str.eq(tsv.get(1, 1), "v2\twith\ttab")

    let semi = CsvDoc.parse_delim("a;\"b;c\";d\n1;2;3", 59)
    assert semi.is_valid() && semi.row_count() == 2
    assert str.eq(semi.get(0, 1), "b;c")
    assert semi.get_i64(1, 2) == 3

    // Trailing delimiter creates empty final cell; empty doc has 0 rows
    let tr = CsvDoc.parse("a,b,")
    assert tr.is_valid() && tr.row_count() == 1 && tr.col_count(0) == 3
    assert str.eq(tr.get(0, 2), "")
    let emp = CsvDoc.parse("")
    assert emp.is_valid() && emp.row_count() == 0

    // Malformed RFC 4180 CSV rejected
    assert !CsvDoc.parse("\"unterminated quote,123").is_valid()
    assert !CsvDoc.parse("\"abc\"junk,123").is_valid()

    // CsvWriter automatic RFC 4180 quoting & lossless round-trip
    var w = CsvWriter.new()
    var hdr = StrVec.new()
    hdr.push("id"); hdr.push("label"); hdr.push("note")
    w.write_row(hdr)
    w.write_i64(1)
    w.write_field("plain")
    w.write_field("contains, comma and \"quotes\"\nand newline")
    w.end_row()
    w.write_field("2")
    w.write_field("simple")
    w.write_field("ok")
    w.end_row()
    let written = w.finish()
    let rt = CsvDoc.parse_with_headers(written)
    assert rt.is_valid() && rt.row_count() == 2
    assert rt.get_i64_by_header(0, "id") == 1
    assert str.eq(rt.get_by_header(0, "note"), "contains, comma and \"quotes\"\nand newline")
    assert str.eq(rt.get_by_header(1, "label"), "simple")

    // Custom delimiter writer round-trip
    var w2 = CsvWriter.with_delim(59)
    w2.write_field("x;y"); w2.write_field("z"); w2.end_row()
    let rt2 = CsvDoc.parse_delim(w2.finish(), 59)
    assert rt2.is_valid() && str.eq(rt2.get(0, 0), "x;y") && str.eq(rt2.get(0, 1), "z")

    // Large 1000-row flat-arena stress test (including > 40-char SIMD unquoted fields)
    var big_w = CsvWriter.new()
    var r: i64 = 0
    while r < 1000 {
        big_w.write_i64(r)
        big_w.write_field("long_unquoted_identifier_exercising_avx2_u8x32_simd_path_0123456789")
        big_w.write_i64(r * 7)
        big_w.end_row()
        r += 1
    }
    let big_doc = CsvDoc.parse(big_w.finish())
    assert big_doc.is_valid() && big_doc.row_count() == 1000
    assert big_doc.get_i64(999, 0) == 999
    assert big_doc.get_i64(999, 2) == 6993
    assert str.eq(big_doc.get(500, 1), "long_unquoted_identifier_exercising_avx2_u8x32_simd_path_0123456789")
}

// ===========================================================================
// 8. `std.log`: Structured Text/ANSI/JSON Logging, Filtering & Globals
// ===========================================================================

test "std.log: levels, plain/ANSI text, RFC 8259 JSON lines & global helpers" {
    assert log.LOG_TRACE == 0 && log.LOG_DEBUG == 1 && log.LOG_INFO == 2
    assert log.LOG_WARN == 3 && log.LOG_ERROR == 4 && log.LOG_OFF == 5
    assert str.eq(log.level_name(log.LOG_WARN), "WARN")
    assert log.parse_level("warning") == log.LOG_WARN
    assert log.parse_level("ERROR") == log.LOG_ERROR

    // Plain text format with deterministic ISO-8601 timestamp + structured kv builder
    var l_txt = Logger.named("db", log.LOG_INFO)
    let suppressed = l_txt.debug("ignored").kv_i64("x", 1).format()
    assert str.len(suppressed) == 0

    let txt_line = l_txt.info("db ready")
        .at_timestamp(1767036029)
        .kv_str("host", "127.0.0.1")
        .kv_i64("port", 5432)
        .kv_bool("tls", true)
        .kv_str("note", "two words")
        .format()
    assert str.contains(txt_line, "2025-12-29T19:20:29Z")
    assert str.contains(txt_line, "INFO ")
    assert str.contains(txt_line, "[db]")
    assert str.contains(txt_line, "db ready")
    assert str.contains(txt_line, "host=127.0.0.1")
    assert str.contains(txt_line, "port=5432")
    assert str.contains(txt_line, "tls=true")
    assert str.contains(txt_line, "note=\"two words\"")

    // Pretty ANSI text mode contains ANSI color codes
    let l_ansi = Logger.pretty(log.LOG_TRACE)
    let ansi_line = l_ansi.error("disk full").at_timestamp(1767036029).kv_i64("pct", 99).format()
    assert str.contains(ansi_line, "\x1b[1;31mERROR\x1b[0m")
    assert str.contains(ansi_line, "disk full")
    assert str.contains(ansi_line, "pct=")

    // Compact RFC 8259 JSON lines: strict validation via `std.json.JsonDoc`!
    var l_json = Logger.json(log.LOG_DEBUG)
    l_json.set_name("api")
    let jline = l_json.warn("slow query \"select\"\nline2")
        .at_timestamp(1767036029)
        .kv_str("host", "127.0.0.1")
        .kv_i64("port", 5432)
        .kv_f64("ms", 12.5)
        .kv_bool("cached", false)
        .kv_null("err")
        .format()
    let jdoc = JsonDoc.parse(jline)
    assert jdoc.is_valid()
    assert str.eq(jdoc.get_str("ts"), "2025-12-29T19:20:29Z")
    assert str.eq(jdoc.get_str("level"), "WARN")
    assert str.eq(jdoc.get_str("logger"), "api")
    assert str.eq(jdoc.get_str("msg"), "slow query \"select\"\nline2")
    assert str.eq(jdoc.get_str("host"), "127.0.0.1")
    assert jdoc.get_i64("port") == 5432
    assert jdoc.get_f64("ms") > 12.4 && jdoc.get_f64("ms") < 12.6
    assert !jdoc.get_bool("cached")

    // LOG_OFF suppresses everything including ERROR
    let l_off = Logger.with_level(log.LOG_OFF)
    assert !l_off.is_enabled(log.LOG_ERROR)
    assert str.len(l_off.error("silent").format()) == 0

    // Global convenience helpers
    log.set_level(log.LOG_WARN)
    log.set_json(true)
    assert str.len(log.trace("t").format()) == 0
    assert str.len(log.debug("d").format()) == 0
    assert str.len(log.info("i").format()) == 0
    let gw = log.warn("global warn").at_timestamp(1767036029).kv_i64("code", 429).format()
    let gj = JsonDoc.parse(gw)
    assert gj.is_valid() && str.eq(gj.get_str("level"), "WARN") && gj.get_i64("code") == 429
    let ge = log.error("global err").at_timestamp(1767036029).format()
    let gej = JsonDoc.parse(ge)
    assert gej.is_valid() && str.eq(gej.get_str("level"), "ERROR")

    // Reset global logger back to defaults
    log.set_level(log.LOG_INFO)
    log.set_json(false)
}

// ===========================================================================
// 9. Adversarial & Boundary Stress Tests (All 4 Modules)
// ===========================================================================

test "adversarial: deep >15-bit Huffman Fibonacci, 70KB stored, window=32768, LZ4 boundaries, UUID/CSV/Log edge cases" {
    let py = python3_path()

    // 1. Fibonacci symbol distribution (18 symbols, Fib(1..18) forces naive Huffman depth > 15 -> exercises 15-bit Kraft limiter!)
    var fib_data = Bytes.with_capacity(12000)
    var fa: i64 = 1
    var fb: i64 = 1
    var sym: i64 = 0
    while sym < 18 {
        var k: i64 = 0
        while k < fa { fib_data.push(sym + 33); k += 1 }
        let nxt = fa + fb
        fa = fb
        fb = nxt
        sym += 1
    }
    let fib_z = compress.zlib_compress(fib_data)
    assert bytes.eq(compress.zlib_decompress(fib_z), fib_data)

    // 2. 70 KiB incompressible random data -> multi-chunk Stored blocks (> 65535 bytes!)
    let rnd70 = make_pseudo_random_bytes(70000)
    let rnd70_g = compress.gzip_compress(rnd70)
    assert rnd70_g.len() <= rnd70.len() + 64
    assert bytes.eq(compress.gzip_decompress(rnd70_g), rnd70)

    // 3. Exact max RFC 1951 distance=32768 & max match length >= 258
    var win_data = Bytes.with_capacity(33500)
    var i: i64 = 0
    while i < 300 { win_data.push((i * 13 + 7) & 255); i += 1 }
    let mid_rnd = make_pseudo_random_bytes(32468)
    win_data.push_bytes(mid_rnd)
    i = 0
    while i < 300 { win_data.push((i * 13 + 7) & 255); i += 1 }
    let win_g = compress.gzip_compress(win_data)
    assert bytes.eq(compress.gzip_decompress(win_g), win_data)

    if str.len(py) > 0 {
        // Verify ALL 3 adversarial Grace outputs decompress cleanly in Python zlib/gzip!
        var in_sb = StringBuilder.with_capacity(300000)
        in_sb.push_str(enc.hex_encode_bytes(fib_data)); in_sb.push_byte(10)
        in_sb.push_str(enc.hex_encode_bytes(fib_z));    in_sb.push_byte(10)
        in_sb.push_str(enc.hex_encode_bytes(rnd70));    in_sb.push_byte(10)
        in_sb.push_str(enc.hex_encode_bytes(rnd70_g));  in_sb.push_byte(10)
        in_sb.push_str(enc.hex_encode_bytes(win_data)); in_sb.push_byte(10)
        in_sb.push_str(enc.hex_encode_bytes(win_g));    in_sb.push_byte(10)
        let py_adv = "import sys, zlib, gzip\n" +
            "ls = [bytes.fromhex(l.strip()) for l in sys.stdin.read().splitlines()]\n" +
            "assert zlib.decompress(ls[1]) == ls[0], 'fib'\n" +
            "assert gzip.decompress(ls[3]) == ls[2], 'rnd70'\n" +
            "assert gzip.decompress(ls[5]) == ls[4], 'win32k'\n" +
            "print('ADV_OK')\n"
        var argv = StrVec.new()
        argv.push(py); argv.push("-c"); argv.push(py_adv)
        assert sys.exec_capture_stdin(argv, in_sb.finish()) == 0
        assert str.eq(str.trim(sys.last_stdout()), "ADV_OK")
    } else {
        println("  skipped external zlib/gzip verification (Python 3 unavailable)")
    }

    // 4. LZ4 boundary lengths (0..17, 270, 271, 65535, 65536, 65537)
    var lens = Vec.new()
    lens.push(0); lens.push(1); lens.push(4); lens.push(5); lens.push(12); lens.push(13)
    lens.push(15); lens.push(16); lens.push(270); lens.push(271); lens.push(65535); lens.push(65536); lens.push(65537)
    var li: i64 = 0
    while li < lens.len() {
        let L = lens[li]
        let buf = make_pseudo_random_bytes(L)
        assert bytes.eq(compress.lz4_decompress_block(compress.lz4_compress_block(buf)), buf)
        assert bytes.eq(compress.lz4_decompress(compress.lz4_compress(buf)), buf)
        li += 1
    }

    // 5. UUID unsigned 128-bit ordering across sign bit (bit 63 of hi & lo) + 5000-call v7 rollover burst!
    let u_lo_sign = Uuid.parse("7fffffff-ffff-ffff-ffff-ffffffffffff")
    let u_hi_sign = Uuid.parse("80000000-0000-0000-0000-000000000000")
    assert u_lo_sign.cmp(u_hi_sign) < 0 && u_hi_sign.cmp(u_lo_sign) > 0
    let u_lo_b63_0 = Uuid.parse("00000000-0000-0000-7fff-ffffffffffff")
    let u_lo_b63_1 = Uuid.parse("00000000-0000-0000-8000-000000000000")
    assert u_lo_b63_0.cmp(u_lo_b63_1) < 0
    assert Uuid.v7_from_ms(0).timestamp_ms() == 0
    assert Uuid.v7_from_ms(281474976710655).timestamp_ms() == 281474976710655
    assert str.eq(Ulid.from_parts(281474976710655, 65535, -1).to_str(), "7ZZZZZZZZZZZZZZZZZZZZZZZZZ")

    var prev7 = Uuid.v7()
    var b: i64 = 0
    while b < 5000 {
        let nxt7 = Uuid.v7()
        assert prev7.cmp(nxt7) < 0
        prev7 = nxt7
        b += 1
    }

    // 6. CSV edge cases: quotes-only, duplicate headers, ragged rows, CRLF writer, long quoted SIMD
    let qonly = CsvDoc.parse("\"\"\"\",\"\"\"\"\"\",\"long quoted field over thirty-two bytes with \"\"escaped\"\" quotes inside!\"\r\n")
    assert qonly.is_valid() && qonly.row_count() == 1
    assert str.eq(qonly.get(0, 0), "\"")
    assert str.eq(qonly.get(0, 1), "\"\"")
    assert str.eq(qonly.get(0, 2), "long quoted field over thirty-two bytes with \"escaped\" quotes inside!")

    let dup_h = CsvDoc.parse_with_headers("a,b,a\n10,20,30\n40\n")
    assert dup_h.is_valid() && dup_h.row_count() == 2
    assert dup_h.get_i64_by_header(0, "a") == 10
    assert dup_h.col_count(1) == 1 && str.eq(dup_h.get(1, 2), "")

    var crlf_w = CsvWriter.new()
    crlf_w.set_crlf(true)
    crlf_w.write_field("x"); crlf_w.write_field("y"); crlf_w.end_row()
    assert str.eq(crlf_w.finish(), "x,y\r\n")

    // 7. Log edge cases: control chars & NaN/Inf in JSON, disabled timestamps, no-op emit
    var lj = Logger.json(log.LOG_TRACE)
    lj.set_timestamps(false)
    let nan_v = 0.0 / 0.0
    let inf_v = 1.0 / 0.0
    let edge_j = lj.info("ctrl\x01\t\r\n\"\\end")
        .kv_f64("nan", nan_v)
        .kv_f64("inf", inf_v)
        .kv_str("esc", "a\"b\\c\nd")
        .format()
    let ejd = JsonDoc.parse(edge_j)
    assert ejd.is_valid()
    assert !ejd.has_key("ts")
    assert str.eq(ejd.get_str("esc"), "a\"b\\c\nd")

    // Filtered emit does nothing (safe silent call)
    let l_silent = Logger.with_level(log.LOG_OFF)
    l_silent.error("must not print").kv_i64("n", 1).emit()
}
