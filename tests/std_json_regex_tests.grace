// tests/std_json_regex_tests.grace — Exhaustive Pure-Grace Test Suite for
// `std.json_pure` and `std.regex_pure` (ZERO C JSON / ZERO POSIX regex.h).

use std.str
use std.math
use std.time
use std.json_pure
use std.json_pure.{PureJsonDoc, PureJsonBuilder}
use std.regex_pure
use std.regex_pure.{PureRegex, RegexMatch}
use std.regex.{Regex}
use std.json.{JsonDoc}

// Helper that allocates a JSON string dynamically and drops it on return,
// verifying that `PureJsonDoc` owns its backing bytes cleanly (no dangling ptr).
fn parse_owned_dynamic_json() -> PureJsonDoc {
    let part1 = "{\"owner\":\"grace-"
    let part2 = "pure\",\"nums\":[10,20,30],\"nested\":{\"ok\":true}}"
    let dynamic_str = str.concat(part1, part2)
    PureJsonDoc.parse(dynamic_str)
}

// ===========================================================================
// 1. `std.json_pure` — Core Drop-In Compatibility, Owned Lifetime & Paths
// ===========================================================================

test "json_pure: drop-in parsing, root kinds, scalars, arrays, objects, and paths" {
    let raw = "{\"name\":\"grace\",\"version\":1,\"fast\":true,\"pi\":3.14,\"empty\":null,\"nums\":[10,20,30]}"
    assert(json_pure.validate(raw))
    let doc = PureJsonDoc.parse(raw)
    assert(doc.is_valid())
    assert(doc.error_msg() == "")
    assert(doc.error_offset() == -1)
    assert(doc.root_kind() == 6) // object
    assert(doc.len() == 6)
    assert(doc.count_nodes() > 6)

    assert(doc.has_key("name"))
    assert(!doc.has_key("missing"))
    assert(doc.get_str("name") == "grace")
    assert(doc.get_i64("version") == 1)
    assert(doc.get_bool("fast"))
    assert(doc.get_f64("pi") > 3.139 && doc.get_f64("pi") < 3.141)
    assert(doc.get_f64("version") == 1.0)
    assert(doc.get_str("missing") == "")
    assert(doc.get_i64("missing") == 0)
    assert(!doc.get_bool("missing"))

    // Top-level keys() preserves document order
    let ks = doc.keys()
    assert(ks.len() == 6)
    assert(ks.get(0) == "name")
    assert(ks.get(1) == "version")
    assert(ks.get(5) == "nums")

    // Path queries
    assert(doc.has_path("nums.2"))
    assert(!doc.has_path("nums.3"))
    assert(doc.get_path("name") == "grace")
    assert(doc.get_path("version") == "1")
    assert(doc.get_path("fast") == "true")
    assert(doc.get_path("empty") == "null")
    assert(doc.get_path("pi") == "3.14")
    assert(doc.get_path_i64("nums.1") == 20)
    assert(doc.get_path_f64("pi") > 3.139 && doc.get_path_f64("pi") < 3.141)
    assert(doc.get_path_bool("fast"))
    assert(doc.path_len("nums") == 3)
    assert(doc.path_kind("empty") == 0)
    assert(doc.path_kind("fast") == 1)
    assert(doc.path_kind("version") == 2)
    assert(doc.path_kind("pi") == 3)
    assert(doc.path_kind("name") == 4)
    assert(doc.path_kind("nums") == 5)
    assert(doc.path_kind("nope") == -1)

    // Root array accessors
    let arr = json_pure.parse("[42, -7, 2.5, true, false, \"hello\", null]")
    assert(arr.is_valid())
    assert(arr.root_kind() == 5)
    assert(arr.len() == 7)
    assert(arr.at_i64(0) == 42)
    assert(arr.at_i64(1) == -7)
    assert(arr.at_f64(2) == 2.5)
    assert(arr.at_f64(0) == 42.0)
    assert(arr.at_bool(3))
    assert(!arr.at_bool(4))
    assert(arr.at_str(5) == "hello")
    assert(arr.at_str(99) == "")
    assert(arr.at_i64(-1) == 0)

    // Scalar root documents
    assert(PureJsonDoc.parse("null").root_kind() == 0)
    assert(PureJsonDoc.parse("true").root_kind() == 1)
    assert(PureJsonDoc.parse("123").root_kind() == 2)
    assert(PureJsonDoc.parse("1.5").root_kind() == 3)
    assert(PureJsonDoc.parse("\"ok\"").root_kind() == 4)

    // Owned source lifetime safety (dynamic string freed inside helper!)
    let owned = parse_owned_dynamic_json()
    assert(owned.is_valid())
    assert(owned.get_str("owner") == "grace-pure")
    assert(owned.get_path_i64("nums.2") == 30)
    assert(owned.get_path_bool("nested.ok"))
}

// ===========================================================================
// 2. `std.json_pure` — Escapes, SIMD Strings & UTF-16 Surrogate Pairs
// ===========================================================================

test "json_pure: full RFC 8259 string escapes, UTF-16 surrogate pairs, and escaped keys" {
    let s = "{\"esc\":\"\\\"\\\\\\/\\b\\f\\n\\r\\t\",\"bmp\":\"\\u0041\\u00e9\\u20AC\\u4E2D\",\"emoji\":\"\\uD83D\\uDE00\\uD834\\uDD1E\\uD83D\\uDE80\",\"\\u006b\\u0065\\u0079\":77,\"long_clean\":\"abcdefghijklmnopqrstuvwxyz0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789!\"}"
    let doc = PureJsonDoc.parse(s)
    assert(doc.is_valid())

    let esc = doc.get_str("esc")
    assert(str.len(esc) == 8)
    assert(esc[0] == 34)  // "
    assert(esc[1] == 92)  // \
    assert(esc[2] == 47)  // /
    assert(esc[3] == 8)   // \b
    assert(esc[4] == 12)  // \f
    assert(esc[5] == 10)  // \n
    assert(esc[6] == 13)  // \r
    assert(esc[7] == 9)   // \t

    // BMP unicode escapes: 'A' (1B) + 'é' (2B: C3 A9) + '€' (3B: E2 82 AC) + '中' (3B: E4 B8 AD)
    let bmp = doc.get_str("bmp")
    assert(bmp == "Aé€中")
    assert(str.len(bmp) == 9)

    // UTF-16 surrogate pairs -> exact 4-byte UTF-8!
    // \uD83D\uDE00 = U+1F600 (😀: F0 9F 98 80)
    // \uD834\uDD1E = U+1D11E (𝄞: F0 9D 84 9E)
    // \uD83D\uDE80 = U+1F680 (🚀: F0 9F 9A 80)
    let emo = doc.get_str("emoji")
    assert(str.len(emo) == 12)
    assert(emo == "😀𝄞🚀")
    assert(emo[0] == 0xF0 && emo[1] == 0x9F && emo[2] == 0x98 && emo[3] == 0x80)
    assert(emo[4] == 0xF0 && emo[5] == 0x9D && emo[6] == 0x84 && emo[7] == 0x9E)
    assert(emo[8] == 0xF0 && emo[9] == 0x9F && emo[10] == 0x9A && emo[11] == 0x80)
    assert(str.is_valid_utf8(emo))

    // Escaped object key lookup works seamlessly!
    assert(doc.has_key("key"))
    assert(doc.get_i64("key") == 77)

    // Long (> 64 bytes) clean SIMD-scanned string
    assert(doc.get_str("long_clean") == "abcdefghijklmnopqrstuvwxyz0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789!")

    // Lone / invalid surrogates strictly rejected
    let bad_hi = PureJsonDoc.parse("\"\\uD83D\"")
    assert(!bad_hi.is_valid())
    assert(str.contains(bad_hi.error_msg(), "surrogate"))

    let bad_lo = PureJsonDoc.parse("\"\\uDE00\"")
    assert(!bad_lo.is_valid())
    assert(str.contains(bad_lo.error_msg(), "surrogate"))

    let bad_pair = PureJsonDoc.parse("\"\\uD83D\\u0041\"")
    assert(!bad_pair.is_valid())
    assert(str.contains(bad_pair.error_msg(), "surrogate"))
}

// ===========================================================================
// 3. `std.json_pure` — Full 64-Bit Integers, Exact Floats & Strict Rejection
// ===========================================================================

test "json_pure: full int64 range, scientific floats, and strict RFC 8259 rejection" {
    let nums_json = "{\"zero\":0,\"nzero\":-0,\"i59max\":576460752303423487,\"i59min\":-576460752303423488,\"bigpos\":576460752303423488,\"imax\":9223372036854775807,\"imin\":-9223372036854775808,\"huge\":9223372036854775808,\"sci\":6.02214076e+23,\"tiny\":1.25e-10,\"negf\":-42.75}"
    let doc = PureJsonDoc.parse(nums_json)
    assert(doc.is_valid())
    assert(doc.get_i64("zero") == 0)
    assert(doc.get_i64("nzero") == 0)
    assert(doc.get_i64("i59max") == 576460752303423487)
    assert(doc.get_i64("i59min") == -576460752303423488)
    assert(doc.get_i64("bigpos") == 576460752303423488)
    assert(doc.get_i64("imax") == 9223372036854775807)
    assert(doc.get_i64("imin") == -9223372036854775807 - 1)
    assert(doc.path_kind("imax") == 2)
    assert(doc.path_kind("imin") == 2)
    // Beyond i64::MAX promotes cleanly to f64
    assert(doc.path_kind("huge") == 3)
    assert(doc.get_f64("huge") > 9.22e18)
    assert(doc.get_f64("sci") > 6.022e23 && doc.get_f64("sci") < 6.023e23)
    assert(doc.get_f64("tiny") > 1.24e-10 && doc.get_f64("tiny") < 1.26e-10)
    assert(doc.get_f64("negf") == -42.75)

    // Strict RFC 8259 rejections + actionable diagnostics
    let bad_empty = PureJsonDoc.parse("   \t\r\n")
    assert(!bad_empty.is_valid())
    assert(str.len(bad_empty.error_msg()) > 0)
    assert(bad_empty.error_offset() == 6)

    let bad_trail = PureJsonDoc.parse("{\"a\":1} garbage")
    assert(!bad_trail.is_valid())
    assert(bad_trail.error_offset() == 8)
    assert(str.contains(bad_trail.error_msg(), "trailing"))

    assert(!json_pure.validate("01"))
    assert(!json_pure.validate("-01"))
    assert(!json_pure.validate("00"))
    assert(!json_pure.validate("+1"))
    assert(!json_pure.validate(".5"))
    assert(!json_pure.validate("1."))
    assert(!json_pure.validate("1e"))
    assert(!json_pure.validate("1e+"))
    assert(!json_pure.validate("-"))
    assert(!json_pure.validate("-.5"))
    assert(!json_pure.validate("[1,]"))
    assert(!json_pure.validate("{\"a\":1,}"))
    assert(!json_pure.validate("{1:2}"))
    assert(!json_pure.validate("{\"a\" 1}"))
    assert(!json_pure.validate("[1 2]"))
    assert(!json_pure.validate("[1, 2}"))
    assert(!json_pure.validate("{\"a\":1"))
    assert(!json_pure.validate("\"unterminated"))
    assert(!json_pure.validate("\"bad\\escape\""))
    assert(!json_pure.validate("\"bad\\u123G\""))
    assert(!json_pure.validate("\"raw\nnewline\""))
    assert(!json_pure.validate("\"raw\ttab\""))
    assert(!json_pure.validate("tru"))
    assert(!json_pure.validate("True"))
    assert(!json_pure.validate("NaN"))
    assert(!json_pure.validate("Infinity"))

    // Max nesting depth guard: 512 succeeds, 513 fails cleanly
    var d512 = StringBuilder.with_capacity(1100)
    var i: i64 = 0
    while i < 512 { d512.push_byte(91); i += 1 }
    i = 0
    while i < 512 { d512.push_byte(93); i += 1 }
    assert(json_pure.validate(d512.finish()))

    var d513 = StringBuilder.with_capacity(1100)
    i = 0
    while i < 513 { d513.push_byte(91); i += 1 }
    i = 0
    while i < 513 { d513.push_byte(93); i += 1 }
    let bad_depth = PureJsonDoc.parse(d513.finish())
    assert(!bad_depth.is_valid())
    assert(str.contains(bad_depth.error_msg(), "512"))
}

// ===========================================================================
// 4. `std.json_pure` — Lazy Large-Object Index (> 16 keys), Builder & Pretty
// ===========================================================================

test "json_pure: lazy large-object O(1) index, JsonBuilder, minify, and pretty-printing" {
    // Build a 150-key root object + 40-key nested object via PureJsonBuilder
    var jb = json_pure.builder()
    jb.begin_obj()
    var i: i64 = 0
    while i < 150 {
        jb.kv_i64(str.concat("k_", str.from_i64(i)), i * 17)
        i += 1
    }
    jb.key("nested")
    jb.begin_obj()
    i = 0
    while i < 40 {
        jb.kv_str(str.concat("m_", str.from_i64(i)), str.concat("val_", str.from_i64(i)))
        i += 1
    }
    jb.end_obj()
    jb.end_obj()

    let built = jb.finish()
    let doc = PureJsonDoc.parse(built)
    assert(doc.is_valid())
    assert(doc.len() == 151)
    assert(doc.keys().len() == 151)
    assert(doc.path_keys("nested").len() == 40)

    // Verify all 150 root keys + all 40 nested keys via lazy hash index
    i = 0
    while i < 150 {
        let k = str.concat("k_", str.from_i64(i))
        assert(doc.has_key(k))
        assert(doc.get_i64(k) == i * 17)
        i += 1
    }
    assert(!doc.has_key("k_999"))
    i = 0
    while i < 40 {
        let p = str.concat("nested.m_", str.from_i64(i))
        assert(doc.has_path(p))
        assert(doc.get_path(p) == str.concat("val_", str.from_i64(i)))
        i += 1
    }
    assert(!doc.has_path("nested.m_99"))

    // Builder full method coverage (incl. raw, floats, NaN/Inf -> null, pretty)
    var b2 = PureJsonBuilder.with_capacity(64)
    b2.begin_obj()
    b2.kv_str("msg", "hello \"grace\"\nline2")
    b2.kv_i64("code", 200)
    b2.kv_f64("score", 9.5)
    b2.kv_f64("nan_safe", math.f64_from_bits(0x7FF8000000000000))
    b2.kv_bool("active", true)
    b2.kv_null("err")
    b2.kv_raw("raw_obj", "{\"x\":1}")
    b2.key("arr")
    b2.begin_arr()
    b2.push_str("a")
    b2.push_i64(2)
    b2.push_f64(3.5)
    b2.push_bool(false)
    b2.push_null()
    b2.push_raw("[7,8]")
    b2.end_arr()
    b2.key("empty_obj")
    b2.begin_obj()
    b2.end_obj()
    b2.key("empty_arr")
    b2.begin_arr()
    b2.end_arr()
    b2.end_obj()

    let compact = b2.finish()
    assert(json_pure.validate(compact))
    let pdoc = PureJsonDoc.parse(compact)
    assert(pdoc.is_valid())
    assert(pdoc.get_str("msg") == "hello \"grace\"\nline2")
    assert(pdoc.path_kind("nan_safe") == 0) // NaN serialized safely as null
    assert(pdoc.get_path_i64("raw_obj.x") == 1)
    assert(pdoc.get_path_i64("arr.5.1") == 8)

    // Pretty-printing & minify round-trip
    let pretty_s = b2.pretty(2)
    assert(str.contains(pretty_s, "\n  \"msg\": \"hello \\\"grace\\\"\\nline2\",\n"))
    assert(str.contains(pretty_s, "\"empty_obj\": {},"))
    assert(str.contains(pretty_s, "\"empty_arr\": []"))
    assert(json_pure.validate(pretty_s))
    assert(json_pure.minify(pretty_s) == compact)
    assert(PureJsonDoc.parse(pretty_s).to_json() == compact)
    assert(json_pure.pretty("{\"a\":[1,2],\"b\":{}}", 2) == "{\n  \"a\": [\n    1,\n    2\n  ],\n  \"b\": {}\n}")

    // stringify_i64_vec
    var v = Vec.new()
    v.push(-5); v.push(0); v.push(42)
    assert(json_pure.stringify_i64_vec(v) == "[-5,0,42]")
}

// ===========================================================================
// 5. `std.regex_pure` — Drop-In API, Captures, Unlimited Groups & Backrefs
// ===========================================================================

test "regex_pure: drop-in API, single-pass captures, unlimited groups (>15), and backrefs" {
    let re = PureRegex.compile("([a-z]+)=([0-9]+)")
    assert(re.is_valid())
    assert(re.error_msg() == "")
    assert(re.group_count() == 2)
    assert(re.is_match("port=8080"))
    assert(!re.is_match("port=abc"))
    assert(re.find("x=1 y=22") == "x=1")
    assert(re.find_start("  k=99") == 2)
    assert(re.find_end("  k=99") == 6)
    assert(re.group("port=8080", 0) == "port=8080")
    assert(re.group("port=8080", 1) == "port")
    assert(re.group("port=8080", 2) == "8080")

    // Single-pass RegexMatch captures()
    let m = re.captures("  host=12345  ")
    assert(m.matched())
    assert(m.start() == 2)
    assert(m.end() == 12)
    assert(m.group(0) == "host=12345")
    assert(m.group(1) == "host")
    assert(m.group_start(1) == 2)
    assert(m.group_end(1) == 6)
    assert(m.group(2) == "12345")
    assert(m.group_start(2) == 7)
    assert(m.group_end(2) == 12)

    let no_m = re.captures("no-match-here")
    assert(!no_m.matched())
    assert(no_m.start() == -1)
    assert(no_m.end() == -1)
    assert(no_m.group(0) == "")

    // find_all & replace_all & top-level helpers
    let all = re.find_all("a=1 b=22 c=333")
    assert(all.len() == 3)
    assert(all.get(0) == "a=1")
    assert(all.get(1) == "b=22")
    assert(all.get(2) == "c=333")
    assert(re.replace_all("a=1 b=2", "X") == "X X")
    assert(regex_pure.is_match("^grace-[0-9]+$", "grace-42"))
    assert(!regex_pure.is_match("^grace-[0-9]+$", "xgrace-42"))
    assert(regex_pure.find("[0-9]+", "v12.34") == "12")
    assert(regex_pure.replace_all("[0-9]+", "v1.2.3", "#") == "v#.#.#")

    // Replacement backreferences ($0, $1..$9, ${N}, $$)
    assert(re.replace_all("a=1 b=22", "\$2:\$1") == "1:a 22:b")
    assert(regex_pure.replace_all("[0-9]+", "pay 42 or 7", "\$\$\$0") == "pay \$42 or \$7")
    assert(regex_pure.replace_all("([a-z]+)", "ab cd", "\${1}_ok") == "ab_ok cd_ok")

    // Unlimited capture groups: 20 groups (well beyond old POSIX 15-group cap!)
    let re20 = PureRegex.compile("(a)(b)(c)(d)(e)(f)(g)(h)(i)(j)(k)(l)(m)(n)(o)(p)(q)(r)(s)(t)")
    assert(re20.is_valid())
    assert(re20.group_count() == 20)
    let m20 = re20.captures("abcdefghijklmnopqrst")
    assert(m20.matched())
    assert(m20.group(1) == "a")
    assert(m20.group(16) == "p")
    assert(m20.group(20) == "t")
    assert(re20.replace_all("abcdefghijklmnopqrst", "\${20}-\${16}-\$1") == "t-p-a")

    // Non-capturing groups + optional unmatched group
    let url_re = PureRegex.compile("(?:https?)://([^/]+)(/.*)?")
    assert(url_re.is_valid())
    assert(url_re.group_count() == 2)
    let u1 = url_re.captures("https://grace.dev/docs")
    assert(u1.matched())
    assert(u1.group(1) == "grace.dev")
    assert(u1.group(2) == "/docs")
    let u2 = url_re.captures("http://grace.dev")
    assert(u2.matched())
    assert(u2.group(1) == "grace.dev")
    assert(u2.group(2) == "")
    assert(u2.group_start(2) == -1)
}

// ===========================================================================
// 6. `std.regex_pure` — Greedy vs Non-Greedy, Classes, POSIX, Anchors, Flags
// ===========================================================================

test "regex_pure: greedy vs non-greedy, shorthands, POSIX classes, boundaries, flags, and split" {
    // Greedy vs non-greedy quantifiers
    assert(regex_pure.find("<.*>", "<a><b><c>") == "<a><b><c>")
    assert(regex_pure.find("<.*?>", "<a><b><c>") == "<a>")
    assert(regex_pure.find("a+", "aaaa") == "aaaa")
    assert(regex_pure.find("a+?", "aaaa") == "a")
    assert(regex_pure.find("a?", "a") == "a")
    assert(regex_pure.find("a??", "a") == "")
    assert(regex_pure.find("a{2,4}", "aaaaa") == "aaaa")
    assert(regex_pure.find("a{2,4}?", "aaaaa") == "aa")
    assert(regex_pure.find("a{3}", "aaaaa") == "aaa")
    assert(regex_pure.find("a{2,}", "aaaaa") == "aaaaa")
    assert(regex_pure.find("a{2,}?", "aaaaa") == "aa")

    // Alternation leftmost-first priority
    assert(regex_pure.find("foo|foobar", "foobar") == "foo")
    assert(regex_pure.find("foobar|foo", "foobar") == "foobar")

    // Shorthands & character classes (including inside [...])
    assert(regex_pure.find("\\d+", "abc123def") == "123")
    assert(regex_pure.find("\\D+", "123abc456") == "abc")
    assert(regex_pure.find("\\w+", "  grace_2026! ") == "grace_2026")
    assert(regex_pure.find("\\W+", "abc---def") == "---")
    assert(regex_pure.find("\\s+", "a \t\n b") == " \t\n ")
    assert(regex_pure.find("\\S+", "  hello  ") == "hello")
    assert(regex_pure.find("[\\d_]+", "x=1_000_000;") == "1_000_000")
    assert(regex_pure.is_match("^[]a]+$", "]a]"))
    assert(regex_pure.is_match("^[-a]+$", "-a-"))
    assert(regex_pure.is_match("^[a-]+$", "a-a"))
    assert(regex_pure.is_match("^\\x41\\x42$", "AB"))

    // POSIX character classes
    assert(regex_pure.find("[[:alpha:]]+", "123Hello456") == "Hello")
    assert(regex_pure.find("[[:xdigit:]]+", "zz0xDEADBEEF!!") == "0")
    assert(regex_pure.find("0x[[:xdigit:]]+", "zz0xDEADBEEF!!") == "0xDEADBEEF")
    assert(regex_pure.find("[[:upper:]]+", "abcXYZdef") == "XYZ")
    assert(regex_pure.find("[[:lower:]]+", "ABCxyzDEF") == "xyz")
    assert(regex_pure.find("[[:punct:]]+", "hello!?.world") == "!?.")
    assert(regex_pure.find("[^[:digit:]]+", "123abc456") == "abc")

    // Word boundaries \b and \B
    assert(regex_pure.is_match("\\bcat\\b", "the cat sat"))
    assert(!regex_pure.is_match("\\bcat\\b", "concatenate"))
    assert(regex_pure.is_match("\\Bcat\\B", "concatenate"))
    assert(!regex_pure.is_match("\\Bcat\\B", "the cat sat"))

    // Inline & scoped flags: (?i), (?-i), (?m), (?s)
    assert(regex_pure.is_match("(?i)grace", "GrAcE"))
    assert(regex_pure.is_match("(?i)^[a-z]+$", "HeLLoWoRLd"))
    assert(regex_pure.is_match("(?i:abc)def", "ABCdef"))
    assert(!regex_pure.is_match("(?i:abc)def", "ABCDEF"))
    assert(regex_pure.is_match("(?i)a(?-i)b", "Ab"))
    assert(!regex_pure.is_match("(?i)a(?-i)b", "AB"))

    let ml = PureRegex.compile("(?m)^line[0-9]+")
    let ml_hits = ml.find_all("hdr\nline1\nskip\nline2\nline3")
    assert(ml_hits.len() == 3)
    assert(ml_hits.get(0) == "line1")
    assert(ml_hits.get(2) == "line3")

    assert(!regex_pure.is_match("a.b", "a\nb"))
    assert(regex_pure.is_match("(?s)a.b", "a\nb"))

    // split()
    let sp1 = regex_pure.split("\\s*,\\s*", "alpha, beta , gamma,  delta")
    assert(sp1.len() == 4)
    assert(sp1.get(0) == "alpha")
    assert(sp1.get(1) == "beta")
    assert(sp1.get(2) == "gamma")
    assert(sp1.get(3) == "delta")

    let sp2 = regex_pure.split(",", "a,b,")
    assert(sp2.len() == 3)
    assert(sp2.get(0) == "a")
    assert(sp2.get(1) == "b")
    assert(sp2.get(2) == "")

    let sp3 = regex_pure.split(",", "")
    assert(sp3.len() == 1)
    assert(sp3.get(0) == "")
}

// ===========================================================================
// 7. `std.regex_pure` — ReDoS Linear-Time Proof, Prefix Scan & Error Handling
// ===========================================================================

test "regex_pure: ReDoS immunity (< 1ms on pathological input), prefix fast-path, and error diagnostics" {
    // Classic catastrophic backtracking bomb: "(a+)+b" on 30 'a's + 'c'
    // Backtracking engines do O(2^30) (~10^9 steps, >10 seconds); PikeVM is O(N*M)!
    let evil = PureRegex.compile("(a+)+b")
    assert(evil.is_valid())
    let t0 = time.now_ns()
    assert(!evil.is_match("aaaaaaaaaaaaaaaaaaaaaaaaaaaaac"))
    let elapsed_ns = time.now_ns() - t0
    // Must complete in well under 1 millisecond (allow generous 5ms ceiling for CI jitter,
    // while checking typical speed)
    assert(elapsed_ns < 5_000_000)

    // Even harder 100-char ReDoS input (2^100 on backtracking engines!)
    let s100 = str.concat(str.repeat("a", 100), "c")
    let t1 = time.now_ns()
    assert(!evil.is_match(s100))
    assert(evil.find(s100) == "")
    let elapsed100_ns = time.now_ns() - t1
    assert(elapsed100_ns < 10_000_000)

    // Nullable nested loops (must never infinite-loop!)
    let null_re = PureRegex.compile("(a*)*b")
    assert(null_re.is_valid())
    assert(!null_re.is_match("aaaaaaaaaaaaaaaaaaaaac"))
    assert(null_re.is_match("aaaaab"))
    let empty_loop = PureRegex.compile("(?:|a)*b")
    assert(empty_loop.is_valid())
    assert(empty_loop.find("aaab") == "aaab")

    // Literal-prefix SIMD fast-forward over a 10KB haystack
    let hay = str.concat(str.repeat("x", 10000), "NEEDLE_98765_tail")
    let pfx_re = PureRegex.compile("NEEDLE_([0-9]+)")
    assert(pfx_re.is_valid())
    let pm = pfx_re.captures(hay)
    assert(pm.matched())
    assert(pm.start() == 10000)
    assert(pm.group(1) == "98765")

    // Invalid regex patterns rejected cleanly with descriptive error_msg()
    let e1 = PureRegex.compile("(unclosed")
    assert(!e1.is_valid())
    assert(str.len(e1.error_msg()) > 0)
    assert(!e1.is_match("unclosed"))

    let e2 = PureRegex.compile("unmatched)")
    assert(!e2.is_valid())
    assert(str.len(e2.error_msg()) > 0)

    let e3 = PureRegex.compile("[unclosed")
    assert(!e3.is_valid())
    assert(str.len(e3.error_msg()) > 0)

    let e4 = PureRegex.compile("[z-a]")
    assert(!e4.is_valid())
    assert(str.len(e4.error_msg()) > 0)

    let e5 = PureRegex.compile("*leading")
    assert(!e5.is_valid())
    assert(str.len(e5.error_msg()) > 0)

    let e6 = PureRegex.compile("a**")
    assert(!e6.is_valid())
    assert(str.len(e6.error_msg()) > 0)

    let e7 = PureRegex.compile("a{5,2}")
    assert(!e7.is_valid())
    assert(str.len(e7.error_msg()) > 0)

    let e8 = PureRegex.compile("trailing\\")
    assert(!e8.is_valid())
    assert(str.len(e8.error_msg()) > 0)

    let e9 = PureRegex.compile("\\xZZ")
    assert(!e9.is_valid())
    assert(str.len(e9.error_msg()) > 0)

    let e10 = PureRegex.compile("(?q)abc")
    assert(!e10.is_valid())
    assert(str.len(e10.error_msg()) > 0)

    let e11 = PureRegex.compile("[[:notaclass:]]")
    assert(!e11.is_valid())
    assert(str.len(e11.error_msg()) > 0)
}

// ===========================================================================
// 8. Adversarial Edge-Case Stress Tests (JSON + Regex)
// ===========================================================================

test "json_pure: adversarial edge cases (empty keys, escaped large-obj keys, SIMD boundaries, bulk parse)" {
    // Empty string key & deeply nested empty containers
    let d1 = PureJsonDoc.parse("{\"\":42,\"a\":{\"b\":{\"c\":[{\"d\":[]},{\"e\":{}},{\"f\":\"ok\"}]}}}")
    assert(d1.is_valid())
    assert(d1.has_key(""))
    assert(d1.get_i64("") == 42)
    assert(d1.keys().get(0) == "")
    assert(d1.get_path("a.b.c.2.f") == "ok")
    assert(d1.path_len("a.b.c.0.d") == 0)
    assert(d1.path_len("a.b.c.1.e") == 0)

    // Duplicate key consistency (small <= 16 and large > 16 objects)
    let dup_small = PureJsonDoc.parse("{\"x\":10,\"x\":20}")
    assert(dup_small.is_valid())
    assert(dup_small.get_i64("x") == 10)

    // Large object (> 16 keys) with escaped keys + duplicate key
    var lb = StringBuilder.with_capacity(512)
    lb.push_str("{\"\\u006b_0\":100")
    var i: i64 = 1
    while i < 30 {
        lb.push_str(",\"k_")
        lb.push_i64(i)
        lb.push_str("\":")
        lb.push_i64(i)
        i += 1
    }
    lb.push_str(",\"line\\nkey\":777,\"k_0\":999}")
    let dup_large = PureJsonDoc.parse(lb.finish())
    assert(dup_large.is_valid())
    assert(dup_large.get_i64("k_0") == 100)
    assert(dup_large.get_i64("k_29") == 29)
    assert(dup_large.get_i64("line\nkey") == 777)

    // SIMD 32-byte boundary escape tests (escapes at byte offsets 30, 31, 32, 33, 63, 64)
    var pad_len: i64 = 29
    while pad_len <= 66 {
        let pfx = str.repeat("a", pad_len)
        var jb = PureJsonBuilder.new()
        jb.begin_obj()
        jb.kv_str("s", str.concat(pfx, "\"\\\n\t\x01\x1fend"))
        jb.end_obj()
        let encoded = jb.finish()
        assert(json_pure.validate(encoded))
        let pd = PureJsonDoc.parse(encoded)
        assert(pd.is_valid())
        let dec = pd.get_str("s")
        assert(dec == str.concat(pfx, "\"\\\n\t\x01\x1fend"))
        assert(pd.to_json() == encoded)
        pad_len += 1
    }

    // Extreme floats (Clinger fallback > 15 digits & subnormals/large exponents)
    let fdoc = PureJsonDoc.parse("[0.0, -0.0, 1e0, 1e+0, 1e-0, 1e-308, 1.7976931348623157e308, 0.12345678901234568]")
    assert(fdoc.is_valid())
    assert(fdoc.at_f64(0) == 0.0)
    assert(fdoc.at_f64(2) == 1.0)
    assert(fdoc.at_f64(5) > 0.0 && fdoc.at_f64(5) < 1e-307)
    assert(fdoc.at_f64(6) > 1.79e308)
    assert(fdoc.at_f64(7) > 0.1234567890123456 && fdoc.at_f64(7) < 0.1234567890123457)

    // Bulk 500-object array parse & query throughput check
    var bulk = PureJsonBuilder.with_capacity(32768)
    bulk.begin_arr()
    i = 0
    while i < 500 {
        bulk.begin_obj()
        bulk.kv_i64("id", i)
        bulk.kv_str("name", str.concat("user_", str.from_i64(i)))
        bulk.kv_bool("active", (i & 1) == 0)
        bulk.end_obj()
        i += 1
    }
    bulk.end_arr()
    let bulk_s = bulk.finish()
    let t0 = time.now_ns()
    let bdoc = PureJsonDoc.parse(bulk_s)
    let parse_ns = time.now_ns() - t0
    assert(bdoc.is_valid())
    assert(bdoc.len() == 500)
    assert(bdoc.get_path("499.name") == "user_499")
    assert(bdoc.get_path_i64("250.id") == 250)
    assert(parse_ns < 50_000_000) // < 50ms even unoptimized
}

test "regex_pure: adversarial edge cases (zero-width, greedy/lazy capture split, overlapping prefixes)" {
    // Exact greedy vs lazy capture group split
    let g_re = PureRegex.compile("^(a+)(a+)$")
    let gm = g_re.captures("aaa")
    assert(gm.matched())
    assert(gm.group(1) == "aa")
    assert(gm.group(2) == "a")

    let l_re = PureRegex.compile("^(a+?)(a+)$")
    let lm = l_re.captures("aaa")
    assert(lm.matched())
    assert(lm.group(1) == "a")
    assert(lm.group(2) == "aa")

    // Exact Python/Rust zero-width semantics for find_all, replace_all, split
    let astar = PureRegex.compile("a*")
    let af = astar.find_all("aba")
    assert(af.len() == 4)
    assert(af.get(0) == "a")
    assert(af.get(1) == "")
    assert(af.get(2) == "a")
    assert(af.get(3) == "")
    assert(astar.replace_all("aba", "-") == "--b--")

    let empty_re = PureRegex.compile("")
    assert(empty_re.is_valid())
    assert(empty_re.find_all("ab").len() == 3)
    assert(empty_re.replace_all("ab", "-") == "-a-b-")
    let esp = empty_re.split("ab")
    assert(esp.len() == 4)
    assert(esp.get(0) == "")
    assert(esp.get(1) == "a")
    assert(esp.get(2) == "b")
    assert(esp.get(3) == "")

    // Zero-width anchors & multiline replace
    assert(regex_pure.replace_all("^", "ab", ">") == ">ab")
    assert(regex_pure.replace_all("$", "ab", "<") == "ab<")
    assert(regex_pure.replace_all("^$", "", "X") == "X")
    assert(regex_pure.replace_all("(?m)^", "a\nb", ">") == ">a\n>b")

    // Overlapping prefix + end anchor (`aba$` on `ababa`, `aaa$` on `aaaa`, `foo$` on `foofoo`)
    assert(regex_pure.find("foo$", "foofoo") == "foo")
    assert(PureRegex.compile("foo$").find_start("foofoo") == 3)
    assert(PureRegex.compile("aba$").find_start("ababa") == 2)
    assert(PureRegex.compile("aaa$").find_start("aaaa") == 1)

    // Repeat count `{0}` and literal `{`
    assert(regex_pure.is_match("^a{0}b$", "b"))
    assert(!regex_pure.is_match("^a{0}b$", "ab"))
    assert(regex_pure.is_match("^\\{\"a\":1\\}$", "{\"a\":1}"))
    assert(regex_pure.is_match("^{foo}$", "{foo}"))

    // Unmatched optional group repeated 0 times
    let opt_re = PureRegex.compile("^([a-z]+)*$")
    let om = opt_re.captures("")
    assert(om.matched())
    assert(om.group_start(1) == -1)
    assert(om.group(1) == "")
}

test "std.regex & std.json: non-matching owned strings, inner-literal fast path, and single-pass groups" {
    // 1. Regression: calling Regex.group / Regex.find on non-matching lines must never double-free
    let who = Regex.compile("ERROR user([0-9]+)@mail([0-9]+)")
    assert(who.is_valid())
    assert(who.group_count() == 2)
    for _ in 0..200 {
        let g1 = who.group("2026-11-22 INFO user42@mail3.example.com", 1)
        assert(str.len(g1) == 0)
        let f0 = who.find("2026-11-22 WARN no match here")
        assert(str.len(f0) == 0)
        let gs_miss = who.groups("2026-11-22 INFO no match")
        assert(gs_miss.len() == 0)
    }

    // 2. Single-pass groups() + split() via std.regex.Regex
    let gs = who.groups("2026-11-22 ERROR user777@mail9.example.com")
    assert(gs.len() == 3)
    assert(str.eq(gs[0], "ERROR user777@mail9"))
    assert(str.eq(gs[1], "777"))
    assert(str.eq(gs[2], "9"))
    assert(str.eq(who.group("2026-11-22 ERROR user777@mail9.example.com", 1), "777"))
    assert(str.eq(who.group("2026-11-22 ERROR user777@mail9.example.com", 2), "9"))

    let sep = Regex.compile("[,; ]+")
    let parts = sep.split("alpha, beta;gamma  delta")
    assert(parts.len() == 4)
    assert(str.eq(parts[0], "alpha") && str.eq(parts[3], "delta"))

    // 3. Inner-literal fast path + adversarial linear-time fallback
    let email = Regex.compile("[a-z0-9.]+@[a-z0-9]+\\.example\\.com")
    let sample = "first foo@a.example.com mid bad.example.com second user.9@mail2.example.com tail"
    let found = email.find_all(sample)
    assert(found.len() == 2)
    assert(str.eq(found[0], "foo@a.example.com"))
    assert(str.eq(found[1], "user.9@mail2.example.com"))

    // Adversarial long prefix of before_bm chars with no '@' before '.example.com' must stay linear-time
    var adv = StringBuilder.with_capacity(60000)
    for _ in 0..50000 { adv.push_byte(97) }
    adv.push_str(".example.com")
    let adv_s = adv.finish()
    let t0 = time.now_ns()
    assert(!email.is_match(adv_s))
    assert(str.len(email.find(adv_s)) == 0)
    let dt_ms = (time.now_ns() - t0) / 1000000
    assert(dt_ms < 250)

    // 4. Regression: JsonDoc get_str / at_str / get_path on missing keys, bools, nulls, invalid docs
    let doc = JsonDoc.parse("{\"ok\":true,\"no\":false,\"nil\":null,\"num\":7}")
    assert(doc.is_valid())
    for _ in 0..50 {
        assert(str.len(doc.get_str("missing")) == 0)
        assert(str.len(doc.get_str("num")) == 0)
        assert(str.eq(doc.get_path("ok"), "true"))
        assert(str.eq(doc.get_path("no"), "false"))
        assert(str.eq(doc.get_path("nil"), "null"))
        assert(str.len(doc.get_path("nope.deep")) == 0)
        assert(str.len(doc.at_str(0)) == 0)
    }
    let bad = JsonDoc.parse("{invalid")
    assert(!bad.is_valid())
    assert(str.len(bad.get_str("x")) == 0)
    assert(str.len(bad.at_str(0)) == 0)
}

test "v0.5.2: JsonDoc flat-tape cursor and Regex find_all_ends + literal alt fast path" {
    let payload = "[{\"id\":10,\"name\":\"alice\",\"score\":9.5,\"good\":true,\"tags\":[\"a\",\"b\"]},{\"id\":20,\"name\":\"bo\\nb\",\"score\":3,\"good\":false,\"tags\":[]}]"
    let doc = JsonDoc.parse(payload)
    assert(doc.is_valid())
    assert(doc.node_kind(0) == 5)
    assert(doc.node_len(0) == 2)
    let end = doc.node_end(0)
    var idx: i64 = 1
    var count: i64 = 0
    var sum_id: i64 = 0
    var sum_tags: i64 = 0
    var sum_name_len: i64 = 0
    while idx < end {
        assert(doc.node_kind(idx) == 6)
        sum_id += doc.obj_get_i64(idx, "id")
        let name_idx = doc.obj_find(idx, "name")
        let name_s = doc.obj_get_str(idx, "name")
        assert(doc.node_str_len(name_idx) == str.len(name_s))
        sum_name_len += doc.node_str_len(name_idx)
        sum_tags += doc.node_len(doc.obj_find(idx, "tags"))
        if count == 0 {
            assert(doc.obj_get_bool(idx, "good"))
            assert(doc.obj_get_f64(idx, "score") > 9.4 && doc.obj_get_f64(idx, "score") < 9.6)
            assert(str.eq(doc.node_str(name_idx), "alice"))
        } else {
            assert(!doc.obj_get_bool(idx, "good"))
            assert(doc.node_i64(doc.obj_find(idx, "score")) == 3)
            assert(doc.node_str_len(name_idx) == 4)
        }
        count += 1
        idx = doc.node_next(idx)
    }
    assert(count == 2 && sum_id == 30 && sum_tags == 2 && sum_name_len == 9)

    let re_email = Regex.compile("[a-z]+[0-9]+@[a-z]+\\.(com|org|net)")
    assert(re_email.is_valid())
    let sample = "bad@x.com ok12@foo.net nope9@bar.xyz yes7@baz.org"
    let starts = re_email.find_all_starts(sample)
    let ends = re_email.find_all_ends(sample)
    assert(starts.len() == 2 && ends.len() == 2)
    assert(str.eq(str.slice(sample, starts[0], ends[0]), "ok12@foo.net"))
    assert(str.eq(str.slice(sample, starts[1], ends[1]), "yes7@baz.org"))

    // Variable-length literal alternation in middle must still match accurately (falls back cleanly)
    let re_mid = Regex.compile("(a|ab)c")
    assert(re_mid.is_match("abc"))
    assert(str.eq(re_mid.find("xxabcyy"), "abc"))
    let re_end = Regex.compile("id=(foo|foobar|x)")
    assert(str.eq(re_end.find("id=foobar"), "id=foo"))
    assert(str.eq(re_end.find("id=x!"), "id=x"))
}
