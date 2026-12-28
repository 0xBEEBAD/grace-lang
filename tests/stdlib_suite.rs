//! Comprehensive Dual-Backend (VM + Native LLVM x86_64) Standard Library Test Suite.
//!
//! Verifies all 19 `std/*.grace` modules against:
//! - Static parsing, type checking, effect checking, and DBM proof verification
//! - Bit-for-bit parity between the Grace VM and native LLVM -O3 x86_64 executables
//! - Official NIST FIPS 180-4 (SHA-256), RFC 4231 (HMAC-SHA256), RFC 8439 (ChaCha20),
//!   iSCSI (CRC-32C), RFC 4648 (Base64/Hex), and RFC 8259 (JSON) test vectors!

use grace::check_source;
use grace::llvm_codegen::{LlvmBuildOptions, LlvmCodegen};
use grace::stdlib::STD_MODULES;
use grace::vm::Vm;
use std::process::Command;

/// Runs a Grace program in BOTH the VM and a native LLVM -O3 x86_64 binary,
/// asserting zero compiler errors, exit code 0, and bit-for-bit identical stdout!
fn assert_vm_and_native_parity(name: &str, src: &str, expected_stdout: &str) {
    let unit = check_source(name, src, None);
    assert!(
        !unit.diags.has_errors(),
        "compile errors in {name}:\n{}",
        unit.diags.render_all(&unit.sources, false)
    );

    // 1. Run in Grace VM
    let mut vm = Vm::new(&unit.ast);
    let vm_res = vm
        .run_main()
        .unwrap_or_else(|e| panic!("VM failed on {name}: {e:?}"));
    let vm_out = vm.stdout.lock().unwrap().clone();
    assert_eq!(
        vm_out.trim(),
        expected_stdout.trim(),
        "VM stdout mismatch on {name} (ret={vm_res:?})"
    );

    // 2. Compile to native LLVM -O3 x86_64 binary & execute
    let bin = std::env::temp_dir().join(format!(
        "grace_stdlib_test_{}_{}",
        name,
        std::process::id()
    ));
    let mut cg = LlvmCodegen::new(&unit.proofs);
    let opts = LlvmBuildOptions {
        opt_level: 3,
        keep_ir: false,
        checked_arith: false,
    };
    cg.compile_to_binary(&unit.ast, &bin, &opts)
        .unwrap_or_else(|e| panic!("LLVM build failed on {name}:\n{e}"));

    let out = Command::new(&bin)
        .output()
        .unwrap_or_else(|e| panic!("failed to run native {name}: {e}"));
    let _ = std::fs::remove_file(&bin);
    assert!(
        out.status.success(),
        "native {name} exited with {:?}\nstderr: {}",
        out.status,
        String::from_utf8_lossy(&out.stderr)
    );
    let native_out = String::from_utf8_lossy(&out.stdout).to_string();
    assert_eq!(
        native_out.trim(),
        expected_stdout.trim(),
        "Native stdout mismatch on {name}"
    );
    assert_eq!(
        vm_out.trim(),
        native_out.trim(),
        "VM vs Native parity mismatch on {name}"
    );
}

#[test]
fn all_21_std_modules_parse_typecheck_and_dbm_verify() {
    assert_eq!(STD_MODULES.len(), 21);
    for &(name, src) in STD_MODULES {
        let unit = check_source(&format!("std/{name}.grace"), src, None);
        assert!(
            !unit.diags.has_errors(),
            "std/{name}.grace failed static verification:\n{}",
            unit.diags.render_all(&unit.sources, false)
        );
    }
}

#[test]
fn std_web_html_xss_css_highlight_and_wasm_island_codegen() {
    let src = r##"
use std.web
use std.str

pub fn main() -> i64 {
    assert str_eq(web_escape_html("<script>alert(\"x&y\")</script>"), "&lt;script&gt;alert(&quot;x&amp;y&quot;)&lt;/script&gt;")
    assert str_eq(web_slugify("Grace Stdlib v0.1!"), "grace-stdlib-v0-1")
    assert str_eq(web_minify_css("body { color: #111; /* c */ margin: 0; }"), "body{color:#111;margin:0;}")
    let hi = web_highlight_grace("pub fn add(a: i64) -> i64 { a + 1 }")
    assert str_contains(hi, "tok-kw")
    assert str_contains(hi, "tok-ty")
    assert str_contains(hi, "tok-fn")

    var h = Html.new()
    h.open("section", "hero")
    h.elem("h1", "title", "Grace <3 Web")
    h.link("cta", "/docs?a=1&b=2", "Read & Build")
    h.island("bench", "./islands/bench.wasm", "visible", "0", "<div>ssr</div>")
    h.close("section")
    let out = h.finish()
    assert str_contains(out, "Grace &lt;3 Web")
    assert str_contains(out, "href=\"/docs?a=1&amp;b=2\"")
    assert str_contains(out, "data-wasm=\"./islands/bench.wasm\"")
    println(h.len())
    0
}
"##;
    assert_vm_and_native_parity("web_html", src, "264");

    // Also verify browser WASM32 island emission with DOM + Canvas imports + string data segment!
    let island_src = r##"
pub fn mount() -> i64 {
    wasm.state_set(0, 42)
    dom.set_text("#status", "PROVED")
    canvas.clear(320, 120, "#f6f3ec")
    canvas.rect(10, 10, 100, 20, "#e02828")
    0
}

pub fn on_click(arg: i64) -> i64 {
    let cur = wasm.state_get(0) + arg
    wasm.state_set(0, cur)
    dom.set_i64("#count", cur)
    cur
}
"##;
    let unit = check_source("island_test.grace", island_src, None);
    assert!(
        !unit.diags.has_errors(),
        "island check failed:\n{}",
        unit.diags.render_all(&unit.sources, false)
    );
    let mut em = grace::wasm_codegen::WasmEmitter::new();
    let wasm = em.emit(&unit.ast).expect("wasm island emit");
    assert_eq!(&wasm[0..4], b"\0asm");
    assert!(wasm.len() < 1024, "island wasm should stay ultra-compact (<1 KiB), got {}B", wasm.len());
}

#[test]
fn std_mem_and_math_vm_and_native() {
    let src = r#"
use std.mem
use std.math

pub fn main() -> i64 {
    assert align_up(13, 8) == 16
    assert align_up(16, 8) == 16
    assert is_aligned(64, 16)
    assert !is_aligned(65, 16)
    assert is_power_of_two(1024)
    assert !is_power_of_two(1000)
    assert next_power_of_two(1000) == 1024
    assert next_power_of_two(1) == 1

    assert abs_i64(-42) == 42
    assert min_i64(7, 3) == 3
    assert max_i64(7, 3) == 7
    assert clamp_i64(150, 0, 100) == 100
    assert signum_i64(-9) == -1
    assert signum_i64(0) == 0
    assert signum_i64(9) == 1
    assert midpoint_i64(10, 20) == 15
    assert div_ceil_i64(10, 3) == 4
    assert div_ceil_i64(9, 3) == 3
    assert gcd_i64(48, 18) == 6
    assert lcm_i64(12, 18) == 36
    assert pow_i64(3, 10) == 59049
    assert isqrt_i64(0) == 0
    assert isqrt_i64(1000000) == 1000
    assert isqrt_i64(999999) == 999

    assert popcnt_i64(0xF0F0) == 8
    assert clz_i64(0) == 64
    assert clz_i64(1) == 63
    assert ctz_i64(0) == 64
    assert ctz_i64(16) == 4
    assert rotl_i64(1, 4) == 16
    assert rotr_i64(16, 4) == 1
    assert saturating_add_i64(9223372036854775800, 100) == 9223372036854775807
    assert saturating_sub_i64(-9223372036854775800, 100) == -9223372036854775808

    println(gcd_i64(1071, 462) + isqrt_i64(144) + popcnt_i64(255))
    0
}
"#;
    assert_vm_and_native_parity("mem_math", src, "41");
}

#[test]
fn std_bits_and_bitset_vm_and_native() {
    let src = r#"
use std.bits

pub fn main() -> i64 {
    assert zigzag_encode(0) == 0
    assert zigzag_encode(-1) == 1
    assert zigzag_encode(1) == 2
    assert zigzag_encode(-2) == 3
    assert zigzag_decode(zigzag_encode(-123456)) == -123456
    assert zigzag_decode(zigzag_encode(987654321)) == 987654321
    assert varint_len(0) == 1
    assert varint_len(127) == 1
    assert varint_len(128) == 2
    assert varint_len(16384) == 3
    assert bswap32(0x12345678) == 0x78563412

    var a = BitSet.new(256)
    var b = BitSet.new(256)
    a.set(0)
    a.set(63)
    a.set(64)
    a.set(200)
    assert a.count() == 4
    assert a.test(64)
    assert !a.test(65)
    assert a.next_set(0) == 0
    assert a.next_set(1) == 63
    assert a.next_set(65) == 200
    assert a.next_set(201) == -1

    a.toggle(63)
    assert !a.test(63)
    assert a.count() == 3

    b.set(64)
    b.set(100)
    b.set(200)
    a.intersect_with(b)
    assert a.count() == 2
    a.union_with(b)
    assert a.count() == 3

    println(a.count() * 100 + a.next_set(65))
    0
}
"#;
    assert_vm_and_native_parity("bits_bitset", src, "400");
}

#[test]
fn std_bytes_str_and_stringbuilder_vm_and_native() {
    let src = r#"
use std.bytes
use std.str

pub fn main() -> i64 {
    var b = Bytes.with_capacity(128)
    b.push_u32_le(0x11223344)
    b.push_u32_be(0x55667788)
    b.push_u64_be(0x0102030405060708)
    assert b.len() == 16
    assert b.read_u32_le(0) == 0x11223344
    assert b.read_u32_be(4) == 0x55667788
    assert b.read_u64_be(8) == 0x0102030405060708

    // Test >64-byte SIMD count_byte & find_byte path
    var big = Bytes.zeroed(100)
    big[10] = 65
    big[45] = 65
    big[99] = 65
    assert count_byte(big, 65) == 3
    assert find_byte_from(big, 65, 0) == 10
    assert find_byte_from(big, 65, 11) == 45
    assert find_byte_from(big, 65, 46) == 99

    assert str_eq("hello", "hello")
    assert !str_eq("hello", "world")
    assert str_cmp("abc", "abd") < 0
    assert str_find("grace stdlib rocks", "stdlib") == 6
    assert str_contains("grace stdlib rocks", "rocks")
    assert str_starts_with("grace_lang", "grace")
    assert str_ends_with("grace_lang", "lang")
    assert str_count_byte("banana", 97) == 3
    assert is_valid_utf8("Grace λ 世界 🚀")
    assert parse_i64_or("  -4209  ", 0) == -4209
    assert parse_i64_or("nope", 77) == 77
    assert str_eq(str_trim("  hi there \n"), "hi there")
    assert str_eq(to_ascii_lower("GrAcE-0.1"), "grace-0.1")
    assert str_eq(to_ascii_upper("GrAcE-0.1"), "GRACE-0.1")
    assert str_eq(i64_to_str(-987654321), "-987654321")

    var sb = StringBuilder.with_capacity(64)
    sb.push_str("v=")
    sb.push_i64(42)
    sb.push_byte(33)
    let out = sb.finish()
    println(out)
    0
}
"#;
    assert_vm_and_native_parity("bytes_str", src, "v=42!");
}

#[test]
fn std_collections_swisstable_deque_heap_vm_and_native() {
    let src = r#"
use std.collections

pub fn main() -> i64 {
    // 1. SSE2 SwissTable HashMap with tombstones & rehashing
    var m = HashMap.new()
    for i in 0..1000 {
        m.insert(i * 7, i * i)
    }
    assert m.len() == 1000
    assert m.get_or(70, -1) == 100
    assert m.get_or(999999, -1) == -1
    for i in 0..500 {
        assert m.remove(i * 7)
    }
    assert m.len() == 500
    assert !m.contains(70)
    assert m.contains(3500)
    // Re-insert over tombstones
    for i in 0..250 {
        m.insert(i * 7, i + 1)
    }
    assert m.len() == 750

    // 2. Keyed SipHash-1-3 SecureMap
    var sm = SecureMap.with_capacity(64)
    for i in 0..100 {
        sm.insert(i, i * 3)
    }
    assert sm.len() == 100
    assert sm.get_or(33, -1) == 99

    // 3. Zero-value-array HashSet
    var hs = HashSet.new()
    for i in 0..200 {
        hs.insert(i % 50)
    }
    assert hs.len() == 50
    assert hs.contains(49)
    assert hs.remove(49)
    assert !hs.contains(49)

    // 4. String-keyed StrMap
    var stm = StrMap.new()
    stm.insert("alpha", 10)
    stm.insert("beta", 20)
    stm.insert("alpha", 15)
    assert stm.len() == 2
    assert stm.get_or("alpha", 0) == 15
    assert stm.get_or("gamma", -1) == -1
    assert stm.remove("beta")
    assert stm.len() == 1

    // 5. Power-of-2 Ring Deque
    var dq = Deque.new()
    for i in 0..40 {
        dq.push_back(i)
    }
    for i in 0..20 {
        assert dq.pop_front() == i
    }
    dq.push_front(999)
    assert dq.peek_front() == 999
    assert dq.peek_back() == 39
    assert dq.pop_front() == 999
    assert dq.pop_back() == 39

    // 6. 4-ary Max-Heap
    var hp = BinaryHeap.new()
    hp.push(14)
    hp.push(99)
    hp.push(3)
    hp.push(77)
    hp.push(99)
    hp.push(42)
    assert hp.peek() == 99
    assert hp.pop() == 99
    assert hp.pop() == 99
    assert hp.pop() == 77
    assert hp.pop() == 42
    assert hp.pop() == 14
    assert hp.pop() == 3
    assert hp.len() == 0

    // 7. Vec helpers
    var v = Vec.with_capacity(5)
    v.push(5)
    v.push(2)
    v.push(9)
    v.push(1)
    assert vec_sum_i64(v) == 17
    assert vec_min_i64(v, 0) == 1
    assert vec_max_i64(v, 0) == 9
    vec_reverse(mut v)
    assert v[0] == 1 && v[3] == 5

    println(m.len() + sm.len() + hs.len() + stm.len())
    0
}
"#;
    assert_vm_and_native_parity("collections", src, "900");
}

#[test]
fn std_sort_pdqsort_adversarial_vm_and_native() {
    let src = r#"
use std.sort

pub fn main() -> i64 {
    // 1. Random LCG array (2000 elements -> triggers BlockQuicksort + Tukey Ninther)
    var a = Vec.with_capacity(2000)
    var st: i64 = 1234567
    for i in 0..2000 {
        st = (st * 1103515245 + 12345) & 2147483647
        a.push(st)
    }
    sort_i64(mut a)
    assert is_sorted_i64(a)
    let mid = a[1000]
    let pos = binary_search_i64(a, mid)
    assert pos >= 0 && a[pos] == mid

    // 2. Descending sort
    sort_i64_desc(mut a)
    assert a[0] >= a[1999]

    // 3. Adversarial inputs: all-equal, sawtooth, reverse
    var eq = Vec.with_capacity(200)
    for i in 0..200 {
        eq.push(7)
    }
    sort_i64(mut eq)
    assert is_sorted_i64(eq)

    var saw = Vec.with_capacity(300)
    for i in 0..300 {
        saw.push(i % 13)
    }
    sort_i64(mut saw)
    assert is_sorted_i64(saw)
    assert lower_bound_i64(saw, 5) < upper_bound_i64(saw, 5)

    // 3b. Signed negative + positive + extreme 64-bit numbers (proves sign-bit MSB radix ordering)
    var neg = Vec.with_capacity(600)
    neg.push(9223372036854775807)
    neg.push(-9223372036854775807)
    neg.push(0)
    neg.push(-1)
    neg.push(1)
    var s2: i64 = 987654321
    for i in 0..595 {
        s2 = (s2 * 1103515245 + 12345) & 2147483647
        neg.push(s2 - 1073741824)
    }
    sort_i64(mut neg)
    assert is_sorted_i64(neg)
    assert neg[0] == -9223372036854775807
    assert neg[599] == 9223372036854775807

    // 4. nth_element
    var nth = Vec.with_capacity(11)
    nth.push(50)
    nth.push(10)
    nth.push(90)
    nth.push(30)
    nth.push(70)
    nth.push(20)
    nth.push(80)
    nth.push(40)
    nth.push(60)
    assert nth_element_i64(mut nth, 4) == 50

    println(a[1999] % 1000 + nth_element_i64(mut nth, 0))
    0
}
"#;
    assert_vm_and_native_parity("sort_pdq", src, "444");
}

#[test]
fn std_hash_and_crypto_official_vectors_vm_and_native() {
    let src = r#"
use std.hash
use std.crypto
use std.enc
use std.str

pub fn main() -> i64 {
    // Official NIST FIPS 180-4 SHA-256 test vectors
    assert str_eq(sha256_str(""), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    assert str_eq(sha256_str("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    assert str_eq(
        sha256_str("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"),
        "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"
    )

    // Official RFC 4231 HMAC-SHA256 Test Case 2
    assert str_eq(
        hmac_sha256_str("Jefe", "what do ya want for nothing?"),
        "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843"
    )

    // Official iSCSI CRC-32C check value for "123456789" == 0xe3069283 (3808858755)
    assert crc32c_str("123456789") == 3808858755

    // Official RFC 8439 Section 2.4.2 ChaCha20 test vector
    let key = hex_decode("000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f")
    let nonce = hex_decode("000000000000004a00000000")
    var msg = Bytes.with_capacity(128)
    msg.push_str("Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it.")
    chacha20_xor(mut msg, key, nonce, 1)
    assert str_eq(
        hex_encode_bytes(msg),
        "6e2e359a2568f98041ba0728dd0d6981e97e7aec1d4360c20a27afccfd9fae0bf91b65c5524733ab8f593dabcd62b3571639d624e65152ab8f530c359f0861d807ca0dbf500d6a6156a38e088a22b65e52bc514d16ccf806818ce91ab77937365af90bbf74a35be6b40b8eedf2785e42874d"
    )
    // Decrypt roundtrip!
    chacha20_xor(mut msg, key, nonce, 1)
    assert str_eq(msg.to_str(), "Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it.")

    // Constant-time equality
    assert ct_eq_str("secret-token", "secret-token")
    assert !ct_eq_str("secret-token", "secret-tokeN")

    // WyHash & SipHash-1-3 deterministic parity across VM & Native!
    let w = wyhash_str("Grace Language Standard Library — WyHash > 20 GB/s!", 42)
    var sb = Bytes.with_capacity(32)
    sb.push_str("untrusted-key-12345")
    let sh = siphash13_bytes(sb, 0x0706050403020100, 0x0f0e0d0c0b0a0908)
    println(w ^ sh)
    0
}
"#;
    // Compute parity between VM and Native automatically; let's assert non-empty & exact match!
    let unit = check_source("hash_crypto", src, None);
    assert!(
        !unit.diags.has_errors(),
        "compile errors:\n{}",
        unit.diags.render_all(&unit.sources, false)
    );
    let mut vm = Vm::new(&unit.ast);
    vm.run_main().expect("VM hash_crypto failed");
    let vm_out = vm.stdout.lock().unwrap().trim().to_string();
    assert!(!vm_out.is_empty());
    assert_vm_and_native_parity("hash_crypto", src, &vm_out);
}

#[test]
fn std_enc_and_json_rfc_vectors_vm_and_native() {
    let src = r#"
use std.enc
use std.json
use std.str

pub fn main() -> i64 {
    // Official RFC 4648 Base64 test vectors
    assert str_eq(base64_encode_str(""), "")
    assert str_eq(base64_encode_str("f"), "Zg==")
    assert str_eq(base64_encode_str("fo"), "Zm8=")
    assert str_eq(base64_encode_str("foo"), "Zm9v")
    assert str_eq(base64_encode_str("foob"), "Zm9vYg==")
    assert str_eq(base64_encode_str("fooba"), "Zm9vYmE=")
    assert str_eq(base64_encode_str("foobar"), "Zm9vYmFy")
    assert str_eq(base64_decode("Zm9vYmFy").to_str(), "foobar")
    // Exercise AVX2 24->32 byte SIMD Base64 encoder (>64 bytes covering full 0..255 spectrum)
    var b64_big = Bytes.zeroed(131)
    for i in 0..131 {
        b64_big[i] = (i * 7 + 13) & 255
    }
    let b64_enc = base64_encode_bytes(b64_big)
    let b64_dec = base64_decode(b64_enc)
    assert b64_dec.len() == 131
    assert b64_dec[0] == 13 && b64_dec[130] == ((130 * 7 + 13) & 255)
    assert str_eq(hex_encode_str("Grace"), "4772616365")
    assert str_eq(hex_decode("4772616365").to_str(), "Grace")

    // Strict RFC 8259 JSON parsing & validation
    assert json_validate("{\"lang\": \"Grace\", \"version\": 1, \"fast\": true, \"items\": [10, 20, 30]}")
    assert !json_validate("{\"bad\": 01}")
    assert !json_validate("[1, 2,]")
    assert !json_validate("\"unterminated")

    let doc = json_parse("{\"lang\": \"Grace\", \"year\": 2026, \"fast\": true, \"nested\": {\"x\": 9}}")
    assert doc.is_valid()
    assert doc.len() == 4
    assert str_eq(doc.get_str("lang"), "Grace")
    assert doc.get_i64("year") == 2026
    assert doc.get_bool("fast")

    let arr = json_parse("[100, \"two\", 300]")
    assert arr.is_valid()
    assert arr.len() == 3
    assert arr.at_i64(0) == 100
    assert str_eq(arr.at_str(1), "two")
    assert arr.at_i64(2) == 300

    assert str_eq(json_minify(" { \"a\" : [ 1 , 2 ] } "), "{\"a\":[1,2]}")
    var v = Vec.with_capacity(3)
    v.push(7)
    v.push(-3)
    v.push(42)
    let j = json_stringify_i64_vec(v)
    println(j)
    0
}
"#;
    assert_vm_and_native_parity("enc_json", src, "[7,-3,42]");
}

#[test]
fn std_rand_sync_fs_time_test_vm_and_native() {
    let tmp = std::env::temp_dir().join(format!("grace_std_fs_{}.txt", std::process::id()));
    let tmp_str = tmp.to_string_lossy().replace('\\', "/");
    let src = format!(
        r#"
use std.rand
use std.sync
use std.fs
use std.time
use std.test
use std.str

pub fn main() -> i64 with fs.Read + fs.Write {{
    // Deterministic Xoshiro256++ PRNG
    var rng = Rng.seeded(42)
    let a = rng.next_i64()
    let b = rng.range(10, 20)
    assert_le_i64(10, b)
    assert_lt_i64(b, 20)
    assert_eq_i64(splitmix64(0), splitmix64(0))

    // Atomics
    let atom = AtomicI64.new(100)
    assert_eq_i64(atom.load(), 100)
    assert_eq_i64(atomic_inc(atom), 100)
    assert_eq_i64(atom.load(), 101)
    assert_true(atom.cas(101, 200))
    assert_false(atom.cas(101, 300))
    assert_eq_i64(atom.load(), 200)

    // Monotonic time
    let t0 = monotonic_now_ns()
    let t1 = monotonic_now_ns()
    assert_le_i64(t0, t1)

    // Capability-gated FS roundtrip
    assert_true(fs_write_text("{tmp_str}", "Grace Stdlib OK"))
    assert_true(fs_exists("{tmp_str}"))
    assert_eq_i64(fs_file_size("{tmp_str}"), 15)
    assert_true(str_eq(fs_read_text("{tmp_str}"), "Grace Stdlib OK"))
    assert_true(fs_remove("{tmp_str}"))
    assert_false(fs_exists("{tmp_str}"))

    println(a ^ atom.load())
    0
}}
"#
    );
    let unit = check_source("rand_sync_fs", &src, None);
    assert!(
        !unit.diags.has_errors(),
        "compile errors:\n{}",
        unit.diags.render_all(&unit.sources, false)
    );
    let mut vm = Vm::new(&unit.ast);
    vm.run_main().expect("VM rand_sync_fs failed");
    let vm_out = vm.stdout.lock().unwrap().trim().to_string();
    assert!(!vm_out.is_empty());
    assert_vm_and_native_parity("rand_sync_fs", &src, &vm_out);
}

#[test]
fn unified_view_dsl_html_and_native_ui_vm_and_native() {
    let src = r#"
use std.web
use std.str

fn static_banner() -> str {
    html {
        header#top.bar.sticky {
            span.brand { "grace" }
            br
        }
    }
}

fn nav_link(href: str, label: str, active: bool) -> str {
    html {
        let extra = if active { "active" } else { "" }
        a.nav-item(href: href, class: extra) { {label} }
    }
}

fn render_page(user: str, items_n: i64, busy: bool) -> str {
    html {
        @static_banner()
        section#main.band {
            h1 { "hi " {user} }
            p(title: user) { "escaped: $user" }
            nav {
                @nav_link("./spec", "spec", true)
                @nav_link("./std", "std", false)
            }
            ul.list {
                for i in 0..items_n {
                    li(data-idx: i) { "row-" {i} }
                }
            }
            button.cta(type: "button", disabled: busy, hidden) { "go" }
            input(type: "range", min: -2, max: 10, value: 4)
            island.hero(name: "demo", wasm: "./demo.wasm", trigger: "load", props: "1") {
                canvas(width: 640, height: 320)
            }
            @code("fn f() -> i64 { 1 }")
            @raw("<em>ok</em>")
        }
    }
}

fn status_badge(label: str) -> UiNode {
    ui {
        Badge#status.pill(tone: "ok") { {label} }
    }
}

fn counter_ui(count: i64, locked: bool) -> UiNode {
    ui {
        VStack#root.panel(gap: 12, padding: 20) {
            Text.title { "count: $count" }
            HStack(gap: 8) {
                Button#inc-btn.primary(on_click: "inc", disabled: locked) { "+" }
                if count > 0 {
                    @status_badge("active")
                }
            }
            for i in 0..count {
                Row(key: i) { "item-" {i} }
            }
        }
    }
}

pub fn main() -> i64 {
    let evil = "<script>\"x\"&'y'</script>"
    let page = render_page(evil, 3, true)
    assert str_contains(page, "<header id=\"top\" class=\"bar sticky\"><span class=\"brand\">grace</span><br></header>")
    assert str_contains(page, "<h1>hi &lt;script&gt;&quot;x&quot;&amp;&#39;y&#39;&lt;/script&gt;</h1>")
    assert str_contains(page, "title=\"&lt;script&gt;&quot;x&quot;&amp;&#39;y&#39;&lt;/script&gt;\"")
    assert str_contains(page, "<a class=\"nav-item active\" href=\"./spec\">spec</a>")
    assert str_contains(page, "<a class=\"nav-item\" href=\"./std\">std</a>")
    assert str_contains(page, "<li data-idx=\"0\">row-0</li><li data-idx=\"1\">row-1</li><li data-idx=\"2\">row-2</li>")
    assert str_contains(page, "<button class=\"cta\" type=\"button\" disabled hidden>go</button>")
    assert str_contains(page, "<input type=\"range\" min=\"-2\" max=\"10\" value=\"4\">")
    assert str_contains(page, "<grace-island class=\"hero\" data-island=\"demo\" data-wasm=\"./demo.wasm\" data-trigger=\"load\" data-props=\"1\"><canvas width=\"640\" height=\"320\"></canvas></grace-island>")
    assert str_contains(page, "<pre class=\"gr-code\"><code>")
    assert str_contains(page, "<em>ok</em>")

    // Verify false boolean attribute is omitted cleanly
    let page_idle = render_page("ada", 1, false)
    assert !str_contains(page_idle, " disabled")

    // Verify unified `ui { ... }` native widget tree & structural diffing
    let u1 = counter_ui(2, false)
    let u2 = counter_ui(2, false)
    let u3 = counter_ui(3, true)
    assert str_eq(u1.tag(), "VStack")
    assert str_eq(u1.id(), "root")
    assert str_eq(u1.class(), "panel")
    assert str_eq(u1.prop("gap"), "12")
    assert u1.has_prop("padding")
    assert u1.child_count() == 4
    let btn = u1.find_id("inc-btn")
    assert str_eq(btn.tag(), "Button")
    assert str_eq(btn.prop("on_click"), "inc")
    assert !btn.has_prop("disabled")
    assert str_eq(btn.text(), "+")
    let badge = u1.find_id("status")
    assert str_eq(badge.tag(), "Badge")
    assert str_eq(badge.text(), "active")
    assert u1.diff_count(u2) == 0
    assert u1.diff_count(u3) > 0
    assert str_contains(u1.to_json(), "\"tag\":\"VStack\"")
    assert str_contains(u1.to_html(), "<VStack id=\"root\" class=\"panel\" gap=\"12\" padding=\"20\">")

    let btn3 = u3.find_id("inc-btn")
    assert btn3.has_prop("disabled")
    println(u1.to_json())
    0
}
"#;
    let unit = check_source("unified_view_dsl", src, None);
    assert!(
        !unit.diags.has_errors(),
        "compile errors:\n{}",
        unit.diags.render_all(&unit.sources, false)
    );
    // Verify pure-static `static_banner()` folds to a zero-alloc .rodata constant in LLVM IR!
    let mut cg = LlvmCodegen::new(&unit.proofs);
    let ir = cg.emit_module(&unit.ast);
    let banner_fn = ir
        .split("static_banner(")
        .nth(1)
        .and_then(|s| s.split("\n}\n").next())
        .expect("static_banner in LLVM IR");
    assert!(
        !banner_fn.contains("grace_html_with_capacity"),
        "pure-static html block should fold to .rodata constant with zero allocation:\n{banner_fn}"
    );

    let mut vm = Vm::new(&unit.ast);
    vm.run_main().expect("VM unified_view_dsl failed");
    let vm_out = vm.stdout.lock().unwrap().trim().to_string();
    assert_vm_and_native_parity("unified_view_dsl", src, &vm_out);
}

#[test]
fn view_dsl_rejects_void_html_children_and_formats_cleanly() {
    let bad = r#"
fn oops() -> str {
    html {
        br { "illegal child" }
    }
}
"#;
    let unit = check_source("void_err", bad, None);
    assert!(
        unit.diags.has_errors(),
        "expected void_html_children compile error"
    );
    assert!(unit.diags.diags.iter().any(|d| d.code == "void_html_children"));

    let good = r#"fn card(title: str) -> UiNode {
    ui {
        VStack#card.surface(gap: 8) {
            Text.h2 { {title} }
            Button(on_click: "open") { "Open" }
        }
    }
}
"#;
    let u1 = check_source("fmt1", good, None);
    assert!(!u1.diags.has_errors());
    let formatted1 = grace::fmt::format_source(&u1.ast);
    let u2 = check_source("fmt2", &formatted1, None);
    assert!(!u2.diags.has_errors(), "formatted source failed check:\n{formatted1}");
    let formatted2 = grace::fmt::format_source(&u2.ast);
    assert_eq!(formatted1, formatted2, "formatter must be idempotent on view DSL");
    assert!(formatted1.contains("VStack#card.surface(gap: 8)"));
}
