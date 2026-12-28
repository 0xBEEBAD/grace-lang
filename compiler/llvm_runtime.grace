// compiler/llvm_runtime.grace — LLVM IR Buffer Helpers, LocalKind Table,
// Runtime Declarations, and Complete 24-Module `std.*` Intrinsic Dispatch.

use std.str
use std.sys
use compiler.embedded.*

// ---------------------------------------------------------------------------
// LocalKind Constants
// ---------------------------------------------------------------------------
pub const LK_SCALAR: i64      = 0
pub const LK_BOOL: i64        = 1
pub const LK_STR: i64         = 2
pub const LK_OWNED_STR: i64   = 3
pub const LK_VEC: i64         = 4
pub const LK_STACK_VEC: i64   = 5
pub const LK_BYTES: i64       = 6
pub const LK_STACK_BYTES: i64 = 7
pub const LK_ARENA: i64       = 8
pub const LK_HASHMAP: i64     = 9
pub const LK_HASHSET: i64     = 10
pub const LK_STRMAP: i64      = 11
pub const LK_BITSET: i64      = 12
pub const LK_DEQUE: i64       = 13
pub const LK_HEAP: i64        = 14
pub const LK_SB: i64          = 15
pub const LK_STRVEC: i64      = 16
pub const LK_HTML: i64        = 17
pub const LK_UINODE: i64      = 18
pub const LK_HTTP: i64        = 19
pub const LK_JSON: i64             = 20
pub const LK_RNG: i64              = 21
pub const LK_ATOMIC: i64           = 22
pub const LK_FLOAT: i64            = 23
pub const LK_JSON_BUILDER: i64     = 24
pub const LK_DICT: i64             = 25
pub const LK_REGEX: i64            = 26
pub const LK_CLI: i64              = 27
pub const LK_HTTP_REQ: i64         = 28
pub const LK_HTTP_RESP: i64        = 29
pub const LK_HTTP_CLIENT_RESP: i64 = 30
pub const LK_FN: i64               = 31
pub const LK_TUPLE: i64            = 32
pub const LK_TOML: i64             = 33
pub const LK_TOML_BUILDER: i64     = 34
pub const LK_YAML: i64             = 35
pub const LK_YAML_BUILDER: i64     = 36

pub fn lk_is_bytes(k: i64) -> bool { k == LK_BYTES || k == LK_STACK_BYTES }
pub fn lk_is_vec(k: i64) -> bool { k == LK_VEC || k == LK_STACK_VEC }
pub fn lk_is_str(k: i64) -> bool { k == LK_STR || k == LK_OWNED_STR }

pub fn lk_drop_fn(k: i64) -> str {
    if k == LK_OWNED_STR        { return "@grace_str_free" }
    if k == LK_VEC              { return "@grace_vec_free" }
    if k == LK_STACK_VEC        { return "@grace_vec_drop_buf" }
    if k == LK_BYTES            { return "@grace_bytes_free" }
    if k == LK_STACK_BYTES      { return "@grace_bytes_drop_buf" }
    if k == LK_ARENA            { return "@grace_arena_free" }
    if k == LK_HASHMAP          { return "@grace_map_free" }
    if k == LK_HASHSET          { return "@grace_set_free" }
    if k == LK_STRMAP           { return "@grace_strmap_free" }
    if k == LK_BITSET           { return "@grace_bitset_free" }
    if k == LK_DEQUE            { return "@grace_deque_free" }
    if k == LK_HEAP             { return "@grace_heap_free" }
    if k == LK_SB               { return "@grace_sb_free" }
    if k == LK_STRVEC           { return "@grace_strvec_free" }
    if k == LK_HTML             { return "@grace_html_free" }
    if k == LK_UINODE           { return "@grace_ui_free" }
    if k == LK_HTTP             { return "@grace_http_free" }
    if k == LK_JSON             { return "@grace_json_free" }
    if k == LK_TOML             { return "@grace_toml_free" }
    if k == LK_TOML_BUILDER     { return "@grace_tb_free" }
    if k == LK_YAML             { return "@grace_yaml_free" }
    if k == LK_YAML_BUILDER     { return "@grace_yb_free" }
    if k == LK_RNG              { return "@grace_rng_free" }
    if k == LK_ATOMIC           { return "@grace_atomic_free" }
    if k == LK_JSON_BUILDER     { return "@grace_jb_free" }
    if k == LK_DICT             { return "@grace_dict_free" }
    if k == LK_REGEX            { return "@grace_regex_free" }
    if k == LK_CLI              { return "@grace_cli_free" }
    if k == LK_HTTP_RESP        { return "@grace_http_resp_free" }
    if k == LK_HTTP_CLIENT_RESP { return "@grace_http_cresp_free" }
    ""
}

pub fn lk_from_type_name(name: str) -> i64 {
    if str.eq(name, "bool")        { return LK_BOOL }
    if str.eq(name, "f64") || str.eq(name, "f32") { return LK_FLOAT }
    if str.eq(name, "str")         { return LK_STR }
    if str.eq(name, "Bytes")       { return LK_BYTES }
    if str.eq(name, "Vec")         { return LK_VEC }
    if str.eq(name, "Arena")       { return LK_ARENA }
    if str.eq(name, "HashMap") || str.eq(name, "SecureMap") { return LK_HASHMAP }
    if str.eq(name, "HashSet")     { return LK_HASHSET }
    if str.eq(name, "StrMap")      { return LK_STRMAP }
    if str.eq(name, "BitSet")      { return LK_BITSET }
    if str.eq(name, "Deque")       { return LK_DEQUE }
    if str.eq(name, "BinaryHeap")  { return LK_HEAP }
    if str.eq(name, "StringBuilder") { return LK_SB }
    if str.eq(name, "StrVec")      { return LK_STRVEC }
    if str.eq(name, "Html")        { return LK_HTML }
    if str.eq(name, "UiNode")      { return LK_UINODE }
    if str.eq(name, "HttpServer")  { return LK_HTTP }
    if str.eq(name, "JsonDoc")     { return LK_JSON }
    if str.eq(name, "TomlDoc")     { return LK_TOML }
    if str.eq(name, "TomlBuilder") { return LK_TOML_BUILDER }
    if str.eq(name, "YamlDoc")     { return LK_YAML }
    if str.eq(name, "YamlBuilder") { return LK_YAML_BUILDER }
    if str.eq(name, "Rng")         { return LK_RNG }
    if str.eq(name, "AtomicI64")   { return LK_ATOMIC }
    if str.eq(name, "JsonBuilder") { return LK_JSON_BUILDER }
    if str.eq(name, "Dict")        { return LK_DICT }
    if str.eq(name, "Regex")       { return LK_REGEX }
    if str.eq(name, "Cli")         { return LK_CLI }
    if str.eq(name, "Request")     { return LK_HTTP_REQ }
    if str.eq(name, "Response")    { return LK_HTTP_RESP }
    if str.eq(name, "HttpResp")    { return LK_HTTP_CLIENT_RESP }
    LK_SCALAR
}

pub fn rt_static_ctor_kind(tname: str, mth: str) -> i64 {
    if str.eq(tname, "Vec") && (str.eq(mth, "new") || str.eq(mth, "with_capacity") || str.eq(mth, "zeroed")) { return LK_VEC }
    if str.eq(tname, "Bytes") && (str.eq(mth, "new") || str.eq(mth, "with_capacity") || str.eq(mth, "zeroed")) { return LK_BYTES }
    if str.eq(tname, "Arena") && (str.eq(mth, "new") || str.eq(mth, "with_capacity")) { return LK_ARENA }
    if (str.eq(tname, "HashMap") || str.eq(tname, "SecureMap")) && (str.eq(mth, "new") || str.eq(mth, "with_capacity")) { return LK_HASHMAP }
    if str.eq(tname, "HashSet") && (str.eq(mth, "new") || str.eq(mth, "with_capacity")) { return LK_HASHSET }
    if str.eq(tname, "StrMap") && (str.eq(mth, "new") || str.eq(mth, "with_capacity")) { return LK_STRMAP }
    if str.eq(tname, "BitSet") && str.eq(mth, "new") { return LK_BITSET }
    if str.eq(tname, "Deque") && (str.eq(mth, "new") || str.eq(mth, "with_capacity")) { return LK_DEQUE }
    if str.eq(tname, "BinaryHeap") && (str.eq(mth, "new") || str.eq(mth, "with_capacity")) { return LK_HEAP }
    if str.eq(tname, "StringBuilder") && (str.eq(mth, "new") || str.eq(mth, "with_capacity")) { return LK_SB }
    if str.eq(tname, "StrVec") && (str.eq(mth, "new") || str.eq(mth, "with_capacity")) { return LK_STRVEC }
    if str.eq(tname, "Html") && (str.eq(mth, "new") || str.eq(mth, "with_capacity")) { return LK_HTML }
    if str.eq(tname, "HttpServer") && str.eq(mth, "new") { return LK_HTTP }
    if str.eq(tname, "JsonDoc") && str.eq(mth, "parse") { return LK_JSON }
    if str.eq(tname, "JsonBuilder") && (str.eq(mth, "new") || str.eq(mth, "with_capacity")) { return LK_JSON_BUILDER }
    if str.eq(tname, "TomlDoc") && str.eq(mth, "parse") { return LK_TOML }
    if str.eq(tname, "TomlBuilder") && (str.eq(mth, "new") || str.eq(mth, "with_capacity")) { return LK_TOML_BUILDER }
    if str.eq(tname, "YamlDoc") && str.eq(mth, "parse") { return LK_YAML }
    if str.eq(tname, "YamlBuilder") && (str.eq(mth, "new") || str.eq(mth, "with_capacity")) { return LK_YAML_BUILDER }
    if str.eq(tname, "Dict") && (str.eq(mth, "new") || str.eq(mth, "with_capacity")) { return LK_DICT }
    if str.eq(tname, "Regex") && str.eq(mth, "compile") { return LK_REGEX }
    if str.eq(tname, "Cli") && str.eq(mth, "new") { return LK_CLI }
    if str.eq(tname, "Response") && (str.eq(mth, "new") || str.eq(mth, "html") || str.eq(mth, "json") || str.eq(mth, "text") || str.eq(mth, "empty") || str.eq(mth, "redirect")) { return LK_HTTP_RESP }
    if str.eq(tname, "Rng") && str.eq(mth, "seeded") { return LK_RNG }
    if str.eq(tname, "AtomicI64") && str.eq(mth, "new") { return LK_ATOMIC }
    LK_SCALAR
}

// ---------------------------------------------------------------------------
// Global IR Builders & Counters (shared with compiler/llvm_codegen.grace)
// ---------------------------------------------------------------------------
pub static mut g_ir: StringBuilder   = 0
pub static mut g_glob: StringBuilder = 0
pub static mut g_help: StringBuilder = 0
pub static mut g_cg_sb_inited: i64   = 0
pub static mut g_tmp_id: i64         = 0
pub static mut g_lbl_id: i64         = 0
pub static mut g_str_id: i64         = 0
pub static mut g_helper_id: i64      = 0

pub fn cg_sb_init() {
    g_tmp_id = 0
    g_lbl_id = 0
    g_str_id = 0
    g_helper_id = 0
    if g_cg_sb_inited == 1 {
        g_ir.clear()
        g_glob.clear()
        g_help.clear()
        return
    }
    g_ir   = StringBuilder.with_capacity(65536)
    g_glob = StringBuilder.with_capacity(8192)
    g_help = StringBuilder.with_capacity(4096)
    g_cg_sb_inited = 1
}

pub fn ir_s(s: str) { g_ir.push_str(s) }
pub fn ir_i(n: i64) { g_ir.push_i64(n) }
pub fn ir_nl() { g_ir.push_byte(10) }
pub fn ir_ln(s: str) { g_ir.push_str(s); g_ir.push_byte(10) }

pub fn next_tmp() -> str {
    let n = g_tmp_id
    g_tmp_id += 1
    str.concat("%t", str.from_i64(n))
}

pub fn next_lbl(pfx: str) -> str {
    let n = g_lbl_id
    g_lbl_id += 1
    var sb = StringBuilder.with_capacity(24)
    sb.push_str(pfx)
    sb.push_byte(46)
    sb.push_i64(n)
    sb.finish()
}

pub fn to_i1(reg: str) -> str {
    let t = next_tmp()
    ir_s("  "); ir_s(t); ir_s(" = icmp ne i64 "); ir_s(reg); ir_ln(", 0")
    t
}

pub fn to_ptr(reg: str) -> str {
    let p = next_tmp()
    ir_s("  "); ir_s(p); ir_s(" = inttoptr i64 "); ir_s(reg); ir_ln(" to ptr")
    p
}

fn hex_digit_char(n: i64) -> i64 {
    if n < 10 { return 48 + n }
    55 + n
}

pub fn intern_cstr(text: str) -> str {
    let id = g_str_id
    g_str_id += 1
    let sym = str.concat("@.str.", str.from_i64(id))
    let slen = str.len(text)
    g_glob.push_str(sym)
    g_glob.push_str(" = private unnamed_addr constant [")
    g_glob.push_i64(slen + 1)
    g_glob.push_str(" x i8] c\"")
    var i: i64 = 0
    while i < slen {
        let b = str.byte_at(text, i)
        if b == 92 { g_glob.push_str("\\5C") }
        else if b == 34 { g_glob.push_str("\\22") }
        else if b >= 32 && b <= 126 { g_glob.push_byte(b) }
        else {
            g_glob.push_byte(92)
            g_glob.push_byte(hex_digit_char((b >> 4) & 15))
            g_glob.push_byte(hex_digit_char(b & 15))
        }
        i += 1
    }
    g_glob.push_str("\\00\"\n")
    sym
}

// ---------------------------------------------------------------------------
// Runtime Header Declarations (Portable or Host-Targeted)
// ---------------------------------------------------------------------------
pub fn emit_runtime_header_for_target(portable: bool, checked_arith: bool, target_triple: str) -> str {
    var h = StringBuilder.with_capacity(8192)
    h.push_str("; Generated by Grace Self-Hosted Compiler v")
    h.push_str(GRACE_VERSION)
    h.push_str(" (LLVM IR)\n")
    if !portable {
        if str.len(target_triple) > 0 && !str.eq(target_triple, "native") {
            h.push_str("target triple = \"")
            h.push_str(target_triple)
            h.push_str("\"\n\n")
        } else {
            let arch = sys.arch()
            let os = sys.os()
            if str.eq(arch, "x86_64") && str.eq(os, "linux") {
                h.push_str("target triple = \"x86_64-pc-linux-gnu\"\n\n")
            } else if str.eq(arch, "aarch64") && str.eq(os, "linux") {
                h.push_str("target triple = \"aarch64-unknown-linux-gnu\"\n\n")
            } else if str.eq(arch, "aarch64") && str.eq(os, "macos") {
                h.push_str("target triple = \"arm64-apple-darwin\"\n\n")
            } else if str.eq(arch, "x86_64") && str.eq(os, "macos") {
                h.push_str("target triple = \"x86_64-apple-darwin\"\n\n")
            } else if str.eq(arch, "x86_64") && str.eq(os, "windows") {
                h.push_str("target triple = \"x86_64-pc-windows-gnu\"\n\n")
            } else if str.eq(arch, "aarch64") && str.eq(os, "windows") {
                h.push_str("target triple = \"aarch64-pc-windows-gnu\"\n\n")
            }
        }
    }
    h.push_str("%GraceResult = type { i1, i64 }\n")
    h.push_str("%OverflowI64 = type { i64, i1 }\n")
    h.push_str("%GraceVec = type { ptr, i64, i64 }\n")
    h.push_str("@g_arena_cur = external global ptr\n")
    h.push_str("@g_arena_end = external global ptr\n")
    h.push_str("declare void @grace_trap(ptr, ptr) #0\n")
    h.push_str("declare void @grace_assert_fail(ptr) #0\n")
    h.push_str("declare void @grace_println_i64(i64)\n")
    h.push_str("declare void @grace_print_i64(i64)\n")
    h.push_str("declare void @grace_eprintln_i64(i64)\n")
    h.push_str("declare void @grace_eprint_i64(i64)\n")
    h.push_str("declare void @grace_println_f64(i64)\n")
    h.push_str("declare void @grace_print_f64(i64)\n")
    h.push_str("declare void @grace_eprintln_f64(i64)\n")
    h.push_str("declare void @grace_eprint_f64(i64)\n")
    h.push_str("declare ptr @grace_str_from_f64(i64, i64)\n")
    h.push_str("declare void @grace_println_str(ptr)\n")
    h.push_str("declare void @grace_print_str(ptr)\n")
    h.push_str("declare void @grace_str_free(ptr)\n")
    h.push_str("declare ptr @grace_str_dup(ptr)\n")
    // Vec
    h.push_str("declare void @grace_vec_init(ptr)\n")
    h.push_str("declare void @grace_vec_init_cap(ptr, i64)\n")
    h.push_str("declare void @grace_vec_init_zeroed(ptr, i64)\n")
    h.push_str("declare void @grace_vec_drop_buf(ptr)\n")
    h.push_str("declare noalias ptr @grace_vec_new()\n")
    h.push_str("declare noalias ptr @grace_vec_with_capacity(i64)\n")
    h.push_str("declare noalias ptr @grace_vec_zeroed(i64)\n")
    h.push_str("declare void @grace_vec_grow(ptr, i64)\n")
    h.push_str("declare void @grace_vec_push(ptr, i64)\n")
    h.push_str("declare i64 @grace_vec_pop(ptr)\n")
    h.push_str("declare void @grace_vec_clear(ptr)\n")
    h.push_str("declare i64 @grace_vec_len(ptr)\n")
    h.push_str("declare i64 @grace_vec_get_checked(ptr, i64)\n")
    h.push_str("declare i64 @grace_vec_get_unchecked(ptr, i64)\n")
    h.push_str("declare void @grace_vec_free(ptr)\n")
    // Bytes
    h.push_str("declare void @grace_bytes_init(ptr)\n")
    h.push_str("declare void @grace_bytes_init_cap(ptr, i64)\n")
    h.push_str("declare void @grace_bytes_init_zeroed(ptr, i64)\n")
    h.push_str("declare void @grace_bytes_drop_buf(ptr)\n")
    h.push_str("declare noalias ptr @grace_bytes_new()\n")
    h.push_str("declare noalias ptr @grace_bytes_with_capacity(i64)\n")
    h.push_str("declare noalias ptr @grace_bytes_zeroed(i64)\n")
    h.push_str("declare void @grace_bytes_push(ptr, i64)\n")
    h.push_str("declare void @grace_bytes_push_str(ptr, ptr)\n")
    h.push_str("declare void @grace_bytes_push_u32_le(ptr, i64)\n")
    h.push_str("declare void @grace_bytes_push_u32_be(ptr, i64)\n")
    h.push_str("declare void @grace_bytes_push_u64_le(ptr, i64)\n")
    h.push_str("declare void @grace_bytes_push_u64_be(ptr, i64)\n")
    h.push_str("declare i64 @grace_bytes_read_u32_le(ptr, i64)\n")
    h.push_str("declare i64 @grace_bytes_read_u32_be(ptr, i64)\n")
    h.push_str("declare i64 @grace_bytes_read_u64_le(ptr, i64)\n")
    h.push_str("declare i64 @grace_bytes_read_u64_be(ptr, i64)\n")
    h.push_str("declare i64 @grace_bytes_find_byte(ptr, i64, i64)\n")
    h.push_str("declare i64 @grace_bytes_count_byte(ptr, i64)\n")
    h.push_str("declare i64 @grace_bytes_eq(ptr, ptr)\n")
    h.push_str("declare void @grace_bytes_fill(ptr, i64)\n")
    h.push_str("declare ptr @grace_bytes_to_str(ptr)\n")
    h.push_str("declare void @grace_bytes_clear(ptr)\n")
    h.push_str("declare i64 @grace_bytes_len(ptr)\n")
    h.push_str("declare void @grace_bytes_free(ptr)\n")
    // BitSet, Deque, Heap, SwissTable
    h.push_str("declare noalias ptr @grace_bitset_new(i64)\n")
    h.push_str("declare void @grace_bitset_set(ptr, i64)\n")
    h.push_str("declare void @grace_bitset_clear(ptr, i64)\n")
    h.push_str("declare i64 @grace_bitset_test(ptr, i64)\n")
    h.push_str("declare void @grace_bitset_toggle(ptr, i64)\n")
    h.push_str("declare i64 @grace_bitset_count(ptr)\n")
    h.push_str("declare i64 @grace_bitset_next_set(ptr, i64)\n")
    h.push_str("declare void @grace_bitset_clear_all(ptr)\n")
    h.push_str("declare void @grace_bitset_union_with(ptr, ptr)\n")
    h.push_str("declare void @grace_bitset_intersect_with(ptr, ptr)\n")
    h.push_str("declare void @grace_bitset_free(ptr)\n")
    h.push_str("declare noalias ptr @grace_deque_new()\n")
    h.push_str("declare noalias ptr @grace_deque_with_capacity(i64)\n")
    h.push_str("declare void @grace_deque_push_back(ptr, i64)\n")
    h.push_str("declare void @grace_deque_push_front(ptr, i64)\n")
    h.push_str("declare i64 @grace_deque_pop_back(ptr)\n")
    h.push_str("declare i64 @grace_deque_pop_front(ptr)\n")
    h.push_str("declare i64 @grace_deque_peek_front(ptr)\n")
    h.push_str("declare i64 @grace_deque_peek_back(ptr)\n")
    h.push_str("declare i64 @grace_deque_len(ptr)\n")
    h.push_str("declare void @grace_deque_clear(ptr)\n")
    h.push_str("declare void @grace_deque_free(ptr)\n")
    h.push_str("declare noalias ptr @grace_heap_new()\n")
    h.push_str("declare noalias ptr @grace_heap_with_capacity(i64)\n")
    h.push_str("declare void @grace_heap_push(ptr, i64)\n")
    h.push_str("declare i64 @grace_heap_pop(ptr)\n")
    h.push_str("declare i64 @grace_heap_peek(ptr)\n")
    h.push_str("declare i64 @grace_heap_len(ptr)\n")
    h.push_str("declare void @grace_heap_clear(ptr)\n")
    h.push_str("declare void @grace_heap_free(ptr)\n")
    h.push_str("declare noalias ptr @grace_map_new()\n")
    h.push_str("declare noalias ptr @grace_map_with_capacity(i64)\n")
    h.push_str("declare noalias ptr @grace_smap_new()\n")
    h.push_str("declare noalias ptr @grace_smap_with_capacity(i64)\n")
    h.push_str("declare void @grace_map_insert(ptr, i64, i64)\n")
    h.push_str("declare i64 @grace_map_get_or(ptr, i64, i64)\n")
    h.push_str("declare i64 @grace_map_contains(ptr, i64)\n")
    h.push_str("declare i64 @grace_map_remove(ptr, i64)\n")
    h.push_str("declare i64 @grace_map_len(ptr)\n")
    h.push_str("declare void @grace_map_clear(ptr)\n")
    h.push_str("declare i64 @grace_map_sum_values(ptr)\n")
    h.push_str("declare void @grace_map_free(ptr)\n")
    h.push_str("declare noalias ptr @grace_set_new()\n")
    h.push_str("declare noalias ptr @grace_set_with_capacity(i64)\n")
    h.push_str("declare i64 @grace_set_insert(ptr, i64)\n")
    h.push_str("declare i64 @grace_set_contains(ptr, i64)\n")
    h.push_str("declare i64 @grace_set_remove(ptr, i64)\n")
    h.push_str("declare i64 @grace_set_len(ptr)\n")
    h.push_str("declare void @grace_set_clear(ptr)\n")
    h.push_str("declare void @grace_set_free(ptr)\n")
    h.push_str("declare noalias ptr @grace_strmap_new()\n")
    h.push_str("declare noalias ptr @grace_strmap_with_capacity(i64)\n")
    h.push_str("declare void @grace_strmap_insert(ptr, ptr, i64)\n")
    h.push_str("declare i64 @grace_strmap_get_or(ptr, ptr, i64)\n")
    h.push_str("declare i64 @grace_strmap_contains(ptr, ptr)\n")
    h.push_str("declare i64 @grace_strmap_remove(ptr, ptr)\n")
    h.push_str("declare i64 @grace_strmap_len(ptr)\n")
    h.push_str("declare void @grace_strmap_clear(ptr)\n")
    h.push_str("declare void @grace_strmap_free(ptr)\n")
    // Math, Bits, Rand, Atomic, Sort, Hash, Crypto, Enc
    h.push_str("declare i64 @grace_math_popcnt(i64)\n")
    h.push_str("declare i64 @grace_math_clz(i64)\n")
    h.push_str("declare i64 @grace_math_ctz(i64)\n")
    h.push_str("declare i64 @grace_math_rotl(i64, i64)\n")
    h.push_str("declare i64 @grace_math_rotr(i64, i64)\n")
    h.push_str("declare i64 @grace_math_saturating_add(i64, i64)\n")
    h.push_str("declare i64 @grace_math_saturating_sub(i64, i64)\n")
    h.push_str("declare i64 @grace_bits_zigzag_decode(i64)\n")
    h.push_str("declare i64 @grace_bits_varint_len(i64)\n")
    h.push_str("declare i64 @grace_bits_bswap64(i64)\n")
    h.push_str("declare i64 @grace_bits_bswap32(i64)\n")
    h.push_str("declare i64 @grace_rand_splitmix64(i64)\n")
    h.push_str("declare noalias ptr @grace_rng_seeded(i64)\n")
    h.push_str("declare i64 @grace_rng_next_i64(ptr)\n")
    h.push_str("declare i64 @grace_rng_range(ptr, i64, i64)\n")
    h.push_str("declare void @grace_rng_fill_bytes(ptr, ptr)\n")
    h.push_str("declare void @grace_rng_free(ptr)\n")
    h.push_str("declare noalias ptr @grace_atomic_new(i64)\n")
    h.push_str("declare i64 @grace_atomic_load(ptr)\n")
    h.push_str("declare void @grace_atomic_store(ptr, i64)\n")
    h.push_str("declare i64 @grace_atomic_fetch_add(ptr, i64)\n")
    h.push_str("declare i64 @grace_atomic_fetch_sub(ptr, i64)\n")
    h.push_str("declare i64 @grace_atomic_cas(ptr, i64, i64)\n")
    h.push_str("declare void @grace_atomic_free(ptr)\n")
    h.push_str("declare void @grace_sort_i64_asc(ptr)\n")
    h.push_str("declare void @grace_sort_i64_desc(ptr)\n")
    h.push_str("declare i64 @grace_sort_nth_i64(ptr, i64)\n")
    h.push_str("declare i64 @grace_hash_wyhash_u64(i64, i64)\n")
    h.push_str("declare i64 @grace_hash_wyhash_bytes(ptr, i64)\n")
    h.push_str("declare i64 @grace_hash_wyhash_str(ptr, i64)\n")
    h.push_str("declare i64 @grace_hash_crc32c_bytes(ptr)\n")
    h.push_str("declare i64 @grace_hash_crc32c_str(ptr)\n")
    h.push_str("declare i64 @grace_hash_siphash13_bytes(ptr, i64, i64)\n")
    h.push_str("declare i64 @grace_hash_fnv1a_bytes(ptr)\n")
    h.push_str("declare ptr @grace_crypto_sha256_str(ptr)\n")
    h.push_str("declare ptr @grace_crypto_sha256_bytes(ptr)\n")
    h.push_str("declare noalias ptr @grace_crypto_sha256_raw(ptr)\n")
    h.push_str("declare ptr @grace_crypto_hmac_sha256_str(ptr, ptr)\n")
    h.push_str("declare void @grace_crypto_chacha20_xor(ptr, ptr, ptr, i64)\n")
    h.push_str("declare i64 @grace_crypto_ct_eq_bytes(ptr, ptr)\n")
    h.push_str("declare i64 @grace_crypto_ct_eq_str(ptr, ptr)\n")
    h.push_str("declare ptr @grace_enc_hex_encode_bytes(ptr)\n")
    h.push_str("declare ptr @grace_enc_hex_encode_str(ptr)\n")
    h.push_str("declare noalias ptr @grace_enc_hex_decode(ptr)\n")
    h.push_str("declare ptr @grace_enc_base64_encode_bytes(ptr)\n")
    h.push_str("declare ptr @grace_enc_base64_encode_str(ptr)\n")
    h.push_str("declare ptr @grace_enc_base64url_encode_bytes(ptr)\n")
    h.push_str("declare noalias ptr @grace_enc_base64_decode(ptr)\n")
    // Str, StringBuilder, StrVec, Json, IO, FS, Sys, Web, UI, HTTP, Time, Arena
    h.push_str("declare i64 @grace_str_len(ptr)\n")
    h.push_str("declare i64 @grace_str_eq(ptr, ptr)\n")
    h.push_str("declare i64 @grace_str_cmp(ptr, ptr)\n")
    h.push_str("declare i64 @grace_str_find(ptr, ptr)\n")
    h.push_str("declare i64 @grace_str_starts_with(ptr, ptr)\n")
    h.push_str("declare i64 @grace_str_ends_with(ptr, ptr)\n")
    h.push_str("declare i64 @grace_str_count_byte(ptr, i64)\n")
    h.push_str("declare i64 @grace_str_is_valid_utf8(ptr)\n")
    h.push_str("declare i64 @grace_str_parse_i64_or(ptr, i64)\n")
    h.push_str("declare ptr @grace_str_trim(ptr)\n")
    h.push_str("declare ptr @grace_str_to_ascii_lower(ptr)\n")
    h.push_str("declare ptr @grace_str_to_ascii_upper(ptr)\n")
    h.push_str("declare ptr @grace_str_from_i64(i64)\n")
    h.push_str("declare i64 @grace_str_byte_at(ptr, i64)\n")
    h.push_str("declare ptr @grace_str_slice(ptr, i64, i64)\n")
    h.push_str("declare ptr @grace_str_concat(ptr, ptr)\n")
    h.push_str("declare ptr @grace_str_from_byte(i64)\n")
    h.push_str("declare i64 @grace_str_find_from(ptr, ptr, i64)\n")
    h.push_str("declare ptr @grace_str_replace_all(ptr, ptr, ptr)\n")
    h.push_str("declare i64 @grace_str_parse_f64_bits(ptr)\n")
    h.push_str("declare i64 @grace_str_parse_f64_or(ptr, i64)\n")
    h.push_str("declare noalias ptr @grace_str_split(ptr, ptr)\n")
    h.push_str("declare noalias ptr @grace_str_lines(ptr)\n")
    h.push_str("declare ptr @grace_str_repeat(ptr, i64)\n")
    h.push_str("declare ptr @grace_str_pad_left(ptr, i64, ptr)\n")
    h.push_str("declare ptr @grace_str_pad_right(ptr, i64, ptr)\n")
    h.push_str("declare i64 @grace_str_rfind(ptr, ptr)\n")
    h.push_str("declare ptr @grace_str_strip_prefix(ptr, ptr)\n")
    h.push_str("declare ptr @grace_str_strip_suffix(ptr, ptr)\n")
    h.push_str("declare noalias ptr @grace_sb_new()\n")
    h.push_str("declare noalias ptr @grace_sb_with_capacity(i64)\n")
    h.push_str("declare void @grace_sb_push_str(ptr, ptr)\n")
    h.push_str("declare void @grace_sb_push_slice(ptr, ptr, i64, i64)\n")
    h.push_str("declare void @grace_sb_push_byte(ptr, i64)\n")
    h.push_str("declare void @grace_sb_push_i64(ptr, i64)\n")
    h.push_str("declare void @grace_sb_push_f64(ptr, i64)\n")
    h.push_str("declare i64 @grace_sb_len(ptr)\n")
    h.push_str("declare void @grace_sb_clear(ptr)\n")
    h.push_str("declare ptr @grace_sb_finish(ptr)\n")
    h.push_str("declare void @grace_sb_free(ptr)\n")
    h.push_str("declare noalias ptr @grace_strvec_new()\n")
    h.push_str("declare noalias ptr @grace_strvec_with_capacity(i64)\n")
    h.push_str("declare void @grace_strvec_push(ptr, ptr)\n")
    h.push_str("declare ptr @grace_strvec_get(ptr, i64)\n")
    h.push_str("declare void @grace_strvec_set(ptr, i64, ptr)\n")
    h.push_str("declare i64 @grace_strvec_len(ptr)\n")
    h.push_str("declare ptr @grace_strvec_pop(ptr)\n")
    h.push_str("declare void @grace_strvec_clear(ptr)\n")
    h.push_str("declare void @grace_strvec_sort(ptr)\n")
    h.push_str("declare ptr @grace_strvec_join(ptr, ptr)\n")
    h.push_str("declare void @grace_strvec_free(ptr)\n")
    h.push_str("declare noalias ptr @grace_json_parse(ptr)\n")
    h.push_str("declare i64 @grace_json_is_valid(ptr)\n")
    h.push_str("declare i64 @grace_json_root_kind(ptr)\n")
    h.push_str("declare i64 @grace_json_len(ptr)\n")
    h.push_str("declare i64 @grace_json_count_nodes(ptr)\n")
    h.push_str("declare i64 @grace_json_get_i64(ptr, ptr)\n")
    h.push_str("declare i64 @grace_json_get_bool(ptr, ptr)\n")
    h.push_str("declare ptr @grace_json_get_str(ptr, ptr)\n")
    h.push_str("declare i64 @grace_json_has_key(ptr, ptr)\n")
    h.push_str("declare ptr @grace_json_get_path(ptr, ptr)\n")
    h.push_str("declare i64 @grace_json_get_path_i64(ptr, ptr)\n")
    h.push_str("declare i64 @grace_json_at_i64(ptr, i64)\n")
    h.push_str("declare ptr @grace_json_at_str(ptr, i64)\n")
    h.push_str("declare void @grace_json_free(ptr)\n")
    h.push_str("declare i64 @grace_json_validate(ptr)\n")
    h.push_str("declare ptr @grace_json_minify(ptr)\n")
    h.push_str("declare ptr @grace_json_stringify_i64_vec(ptr)\n")
    // TOML v1.0.0 & YAML 1.2 (Zero-Copy 16B Flat-Node SIMD)
    h.push_str("declare noalias ptr @grace_toml_parse(ptr)\n")
    h.push_str("declare i64 @grace_toml_is_valid(ptr)\n")
    h.push_str("declare i64 @grace_toml_len(ptr)\n")
    h.push_str("declare i64 @grace_toml_count_nodes(ptr)\n")
    h.push_str("declare i64 @grace_toml_has_key(ptr, ptr)\n")
    h.push_str("declare ptr @grace_toml_get_str(ptr, ptr)\n")
    h.push_str("declare i64 @grace_toml_get_i64(ptr, ptr)\n")
    h.push_str("declare i64 @grace_toml_get_f64(ptr, ptr)\n")
    h.push_str("declare i64 @grace_toml_get_bool(ptr, ptr)\n")
    h.push_str("declare i64 @grace_toml_has_path(ptr, ptr)\n")
    h.push_str("declare ptr @grace_toml_get_path(ptr, ptr)\n")
    h.push_str("declare i64 @grace_toml_get_path_i64(ptr, ptr)\n")
    h.push_str("declare i64 @grace_toml_get_path_f64(ptr, ptr)\n")
    h.push_str("declare i64 @grace_toml_get_path_bool(ptr, ptr)\n")
    h.push_str("declare i64 @grace_toml_path_len(ptr, ptr)\n")
    h.push_str("declare i64 @grace_toml_path_kind(ptr, ptr)\n")
    h.push_str("declare noalias ptr @grace_toml_keys(ptr)\n")
    h.push_str("declare ptr @grace_toml_to_json(ptr)\n")
    h.push_str("declare void @grace_toml_free(ptr)\n")
    h.push_str("declare i64 @grace_toml_validate(ptr)\n")
    h.push_str("declare ptr @grace_toml_str_to_json(ptr)\n")
    h.push_str("declare noalias ptr @grace_tb_new()\n")
    h.push_str("declare noalias ptr @grace_tb_with_capacity(i64)\n")
    h.push_str("declare void @grace_tb_table(ptr, ptr)\n")
    h.push_str("declare void @grace_tb_array_table(ptr, ptr)\n")
    h.push_str("declare void @grace_tb_kv_str(ptr, ptr, ptr)\n")
    h.push_str("declare void @grace_tb_kv_i64(ptr, ptr, i64)\n")
    h.push_str("declare void @grace_tb_kv_f64(ptr, ptr, i64)\n")
    h.push_str("declare void @grace_tb_kv_bool(ptr, ptr, i64)\n")
    h.push_str("declare void @grace_tb_kv_i64_array(ptr, ptr, ptr)\n")
    h.push_str("declare void @grace_tb_kv_str_array(ptr, ptr, ptr)\n")
    h.push_str("declare void @grace_tb_comment(ptr, ptr)\n")
    h.push_str("declare void @grace_tb_blank(ptr)\n")
    h.push_str("declare ptr @grace_tb_finish(ptr)\n")
    h.push_str("declare void @grace_tb_free(ptr)\n")
    h.push_str("declare noalias ptr @grace_yaml_parse(ptr)\n")
    h.push_str("declare i64 @grace_yaml_is_valid(ptr)\n")
    h.push_str("declare i64 @grace_yaml_root_kind(ptr)\n")
    h.push_str("declare i64 @grace_yaml_len(ptr)\n")
    h.push_str("declare i64 @grace_yaml_count_nodes(ptr)\n")
    h.push_str("declare i64 @grace_yaml_has_key(ptr, ptr)\n")
    h.push_str("declare ptr @grace_yaml_get_str(ptr, ptr)\n")
    h.push_str("declare i64 @grace_yaml_get_i64(ptr, ptr)\n")
    h.push_str("declare i64 @grace_yaml_get_f64(ptr, ptr)\n")
    h.push_str("declare i64 @grace_yaml_get_bool(ptr, ptr)\n")
    h.push_str("declare i64 @grace_yaml_has_path(ptr, ptr)\n")
    h.push_str("declare ptr @grace_yaml_get_path(ptr, ptr)\n")
    h.push_str("declare i64 @grace_yaml_get_path_i64(ptr, ptr)\n")
    h.push_str("declare i64 @grace_yaml_get_path_f64(ptr, ptr)\n")
    h.push_str("declare i64 @grace_yaml_get_path_bool(ptr, ptr)\n")
    h.push_str("declare i64 @grace_yaml_path_len(ptr, ptr)\n")
    h.push_str("declare i64 @grace_yaml_path_kind(ptr, ptr)\n")
    h.push_str("declare i64 @grace_yaml_at_i64(ptr, i64)\n")
    h.push_str("declare ptr @grace_yaml_at_str(ptr, i64)\n")
    h.push_str("declare noalias ptr @grace_yaml_keys(ptr)\n")
    h.push_str("declare ptr @grace_yaml_to_json(ptr)\n")
    h.push_str("declare void @grace_yaml_free(ptr)\n")
    h.push_str("declare i64 @grace_yaml_validate(ptr)\n")
    h.push_str("declare ptr @grace_yaml_str_to_json(ptr)\n")
    h.push_str("declare noalias ptr @grace_yb_new()\n")
    h.push_str("declare noalias ptr @grace_yb_with_capacity(i64)\n")
    h.push_str("declare void @grace_yb_begin_map(ptr, ptr)\n")
    h.push_str("declare void @grace_yb_end_map(ptr)\n")
    h.push_str("declare void @grace_yb_begin_seq(ptr, ptr)\n")
    h.push_str("declare void @grace_yb_end_seq(ptr)\n")
    h.push_str("declare void @grace_yb_kv_str(ptr, ptr, ptr)\n")
    h.push_str("declare void @grace_yb_kv_i64(ptr, ptr, i64)\n")
    h.push_str("declare void @grace_yb_kv_f64(ptr, ptr, i64)\n")
    h.push_str("declare void @grace_yb_kv_bool(ptr, ptr, i64)\n")
    h.push_str("declare void @grace_yb_kv_null(ptr, ptr)\n")
    h.push_str("declare void @grace_yb_item_str(ptr, ptr)\n")
    h.push_str("declare void @grace_yb_item_i64(ptr, i64)\n")
    h.push_str("declare void @grace_yb_item_bool(ptr, i64)\n")
    h.push_str("declare void @grace_yb_comment(ptr, ptr)\n")
    h.push_str("declare ptr @grace_yb_finish(ptr)\n")
    h.push_str("declare void @grace_yb_free(ptr)\n")
    // JsonBuilder, Dict, Regex, Cli
    h.push_str("declare noalias ptr @grace_jb_new()\n")
    h.push_str("declare noalias ptr @grace_jb_with_capacity(i64)\n")
    h.push_str("declare void @grace_jb_begin_obj(ptr)\n")
    h.push_str("declare void @grace_jb_end_obj(ptr)\n")
    h.push_str("declare void @grace_jb_begin_arr(ptr)\n")
    h.push_str("declare void @grace_jb_end_arr(ptr)\n")
    h.push_str("declare void @grace_jb_key(ptr, ptr)\n")
    h.push_str("declare void @grace_jb_kv_str(ptr, ptr, ptr)\n")
    h.push_str("declare void @grace_jb_kv_i64(ptr, ptr, i64)\n")
    h.push_str("declare void @grace_jb_kv_f64(ptr, ptr, i64)\n")
    h.push_str("declare void @grace_jb_kv_bool(ptr, ptr, i64)\n")
    h.push_str("declare void @grace_jb_kv_null(ptr, ptr)\n")
    h.push_str("declare void @grace_jb_kv_raw(ptr, ptr, ptr)\n")
    h.push_str("declare void @grace_jb_push_str(ptr, ptr)\n")
    h.push_str("declare void @grace_jb_push_i64(ptr, i64)\n")
    h.push_str("declare void @grace_jb_push_f64(ptr, i64)\n")
    h.push_str("declare void @grace_jb_push_bool(ptr, i64)\n")
    h.push_str("declare void @grace_jb_push_null(ptr)\n")
    h.push_str("declare void @grace_jb_push_raw(ptr, ptr)\n")
    h.push_str("declare ptr @grace_jb_finish(ptr)\n")
    h.push_str("declare void @grace_jb_free(ptr)\n")
    h.push_str("declare noalias ptr @grace_dict_new()\n")
    h.push_str("declare noalias ptr @grace_dict_with_capacity(i64)\n")
    h.push_str("declare void @grace_dict_set(ptr, ptr, ptr)\n")
    h.push_str("declare ptr @grace_dict_get(ptr, ptr)\n")
    h.push_str("declare ptr @grace_dict_get_or(ptr, ptr, ptr)\n")
    h.push_str("declare i64 @grace_dict_contains(ptr, ptr)\n")
    h.push_str("declare i64 @grace_dict_remove(ptr, ptr)\n")
    h.push_str("declare i64 @grace_dict_len(ptr)\n")
    h.push_str("declare noalias ptr @grace_dict_keys(ptr)\n")
    h.push_str("declare void @grace_dict_clear(ptr)\n")
    h.push_str("declare void @grace_dict_free(ptr)\n")
    h.push_str("declare noalias ptr @grace_regex_compile(ptr)\n")
    h.push_str("declare i64 @grace_regex_is_valid(ptr)\n")
    h.push_str("declare i64 @grace_regex_is_match(ptr, ptr)\n")
    h.push_str("declare ptr @grace_regex_find(ptr, ptr)\n")
    h.push_str("declare i64 @grace_regex_find_start(ptr, ptr)\n")
    h.push_str("declare i64 @grace_regex_find_end(ptr, ptr)\n")
    h.push_str("declare ptr @grace_regex_group(ptr, ptr, i64)\n")
    h.push_str("declare noalias ptr @grace_regex_find_all(ptr, ptr)\n")
    h.push_str("declare ptr @grace_regex_replace_all(ptr, ptr, ptr)\n")
    h.push_str("declare void @grace_regex_free(ptr)\n")
    h.push_str("declare i64 @grace_re_is_match(ptr, ptr)\n")
    h.push_str("declare ptr @grace_re_find(ptr, ptr)\n")
    h.push_str("declare ptr @grace_re_replace_all(ptr, ptr, ptr)\n")
    h.push_str("declare noalias ptr @grace_cli_new(ptr, ptr, ptr)\n")
    h.push_str("declare void @grace_cli_flag(ptr, ptr, ptr, ptr)\n")
    h.push_str("declare void @grace_cli_opt(ptr, ptr, ptr, ptr, ptr)\n")
    h.push_str("declare i64 @grace_cli_parse(ptr)\n")
    h.push_str("declare i64 @grace_cli_parse_args(ptr, ptr)\n")
    h.push_str("declare i64 @grace_cli_has(ptr, ptr)\n")
    h.push_str("declare ptr @grace_cli_get(ptr, ptr)\n")
    h.push_str("declare i64 @grace_cli_get_i64(ptr, ptr, i64)\n")
    h.push_str("declare i64 @grace_cli_pos_count(ptr)\n")
    h.push_str("declare ptr @grace_cli_pos(ptr, i64)\n")
    h.push_str("declare ptr @grace_cli_subcommand(ptr)\n")
    h.push_str("declare i64 @grace_cli_wants_help(ptr)\n")
    h.push_str("declare i64 @grace_cli_wants_version(ptr)\n")
    h.push_str("declare ptr @grace_cli_help_text(ptr)\n")
    h.push_str("declare void @grace_cli_free(ptr)\n")
    h.push_str("declare i64 @grace_term_is_tty()\n")
    h.push_str("declare i64 @grace_term_width()\n")
    h.push_str("declare i64 @grace_term_color_enabled()\n")
    h.push_str("declare ptr @grace_ansi_wrap(ptr, ptr)\n")
    h.push_str("declare ptr @grace_ansi_strip(ptr)\n")
    h.push_str("declare ptr @grace_cli_prompt(ptr)\n")
    h.push_str("declare i64 @grace_cli_confirm(ptr, i64)\n")
    h.push_str("declare void @grace_io_print(ptr)\n")
    h.push_str("declare void @grace_io_println(ptr)\n")
    h.push_str("declare void @grace_io_eprintln(ptr)\n")
    h.push_str("declare void @grace_io_eprint(ptr)\n")
    h.push_str("declare void @grace_io_flush()\n")
    h.push_str("declare ptr @grace_fs_read_text(ptr)\n")
    h.push_str("declare noalias ptr @grace_fs_read_bytes(ptr)\n")
    h.push_str("declare i64 @grace_fs_write_text(ptr, ptr)\n")
    h.push_str("declare i64 @grace_fs_write_bytes(ptr, ptr)\n")
    h.push_str("declare i64 @grace_fs_exists(ptr)\n")
    h.push_str("declare i64 @grace_fs_file_size(ptr)\n")
    h.push_str("declare i64 @grace_fs_remove(ptr)\n")
    h.push_str("declare i64 @grace_fs_mkdir_all(ptr)\n")
    h.push_str("declare i64 @grace_fs_copy_file(ptr, ptr)\n")
    h.push_str("declare i64 @grace_fs_is_file(ptr)\n")
    h.push_str("declare i64 @grace_fs_is_dir(ptr)\n")
    h.push_str("declare i64 @grace_fs_mtime_sec(ptr)\n")
    h.push_str("declare i64 @grace_fs_rename(ptr, ptr)\n")
    h.push_str("declare i64 @grace_fs_hard_link(ptr, ptr)\n")
    h.push_str("declare i64 @grace_fs_chmod_exec(ptr)\n")
    h.push_str("declare i64 @grace_fs_remove_all(ptr)\n")
    h.push_str("declare noalias ptr @grace_fs_list_dir(ptr)\n")
    h.push_str("declare ptr @grace_fs_path_parent(ptr)\n")
    h.push_str("declare ptr @grace_fs_path_stem(ptr)\n")
    h.push_str("declare ptr @grace_fs_path_ext(ptr)\n")
    h.push_str("declare ptr @grace_fs_path_join(ptr, ptr)\n")
    h.push_str("declare i64 @grace_fs_append_text(ptr, ptr)\n")
    h.push_str("declare noalias ptr @grace_fs_walk_dir(ptr)\n")
    h.push_str("declare noalias ptr @grace_fs_read_lines(ptr)\n")
    h.push_str("declare ptr @grace_fs_abs_path(ptr)\n")
    h.push_str("declare i64 @grace_fs_glob_match(ptr, ptr)\n")
    h.push_str("declare void @grace_sys_init_args(i32, ptr)\n")
    h.push_str("declare i64 @grace_sys_argc()\n")
    h.push_str("declare ptr @grace_sys_arg(i64)\n")
    h.push_str("declare ptr @grace_sys_env(ptr)\n")
    h.push_str("declare i64 @grace_sys_has_env(ptr)\n")
    h.push_str("declare i64 @grace_sys_pid()\n")
    h.push_str("declare ptr @grace_sys_arch()\n")
    h.push_str("declare ptr @grace_sys_os()\n")
    h.push_str("declare ptr @grace_sys_cwd()\n")
    h.push_str("declare ptr @grace_sys_temp_dir()\n")
    h.push_str("declare ptr @grace_sys_find_in_path(ptr)\n")
    h.push_str("declare i64 @grace_sys_exec_argv(ptr)\n")
    h.push_str("declare i64 @grace_sys_exec_capture(ptr)\n")
    h.push_str("declare i64 @grace_sys_exec_capture_stdin(ptr, ptr)\n")
    h.push_str("declare ptr @grace_sys_last_stdout()\n")
    h.push_str("declare ptr @grace_sys_last_stderr()\n")
    h.push_str("declare i64 @grace_sys_cpu_count()\n")
    h.push_str("declare i64 @grace_sys_exec_parallel(ptr, i64)\n")
    h.push_str("declare ptr @grace_sys_read_stdin_line()\n")
    h.push_str("declare i64 @grace_sys_stdin_eof()\n")
    h.push_str("declare ptr @grace_sys_read_stdin_bytes(i64)\n")
    h.push_str("declare void @grace_sys_exit(i64) #0\n")
    h.push_str("declare i64 @grace_sys_set_env(ptr, ptr)\n")
    h.push_str("declare i64 @grace_sys_unset_env(ptr)\n")
    h.push_str("declare i64 @grace_sys_chdir(ptr)\n")
    h.push_str("declare ptr @grace_sys_read_stdin_all()\n")
    h.push_str("declare ptr @grace_sys_home_dir()\n")
    h.push_str("declare noalias ptr @grace_html_new()\n")
    h.push_str("declare noalias ptr @grace_html_with_capacity(i64)\n")
    h.push_str("declare void @grace_html_free(ptr)\n")
    h.push_str("declare i64 @grace_html_len(ptr)\n")
    h.push_str("declare void @grace_html_clear(ptr)\n")
    h.push_str("declare ptr @grace_html_finish(ptr)\n")
    h.push_str("declare ptr @grace_html_into_str(ptr)\n")
    h.push_str("declare void @grace_html_raw(ptr, ptr)\n")
    h.push_str("declare void @grace_html_raw_len(ptr, ptr, i64)\n")
    h.push_str("declare void @grace_html_text(ptr, ptr)\n")
    h.push_str("declare void @grace_html_i64(ptr, i64)\n")
    h.push_str("declare void @grace_html_bool(ptr, i64)\n")
    h.push_str("declare void @grace_html_open(ptr, ptr, ptr)\n")
    h.push_str("declare void @grace_html_open_id(ptr, ptr, ptr, ptr)\n")
    h.push_str("declare void @grace_html_open_attrs(ptr, ptr, ptr)\n")
    h.push_str("declare void @grace_html_close(ptr, ptr)\n")
    h.push_str("declare void @grace_html_elem(ptr, ptr, ptr, ptr)\n")
    h.push_str("declare void @grace_html_link(ptr, ptr, ptr, ptr)\n")
    h.push_str("declare void @grace_html_code_grace(ptr, ptr)\n")
    h.push_str("declare void @grace_html_island(ptr, ptr, ptr, ptr, ptr, ptr)\n")
    h.push_str("declare noalias ptr @grace_ui_elem(ptr, ptr, ptr)\n")
    h.push_str("declare noalias ptr @grace_ui_fragment()\n")
    h.push_str("declare noalias ptr @grace_ui_text_node(ptr)\n")
    h.push_str("declare ptr @grace_ui_retain(ptr)\n")
    h.push_str("declare void @grace_ui_free(ptr)\n")
    h.push_str("declare void @grace_ui_set_prop_str(ptr, ptr, ptr)\n")
    h.push_str("declare void @grace_ui_set_prop_i64(ptr, ptr, i64)\n")
    h.push_str("declare void @grace_ui_set_prop_bool(ptr, ptr, i64)\n")
    h.push_str("declare void @grace_ui_append_child(ptr, ptr)\n")
    h.push_str("declare void @grace_ui_append_text(ptr, ptr)\n")
    h.push_str("declare void @grace_ui_append_i64(ptr, i64)\n")
    h.push_str("declare void @grace_ui_append_bool(ptr, i64)\n")
    h.push_str("declare ptr @grace_ui_tag(ptr)\n")
    h.push_str("declare ptr @grace_ui_id(ptr)\n")
    h.push_str("declare ptr @grace_ui_class(ptr)\n")
    h.push_str("declare ptr @grace_ui_text(ptr)\n")
    h.push_str("declare ptr @grace_ui_prop(ptr, ptr)\n")
    h.push_str("declare i64 @grace_ui_has_prop(ptr, ptr)\n")
    h.push_str("declare i64 @grace_ui_child_count(ptr)\n")
    h.push_str("declare ptr @grace_ui_child(ptr, i64)\n")
    h.push_str("declare ptr @grace_ui_find_id(ptr, ptr)\n")
    h.push_str("declare ptr @grace_ui_to_json(ptr)\n")
    h.push_str("declare ptr @grace_ui_to_html(ptr)\n")
    h.push_str("declare i64 @grace_ui_diff_count(ptr, ptr)\n")
    h.push_str("declare ptr @grace_web_escape_html(ptr)\n")
    h.push_str("declare ptr @grace_web_escape_attr(ptr)\n")
    h.push_str("declare ptr @grace_web_slugify(ptr)\n")
    h.push_str("declare ptr @grace_web_minify_css(ptr)\n")
    h.push_str("declare ptr @grace_web_highlight_grace(ptr)\n")
    h.push_str("declare ptr @grace_web_markdown_to_html(ptr)\n")
    h.push_str("declare ptr @grace_web_document(ptr, ptr, ptr, ptr, ptr)\n")
    h.push_str("declare ptr @grace_web_islands_runtime_js()\n")
    h.push_str("declare ptr @grace_web_island_tag(ptr, ptr, ptr, ptr, ptr)\n")
    h.push_str("declare noalias ptr @grace_http_new()\n")
    h.push_str("declare void @grace_http_route(ptr, ptr, ptr, i64)\n")
    h.push_str("declare void @grace_http_get_html(ptr, ptr, ptr)\n")
    h.push_str("declare void @grace_http_get_json(ptr, ptr, ptr)\n")
    h.push_str("declare void @grace_http_get_text(ptr, ptr, ptr)\n")
    h.push_str("declare void @grace_http_static_dir(ptr, ptr)\n")
    h.push_str("declare void @grace_http_cors(ptr, ptr)\n")
    h.push_str("declare void @grace_http_logger(ptr, i64)\n")
    h.push_str("declare i64 @grace_http_listen_host(ptr, ptr, i64)\n")
    h.push_str("declare i64 @grace_http_listen(ptr, i64)\n")
    h.push_str("declare i64 @grace_http_start_bg(ptr, i64)\n")
    h.push_str("declare i64 @grace_http_bound_port(ptr)\n")
    h.push_str("declare void @grace_http_stop(ptr)\n")
    h.push_str("declare void @grace_http_free(ptr)\n")
    h.push_str("declare i64 @grace_http_serve_dir(i64, ptr)\n")
    h.push_str("declare ptr @grace_url_encode(ptr)\n")
    h.push_str("declare ptr @grace_url_decode(ptr)\n")
    h.push_str("declare ptr @grace_http_req_method(ptr)\n")
    h.push_str("declare ptr @grace_http_req_path(ptr)\n")
    h.push_str("declare ptr @grace_http_req_raw_query(ptr)\n")
    h.push_str("declare ptr @grace_http_req_body(ptr)\n")
    h.push_str("declare ptr @grace_http_req_remote_addr(ptr)\n")
    h.push_str("declare ptr @grace_http_req_param(ptr, ptr)\n")
    h.push_str("declare ptr @grace_http_req_query(ptr, ptr)\n")
    h.push_str("declare ptr @grace_http_req_query_or(ptr, ptr, ptr)\n")
    h.push_str("declare i64 @grace_http_req_query_i64(ptr, ptr, i64)\n")
    h.push_str("declare ptr @grace_http_req_header(ptr, ptr)\n")
    h.push_str("declare ptr @grace_http_req_cookie(ptr, ptr)\n")
    h.push_str("declare noalias ptr @grace_http_req_json(ptr)\n")
    h.push_str("declare noalias ptr @grace_http_resp_new(i64, ptr, ptr)\n")
    h.push_str("declare noalias ptr @grace_http_resp_html(i64, ptr)\n")
    h.push_str("declare noalias ptr @grace_http_resp_json(i64, ptr)\n")
    h.push_str("declare noalias ptr @grace_http_resp_text(i64, ptr)\n")
    h.push_str("declare noalias ptr @grace_http_resp_empty(i64)\n")
    h.push_str("declare noalias ptr @grace_http_resp_redirect(ptr, i64)\n")
    h.push_str("declare ptr @grace_http_resp_set_status(ptr, i64)\n")
    h.push_str("declare ptr @grace_http_resp_header(ptr, ptr, ptr)\n")
    h.push_str("declare ptr @grace_http_resp_cookie(ptr, ptr, ptr)\n")
    h.push_str("declare void @grace_http_resp_free(ptr)\n")
    h.push_str("declare noalias ptr @grace_http_client_request(ptr, ptr, ptr, ptr, ptr)\n")
    h.push_str("declare i64 @grace_http_cresp_status(ptr)\n")
    h.push_str("declare i64 @grace_http_cresp_ok(ptr)\n")
    h.push_str("declare ptr @grace_http_cresp_body(ptr)\n")
    h.push_str("declare ptr @grace_http_cresp_header(ptr, ptr)\n")
    h.push_str("declare noalias ptr @grace_http_cresp_json(ptr)\n")
    h.push_str("declare void @grace_http_cresp_free(ptr)\n")
    h.push_str("declare i64 @grace_time_now_ns()\n")
    h.push_str("declare i64 @grace_time_unix_sec()\n")
    h.push_str("declare i64 @grace_time_unix_ms()\n")
    h.push_str("declare ptr @grace_time_format_iso8601(i64)\n")
    h.push_str("declare ptr @grace_time_format_http_date(i64)\n")
    h.push_str("declare void @grace_time_sleep_ms(i64)\n")
    h.push_str("declare noalias ptr @grace_arena_new()\n")
    h.push_str("declare ptr @grace_arena_alloc(ptr, i64)\n")
    h.push_str("declare void @grace_arena_free(ptr)\n")
    h.push_str("declare void @grace_arena_push()\n")
    h.push_str("declare void @grace_arena_pop()\n")
    h.push_str("declare noalias ptr @grace_alloc_struct_slow(i64)\n")
    h.push_str("declare void @grace_sim_enter(i64)\n")
    h.push_str("declare void @grace_sim_leave()\n")
    h.push_str("declare i64 @grace_clock_now_ns()\n")
    h.push_str("declare void @grace_task_sleep_ns(i64)\n")
    h.push_str("declare i64 @grace_sim_race2(ptr, ptr)\n")
    h.push_str("declare i64 @grace_opt_affine_pow(i64, i64, i64, i64, i64)\n")
    h.push_str("declare noalias ptr @malloc(i64)\n")
    if checked_arith {
        h.push_str("declare %OverflowI64 @llvm.sadd.with.overflow.i64(i64, i64)\n")
        h.push_str("declare %OverflowI64 @llvm.ssub.with.overflow.i64(i64, i64)\n")
        h.push_str("declare %OverflowI64 @llvm.smul.with.overflow.i64(i64, i64)\n")
    }
    h.finish()
}

pub fn emit_runtime_header(portable: bool, checked_arith: bool) -> str {
    emit_runtime_header_for_target(portable, checked_arith, "")
}

// ---------------------------------------------------------------------------
// Generic C-ABI Runtime Call Emitters
// ---------------------------------------------------------------------------
// `sig` encodes parameter types using single chars: 'p' = ptr, 'i' = i64.
// `ret_mode`: 0 = void (returns "0"), 1 = i64, 2 = ptr (ptrtoint -> i64).
fn emit_rt_call(sym: str, ret_mode: i64, sig: str, args: StrVec) -> str {
    let n = str.len(sig)
    var p_sb = StringBuilder.with_capacity(64)
    var i: i64 = 0
    while i < n {
        if i > 0 { p_sb.push_str(", ") }
        var av: str = "0"
        if i < args.len() { av = args.get(i) }
        if str.byte_at(sig, i) == 112 { // 'p'
            let pv = to_ptr(av)
            p_sb.push_str("ptr ")
            p_sb.push_str(pv)
        } else {
            p_sb.push_str("i64 ")
            p_sb.push_str(av)
        }
        i += 1
    }
    let plist = p_sb.finish()
    if ret_mode == 0 {
        ir_s("  call void "); ir_s(sym); ir_s("("); ir_s(plist); ir_ln(")")
        return "0"
    }
    if ret_mode == 1 {
        let r = next_tmp()
        ir_s("  "); ir_s(r); ir_s(" = call i64 "); ir_s(sym); ir_s("("); ir_s(plist); ir_ln(")")
        return r
    }
    let p = next_tmp()
    let r = next_tmp()
    ir_s("  "); ir_s(p); ir_s(" = call ptr "); ir_s(sym); ir_s("("); ir_s(plist); ir_ln(")")
    ir_s("  "); ir_s(r); ir_s(" = ptrtoint ptr "); ir_s(p); ir_ln(" to i64")
    r
}

// Returns "" if (module, method) is not a built-in static stdlib call; otherwise returns LLVM reg.
pub fn cg_emit_static_stdlib(m: str, method: str, av: StrVec) -> str {
    // Container constructors
    if str.eq(m, "Vec") {
        if str.eq(method, "new") { return emit_rt_call("@grace_vec_new", 2, "", av) }
        if str.eq(method, "with_capacity") { return emit_rt_call("@grace_vec_with_capacity", 2, "i", av) }
        if str.eq(method, "zeroed") { return emit_rt_call("@grace_vec_zeroed", 2, "i", av) }
    } else if str.eq(m, "Bytes") {
        if str.eq(method, "new") { return emit_rt_call("@grace_bytes_new", 2, "", av) }
        if str.eq(method, "with_capacity") { return emit_rt_call("@grace_bytes_with_capacity", 2, "i", av) }
        if str.eq(method, "zeroed") { return emit_rt_call("@grace_bytes_zeroed", 2, "i", av) }
    } else if str.eq(m, "Arena") {
        if str.eq(method, "new") || str.eq(method, "with_capacity") { return emit_rt_call("@grace_arena_new", 2, "", av) }
    } else if str.eq(m, "HashMap") {
        if str.eq(method, "new") { return emit_rt_call("@grace_map_new", 2, "", av) }
        if str.eq(method, "with_capacity") { return emit_rt_call("@grace_map_with_capacity", 2, "i", av) }
    } else if str.eq(m, "SecureMap") {
        if str.eq(method, "new") { return emit_rt_call("@grace_smap_new", 2, "", av) }
        if str.eq(method, "with_capacity") { return emit_rt_call("@grace_smap_with_capacity", 2, "i", av) }
    } else if str.eq(m, "HashSet") {
        if str.eq(method, "new") { return emit_rt_call("@grace_set_new", 2, "", av) }
        if str.eq(method, "with_capacity") { return emit_rt_call("@grace_set_with_capacity", 2, "i", av) }
    } else if str.eq(m, "StrMap") {
        if str.eq(method, "new") { return emit_rt_call("@grace_strmap_new", 2, "", av) }
        if str.eq(method, "with_capacity") { return emit_rt_call("@grace_strmap_with_capacity", 2, "i", av) }
    } else if str.eq(m, "BitSet") {
        if str.eq(method, "new") { return emit_rt_call("@grace_bitset_new", 2, "i", av) }
    } else if str.eq(m, "Deque") {
        if str.eq(method, "new") { return emit_rt_call("@grace_deque_new", 2, "", av) }
        if str.eq(method, "with_capacity") { return emit_rt_call("@grace_deque_with_capacity", 2, "i", av) }
    } else if str.eq(m, "BinaryHeap") {
        if str.eq(method, "new") { return emit_rt_call("@grace_heap_new", 2, "", av) }
        if str.eq(method, "with_capacity") { return emit_rt_call("@grace_heap_with_capacity", 2, "i", av) }
    } else if str.eq(m, "StringBuilder") {
        if str.eq(method, "new") { return emit_rt_call("@grace_sb_new", 2, "", av) }
        if str.eq(method, "with_capacity") { return emit_rt_call("@grace_sb_with_capacity", 2, "i", av) }
    } else if str.eq(m, "StrVec") {
        if str.eq(method, "new") { return emit_rt_call("@grace_strvec_new", 2, "", av) }
        if str.eq(method, "with_capacity") { return emit_rt_call("@grace_strvec_with_capacity", 2, "i", av) }
    } else if str.eq(m, "Html") {
        if str.eq(method, "new") { return emit_rt_call("@grace_html_new", 2, "", av) }
        if str.eq(method, "with_capacity") { return emit_rt_call("@grace_html_with_capacity", 2, "i", av) }
    } else if str.eq(m, "HttpServer") {
        if str.eq(method, "new") { return emit_rt_call("@grace_http_new", 2, "", av) }
    } else if str.eq(m, "JsonDoc") {
        if str.eq(method, "parse") { return emit_rt_call("@grace_json_parse", 2, "p", av) }
    } else if str.eq(m, "TomlDoc") {
        if str.eq(method, "parse") { return emit_rt_call("@grace_toml_parse", 2, "p", av) }
    } else if str.eq(m, "TomlBuilder") {
        if str.eq(method, "new") { return emit_rt_call("@grace_tb_new", 2, "", av) }
        if str.eq(method, "with_capacity") { return emit_rt_call("@grace_tb_with_capacity", 2, "i", av) }
    } else if str.eq(m, "YamlDoc") {
        if str.eq(method, "parse") { return emit_rt_call("@grace_yaml_parse", 2, "p", av) }
    } else if str.eq(m, "YamlBuilder") {
        if str.eq(method, "new") { return emit_rt_call("@grace_yb_new", 2, "", av) }
        if str.eq(method, "with_capacity") { return emit_rt_call("@grace_yb_with_capacity", 2, "i", av) }
    } else if str.eq(m, "Rng") {
        if str.eq(method, "seeded") { return emit_rt_call("@grace_rng_seeded", 2, "i", av) }
    } else if str.eq(m, "AtomicI64") {
        if str.eq(method, "new") { return emit_rt_call("@grace_atomic_new", 2, "i", av) }
    } else if str.eq(m, "JsonBuilder") {
        if str.eq(method, "new") { return emit_rt_call("@grace_jb_new", 2, "", av) }
        if str.eq(method, "with_capacity") { return emit_rt_call("@grace_jb_with_capacity", 2, "i", av) }
    } else if str.eq(m, "Dict") {
        if str.eq(method, "new") { return emit_rt_call("@grace_dict_new", 2, "", av) }
        if str.eq(method, "with_capacity") { return emit_rt_call("@grace_dict_with_capacity", 2, "i", av) }
    } else if str.eq(m, "Regex") {
        if str.eq(method, "compile") { return emit_rt_call("@grace_regex_compile", 2, "p", av) }
    } else if str.eq(m, "Cli") {
        if str.eq(method, "new") { return emit_rt_call("@grace_cli_new", 2, "ppp", av) }
    } else if str.eq(m, "Response") {
        if str.eq(method, "new") { return emit_rt_call("@grace_http_resp_new", 2, "ipp", av) }
        if str.eq(method, "html") {
            if av.len() == 1 {
                var a2 = StrVec.with_capacity(2)
                a2.push("200")
                a2.push(av.get(0))
                return emit_rt_call("@grace_http_resp_html", 2, "ip", a2)
            }
            return emit_rt_call("@grace_http_resp_html", 2, "ip", av)
        }
        if str.eq(method, "json") {
            if av.len() == 1 {
                var a2 = StrVec.with_capacity(2)
                a2.push("200")
                a2.push(av.get(0))
                return emit_rt_call("@grace_http_resp_json", 2, "ip", a2)
            }
            return emit_rt_call("@grace_http_resp_json", 2, "ip", av)
        }
        if str.eq(method, "text") {
            if av.len() == 1 {
                var a2 = StrVec.with_capacity(2)
                a2.push("200")
                a2.push(av.get(0))
                return emit_rt_call("@grace_http_resp_text", 2, "ip", a2)
            }
            return emit_rt_call("@grace_http_resp_text", 2, "ip", av)
        }
        if str.eq(method, "empty") {
            if av.len() == 0 {
                var a1 = StrVec.with_capacity(1)
                a1.push("204")
                return emit_rt_call("@grace_http_resp_empty", 2, "i", a1)
            }
            return emit_rt_call("@grace_http_resp_empty", 2, "i", av)
        }
        if str.eq(method, "redirect") {
            if av.len() == 1 {
                var a2 = StrVec.with_capacity(2)
                a2.push(av.get(0))
                a2.push("302")
                return emit_rt_call("@grace_http_resp_redirect", 2, "pi", a2)
            }
            return emit_rt_call("@grace_http_resp_redirect", 2, "pi", av)
        }
    } else if str.eq(m, "__rt") {
        // Private runtime intrinsic bridge — called only by `std.*` modules!
        if str.eq(method, "math_popcnt") { return emit_rt_call("@grace_math_popcnt", 1, "i", av) }
        if str.eq(method, "math_clz") { return emit_rt_call("@grace_math_clz", 1, "i", av) }
        if str.eq(method, "math_ctz") { return emit_rt_call("@grace_math_ctz", 1, "i", av) }
        if str.eq(method, "math_rotl") { return emit_rt_call("@grace_math_rotl", 1, "ii", av) }
        if str.eq(method, "math_rotr") { return emit_rt_call("@grace_math_rotr", 1, "ii", av) }
        if str.eq(method, "math_saturating_add") { return emit_rt_call("@grace_math_saturating_add", 1, "ii", av) }
        if str.eq(method, "math_saturating_sub") { return emit_rt_call("@grace_math_saturating_sub", 1, "ii", av) }
        if str.eq(method, "bits_zigzag_decode") { return emit_rt_call("@grace_bits_zigzag_decode", 1, "i", av) }
        if str.eq(method, "bits_varint_len") { return emit_rt_call("@grace_bits_varint_len", 1, "i", av) }
        if str.eq(method, "bits_bswap64") { return emit_rt_call("@grace_bits_bswap64", 1, "i", av) }
        if str.eq(method, "bits_bswap32") { return emit_rt_call("@grace_bits_bswap32", 1, "i", av) }
        if str.eq(method, "bytes_find_byte") { return emit_rt_call("@grace_bytes_find_byte", 1, "pii", av) }
        if str.eq(method, "bytes_count_byte") { return emit_rt_call("@grace_bytes_count_byte", 1, "pi", av) }
        if str.eq(method, "bytes_eq") { return emit_rt_call("@grace_bytes_eq", 1, "pp", av) }
        if str.eq(method, "bytes_fill") { return emit_rt_call("@grace_bytes_fill", 0, "pi", av) }
        if str.eq(method, "str_len") { return emit_rt_call("@grace_str_len", 1, "p", av) }
        if str.eq(method, "str_eq") { return emit_rt_call("@grace_str_eq", 1, "pp", av) }
        if str.eq(method, "str_cmp") { return emit_rt_call("@grace_str_cmp", 1, "pp", av) }
        if str.eq(method, "str_find") { return emit_rt_call("@grace_str_find", 1, "pp", av) }
        if str.eq(method, "str_starts_with") { return emit_rt_call("@grace_str_starts_with", 1, "pp", av) }
        if str.eq(method, "str_ends_with") { return emit_rt_call("@grace_str_ends_with", 1, "pp", av) }
        if str.eq(method, "str_count_byte") { return emit_rt_call("@grace_str_count_byte", 1, "pi", av) }
        if str.eq(method, "str_is_valid_utf8") { return emit_rt_call("@grace_str_is_valid_utf8", 1, "p", av) }
        if str.eq(method, "str_parse_i64_or") { return emit_rt_call("@grace_str_parse_i64_or", 1, "pi", av) }
        if str.eq(method, "str_trim") { return emit_rt_call("@grace_str_trim", 2, "p", av) }
        if str.eq(method, "str_to_ascii_lower") { return emit_rt_call("@grace_str_to_ascii_lower", 2, "p", av) }
        if str.eq(method, "str_to_ascii_upper") { return emit_rt_call("@grace_str_to_ascii_upper", 2, "p", av) }
        if str.eq(method, "str_from_i64") { return emit_rt_call("@grace_str_from_i64", 2, "i", av) }
        if str.eq(method, "str_byte_at") { return emit_rt_call("@grace_str_byte_at", 1, "pi", av) }
        if str.eq(method, "str_slice") { return emit_rt_call("@grace_str_slice", 2, "pii", av) }
        if str.eq(method, "str_concat") { return emit_rt_call("@grace_str_concat", 2, "pp", av) }
        if str.eq(method, "str_from_byte") { return emit_rt_call("@grace_str_from_byte", 2, "i", av) }
        if str.eq(method, "str_find_from") { return emit_rt_call("@grace_str_find_from", 1, "ppi", av) }
        if str.eq(method, "str_replace_all") { return emit_rt_call("@grace_str_replace_all", 2, "ppp", av) }
        if str.eq(method, "str_parse_f64_bits") { return emit_rt_call("@grace_str_parse_f64_bits", 1, "p", av) }
        if str.eq(method, "str_parse_f64_or") { return emit_rt_call("@grace_str_parse_f64_or", 1, "pi", av) }
        if str.eq(method, "str_from_f64") { return emit_rt_call("@grace_str_from_f64", 2, "ii", av) }
        if str.eq(method, "str_split") { return emit_rt_call("@grace_str_split", 2, "pp", av) }
        if str.eq(method, "str_lines") { return emit_rt_call("@grace_str_lines", 2, "p", av) }
        if str.eq(method, "str_repeat") { return emit_rt_call("@grace_str_repeat", 2, "pi", av) }
        if str.eq(method, "str_pad_left") { return emit_rt_call("@grace_str_pad_left", 2, "pip", av) }
        if str.eq(method, "str_pad_right") { return emit_rt_call("@grace_str_pad_right", 2, "pip", av) }
        if str.eq(method, "str_rfind") { return emit_rt_call("@grace_str_rfind", 1, "pp", av) }
        if str.eq(method, "str_strip_prefix") { return emit_rt_call("@grace_str_strip_prefix", 2, "pp", av) }
        if str.eq(method, "str_strip_suffix") { return emit_rt_call("@grace_str_strip_suffix", 2, "pp", av) }
        if str.eq(method, "sort_i64_asc") { return emit_rt_call("@grace_sort_i64_asc", 0, "p", av) }
        if str.eq(method, "sort_i64_desc") { return emit_rt_call("@grace_sort_i64_desc", 0, "p", av) }
        if str.eq(method, "sort_nth_i64") { return emit_rt_call("@grace_sort_nth_i64", 1, "pi", av) }
        if str.eq(method, "hash_wyhash_u64") { return emit_rt_call("@grace_hash_wyhash_u64", 1, "ii", av) }
        if str.eq(method, "hash_wyhash_bytes") { return emit_rt_call("@grace_hash_wyhash_bytes", 1, "pi", av) }
        if str.eq(method, "hash_wyhash_str") { return emit_rt_call("@grace_hash_wyhash_str", 1, "pi", av) }
        if str.eq(method, "hash_crc32c_bytes") { return emit_rt_call("@grace_hash_crc32c_bytes", 1, "p", av) }
        if str.eq(method, "hash_crc32c_str") { return emit_rt_call("@grace_hash_crc32c_str", 1, "p", av) }
        if str.eq(method, "hash_siphash13_bytes") { return emit_rt_call("@grace_hash_siphash13_bytes", 1, "pii", av) }
        if str.eq(method, "hash_fnv1a_bytes") { return emit_rt_call("@grace_hash_fnv1a_bytes", 1, "p", av) }
        if str.eq(method, "crypto_sha256_str") { return emit_rt_call("@grace_crypto_sha256_str", 2, "p", av) }
        if str.eq(method, "crypto_sha256_bytes") { return emit_rt_call("@grace_crypto_sha256_bytes", 2, "p", av) }
        if str.eq(method, "crypto_sha256_raw") { return emit_rt_call("@grace_crypto_sha256_raw", 2, "p", av) }
        if str.eq(method, "crypto_hmac_sha256_str") { return emit_rt_call("@grace_crypto_hmac_sha256_str", 2, "pp", av) }
        if str.eq(method, "crypto_chacha20_xor") { return emit_rt_call("@grace_crypto_chacha20_xor", 0, "pppi", av) }
        if str.eq(method, "crypto_ct_eq_bytes") { return emit_rt_call("@grace_crypto_ct_eq_bytes", 1, "pp", av) }
        if str.eq(method, "crypto_ct_eq_str") { return emit_rt_call("@grace_crypto_ct_eq_str", 1, "pp", av) }
        if str.eq(method, "enc_hex_encode_bytes") { return emit_rt_call("@grace_enc_hex_encode_bytes", 2, "p", av) }
        if str.eq(method, "enc_hex_encode_str") { return emit_rt_call("@grace_enc_hex_encode_str", 2, "p", av) }
        if str.eq(method, "enc_hex_decode") { return emit_rt_call("@grace_enc_hex_decode", 2, "p", av) }
        if str.eq(method, "enc_base64_encode_bytes") { return emit_rt_call("@grace_enc_base64_encode_bytes", 2, "p", av) }
        if str.eq(method, "enc_base64_encode_str") { return emit_rt_call("@grace_enc_base64_encode_str", 2, "p", av) }
        if str.eq(method, "enc_base64url_encode_bytes") { return emit_rt_call("@grace_enc_base64url_encode_bytes", 2, "p", av) }
        if str.eq(method, "enc_base64_decode") { return emit_rt_call("@grace_enc_base64_decode", 2, "p", av) }
        if str.eq(method, "json_parse") { return emit_rt_call("@grace_json_parse", 2, "p", av) }
        if str.eq(method, "json_validate") { return emit_rt_call("@grace_json_validate", 1, "p", av) }
        if str.eq(method, "json_minify") { return emit_rt_call("@grace_json_minify", 2, "p", av) }
        if str.eq(method, "json_stringify_i64_vec") { return emit_rt_call("@grace_json_stringify_i64_vec", 2, "p", av) }
        if str.eq(method, "toml_parse") { return emit_rt_call("@grace_toml_parse", 2, "p", av) }
        if str.eq(method, "toml_validate") { return emit_rt_call("@grace_toml_validate", 1, "p", av) }
        if str.eq(method, "toml_str_to_json") { return emit_rt_call("@grace_toml_str_to_json", 2, "p", av) }
        if str.eq(method, "yaml_parse") { return emit_rt_call("@grace_yaml_parse", 2, "p", av) }
        if str.eq(method, "yaml_validate") { return emit_rt_call("@grace_yaml_validate", 1, "p", av) }
        if str.eq(method, "yaml_str_to_json") { return emit_rt_call("@grace_yaml_str_to_json", 2, "p", av) }
        if str.eq(method, "io_print") { return emit_rt_call("@grace_io_print", 0, "p", av) }
        if str.eq(method, "io_println") { return emit_rt_call("@grace_io_println", 0, "p", av) }
        if str.eq(method, "io_eprintln") { return emit_rt_call("@grace_io_eprintln", 0, "p", av) }
        if str.eq(method, "io_eprint") { return emit_rt_call("@grace_io_eprint", 0, "p", av) }
        if str.eq(method, "io_flush") { return emit_rt_call("@grace_io_flush", 0, "", av) }
        if str.eq(method, "fs_read_text") { return emit_rt_call("@grace_fs_read_text", 2, "p", av) }
        if str.eq(method, "fs_read_bytes") { return emit_rt_call("@grace_fs_read_bytes", 2, "p", av) }
        if str.eq(method, "fs_write_text") { return emit_rt_call("@grace_fs_write_text", 1, "pp", av) }
        if str.eq(method, "fs_write_bytes") { return emit_rt_call("@grace_fs_write_bytes", 1, "pp", av) }
        if str.eq(method, "fs_exists") { return emit_rt_call("@grace_fs_exists", 1, "p", av) }
        if str.eq(method, "fs_file_size") { return emit_rt_call("@grace_fs_file_size", 1, "p", av) }
        if str.eq(method, "fs_remove") { return emit_rt_call("@grace_fs_remove", 1, "p", av) }
        if str.eq(method, "fs_mkdir_all") { return emit_rt_call("@grace_fs_mkdir_all", 1, "p", av) }
        if str.eq(method, "fs_copy_file") { return emit_rt_call("@grace_fs_copy_file", 1, "pp", av) }
        if str.eq(method, "fs_is_file") { return emit_rt_call("@grace_fs_is_file", 1, "p", av) }
        if str.eq(method, "fs_is_dir") { return emit_rt_call("@grace_fs_is_dir", 1, "p", av) }
        if str.eq(method, "fs_mtime_sec") { return emit_rt_call("@grace_fs_mtime_sec", 1, "p", av) }
        if str.eq(method, "fs_rename") { return emit_rt_call("@grace_fs_rename", 1, "pp", av) }
        if str.eq(method, "fs_hard_link") { return emit_rt_call("@grace_fs_hard_link", 1, "pp", av) }
        if str.eq(method, "fs_chmod_exec") { return emit_rt_call("@grace_fs_chmod_exec", 1, "p", av) }
        if str.eq(method, "fs_remove_all") { return emit_rt_call("@grace_fs_remove_all", 1, "p", av) }
        if str.eq(method, "fs_list_dir") { return emit_rt_call("@grace_fs_list_dir", 2, "p", av) }
        if str.eq(method, "fs_path_parent") { return emit_rt_call("@grace_fs_path_parent", 2, "p", av) }
        if str.eq(method, "fs_path_stem") { return emit_rt_call("@grace_fs_path_stem", 2, "p", av) }
        if str.eq(method, "fs_path_ext") { return emit_rt_call("@grace_fs_path_ext", 2, "p", av) }
        if str.eq(method, "fs_path_join") { return emit_rt_call("@grace_fs_path_join", 2, "pp", av) }
        if str.eq(method, "fs_append_text") { return emit_rt_call("@grace_fs_append_text", 1, "pp", av) }
        if str.eq(method, "fs_walk_dir") { return emit_rt_call("@grace_fs_walk_dir", 2, "p", av) }
        if str.eq(method, "fs_read_lines") { return emit_rt_call("@grace_fs_read_lines", 2, "p", av) }
        if str.eq(method, "fs_abs_path") { return emit_rt_call("@grace_fs_abs_path", 2, "p", av) }
        if str.eq(method, "fs_glob_match") { return emit_rt_call("@grace_fs_glob_match", 1, "pp", av) }
        if str.eq(method, "sys_argc") { return emit_rt_call("@grace_sys_argc", 1, "", av) }
        if str.eq(method, "sys_arg") { return emit_rt_call("@grace_sys_arg", 2, "i", av) }
        if str.eq(method, "sys_env") { return emit_rt_call("@grace_sys_env", 2, "p", av) }
        if str.eq(method, "sys_has_env") { return emit_rt_call("@grace_sys_has_env", 1, "p", av) }
        if str.eq(method, "sys_pid") { return emit_rt_call("@grace_sys_pid", 1, "", av) }
        if str.eq(method, "sys_arch") { return emit_rt_call("@grace_sys_arch", 2, "", av) }
        if str.eq(method, "sys_os") { return emit_rt_call("@grace_sys_os", 2, "", av) }
        if str.eq(method, "sys_cwd") { return emit_rt_call("@grace_sys_cwd", 2, "", av) }
        if str.eq(method, "sys_temp_dir") { return emit_rt_call("@grace_sys_temp_dir", 2, "", av) }
        if str.eq(method, "sys_find_in_path") { return emit_rt_call("@grace_sys_find_in_path", 2, "p", av) }
        if str.eq(method, "sys_exec_argv") { return emit_rt_call("@grace_sys_exec_argv", 1, "p", av) }
        if str.eq(method, "sys_exec_capture") { return emit_rt_call("@grace_sys_exec_capture", 1, "p", av) }
        if str.eq(method, "sys_exec_capture_stdin") { return emit_rt_call("@grace_sys_exec_capture_stdin", 1, "pp", av) }
        if str.eq(method, "sys_last_stdout") { return emit_rt_call("@grace_sys_last_stdout", 2, "", av) }
        if str.eq(method, "sys_last_stderr") { return emit_rt_call("@grace_sys_last_stderr", 2, "", av) }
        if str.eq(method, "sys_cpu_count") { return emit_rt_call("@grace_sys_cpu_count", 1, "", av) }
        if str.eq(method, "sys_exec_parallel") { return emit_rt_call("@grace_sys_exec_parallel", 1, "pi", av) }
        if str.eq(method, "sys_read_stdin_line") { return emit_rt_call("@grace_sys_read_stdin_line", 2, "", av) }
        if str.eq(method, "sys_stdin_eof") { return emit_rt_call("@grace_sys_stdin_eof", 1, "", av) }
        if str.eq(method, "sys_read_stdin_bytes") { return emit_rt_call("@grace_sys_read_stdin_bytes", 2, "i", av) }
        if str.eq(method, "sys_exit") { return emit_rt_call("@grace_sys_exit", 0, "i", av) }
        if str.eq(method, "sys_set_env") { return emit_rt_call("@grace_sys_set_env", 1, "pp", av) }
        if str.eq(method, "sys_unset_env") { return emit_rt_call("@grace_sys_unset_env", 1, "p", av) }
        if str.eq(method, "sys_chdir") { return emit_rt_call("@grace_sys_chdir", 1, "p", av) }
        if str.eq(method, "sys_read_stdin_all") { return emit_rt_call("@grace_sys_read_stdin_all", 2, "", av) }
        if str.eq(method, "sys_home_dir") { return emit_rt_call("@grace_sys_home_dir", 2, "", av) }
        if str.eq(method, "web_escape_html") { return emit_rt_call("@grace_web_escape_html", 2, "p", av) }
        if str.eq(method, "web_escape_attr") { return emit_rt_call("@grace_web_escape_attr", 2, "p", av) }
        if str.eq(method, "web_slugify") { return emit_rt_call("@grace_web_slugify", 2, "p", av) }
        if str.eq(method, "web_minify_css") { return emit_rt_call("@grace_web_minify_css", 2, "p", av) }
        if str.eq(method, "web_highlight_grace") { return emit_rt_call("@grace_web_highlight_grace", 2, "p", av) }
        if str.eq(method, "web_markdown_to_html") { return emit_rt_call("@grace_web_markdown_to_html", 2, "p", av) }
        if str.eq(method, "web_document") { return emit_rt_call("@grace_web_document", 2, "ppppp", av) }
        if str.eq(method, "web_islands_runtime_js") { return emit_rt_call("@grace_web_islands_runtime_js", 2, "", av) }
        if str.eq(method, "web_island_tag") { return emit_rt_call("@grace_web_island_tag", 2, "ppppp", av) }
        if str.eq(method, "http_serve_dir") { return emit_rt_call("@grace_http_serve_dir", 1, "ip", av) }
        if str.eq(method, "http_request") { return emit_rt_call("@grace_http_client_request", 2, "ppppp", av) }
        if str.eq(method, "http_url_encode") { return emit_rt_call("@grace_url_encode", 2, "p", av) }
        if str.eq(method, "http_url_decode") { return emit_rt_call("@grace_url_decode", 2, "p", av) }
        if str.eq(method, "time_now_ns") { return emit_rt_call("@grace_time_now_ns", 1, "", av) }
        if str.eq(method, "time_unix_sec") { return emit_rt_call("@grace_time_unix_sec", 1, "", av) }
        if str.eq(method, "time_unix_ms") { return emit_rt_call("@grace_time_unix_ms", 1, "", av) }
        if str.eq(method, "time_format_iso8601") { return emit_rt_call("@grace_time_format_iso8601", 2, "i", av) }
        if str.eq(method, "time_format_http_date") { return emit_rt_call("@grace_time_format_http_date", 2, "i", av) }
        if str.eq(method, "time_sleep_ms") { return emit_rt_call("@grace_time_sleep_ms", 0, "i", av) }
        if str.eq(method, "cli_term_is_tty") { return emit_rt_call("@grace_term_is_tty", 1, "", av) }
        if str.eq(method, "cli_term_width") { return emit_rt_call("@grace_term_width", 1, "", av) }
        if str.eq(method, "cli_term_color_enabled") { return emit_rt_call("@grace_term_color_enabled", 1, "", av) }
        if str.eq(method, "cli_ansi_wrap") { return emit_rt_call("@grace_ansi_wrap", 2, "pp", av) }
        if str.eq(method, "cli_ansi_strip") { return emit_rt_call("@grace_ansi_strip", 2, "p", av) }
        if str.eq(method, "cli_prompt") { return emit_rt_call("@grace_cli_prompt", 2, "p", av) }
        if str.eq(method, "cli_confirm") { return emit_rt_call("@grace_cli_confirm", 1, "pi", av) }
        if str.eq(method, "regex_is_match") { return emit_rt_call("@grace_re_is_match", 1, "pp", av) }
        if str.eq(method, "regex_find") { return emit_rt_call("@grace_re_find", 2, "pp", av) }
        if str.eq(method, "regex_replace_all") { return emit_rt_call("@grace_re_replace_all", 2, "ppp", av) }
        if str.eq(method, "rand_splitmix64") { return emit_rt_call("@grace_rand_splitmix64", 1, "i", av) }
    } else if str.eq(m, "Clock") {
        if str.eq(method, "now") { return emit_rt_call("@grace_clock_now_ns", 1, "", av) }
    } else if str.eq(m, "task") {
        if str.eq(method, "sleep") { return emit_rt_call("@grace_task_sleep_ns", 0, "i", av) }
    }
    ""
}

pub fn rt_return_kind(method: str) -> i64 {
    if str.eq(method, "str_trim") || str.eq(method, "str_to_ascii_lower") ||
        str.eq(method, "str_to_ascii_upper") || str.eq(method, "str_from_i64") ||
        str.eq(method, "str_from_f64") || str.eq(method, "str_slice") ||
        str.eq(method, "str_concat") || str.eq(method, "str_from_byte") ||
        str.eq(method, "str_replace_all") || str.eq(method, "str_repeat") ||
        str.eq(method, "str_pad_left") || str.eq(method, "str_pad_right") ||
        str.eq(method, "str_strip_prefix") || str.eq(method, "str_strip_suffix") ||
        str.eq(method, "fs_read_text") || str.eq(method, "fs_path_parent") ||
        str.eq(method, "fs_path_stem") || str.eq(method, "fs_path_ext") ||
        str.eq(method, "fs_path_join") || str.eq(method, "fs_abs_path") ||
        str.eq(method, "sys_arg") || str.eq(method, "sys_env") || str.eq(method, "sys_arch") ||
        str.eq(method, "sys_os") || str.eq(method, "sys_cwd") || str.eq(method, "sys_temp_dir") ||
        str.eq(method, "sys_find_in_path") || str.eq(method, "sys_last_stdout") ||
        str.eq(method, "sys_last_stderr") || str.eq(method, "sys_read_stdin_line") ||
        str.eq(method, "sys_read_stdin_bytes") || str.eq(method, "sys_read_stdin_all") ||
        str.eq(method, "sys_home_dir") || str.eq(method, "time_format_iso8601") ||
        str.eq(method, "time_format_http_date") || str.eq(method, "http_url_encode") ||
        str.eq(method, "http_url_decode") || str.eq(method, "cli_ansi_wrap") ||
        str.eq(method, "cli_ansi_strip") || str.eq(method, "cli_prompt") ||
        str.eq(method, "regex_find") || str.eq(method, "regex_replace_all") ||
        str.eq(method, "crypto_sha256_str") || str.eq(method, "crypto_sha256_bytes") ||
        str.eq(method, "crypto_hmac_sha256_str") || str.eq(method, "enc_hex_encode_bytes") ||
        str.eq(method, "enc_hex_encode_str") || str.eq(method, "enc_base64_encode_bytes") ||
        str.eq(method, "enc_base64_encode_str") || str.eq(method, "enc_base64url_encode_bytes") ||
        str.eq(method, "json_minify") || str.eq(method, "json_stringify_i64_vec") ||
        str.eq(method, "toml_str_to_json") || str.eq(method, "yaml_str_to_json") ||
        str.eq(method, "web_escape_html") || str.eq(method, "web_escape_attr") ||
        str.eq(method, "web_slugify") || str.eq(method, "web_minify_css") ||
        str.eq(method, "web_highlight_grace") || str.eq(method, "web_markdown_to_html") ||
        str.eq(method, "web_document") || str.eq(method, "web_islands_runtime_js") ||
        str.eq(method, "web_island_tag")
    {
        return LK_OWNED_STR
    }
    if str.eq(method, "str_split") || str.eq(method, "str_lines") ||
        str.eq(method, "fs_list_dir") || str.eq(method, "fs_walk_dir") || str.eq(method, "fs_read_lines")
    {
        return LK_STRVEC
    }
    if str.eq(method, "fs_read_bytes") || str.eq(method, "crypto_sha256_raw") ||
        str.eq(method, "enc_hex_decode") || str.eq(method, "enc_base64_decode")
    {
        return LK_BYTES
    }
    if str.eq(method, "json_parse") { return LK_JSON }
    if str.eq(method, "toml_parse") { return LK_TOML }
    if str.eq(method, "yaml_parse") { return LK_YAML }
    if str.eq(method, "http_request") { return LK_HTTP_CLIENT_RESP }
    if str.eq(method, "str_parse_f64_or") { return LK_FLOAT }
    if str.eq(method, "str_eq") || str.eq(method, "str_starts_with") || str.eq(method, "str_ends_with") ||
        str.eq(method, "str_is_valid_utf8") || str.eq(method, "bytes_eq") || str.eq(method, "json_validate") ||
        str.eq(method, "toml_validate") || str.eq(method, "yaml_validate") ||
        str.eq(method, "crypto_ct_eq_bytes") || str.eq(method, "crypto_ct_eq_str") ||
        str.eq(method, "fs_write_text") || str.eq(method, "fs_write_bytes") || str.eq(method, "fs_exists") ||
        str.eq(method, "fs_remove") || str.eq(method, "fs_mkdir_all") || str.eq(method, "fs_copy_file") ||
        str.eq(method, "fs_is_file") || str.eq(method, "fs_is_dir") || str.eq(method, "fs_rename") ||
        str.eq(method, "fs_hard_link") || str.eq(method, "fs_chmod_exec") || str.eq(method, "fs_remove_all") ||
        str.eq(method, "fs_append_text") || str.eq(method, "fs_glob_match") ||
        str.eq(method, "sys_has_env") || str.eq(method, "sys_stdin_eof") ||
        str.eq(method, "sys_set_env") || str.eq(method, "sys_unset_env") || str.eq(method, "sys_chdir") ||
        str.eq(method, "cli_term_is_tty") || str.eq(method, "cli_term_color_enabled") ||
        str.eq(method, "cli_confirm") || str.eq(method, "regex_is_match")
    {
        return LK_BOOL
    }
    LK_SCALAR
}

// Emits an instance method on a built-in container type. Returns "" if unhandled.
pub fn cg_emit_instance_stdlib(rk: i64, rv: str, method: str, av: StrVec) -> str {
    // Build full args list [rv, av[0], av[1], ...]
    var all = StrVec.with_capacity(av.len() + 1)
    all.push(rv)
    var i: i64 = 0
    while i < av.len() { all.push(av.get(i)); i += 1 }

    // Inline 6-instruction fast-path Vec.push / len / pop / clear!
    if lk_is_vec(rk) {
        if str.eq(method, "push") {
            let vp = to_ptr(rv)
            let val = av.get(0)
            let len_p = next_tmp()
            let cap_p = next_tmp()
            let len_v = next_tmp()
            let cap_v = next_tmp()
            let need = next_tmp()
            let grow_l = next_lbl("vec.grow")
            let store_l = next_lbl("vec.store")
            ir_s("  "); ir_s(len_p); ir_s(" = getelementptr inbounds i64, ptr "); ir_s(vp); ir_ln(", i64 1")
            ir_s("  "); ir_s(cap_p); ir_s(" = getelementptr inbounds i64, ptr "); ir_s(vp); ir_ln(", i64 2")
            ir_s("  "); ir_s(len_v); ir_s(" = load i64, ptr "); ir_ln(len_p)
            ir_s("  "); ir_s(cap_v); ir_s(" = load i64, ptr "); ir_ln(cap_p)
            ir_s("  "); ir_s(need); ir_s(" = icmp eq i64 "); ir_s(len_v); ir_s(", "); ir_ln(cap_v)
            ir_s("  br i1 "); ir_s(need); ir_s(", label %"); ir_s(grow_l); ir_s(", label %"); ir_s(store_l); ir_ln(", !prof !0")
            ir_s(grow_l); ir_ln(":")
            ir_s("  call void @grace_vec_grow(ptr "); ir_s(vp); ir_s(", i64 "); ir_s(val); ir_ln(")")
            let done_l = next_lbl("vec.done")
            ir_s("  br label %"); ir_ln(done_l)
            ir_s(store_l); ir_ln(":")
            let data_v = next_tmp()
            let slot = next_tmp()
            let nlen = next_tmp()
            ir_s("  "); ir_s(data_v); ir_s(" = load ptr, ptr "); ir_ln(vp)
            ir_s("  "); ir_s(slot); ir_s(" = getelementptr inbounds i64, ptr "); ir_s(data_v); ir_s(", i64 "); ir_ln(len_v)
            ir_s("  store i64 "); ir_s(val); ir_s(", ptr "); ir_ln(slot)
            ir_s("  "); ir_s(nlen); ir_s(" = add nuw i64 "); ir_s(len_v); ir_ln(", 1")
            ir_s("  store i64 "); ir_s(nlen); ir_s(", ptr "); ir_ln(len_p)
            ir_s("  br label %"); ir_ln(done_l)
            ir_s(done_l); ir_ln(":")
            return "0"
        }
        if str.eq(method, "len") {
            let vp = to_ptr(rv)
            let lp = next_tmp()
            let lv = next_tmp()
            ir_s("  "); ir_s(lp); ir_s(" = getelementptr i64, ptr "); ir_s(vp); ir_ln(", i64 1")
            ir_s("  "); ir_s(lv); ir_s(" = load i64, ptr "); ir_ln(lp)
            return lv
        }
        if str.eq(method, "is_empty") {
            let vp = to_ptr(rv)
            let lp = next_tmp()
            let lv = next_tmp()
            let z = next_tmp()
            let r = next_tmp()
            ir_s("  "); ir_s(lp); ir_s(" = getelementptr i64, ptr "); ir_s(vp); ir_ln(", i64 1")
            ir_s("  "); ir_s(lv); ir_s(" = load i64, ptr "); ir_ln(lp)
            ir_s("  "); ir_s(z); ir_s(" = icmp eq i64 "); ir_s(lv); ir_ln(", 0")
            ir_s("  "); ir_s(r); ir_s(" = zext i1 "); ir_s(z); ir_ln(" to i64")
            return r
        }
        if str.eq(method, "pop") { return emit_rt_call("@grace_vec_pop", 1, "p", all) }
        if str.eq(method, "clear") { return emit_rt_call("@grace_vec_clear", 0, "p", all) }
    } else if lk_is_bytes(rk) {
        if str.eq(method, "push") || str.eq(method, "push_byte") { return emit_rt_call("@grace_bytes_push", 0, "pi", all) }
        if str.eq(method, "len") {
            let vp = to_ptr(rv)
            let lp = next_tmp()
            let lv = next_tmp()
            ir_s("  "); ir_s(lp); ir_s(" = getelementptr i64, ptr "); ir_s(vp); ir_ln(", i64 1")
            ir_s("  "); ir_s(lv); ir_s(" = load i64, ptr "); ir_ln(lp)
            return lv
        }
        if str.eq(method, "clear") { return emit_rt_call("@grace_bytes_clear", 0, "p", all) }
        if str.eq(method, "push_str") { return emit_rt_call("@grace_bytes_push_str", 0, "pp", all) }
        if str.eq(method, "push_u32_le") { return emit_rt_call("@grace_bytes_push_u32_le", 0, "pi", all) }
        if str.eq(method, "push_u32_be") { return emit_rt_call("@grace_bytes_push_u32_be", 0, "pi", all) }
        if str.eq(method, "push_u64_le") { return emit_rt_call("@grace_bytes_push_u64_le", 0, "pi", all) }
        if str.eq(method, "push_u64_be") { return emit_rt_call("@grace_bytes_push_u64_be", 0, "pi", all) }
        if str.eq(method, "read_u32_le") { return emit_rt_call("@grace_bytes_read_u32_le", 1, "pi", all) }
        if str.eq(method, "read_u32_be") { return emit_rt_call("@grace_bytes_read_u32_be", 1, "pi", all) }
        if str.eq(method, "read_u64_le") { return emit_rt_call("@grace_bytes_read_u64_le", 1, "pi", all) }
        if str.eq(method, "read_u64_be") { return emit_rt_call("@grace_bytes_read_u64_be", 1, "pi", all) }
        if str.eq(method, "find_byte") { return emit_rt_call("@grace_bytes_find_byte", 1, "pii", all) }
        if str.eq(method, "count_byte") { return emit_rt_call("@grace_bytes_count_byte", 1, "pi", all) }
        if str.eq(method, "eq") { return emit_rt_call("@grace_bytes_eq", 1, "pp", all) }
        if str.eq(method, "fill") { return emit_rt_call("@grace_bytes_fill", 0, "pi", all) }
        if str.eq(method, "to_str") { return emit_rt_call("@grace_bytes_to_str", 2, "p", all) }
    } else if rk == LK_HASHMAP {
        if str.eq(method, "insert") { return emit_rt_call("@grace_map_insert", 0, "pii", all) }
        if str.eq(method, "get_or") { return emit_rt_call("@grace_map_get_or", 1, "pii", all) }
        if str.eq(method, "contains") { return emit_rt_call("@grace_map_contains", 1, "pi", all) }
        if str.eq(method, "remove") { return emit_rt_call("@grace_map_remove", 1, "pi", all) }
        if str.eq(method, "len") { return emit_rt_call("@grace_map_len", 1, "p", all) }
        if str.eq(method, "clear") { return emit_rt_call("@grace_map_clear", 0, "p", all) }
        if str.eq(method, "sum_values") { return emit_rt_call("@grace_map_sum_values", 1, "p", all) }
        if str.eq(method, "is_empty") {
            let l = emit_rt_call("@grace_map_len", 1, "p", all)
            let z = next_tmp()
            let r = next_tmp()
            ir_s("  "); ir_s(z); ir_s(" = icmp eq i64 "); ir_s(l); ir_ln(", 0")
            ir_s("  "); ir_s(r); ir_s(" = zext i1 "); ir_s(z); ir_ln(" to i64")
            return r
        }
    } else if rk == LK_HASHSET {
        if str.eq(method, "insert") { return emit_rt_call("@grace_set_insert", 1, "pi", all) }
        if str.eq(method, "contains") { return emit_rt_call("@grace_set_contains", 1, "pi", all) }
        if str.eq(method, "remove") { return emit_rt_call("@grace_set_remove", 1, "pi", all) }
        if str.eq(method, "len") { return emit_rt_call("@grace_set_len", 1, "p", all) }
        if str.eq(method, "clear") { return emit_rt_call("@grace_set_clear", 0, "p", all) }
    } else if rk == LK_STRMAP {
        if str.eq(method, "insert") { return emit_rt_call("@grace_strmap_insert", 0, "ppi", all) }
        if str.eq(method, "get_or") { return emit_rt_call("@grace_strmap_get_or", 1, "ppi", all) }
        if str.eq(method, "contains") { return emit_rt_call("@grace_strmap_contains", 1, "pp", all) }
        if str.eq(method, "remove") { return emit_rt_call("@grace_strmap_remove", 1, "pp", all) }
        if str.eq(method, "len") { return emit_rt_call("@grace_strmap_len", 1, "p", all) }
        if str.eq(method, "clear") { return emit_rt_call("@grace_strmap_clear", 0, "p", all) }
    } else if rk == LK_BITSET {
        if str.eq(method, "set") { return emit_rt_call("@grace_bitset_set", 0, "pi", all) }
        if str.eq(method, "clear") { return emit_rt_call("@grace_bitset_clear", 0, "pi", all) }
        if str.eq(method, "test") { return emit_rt_call("@grace_bitset_test", 1, "pi", all) }
        if str.eq(method, "toggle") { return emit_rt_call("@grace_bitset_toggle", 0, "pi", all) }
        if str.eq(method, "count") { return emit_rt_call("@grace_bitset_count", 1, "p", all) }
        if str.eq(method, "next_set") { return emit_rt_call("@grace_bitset_next_set", 1, "pi", all) }
        if str.eq(method, "clear_all") { return emit_rt_call("@grace_bitset_clear_all", 0, "p", all) }
        if str.eq(method, "union_with") { return emit_rt_call("@grace_bitset_union_with", 0, "pp", all) }
        if str.eq(method, "intersect_with") { return emit_rt_call("@grace_bitset_intersect_with", 0, "pp", all) }
    } else if rk == LK_DEQUE {
        if str.eq(method, "push_back") { return emit_rt_call("@grace_deque_push_back", 0, "pi", all) }
        if str.eq(method, "push_front") { return emit_rt_call("@grace_deque_push_front", 0, "pi", all) }
        if str.eq(method, "pop_back") { return emit_rt_call("@grace_deque_pop_back", 1, "p", all) }
        if str.eq(method, "pop_front") { return emit_rt_call("@grace_deque_pop_front", 1, "p", all) }
        if str.eq(method, "peek_front") { return emit_rt_call("@grace_deque_peek_front", 1, "p", all) }
        if str.eq(method, "peek_back") { return emit_rt_call("@grace_deque_peek_back", 1, "p", all) }
        if str.eq(method, "len") { return emit_rt_call("@grace_deque_len", 1, "p", all) }
        if str.eq(method, "clear") { return emit_rt_call("@grace_deque_clear", 0, "p", all) }
    } else if rk == LK_HEAP {
        if str.eq(method, "push") { return emit_rt_call("@grace_heap_push", 0, "pi", all) }
        if str.eq(method, "pop") { return emit_rt_call("@grace_heap_pop", 1, "p", all) }
        if str.eq(method, "peek") { return emit_rt_call("@grace_heap_peek", 1, "p", all) }
        if str.eq(method, "len") { return emit_rt_call("@grace_heap_len", 1, "p", all) }
        if str.eq(method, "clear") { return emit_rt_call("@grace_heap_clear", 0, "p", all) }
    } else if rk == LK_SB {
        if str.eq(method, "push_str") { return emit_rt_call("@grace_sb_push_str", 0, "pp", all) }
        if str.eq(method, "push_slice") { return emit_rt_call("@grace_sb_push_slice", 0, "ppii", all) }
        if str.eq(method, "push_byte") { return emit_rt_call("@grace_sb_push_byte", 0, "pi", all) }
        if str.eq(method, "push_i64") { return emit_rt_call("@grace_sb_push_i64", 0, "pi", all) }
        if str.eq(method, "push_f64") { return emit_rt_call("@grace_sb_push_f64", 0, "pi", all) }
        if str.eq(method, "len") { return emit_rt_call("@grace_sb_len", 1, "p", all) }
        if str.eq(method, "clear") { return emit_rt_call("@grace_sb_clear", 0, "p", all) }
        if str.eq(method, "finish") { return emit_rt_call("@grace_sb_finish", 2, "p", all) }
    } else if rk == LK_STRVEC {
        if str.eq(method, "push") { return emit_rt_call("@grace_strvec_push", 0, "pp", all) }
        if str.eq(method, "get") { return emit_rt_call("@grace_strvec_get", 2, "pi", all) }
        if str.eq(method, "set") { return emit_rt_call("@grace_strvec_set", 0, "pip", all) }
        if str.eq(method, "len") { return emit_rt_call("@grace_strvec_len", 1, "p", all) }
        if str.eq(method, "is_empty") {
            let l = emit_rt_call("@grace_strvec_len", 1, "p", all)
            let z = next_tmp()
            let r = next_tmp()
            ir_s("  "); ir_s(z); ir_s(" = icmp eq i64 "); ir_s(l); ir_ln(", 0")
            ir_s("  "); ir_s(r); ir_s(" = zext i1 "); ir_s(z); ir_ln(" to i64")
            return r
        }
        if str.eq(method, "pop") { return emit_rt_call("@grace_strvec_pop", 2, "p", all) }
        if str.eq(method, "clear") { return emit_rt_call("@grace_strvec_clear", 0, "p", all) }
        if str.eq(method, "sort") { return emit_rt_call("@grace_strvec_sort", 0, "p", all) }
        if str.eq(method, "join") { return emit_rt_call("@grace_strvec_join", 2, "pp", all) }
    } else if rk == LK_HTML {
        if str.eq(method, "raw") { return emit_rt_call("@grace_html_raw", 0, "pp", all) }
        if str.eq(method, "text") { return emit_rt_call("@grace_html_text", 0, "pp", all) }
        if str.eq(method, "i64") { return emit_rt_call("@grace_html_i64", 0, "pi", all) }
        if str.eq(method, "open") { return emit_rt_call("@grace_html_open", 0, "ppp", all) }
        if str.eq(method, "open_id") { return emit_rt_call("@grace_html_open_id", 0, "pppp", all) }
        if str.eq(method, "open_attrs") { return emit_rt_call("@grace_html_open_attrs", 0, "ppp", all) }
        if str.eq(method, "close") { return emit_rt_call("@grace_html_close", 0, "pp", all) }
        if str.eq(method, "elem") { return emit_rt_call("@grace_html_elem", 0, "pppp", all) }
        if str.eq(method, "link") { return emit_rt_call("@grace_html_link", 0, "pppp", all) }
        if str.eq(method, "code_grace") { return emit_rt_call("@grace_html_code_grace", 0, "pp", all) }
        if str.eq(method, "island") { return emit_rt_call("@grace_html_island", 0, "pppppp", all) }
        if str.eq(method, "len") { return emit_rt_call("@grace_html_len", 1, "p", all) }
        if str.eq(method, "clear") { return emit_rt_call("@grace_html_clear", 0, "p", all) }
        if str.eq(method, "finish") { return emit_rt_call("@grace_html_finish", 2, "p", all) }
    } else if rk == LK_UINODE {
        if str.eq(method, "tag") { return emit_rt_call("@grace_ui_tag", 2, "p", all) }
        if str.eq(method, "id") { return emit_rt_call("@grace_ui_id", 2, "p", all) }
        if str.eq(method, "class") { return emit_rt_call("@grace_ui_class", 2, "p", all) }
        if str.eq(method, "text") { return emit_rt_call("@grace_ui_text", 2, "p", all) }
        if str.eq(method, "prop") { return emit_rt_call("@grace_ui_prop", 2, "pp", all) }
        if str.eq(method, "has_prop") { return emit_rt_call("@grace_ui_has_prop", 1, "pp", all) }
        if str.eq(method, "child_count") { return emit_rt_call("@grace_ui_child_count", 1, "p", all) }
        if str.eq(method, "child") { return emit_rt_call("@grace_ui_child", 2, "pi", all) }
        if str.eq(method, "find_id") { return emit_rt_call("@grace_ui_find_id", 2, "pp", all) }
        if str.eq(method, "to_json") { return emit_rt_call("@grace_ui_to_json", 2, "p", all) }
        if str.eq(method, "to_html") { return emit_rt_call("@grace_ui_to_html", 2, "p", all) }
        if str.eq(method, "diff_count") { return emit_rt_call("@grace_ui_diff_count", 1, "pp", all) }
    } else if rk == LK_HTTP {
        if str.eq(method, "route") { return emit_rt_call("@grace_http_route", 0, "pppi", all) }
        if str.eq(method, "get") || str.eq(method, "post") || str.eq(method, "put") ||
            str.eq(method, "patch") || str.eq(method, "delete") || str.eq(method, "any")
        {
            var verb: str = "*"
            if str.eq(method, "get") { verb = "GET" }
            else if str.eq(method, "post") { verb = "POST" }
            else if str.eq(method, "put") { verb = "PUT" }
            else if str.eq(method, "patch") { verb = "PATCH" }
            else if str.eq(method, "delete") { verb = "DELETE" }
            let vsym = intern_cstr(verb)
            let vreg = next_tmp()
            ir_s("  "); ir_s(vreg); ir_s(" = ptrtoint ptr "); ir_s(vsym); ir_ln(" to i64")
            var rargs = StrVec.with_capacity(4)
            rargs.push(rv)
            rargs.push(vreg)
            rargs.push(av.get(0))
            rargs.push(av.get(1))
            return emit_rt_call("@grace_http_route", 0, "pppi", rargs)
        }
        if str.eq(method, "get_html") { return emit_rt_call("@grace_http_get_html", 0, "ppp", all) }
        if str.eq(method, "get_json") { return emit_rt_call("@grace_http_get_json", 0, "ppp", all) }
        if str.eq(method, "get_text") { return emit_rt_call("@grace_http_get_text", 0, "ppp", all) }
        if str.eq(method, "static_dir") { return emit_rt_call("@grace_http_static_dir", 0, "pp", all) }
        if str.eq(method, "cors") { return emit_rt_call("@grace_http_cors", 0, "pp", all) }
        if str.eq(method, "logger") { return emit_rt_call("@grace_http_logger", 0, "pi", all) }
        if str.eq(method, "listen_host") { return emit_rt_call("@grace_http_listen_host", 1, "ppi", all) }
        if str.eq(method, "listen") { return emit_rt_call("@grace_http_listen", 1, "pi", all) }
        if str.eq(method, "start_bg") { return emit_rt_call("@grace_http_start_bg", 1, "pi", all) }
        if str.eq(method, "bound_port") { return emit_rt_call("@grace_http_bound_port", 1, "p", all) }
        if str.eq(method, "stop") { return emit_rt_call("@grace_http_stop", 0, "p", all) }
    } else if rk == LK_HTTP_REQ {
        if str.eq(method, "method") { return emit_rt_call("@grace_http_req_method", 2, "p", all) }
        if str.eq(method, "path") { return emit_rt_call("@grace_http_req_path", 2, "p", all) }
        if str.eq(method, "raw_query") { return emit_rt_call("@grace_http_req_raw_query", 2, "p", all) }
        if str.eq(method, "body") { return emit_rt_call("@grace_http_req_body", 2, "p", all) }
        if str.eq(method, "remote_addr") { return emit_rt_call("@grace_http_req_remote_addr", 2, "p", all) }
        if str.eq(method, "param") { return emit_rt_call("@grace_http_req_param", 2, "pp", all) }
        if str.eq(method, "query") { return emit_rt_call("@grace_http_req_query", 2, "pp", all) }
        if str.eq(method, "query_or") { return emit_rt_call("@grace_http_req_query_or", 2, "ppp", all) }
        if str.eq(method, "query_i64") { return emit_rt_call("@grace_http_req_query_i64", 1, "ppi", all) }
        if str.eq(method, "header") { return emit_rt_call("@grace_http_req_header", 2, "pp", all) }
        if str.eq(method, "cookie") { return emit_rt_call("@grace_http_req_cookie", 2, "pp", all) }
        if str.eq(method, "json") { return emit_rt_call("@grace_http_req_json", 2, "p", all) }
    } else if rk == LK_HTTP_RESP {
        if str.eq(method, "status") { return emit_rt_call("@grace_http_resp_set_status", 2, "pi", all) }
        if str.eq(method, "header") { return emit_rt_call("@grace_http_resp_header", 2, "ppp", all) }
        if str.eq(method, "cookie") { return emit_rt_call("@grace_http_resp_cookie", 2, "ppp", all) }
    } else if rk == LK_HTTP_CLIENT_RESP {
        if str.eq(method, "status") { return emit_rt_call("@grace_http_cresp_status", 1, "p", all) }
        if str.eq(method, "ok") { return emit_rt_call("@grace_http_cresp_ok", 1, "p", all) }
        if str.eq(method, "body") { return emit_rt_call("@grace_http_cresp_body", 2, "p", all) }
        if str.eq(method, "header") { return emit_rt_call("@grace_http_cresp_header", 2, "pp", all) }
        if str.eq(method, "json") { return emit_rt_call("@grace_http_cresp_json", 2, "p", all) }
    } else if rk == LK_JSON {
        if str.eq(method, "is_valid") { return emit_rt_call("@grace_json_is_valid", 1, "p", all) }
        if str.eq(method, "root_kind") { return emit_rt_call("@grace_json_root_kind", 1, "p", all) }
        if str.eq(method, "len") { return emit_rt_call("@grace_json_len", 1, "p", all) }
        if str.eq(method, "count_nodes") { return emit_rt_call("@grace_json_count_nodes", 1, "p", all) }
        if str.eq(method, "get_i64") { return emit_rt_call("@grace_json_get_i64", 1, "pp", all) }
        if str.eq(method, "get_bool") { return emit_rt_call("@grace_json_get_bool", 1, "pp", all) }
        if str.eq(method, "get_str") { return emit_rt_call("@grace_json_get_str", 2, "pp", all) }
        if str.eq(method, "has_key") { return emit_rt_call("@grace_json_has_key", 1, "pp", all) }
        if str.eq(method, "get_path") { return emit_rt_call("@grace_json_get_path", 2, "pp", all) }
        if str.eq(method, "get_path_i64") { return emit_rt_call("@grace_json_get_path_i64", 1, "pp", all) }
        if str.eq(method, "at_i64") { return emit_rt_call("@grace_json_at_i64", 1, "pi", all) }
        if str.eq(method, "at_str") { return emit_rt_call("@grace_json_at_str", 2, "pi", all) }
    } else if rk == LK_JSON_BUILDER {
        if str.eq(method, "begin_obj") { return emit_rt_call("@grace_jb_begin_obj", 0, "p", all) }
        if str.eq(method, "end_obj") { return emit_rt_call("@grace_jb_end_obj", 0, "p", all) }
        if str.eq(method, "begin_arr") { return emit_rt_call("@grace_jb_begin_arr", 0, "p", all) }
        if str.eq(method, "end_arr") { return emit_rt_call("@grace_jb_end_arr", 0, "p", all) }
        if str.eq(method, "key") { return emit_rt_call("@grace_jb_key", 0, "pp", all) }
        if str.eq(method, "kv_str") { return emit_rt_call("@grace_jb_kv_str", 0, "ppp", all) }
        if str.eq(method, "kv_i64") { return emit_rt_call("@grace_jb_kv_i64", 0, "ppi", all) }
        if str.eq(method, "kv_f64") { return emit_rt_call("@grace_jb_kv_f64", 0, "ppi", all) }
        if str.eq(method, "kv_bool") { return emit_rt_call("@grace_jb_kv_bool", 0, "ppi", all) }
        if str.eq(method, "kv_null") { return emit_rt_call("@grace_jb_kv_null", 0, "pp", all) }
        if str.eq(method, "kv_raw") { return emit_rt_call("@grace_jb_kv_raw", 0, "ppp", all) }
        if str.eq(method, "push_str") { return emit_rt_call("@grace_jb_push_str", 0, "pp", all) }
        if str.eq(method, "push_i64") { return emit_rt_call("@grace_jb_push_i64", 0, "pi", all) }
        if str.eq(method, "push_f64") { return emit_rt_call("@grace_jb_push_f64", 0, "pi", all) }
        if str.eq(method, "push_bool") { return emit_rt_call("@grace_jb_push_bool", 0, "pi", all) }
        if str.eq(method, "push_null") { return emit_rt_call("@grace_jb_push_null", 0, "p", all) }
        if str.eq(method, "push_raw") { return emit_rt_call("@grace_jb_push_raw", 0, "pp", all) }
        if str.eq(method, "finish") { return emit_rt_call("@grace_jb_finish", 2, "p", all) }
    } else if rk == LK_TOML {
        if str.eq(method, "is_valid") { return emit_rt_call("@grace_toml_is_valid", 1, "p", all) }
        if str.eq(method, "len") { return emit_rt_call("@grace_toml_len", 1, "p", all) }
        if str.eq(method, "count_nodes") { return emit_rt_call("@grace_toml_count_nodes", 1, "p", all) }
        if str.eq(method, "has_key") { return emit_rt_call("@grace_toml_has_key", 1, "pp", all) }
        if str.eq(method, "get_str") { return emit_rt_call("@grace_toml_get_str", 2, "pp", all) }
        if str.eq(method, "get_i64") { return emit_rt_call("@grace_toml_get_i64", 1, "pp", all) }
        if str.eq(method, "get_f64") { return emit_rt_call("@grace_toml_get_f64", 1, "pp", all) }
        if str.eq(method, "get_bool") { return emit_rt_call("@grace_toml_get_bool", 1, "pp", all) }
        if str.eq(method, "has_path") { return emit_rt_call("@grace_toml_has_path", 1, "pp", all) }
        if str.eq(method, "get_path") { return emit_rt_call("@grace_toml_get_path", 2, "pp", all) }
        if str.eq(method, "get_path_i64") { return emit_rt_call("@grace_toml_get_path_i64", 1, "pp", all) }
        if str.eq(method, "get_path_f64") { return emit_rt_call("@grace_toml_get_path_f64", 1, "pp", all) }
        if str.eq(method, "get_path_bool") { return emit_rt_call("@grace_toml_get_path_bool", 1, "pp", all) }
        if str.eq(method, "path_len") { return emit_rt_call("@grace_toml_path_len", 1, "pp", all) }
        if str.eq(method, "path_kind") { return emit_rt_call("@grace_toml_path_kind", 1, "pp", all) }
        if str.eq(method, "keys") { return emit_rt_call("@grace_toml_keys", 2, "p", all) }
        if str.eq(method, "to_json") { return emit_rt_call("@grace_toml_to_json", 2, "p", all) }
    } else if rk == LK_TOML_BUILDER {
        if str.eq(method, "table") { return emit_rt_call("@grace_tb_table", 0, "pp", all) }
        if str.eq(method, "array_table") { return emit_rt_call("@grace_tb_array_table", 0, "pp", all) }
        if str.eq(method, "kv_str") { return emit_rt_call("@grace_tb_kv_str", 0, "ppp", all) }
        if str.eq(method, "kv_i64") { return emit_rt_call("@grace_tb_kv_i64", 0, "ppi", all) }
        if str.eq(method, "kv_f64") { return emit_rt_call("@grace_tb_kv_f64", 0, "ppi", all) }
        if str.eq(method, "kv_bool") { return emit_rt_call("@grace_tb_kv_bool", 0, "ppi", all) }
        if str.eq(method, "kv_i64_array") { return emit_rt_call("@grace_tb_kv_i64_array", 0, "ppp", all) }
        if str.eq(method, "kv_str_array") { return emit_rt_call("@grace_tb_kv_str_array", 0, "ppp", all) }
        if str.eq(method, "comment") { return emit_rt_call("@grace_tb_comment", 0, "pp", all) }
        if str.eq(method, "blank") { return emit_rt_call("@grace_tb_blank", 0, "p", all) }
        if str.eq(method, "finish") { return emit_rt_call("@grace_tb_finish", 2, "p", all) }
    } else if rk == LK_YAML {
        if str.eq(method, "is_valid") { return emit_rt_call("@grace_yaml_is_valid", 1, "p", all) }
        if str.eq(method, "root_kind") { return emit_rt_call("@grace_yaml_root_kind", 1, "p", all) }
        if str.eq(method, "len") { return emit_rt_call("@grace_yaml_len", 1, "p", all) }
        if str.eq(method, "count_nodes") { return emit_rt_call("@grace_yaml_count_nodes", 1, "p", all) }
        if str.eq(method, "has_key") { return emit_rt_call("@grace_yaml_has_key", 1, "pp", all) }
        if str.eq(method, "get_str") { return emit_rt_call("@grace_yaml_get_str", 2, "pp", all) }
        if str.eq(method, "get_i64") { return emit_rt_call("@grace_yaml_get_i64", 1, "pp", all) }
        if str.eq(method, "get_f64") { return emit_rt_call("@grace_yaml_get_f64", 1, "pp", all) }
        if str.eq(method, "get_bool") { return emit_rt_call("@grace_yaml_get_bool", 1, "pp", all) }
        if str.eq(method, "has_path") { return emit_rt_call("@grace_yaml_has_path", 1, "pp", all) }
        if str.eq(method, "get_path") { return emit_rt_call("@grace_yaml_get_path", 2, "pp", all) }
        if str.eq(method, "get_path_i64") { return emit_rt_call("@grace_yaml_get_path_i64", 1, "pp", all) }
        if str.eq(method, "get_path_f64") { return emit_rt_call("@grace_yaml_get_path_f64", 1, "pp", all) }
        if str.eq(method, "get_path_bool") { return emit_rt_call("@grace_yaml_get_path_bool", 1, "pp", all) }
        if str.eq(method, "path_len") { return emit_rt_call("@grace_yaml_path_len", 1, "pp", all) }
        if str.eq(method, "path_kind") { return emit_rt_call("@grace_yaml_path_kind", 1, "pp", all) }
        if str.eq(method, "at_i64") { return emit_rt_call("@grace_yaml_at_i64", 1, "pi", all) }
        if str.eq(method, "at_str") { return emit_rt_call("@grace_yaml_at_str", 2, "pi", all) }
        if str.eq(method, "keys") { return emit_rt_call("@grace_yaml_keys", 2, "p", all) }
        if str.eq(method, "to_json") { return emit_rt_call("@grace_yaml_to_json", 2, "p", all) }
    } else if rk == LK_YAML_BUILDER {
        if str.eq(method, "begin_map") { return emit_rt_call("@grace_yb_begin_map", 0, "pp", all) }
        if str.eq(method, "end_map") { return emit_rt_call("@grace_yb_end_map", 0, "p", all) }
        if str.eq(method, "begin_seq") { return emit_rt_call("@grace_yb_begin_seq", 0, "pp", all) }
        if str.eq(method, "end_seq") { return emit_rt_call("@grace_yb_end_seq", 0, "p", all) }
        if str.eq(method, "kv_str") { return emit_rt_call("@grace_yb_kv_str", 0, "ppp", all) }
        if str.eq(method, "kv_i64") { return emit_rt_call("@grace_yb_kv_i64", 0, "ppi", all) }
        if str.eq(method, "kv_f64") { return emit_rt_call("@grace_yb_kv_f64", 0, "ppi", all) }
        if str.eq(method, "kv_bool") { return emit_rt_call("@grace_yb_kv_bool", 0, "ppi", all) }
        if str.eq(method, "kv_null") { return emit_rt_call("@grace_yb_kv_null", 0, "pp", all) }
        if str.eq(method, "item_str") { return emit_rt_call("@grace_yb_item_str", 0, "pp", all) }
        if str.eq(method, "item_i64") { return emit_rt_call("@grace_yb_item_i64", 0, "pi", all) }
        if str.eq(method, "item_bool") { return emit_rt_call("@grace_yb_item_bool", 0, "pi", all) }
        if str.eq(method, "comment") { return emit_rt_call("@grace_yb_comment", 0, "pp", all) }
        if str.eq(method, "finish") { return emit_rt_call("@grace_yb_finish", 2, "p", all) }
    } else if rk == LK_DICT {
        if str.eq(method, "set") { return emit_rt_call("@grace_dict_set", 0, "ppp", all) }
        if str.eq(method, "get") { return emit_rt_call("@grace_dict_get", 2, "pp", all) }
        if str.eq(method, "get_or") { return emit_rt_call("@grace_dict_get_or", 2, "ppp", all) }
        if str.eq(method, "contains") { return emit_rt_call("@grace_dict_contains", 1, "pp", all) }
        if str.eq(method, "remove") { return emit_rt_call("@grace_dict_remove", 1, "pp", all) }
        if str.eq(method, "len") { return emit_rt_call("@grace_dict_len", 1, "p", all) }
        if str.eq(method, "is_empty") {
            let l = emit_rt_call("@grace_dict_len", 1, "p", all)
            let z = next_tmp()
            let r = next_tmp()
            ir_s("  "); ir_s(z); ir_s(" = icmp eq i64 "); ir_s(l); ir_ln(", 0")
            ir_s("  "); ir_s(r); ir_s(" = zext i1 "); ir_s(z); ir_ln(" to i64")
            return r
        }
        if str.eq(method, "keys") { return emit_rt_call("@grace_dict_keys", 2, "p", all) }
        if str.eq(method, "clear") { return emit_rt_call("@grace_dict_clear", 0, "p", all) }
    } else if rk == LK_REGEX {
        if str.eq(method, "is_valid") { return emit_rt_call("@grace_regex_is_valid", 1, "p", all) }
        if str.eq(method, "is_match") { return emit_rt_call("@grace_regex_is_match", 1, "pp", all) }
        if str.eq(method, "find") { return emit_rt_call("@grace_regex_find", 2, "pp", all) }
        if str.eq(method, "find_start") { return emit_rt_call("@grace_regex_find_start", 1, "pp", all) }
        if str.eq(method, "find_end") { return emit_rt_call("@grace_regex_find_end", 1, "pp", all) }
        if str.eq(method, "group") { return emit_rt_call("@grace_regex_group", 2, "ppi", all) }
        if str.eq(method, "find_all") { return emit_rt_call("@grace_regex_find_all", 2, "pp", all) }
        if str.eq(method, "replace_all") { return emit_rt_call("@grace_regex_replace_all", 2, "ppp", all) }
    } else if rk == LK_CLI {
        if str.eq(method, "flag") { return emit_rt_call("@grace_cli_flag", 0, "pppp", all) }
        if str.eq(method, "opt") { return emit_rt_call("@grace_cli_opt", 0, "ppppp", all) }
        if str.eq(method, "parse") { return emit_rt_call("@grace_cli_parse", 1, "p", all) }
        if str.eq(method, "parse_args") { return emit_rt_call("@grace_cli_parse_args", 1, "pp", all) }
        if str.eq(method, "has") { return emit_rt_call("@grace_cli_has", 1, "pp", all) }
        if str.eq(method, "get") { return emit_rt_call("@grace_cli_get", 2, "pp", all) }
        if str.eq(method, "get_i64") { return emit_rt_call("@grace_cli_get_i64", 1, "ppi", all) }
        if str.eq(method, "pos_count") { return emit_rt_call("@grace_cli_pos_count", 1, "p", all) }
        if str.eq(method, "pos") { return emit_rt_call("@grace_cli_pos", 2, "pi", all) }
        if str.eq(method, "subcommand") { return emit_rt_call("@grace_cli_subcommand", 2, "p", all) }
        if str.eq(method, "wants_help") { return emit_rt_call("@grace_cli_wants_help", 1, "p", all) }
        if str.eq(method, "wants_version") { return emit_rt_call("@grace_cli_wants_version", 1, "p", all) }
        if str.eq(method, "help_text") { return emit_rt_call("@grace_cli_help_text", 2, "p", all) }
    } else if lk_is_str(rk) {
        if str.eq(method, "len") { return emit_rt_call("@grace_str_len", 1, "p", all) }
        if str.eq(method, "is_empty") {
            let l = emit_rt_call("@grace_str_len", 1, "p", all)
            let z = next_tmp()
            let r = next_tmp()
            ir_s("  "); ir_s(z); ir_s(" = icmp eq i64 "); ir_s(l); ir_ln(", 0")
            ir_s("  "); ir_s(r); ir_s(" = zext i1 "); ir_s(z); ir_ln(" to i64")
            return r
        }
        if str.eq(method, "starts_with") { return emit_rt_call("@grace_str_starts_with", 1, "pp", all) }
        if str.eq(method, "ends_with") { return emit_rt_call("@grace_str_ends_with", 1, "pp", all) }
        if str.eq(method, "contains") {
            let idx = emit_rt_call("@grace_str_find", 1, "pp", all)
            let ge = next_tmp()
            let r = next_tmp()
            ir_s("  "); ir_s(ge); ir_s(" = icmp sge i64 "); ir_s(idx); ir_ln(", 0")
            ir_s("  "); ir_s(r); ir_s(" = zext i1 "); ir_s(ge); ir_ln(" to i64")
            return r
        }
        if str.eq(method, "find") { return emit_rt_call("@grace_str_find", 1, "pp", all) }
        if str.eq(method, "rfind") { return emit_rt_call("@grace_str_rfind", 1, "pp", all) }
        if str.eq(method, "trim") { return emit_rt_call("@grace_str_trim", 2, "p", all) }
        if str.eq(method, "split") { return emit_rt_call("@grace_str_split", 2, "pp", all) }
        if str.eq(method, "lines") { return emit_rt_call("@grace_str_lines", 2, "p", all) }
        if str.eq(method, "replace") { return emit_rt_call("@grace_str_replace_all", 2, "ppp", all) }
        if str.eq(method, "to_lower") || str.eq(method, "to_ascii_lower") { return emit_rt_call("@grace_str_to_ascii_lower", 2, "p", all) }
        if str.eq(method, "to_upper") || str.eq(method, "to_ascii_upper") { return emit_rt_call("@grace_str_to_ascii_upper", 2, "p", all) }
        if str.eq(method, "slice") { return emit_rt_call("@grace_str_slice", 2, "pii", all) }
        if str.eq(method, "strip_prefix") { return emit_rt_call("@grace_str_strip_prefix", 2, "pp", all) }
        if str.eq(method, "strip_suffix") { return emit_rt_call("@grace_str_strip_suffix", 2, "pp", all) }
        if str.eq(method, "repeat") { return emit_rt_call("@grace_str_repeat", 2, "pi", all) }
        if str.eq(method, "byte_at") { return emit_rt_call("@grace_str_byte_at", 1, "pi", all) }
        if str.eq(method, "parse_i64") || str.eq(method, "parse_i64_or") {
            if av.len() == 0 {
                var a2 = StrVec.with_capacity(2)
                a2.push(rv)
                a2.push("0")
                return emit_rt_call("@grace_str_parse_i64_or", 1, "pi", a2)
            }
            return emit_rt_call("@grace_str_parse_i64_or", 1, "pi", all)
        }
        if str.eq(method, "parse_f64") || str.eq(method, "parse_f64_or") {
            if av.len() == 0 {
                var a2 = StrVec.with_capacity(2)
                a2.push(rv)
                a2.push("0")
                return emit_rt_call("@grace_str_parse_f64_or", 1, "pi", a2)
            }
            return emit_rt_call("@grace_str_parse_f64_or", 1, "pi", all)
        }
    } else if rk == LK_RNG {
        if str.eq(method, "next_i64") { return emit_rt_call("@grace_rng_next_i64", 1, "p", all) }
        if str.eq(method, "range") { return emit_rt_call("@grace_rng_range", 1, "pii", all) }
        if str.eq(method, "fill_bytes") { return emit_rt_call("@grace_rng_fill_bytes", 0, "pp", all) }
    } else if rk == LK_ATOMIC {
        if str.eq(method, "load") { return emit_rt_call("@grace_atomic_load", 1, "p", all) }
        if str.eq(method, "store") { return emit_rt_call("@grace_atomic_store", 0, "pi", all) }
        if str.eq(method, "fetch_add") { return emit_rt_call("@grace_atomic_fetch_add", 1, "pi", all) }
        if str.eq(method, "fetch_sub") { return emit_rt_call("@grace_atomic_fetch_sub", 1, "pi", all) }
        if str.eq(method, "cas") { return emit_rt_call("@grace_atomic_cas", 1, "pii", all) }
    }
    ""
}
