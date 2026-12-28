//! Real Native LLVM 23 IR Code Generator (`grace build` / `grace run --native`).
//!
//! Compiles Grace directly to opaque-pointer LLVM IR and links via `clang` into
//! standalone native x86_64 executables with `-ffunction-sections -Wl,--gc-sections`:
//! - Stack-unboxed 24B `Vec` & `Bytes` headers (`alloca %GraceVec`) for non-escaping locals
//! - DBM-proved bounds & div0 check elision + inline `icmp ult` fast bounds checks
//! - `cold noreturn nounwind` trap annotations + `!prof` branch weights
//! - Deterministic RAII drops for all owned stdlib containers (`Vec`, `Bytes`, `Arena`,
//!   `HashMap`, `SecureMap`, `HashSet`, `StrMap`, `BitSet`, `Deque`, `BinaryHeap`,
//!   `StringBuilder`, `JsonDoc`, `Rng`, `AtomicI64`)
//! - 3-instruction inline bump allocation (`@g_arena_cur` / `@g_arena_end`) inside `with Arena.new()`
//! - Niche-optimized `enum` layout (`Leaf = 0`, headerless `Node(l, r)` = 16B) & `match` lowering
//! - Guaranteed `become` tail calls via `musttail call fastcc`
//! - Optional `--checked-arith` using LLVM `sadd`/`ssub`/`smul.with.overflow.i64`
//! - Full SIMD-accelerated `std.*` runtime bindings

use crate::ast::*;
use crate::hash::Hasher;
use crate::prove::ProofReport;
use crate::runtime_c::full_runtime_c;
use crate::span::Span;
use std::collections::{HashMap, HashSet};
use std::fmt::Write as _;
use std::fs;
use std::io::Write as IoWrite;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::OnceLock;

#[derive(Clone, Debug)]
pub struct LlvmBuildOptions {
    pub opt_level: u8, // 0, 2, 3
    pub keep_ir: bool,
    pub checked_arith: bool,
}

impl Default for LlvmBuildOptions {
    fn default() -> Self {
        Self {
            opt_level: 2,
            keep_ir: false,
            checked_arith: false,
        }
    }
}

#[derive(Copy, Clone, Debug, PartialEq, Eq)]
enum LocalKind {
    Scalar,
    Bool,
    Str,
    OwnedStr,
    Vec,
    StackVec,
    Bytes,
    StackBytes,
    Arena,
    HashMap,
    HashSet,
    StrMap,
    BitSet,
    Deque,
    BinaryHeap,
    StringBuilder,
    Html,
    UiNode,
    HttpServer,
    JsonDoc,
    Rng,
    AtomicI64,
}

impl LocalKind {
    fn is_bytes(self) -> bool {
        matches!(self, LocalKind::Bytes | LocalKind::StackBytes)
    }
    fn is_str(self) -> bool {
        matches!(self, LocalKind::Str | LocalKind::OwnedStr)
    }
    fn drop_fn(self) -> Option<&'static str> {
        match self {
            LocalKind::OwnedStr => Some("@grace_str_free"),
            LocalKind::Vec => Some("@grace_vec_free"),
            LocalKind::StackVec => Some("@grace_vec_drop_buf"),
            LocalKind::Bytes => Some("@grace_bytes_free"),
            LocalKind::StackBytes => Some("@grace_bytes_drop_buf"),
            LocalKind::Arena => Some("@grace_arena_free"),
            LocalKind::HashMap => Some("@grace_map_free"),
            LocalKind::HashSet => Some("@grace_set_free"),
            LocalKind::StrMap => Some("@grace_strmap_free"),
            LocalKind::BitSet => Some("@grace_bitset_free"),
            LocalKind::Deque => Some("@grace_deque_free"),
            LocalKind::BinaryHeap => Some("@grace_heap_free"),
            LocalKind::StringBuilder => Some("@grace_sb_free"),
            LocalKind::Html => Some("@grace_html_free"),
            LocalKind::UiNode => Some("@grace_ui_free"),
            LocalKind::HttpServer => Some("@grace_http_free"),
            LocalKind::JsonDoc => Some("@grace_json_free"),
            LocalKind::Rng => Some("@grace_rng_free"),
            LocalKind::AtomicI64 => Some("@grace_atomic_free"),
            LocalKind::Scalar | LocalKind::Bool | LocalKind::Str => None,
        }
    }
}

#[derive(Clone, Debug)]
struct EnumLayout {
    variants: Vec<(String, usize)>,
    niche_opt: bool,
}

pub struct LlvmCodegen<'a> {
    ir: String,
    globals: String,
    helpers: String,
    proof: &'a ProofReport,
    checked_arith: bool,
    tmp_id: usize,
    lbl_id: usize,
    str_id: usize,
    helper_id: usize,
    locals: HashMap<String, String>,
    var_kinds: HashMap<String, LocalKind>,
    fn_ret_kinds: HashMap<String, LocalKind>,
    returned_vars: HashSet<String>,
    scope_drops: Vec<Vec<(String, LocalKind, String)>>,
    array_lens: HashMap<String, usize>,
    throwing_fns: HashSet<String>,
    tail_fns: HashSet<String>,
    struct_fields: HashMap<String, Vec<String>>,
    enum_layouts: HashMap<String, EnumLayout>,
    variant_to_enum: HashMap<String, (String, usize)>,
    loop_stack: Vec<(String, String, usize)>,
    arena_depth: usize,
    cur_fn_throws: bool,
    cur_fn_fastcc: bool,
    cur_fn_name: String,
    pub elided_bounds_checks: usize,
    pub elided_div0_checks: usize,
}

impl<'a> LlvmCodegen<'a> {
    pub fn new(proof: &'a ProofReport) -> Self {
        Self {
            ir: String::new(),
            globals: String::new(),
            helpers: String::new(),
            proof,
            checked_arith: false,
            tmp_id: 0,
            lbl_id: 0,
            str_id: 0,
            helper_id: 0,
            locals: HashMap::new(),
            var_kinds: HashMap::new(),
            fn_ret_kinds: HashMap::new(),
            returned_vars: HashSet::new(),
            scope_drops: Vec::new(),
            array_lens: HashMap::new(),
            throwing_fns: HashSet::new(),
            tail_fns: HashSet::new(),
            struct_fields: HashMap::new(),
            enum_layouts: HashMap::new(),
            variant_to_enum: HashMap::new(),
            loop_stack: Vec::new(),
            arena_depth: 0,
            cur_fn_throws: false,
            cur_fn_fastcc: false,
            cur_fn_name: String::new(),
            elided_bounds_checks: 0,
            elided_div0_checks: 0,
        }
    }

    pub fn with_checked_arith(mut self, enabled: bool) -> Self {
        self.checked_arith = enabled;
        self
    }

    pub fn emit_module(&mut self, file: &SourceFile) -> String {
        for item in &file.items {
            match &item.kind {
                ItemKind::Struct(s) => {
                    if let StructBody::Named(fs) = &s.body {
                        self.struct_fields.insert(
                            s.name.name.clone(),
                            fs.iter().map(|f| f.name.name.clone()).collect(),
                        );
                    }
                }
                ItemKind::Enum(e) => {
                    let mut variants = Vec::new();
                    for (idx, v) in e.variants.iter().enumerate() {
                        let arity = match &v.body {
                            StructBody::Unit => 0,
                            StructBody::Tuple(fs) => fs.len(),
                            StructBody::Named(fs) => fs.len(),
                        };
                        variants.push((v.name.name.clone(), arity));
                        self.variant_to_enum
                            .insert(v.name.name.clone(), (e.name.name.clone(), idx));
                    }
                    let niche_opt =
                        variants.len() == 2 && variants[0].1 == 0 && variants[1].1 > 0;
                    self.enum_layouts.insert(
                        e.name.name.clone(),
                        EnumLayout {
                            variants,
                            niche_opt,
                        },
                    );
                }
                ItemKind::Fn(f) => {
                    if f.throws.is_some() {
                        self.throwing_fns.insert(f.name.name.clone());
                    }
                    if fn_uses_become(f) {
                        self.tail_fns.insert(f.name.name.clone());
                    }
                    if let Some(ref rt) = f.ret {
                        let mut rk = Self::infer_type_kind(rt);
                        if rk == LocalKind::Str && fn_returns_owned_str(f) {
                            rk = LocalKind::OwnedStr;
                        }
                        self.fn_ret_kinds.insert(f.name.name.clone(), rk);
                    }
                }
                _ => {}
            }
        }

        let header = self.emit_runtime_declarations();

        let mut has_main = false;
        for item in &file.items {
            match &item.kind {
                ItemKind::Fn(f) => {
                    if f.name.name == "main" {
                        has_main = true;
                    }
                    self.emit_fn(f, None);
                }
                ItemKind::Impl(imp) => {
                    let owner = match &imp.target.kind {
                        TypeKind::Path { path, .. } => path.last_name().to_string(),
                        _ => continue,
                    };
                    for sub in &imp.items {
                        if let ItemKind::Fn(f) = &sub.kind {
                            self.emit_fn(f, Some(&owner));
                        }
                    }
                }
                _ => {}
            }
        }

        if has_main {
            let main_throws = self.throwing_fns.contains("main");
            let main_fastcc = self.tail_fns.contains("main");
            let cc = if main_fastcc { "fastcc " } else { "" };
            let _ = writeln!(self.ir, "define i32 @main() {{");
            let _ = writeln!(self.ir, "entry:");
            if main_throws {
                let _ = writeln!(self.ir, "  %res = call {cc}%GraceResult @grace_fn_main()");
                let _ = writeln!(self.ir, "  %is_err = extractvalue %GraceResult %res, 0");
                let _ = writeln!(self.ir, "  %val = extractvalue %GraceResult %res, 1");
                let _ = writeln!(self.ir, "  %exit_ok = trunc i64 %val to i32");
                let _ = writeln!(self.ir, "  %exit = select i1 %is_err, i32 1, i32 %exit_ok");
                let _ = writeln!(self.ir, "  ret i32 %exit");
            } else {
                let _ = writeln!(self.ir, "  %val = call {cc}i64 @grace_fn_main()");
                let _ = writeln!(self.ir, "  %exit = trunc i64 %val to i32");
                let _ = writeln!(self.ir, "  ret i32 %exit");
            }
            let _ = writeln!(self.ir, "}}");
        }

        let footer = "\nattributes #0 = { cold noreturn nounwind }\n!0 = !{!\"branch_weights\", i32 1, i32 10000}\n!1 = !{!\"branch_weights\", i32 10000, i32 1}\n";
        format!(
            "{header}\n{}\n{}\n{}{footer}",
            self.globals, self.helpers, self.ir
        )
    }

    fn emit_runtime_declarations(&self) -> String {
        let mut h = String::new();
        let _ = writeln!(
            h,
            "; Generated by Grace Compiler v{} (LLVM IR)",
            env!("CARGO_PKG_VERSION")
        );
        let triple = if cfg!(all(target_arch = "x86_64", target_os = "linux")) {
            Some("x86_64-pc-linux-gnu")
        } else if cfg!(all(target_arch = "aarch64", target_os = "linux")) {
            Some("aarch64-unknown-linux-gnu")
        } else if cfg!(all(target_arch = "aarch64", target_os = "macos")) {
            Some("arm64-apple-darwin")
        } else if cfg!(all(target_arch = "x86_64", target_os = "macos")) {
            Some("x86_64-apple-darwin")
        } else {
            None
        };
        if let Some(t) = triple {
            let _ = writeln!(h, "target triple = \"{t}\"\n");
        }
        let _ = writeln!(h, "%GraceResult = type {{ i1, i64 }}");
        let _ = writeln!(h, "%OverflowI64 = type {{ i64, i1 }}");
        let _ = writeln!(h, "%GraceVec = type {{ ptr, i64, i64 }}");
        let _ = writeln!(h, "@g_arena_cur = external global ptr");
        let _ = writeln!(h, "@g_arena_end = external global ptr");
        let _ = writeln!(h, "declare void @grace_trap(ptr, ptr) #0");
        let _ = writeln!(h, "declare void @grace_assert_fail(ptr) #0");
        let _ = writeln!(h, "declare void @grace_println_i64(i64)");
        let _ = writeln!(h, "declare void @grace_println_str(ptr)");
        let _ = writeln!(h, "declare void @grace_print_str(ptr)");
        let _ = writeln!(h, "declare void @grace_str_free(ptr)");
        // Vec (heap & stack-unboxed)
        let _ = writeln!(h, "declare void @grace_vec_init(ptr)");
        let _ = writeln!(h, "declare void @grace_vec_init_cap(ptr, i64)");
        let _ = writeln!(h, "declare void @grace_vec_init_zeroed(ptr, i64)");
        let _ = writeln!(h, "declare void @grace_vec_drop_buf(ptr)");
        let _ = writeln!(h, "declare noalias ptr @grace_vec_new()");
        let _ = writeln!(h, "declare noalias ptr @grace_vec_with_capacity(i64)");
        let _ = writeln!(h, "declare noalias ptr @grace_vec_zeroed(i64)");
        let _ = writeln!(h, "declare void @grace_vec_grow(ptr, i64)");
        let _ = writeln!(h, "declare void @grace_vec_push(ptr, i64)");
        let _ = writeln!(h, "declare i64 @grace_vec_pop(ptr)");
        let _ = writeln!(h, "declare void @grace_vec_clear(ptr)");
        let _ = writeln!(h, "declare i64 @grace_vec_len(ptr)");
        let _ = writeln!(h, "declare i64 @grace_vec_get_checked(ptr, i64)");
        let _ = writeln!(h, "declare i64 @grace_vec_get_unchecked(ptr, i64)");
        let _ = writeln!(h, "declare void @grace_vec_free(ptr)");
        // Bytes (heap & stack-unboxed + SIMD)
        let _ = writeln!(h, "declare void @grace_bytes_init(ptr)");
        let _ = writeln!(h, "declare void @grace_bytes_init_cap(ptr, i64)");
        let _ = writeln!(h, "declare void @grace_bytes_init_zeroed(ptr, i64)");
        let _ = writeln!(h, "declare void @grace_bytes_drop_buf(ptr)");
        let _ = writeln!(h, "declare noalias ptr @grace_bytes_new()");
        let _ = writeln!(h, "declare noalias ptr @grace_bytes_with_capacity(i64)");
        let _ = writeln!(h, "declare noalias ptr @grace_bytes_zeroed(i64)");
        let _ = writeln!(h, "declare void @grace_bytes_push(ptr, i64)");
        let _ = writeln!(h, "declare void @grace_bytes_push_str(ptr, ptr)");
        let _ = writeln!(h, "declare void @grace_bytes_push_u32_le(ptr, i64)");
        let _ = writeln!(h, "declare void @grace_bytes_push_u32_be(ptr, i64)");
        let _ = writeln!(h, "declare void @grace_bytes_push_u64_le(ptr, i64)");
        let _ = writeln!(h, "declare void @grace_bytes_push_u64_be(ptr, i64)");
        let _ = writeln!(h, "declare i64 @grace_bytes_read_u32_le(ptr, i64)");
        let _ = writeln!(h, "declare i64 @grace_bytes_read_u32_be(ptr, i64)");
        let _ = writeln!(h, "declare i64 @grace_bytes_read_u64_le(ptr, i64)");
        let _ = writeln!(h, "declare i64 @grace_bytes_read_u64_be(ptr, i64)");
        let _ = writeln!(h, "declare i64 @grace_bytes_find_byte(ptr, i64, i64)");
        let _ = writeln!(h, "declare i64 @grace_bytes_count_byte(ptr, i64)");
        let _ = writeln!(h, "declare i64 @grace_bytes_eq(ptr, ptr)");
        let _ = writeln!(h, "declare void @grace_bytes_fill(ptr, i64)");
        let _ = writeln!(h, "declare ptr @grace_bytes_to_str(ptr)");
        let _ = writeln!(h, "declare void @grace_bytes_clear(ptr)");
        let _ = writeln!(h, "declare i64 @grace_bytes_len(ptr)");
        let _ = writeln!(h, "declare void @grace_bytes_free(ptr)");
        // BitSet
        let _ = writeln!(h, "declare noalias ptr @grace_bitset_new(i64)");
        let _ = writeln!(h, "declare void @grace_bitset_set(ptr, i64)");
        let _ = writeln!(h, "declare void @grace_bitset_clear(ptr, i64)");
        let _ = writeln!(h, "declare i64 @grace_bitset_test(ptr, i64)");
        let _ = writeln!(h, "declare void @grace_bitset_toggle(ptr, i64)");
        let _ = writeln!(h, "declare i64 @grace_bitset_count(ptr)");
        let _ = writeln!(h, "declare i64 @grace_bitset_next_set(ptr, i64)");
        let _ = writeln!(h, "declare void @grace_bitset_clear_all(ptr)");
        let _ = writeln!(h, "declare void @grace_bitset_union_with(ptr, ptr)");
        let _ = writeln!(h, "declare void @grace_bitset_intersect_with(ptr, ptr)");
        let _ = writeln!(h, "declare void @grace_bitset_free(ptr)");
        // Deque
        let _ = writeln!(h, "declare noalias ptr @grace_deque_new()");
        let _ = writeln!(h, "declare noalias ptr @grace_deque_with_capacity(i64)");
        let _ = writeln!(h, "declare void @grace_deque_push_back(ptr, i64)");
        let _ = writeln!(h, "declare void @grace_deque_push_front(ptr, i64)");
        let _ = writeln!(h, "declare i64 @grace_deque_pop_back(ptr)");
        let _ = writeln!(h, "declare i64 @grace_deque_pop_front(ptr)");
        let _ = writeln!(h, "declare i64 @grace_deque_peek_front(ptr)");
        let _ = writeln!(h, "declare i64 @grace_deque_peek_back(ptr)");
        let _ = writeln!(h, "declare i64 @grace_deque_len(ptr)");
        let _ = writeln!(h, "declare void @grace_deque_clear(ptr)");
        let _ = writeln!(h, "declare void @grace_deque_free(ptr)");
        // BinaryHeap (4-ary)
        let _ = writeln!(h, "declare noalias ptr @grace_heap_new()");
        let _ = writeln!(h, "declare noalias ptr @grace_heap_with_capacity(i64)");
        let _ = writeln!(h, "declare void @grace_heap_push(ptr, i64)");
        let _ = writeln!(h, "declare i64 @grace_heap_pop(ptr)");
        let _ = writeln!(h, "declare i64 @grace_heap_peek(ptr)");
        let _ = writeln!(h, "declare i64 @grace_heap_len(ptr)");
        let _ = writeln!(h, "declare void @grace_heap_clear(ptr)");
        let _ = writeln!(h, "declare void @grace_heap_free(ptr)");
        // SwissTable HashMap / SecureMap / HashSet / StrMap
        let _ = writeln!(h, "declare noalias ptr @grace_map_new()");
        let _ = writeln!(h, "declare noalias ptr @grace_map_with_capacity(i64)");
        let _ = writeln!(h, "declare noalias ptr @grace_smap_new()");
        let _ = writeln!(h, "declare noalias ptr @grace_smap_with_capacity(i64)");
        let _ = writeln!(h, "declare void @grace_map_insert(ptr, i64, i64)");
        let _ = writeln!(h, "declare i64 @grace_map_get_or(ptr, i64, i64)");
        let _ = writeln!(h, "declare i64 @grace_map_contains(ptr, i64)");
        let _ = writeln!(h, "declare i64 @grace_map_remove(ptr, i64)");
        let _ = writeln!(h, "declare i64 @grace_map_len(ptr)");
        let _ = writeln!(h, "declare void @grace_map_clear(ptr)");
        let _ = writeln!(h, "declare i64 @grace_map_sum_values(ptr)");
        let _ = writeln!(h, "declare void @grace_map_free(ptr)");
        let _ = writeln!(h, "declare noalias ptr @grace_set_new()");
        let _ = writeln!(h, "declare noalias ptr @grace_set_with_capacity(i64)");
        let _ = writeln!(h, "declare i64 @grace_set_insert(ptr, i64)");
        let _ = writeln!(h, "declare i64 @grace_set_contains(ptr, i64)");
        let _ = writeln!(h, "declare i64 @grace_set_remove(ptr, i64)");
        let _ = writeln!(h, "declare i64 @grace_set_len(ptr)");
        let _ = writeln!(h, "declare void @grace_set_clear(ptr)");
        let _ = writeln!(h, "declare void @grace_set_free(ptr)");
        let _ = writeln!(h, "declare noalias ptr @grace_strmap_new()");
        let _ = writeln!(h, "declare noalias ptr @grace_strmap_with_capacity(i64)");
        let _ = writeln!(h, "declare void @grace_strmap_insert(ptr, ptr, i64)");
        let _ = writeln!(h, "declare i64 @grace_strmap_get_or(ptr, ptr, i64)");
        let _ = writeln!(h, "declare i64 @grace_strmap_contains(ptr, ptr)");
        let _ = writeln!(h, "declare i64 @grace_strmap_remove(ptr, ptr)");
        let _ = writeln!(h, "declare i64 @grace_strmap_len(ptr)");
        let _ = writeln!(h, "declare void @grace_strmap_clear(ptr)");
        let _ = writeln!(h, "declare void @grace_strmap_free(ptr)");
        // Math, Bits, Rand, Atomic
        let _ = writeln!(h, "declare i64 @grace_math_popcnt(i64)");
        let _ = writeln!(h, "declare i64 @grace_math_clz(i64)");
        let _ = writeln!(h, "declare i64 @grace_math_ctz(i64)");
        let _ = writeln!(h, "declare i64 @grace_math_rotl(i64, i64)");
        let _ = writeln!(h, "declare i64 @grace_math_rotr(i64, i64)");
        let _ = writeln!(h, "declare i64 @grace_math_saturating_add(i64, i64)");
        let _ = writeln!(h, "declare i64 @grace_math_saturating_sub(i64, i64)");
        let _ = writeln!(h, "declare i64 @grace_bits_zigzag_decode(i64)");
        let _ = writeln!(h, "declare i64 @grace_bits_varint_len(i64)");
        let _ = writeln!(h, "declare i64 @grace_bits_bswap64(i64)");
        let _ = writeln!(h, "declare i64 @grace_bits_bswap32(i64)");
        let _ = writeln!(h, "declare i64 @grace_rand_splitmix64(i64)");
        let _ = writeln!(h, "declare noalias ptr @grace_rng_seeded(i64)");
        let _ = writeln!(h, "declare i64 @grace_rng_next_i64(ptr)");
        let _ = writeln!(h, "declare i64 @grace_rng_range(ptr, i64, i64)");
        let _ = writeln!(h, "declare void @grace_rng_fill_bytes(ptr, ptr)");
        let _ = writeln!(h, "declare void @grace_rng_free(ptr)");
        let _ = writeln!(h, "declare noalias ptr @grace_atomic_new(i64)");
        let _ = writeln!(h, "declare i64 @grace_atomic_load(ptr)");
        let _ = writeln!(h, "declare void @grace_atomic_store(ptr, i64)");
        let _ = writeln!(h, "declare i64 @grace_atomic_fetch_add(ptr, i64)");
        let _ = writeln!(h, "declare i64 @grace_atomic_fetch_sub(ptr, i64)");
        let _ = writeln!(h, "declare i64 @grace_atomic_cas(ptr, i64, i64)");
        let _ = writeln!(h, "declare void @grace_atomic_free(ptr)");
        // Sort, Hash, Crypto, Enc
        let _ = writeln!(h, "declare void @grace_sort_i64_asc(ptr)");
        let _ = writeln!(h, "declare void @grace_sort_i64_desc(ptr)");
        let _ = writeln!(h, "declare i64 @grace_sort_nth_i64(ptr, i64)");
        let _ = writeln!(h, "declare i64 @grace_hash_wyhash_u64(i64, i64)");
        let _ = writeln!(h, "declare i64 @grace_hash_wyhash_bytes(ptr, i64)");
        let _ = writeln!(h, "declare i64 @grace_hash_wyhash_str(ptr, i64)");
        let _ = writeln!(h, "declare i64 @grace_hash_crc32c_bytes(ptr)");
        let _ = writeln!(h, "declare i64 @grace_hash_crc32c_str(ptr)");
        let _ = writeln!(h, "declare i64 @grace_hash_siphash13_bytes(ptr, i64, i64)");
        let _ = writeln!(h, "declare i64 @grace_hash_fnv1a_bytes(ptr)");
        let _ = writeln!(h, "declare ptr @grace_crypto_sha256_str(ptr)");
        let _ = writeln!(h, "declare ptr @grace_crypto_sha256_bytes(ptr)");
        let _ = writeln!(h, "declare noalias ptr @grace_crypto_sha256_raw(ptr)");
        let _ = writeln!(h, "declare ptr @grace_crypto_hmac_sha256_str(ptr, ptr)");
        let _ = writeln!(h, "declare void @grace_crypto_chacha20_xor(ptr, ptr, ptr, i64)");
        let _ = writeln!(h, "declare i64 @grace_crypto_ct_eq_bytes(ptr, ptr)");
        let _ = writeln!(h, "declare i64 @grace_crypto_ct_eq_str(ptr, ptr)");
        let _ = writeln!(h, "declare ptr @grace_enc_hex_encode_bytes(ptr)");
        let _ = writeln!(h, "declare ptr @grace_enc_hex_encode_str(ptr)");
        let _ = writeln!(h, "declare noalias ptr @grace_enc_hex_decode(ptr)");
        let _ = writeln!(h, "declare ptr @grace_enc_base64_encode_bytes(ptr)");
        let _ = writeln!(h, "declare ptr @grace_enc_base64_encode_str(ptr)");
        let _ = writeln!(h, "declare ptr @grace_enc_base64url_encode_bytes(ptr)");
        let _ = writeln!(h, "declare noalias ptr @grace_enc_base64_decode(ptr)");
        // Str, StringBuilder, JsonDoc, IO, FS, Time
        let _ = writeln!(h, "declare i64 @grace_str_len(ptr)");
        let _ = writeln!(h, "declare i64 @grace_str_eq(ptr, ptr)");
        let _ = writeln!(h, "declare i64 @grace_str_cmp(ptr, ptr)");
        let _ = writeln!(h, "declare i64 @grace_str_find(ptr, ptr)");
        let _ = writeln!(h, "declare i64 @grace_str_starts_with(ptr, ptr)");
        let _ = writeln!(h, "declare i64 @grace_str_ends_with(ptr, ptr)");
        let _ = writeln!(h, "declare i64 @grace_str_count_byte(ptr, i64)");
        let _ = writeln!(h, "declare i64 @grace_str_is_valid_utf8(ptr)");
        let _ = writeln!(h, "declare i64 @grace_str_parse_i64_or(ptr, i64)");
        let _ = writeln!(h, "declare ptr @grace_str_trim(ptr)");
        let _ = writeln!(h, "declare ptr @grace_str_to_ascii_lower(ptr)");
        let _ = writeln!(h, "declare ptr @grace_str_to_ascii_upper(ptr)");
        let _ = writeln!(h, "declare ptr @grace_str_from_i64(i64)");
        let _ = writeln!(h, "declare noalias ptr @grace_sb_new()");
        let _ = writeln!(h, "declare noalias ptr @grace_sb_with_capacity(i64)");
        let _ = writeln!(h, "declare void @grace_sb_push_str(ptr, ptr)");
        let _ = writeln!(h, "declare void @grace_sb_push_byte(ptr, i64)");
        let _ = writeln!(h, "declare void @grace_sb_push_i64(ptr, i64)");
        let _ = writeln!(h, "declare i64 @grace_sb_len(ptr)");
        let _ = writeln!(h, "declare void @grace_sb_clear(ptr)");
        let _ = writeln!(h, "declare ptr @grace_sb_finish(ptr)");
        let _ = writeln!(h, "declare void @grace_sb_free(ptr)");
        let _ = writeln!(h, "declare noalias ptr @grace_json_parse(ptr)");
        let _ = writeln!(h, "declare i64 @grace_json_is_valid(ptr)");
        let _ = writeln!(h, "declare i64 @grace_json_root_kind(ptr)");
        let _ = writeln!(h, "declare i64 @grace_json_len(ptr)");
        let _ = writeln!(h, "declare i64 @grace_json_count_nodes(ptr)");
        let _ = writeln!(h, "declare i64 @grace_json_get_i64(ptr, ptr)");
        let _ = writeln!(h, "declare i64 @grace_json_get_bool(ptr, ptr)");
        let _ = writeln!(h, "declare ptr @grace_json_get_str(ptr, ptr)");
        let _ = writeln!(h, "declare i64 @grace_json_at_i64(ptr, i64)");
        let _ = writeln!(h, "declare ptr @grace_json_at_str(ptr, i64)");
        let _ = writeln!(h, "declare void @grace_json_free(ptr)");
        let _ = writeln!(h, "declare i64 @grace_json_validate(ptr)");
        let _ = writeln!(h, "declare ptr @grace_json_minify(ptr)");
        let _ = writeln!(h, "declare ptr @grace_json_stringify_i64_vec(ptr)");
        let _ = writeln!(h, "declare void @grace_io_print(ptr)");
        let _ = writeln!(h, "declare void @grace_io_println(ptr)");
        let _ = writeln!(h, "declare void @grace_io_eprintln(ptr)");
        let _ = writeln!(h, "declare void @grace_io_flush()");
        let _ = writeln!(h, "declare ptr @grace_fs_read_text(ptr)");
        let _ = writeln!(h, "declare noalias ptr @grace_fs_read_bytes(ptr)");
        let _ = writeln!(h, "declare i64 @grace_fs_write_text(ptr, ptr)");
        let _ = writeln!(h, "declare i64 @grace_fs_write_bytes(ptr, ptr)");
        let _ = writeln!(h, "declare i64 @grace_fs_exists(ptr)");
        let _ = writeln!(h, "declare i64 @grace_fs_file_size(ptr)");
        let _ = writeln!(h, "declare i64 @grace_fs_remove(ptr)");
        let _ = writeln!(h, "declare i64 @grace_fs_mkdir_all(ptr)");
        let _ = writeln!(h, "declare i64 @grace_fs_copy_file(ptr, ptr)");
        // Web (Html builder, Markdown, Syntax Highlighting, CSS Minifier, Islands) & HTTP
        let _ = writeln!(h, "declare noalias ptr @grace_html_new()");
        let _ = writeln!(h, "declare noalias ptr @grace_html_with_capacity(i64)");
        let _ = writeln!(h, "declare void @grace_html_free(ptr)");
        let _ = writeln!(h, "declare i64 @grace_html_len(ptr)");
        let _ = writeln!(h, "declare void @grace_html_clear(ptr)");
        let _ = writeln!(h, "declare ptr @grace_html_finish(ptr)");
        let _ = writeln!(h, "declare ptr @grace_html_into_str(ptr)");
        let _ = writeln!(h, "declare void @grace_html_raw(ptr, ptr)");
        let _ = writeln!(h, "declare void @grace_html_raw_len(ptr, ptr, i64)");
        let _ = writeln!(h, "declare void @grace_html_text(ptr, ptr)");
        let _ = writeln!(h, "declare void @grace_html_i64(ptr, i64)");
        let _ = writeln!(h, "declare void @grace_html_bool(ptr, i64)");
        let _ = writeln!(h, "declare noalias ptr @grace_ui_elem(ptr, ptr, ptr)");
        let _ = writeln!(h, "declare noalias ptr @grace_ui_fragment()");
        let _ = writeln!(h, "declare noalias ptr @grace_ui_text_node(ptr)");
        let _ = writeln!(h, "declare ptr @grace_ui_retain(ptr)");
        let _ = writeln!(h, "declare void @grace_ui_free(ptr)");
        let _ = writeln!(h, "declare void @grace_ui_set_prop_str(ptr, ptr, ptr)");
        let _ = writeln!(h, "declare void @grace_ui_set_prop_i64(ptr, ptr, i64)");
        let _ = writeln!(h, "declare void @grace_ui_set_prop_bool(ptr, ptr, i64)");
        let _ = writeln!(h, "declare void @grace_ui_append_child(ptr, ptr)");
        let _ = writeln!(h, "declare void @grace_ui_append_text(ptr, ptr)");
        let _ = writeln!(h, "declare void @grace_ui_append_i64(ptr, i64)");
        let _ = writeln!(h, "declare void @grace_ui_append_bool(ptr, i64)");
        let _ = writeln!(h, "declare ptr @grace_ui_tag(ptr)");
        let _ = writeln!(h, "declare ptr @grace_ui_id(ptr)");
        let _ = writeln!(h, "declare ptr @grace_ui_class(ptr)");
        let _ = writeln!(h, "declare ptr @grace_ui_text(ptr)");
        let _ = writeln!(h, "declare ptr @grace_ui_prop(ptr, ptr)");
        let _ = writeln!(h, "declare i64 @grace_ui_has_prop(ptr, ptr)");
        let _ = writeln!(h, "declare i64 @grace_ui_child_count(ptr)");
        let _ = writeln!(h, "declare ptr @grace_ui_child(ptr, i64)");
        let _ = writeln!(h, "declare ptr @grace_ui_find_id(ptr, ptr)");
        let _ = writeln!(h, "declare ptr @grace_ui_to_json(ptr)");
        let _ = writeln!(h, "declare ptr @grace_ui_to_html(ptr)");
        let _ = writeln!(h, "declare i64 @grace_ui_diff_count(ptr, ptr)");
        let _ = writeln!(h, "declare void @grace_html_open(ptr, ptr, ptr)");
        let _ = writeln!(h, "declare void @grace_html_open_id(ptr, ptr, ptr, ptr)");
        let _ = writeln!(h, "declare void @grace_html_open_attrs(ptr, ptr, ptr)");
        let _ = writeln!(h, "declare void @grace_html_close(ptr, ptr)");
        let _ = writeln!(h, "declare void @grace_html_elem(ptr, ptr, ptr, ptr)");
        let _ = writeln!(h, "declare void @grace_html_link(ptr, ptr, ptr, ptr)");
        let _ = writeln!(h, "declare void @grace_html_code_grace(ptr, ptr)");
        let _ = writeln!(h, "declare void @grace_html_island(ptr, ptr, ptr, ptr, ptr, ptr)");
        let _ = writeln!(h, "declare ptr @grace_web_escape_html(ptr)");
        let _ = writeln!(h, "declare ptr @grace_web_escape_attr(ptr)");
        let _ = writeln!(h, "declare ptr @grace_web_slugify(ptr)");
        let _ = writeln!(h, "declare ptr @grace_web_minify_css(ptr)");
        let _ = writeln!(h, "declare ptr @grace_web_highlight_grace(ptr)");
        let _ = writeln!(h, "declare ptr @grace_web_markdown_to_html(ptr)");
        let _ = writeln!(h, "declare ptr @grace_web_document(ptr, ptr, ptr, ptr, ptr)");
        let _ = writeln!(h, "declare ptr @grace_web_islands_runtime_js()");
        let _ = writeln!(h, "declare ptr @grace_web_island_tag(ptr, ptr, ptr, ptr, ptr)");
        let _ = writeln!(h, "declare noalias ptr @grace_http_new()");
        let _ = writeln!(h, "declare void @grace_http_get_html(ptr, ptr, ptr)");
        let _ = writeln!(h, "declare void @grace_http_get_json(ptr, ptr, ptr)");
        let _ = writeln!(h, "declare void @grace_http_get_text(ptr, ptr, ptr)");
        let _ = writeln!(h, "declare void @grace_http_static_dir(ptr, ptr)");
        let _ = writeln!(h, "declare i64 @grace_http_listen(ptr, i64)");
        let _ = writeln!(h, "declare void @grace_http_free(ptr)");
        let _ = writeln!(h, "declare i64 @grace_http_serve_dir(i64, ptr)");
        let _ = writeln!(h, "declare i64 @grace_time_now_ns()");
        // Arena & Fibers
        let _ = writeln!(h, "declare noalias ptr @grace_arena_new()");
        let _ = writeln!(h, "declare ptr @grace_arena_alloc(ptr, i64)");
        let _ = writeln!(h, "declare void @grace_arena_free(ptr)");
        let _ = writeln!(h, "declare void @grace_arena_push()");
        let _ = writeln!(h, "declare void @grace_arena_pop()");
        let _ = writeln!(h, "declare noalias ptr @grace_alloc_struct_slow(i64)");
        let _ = writeln!(h, "declare void @grace_sim_enter(i64)");
        let _ = writeln!(h, "declare void @grace_sim_leave()");
        let _ = writeln!(h, "declare i64 @grace_clock_now_ns()");
        let _ = writeln!(h, "declare void @grace_task_sleep_ns(i64)");
        let _ = writeln!(h, "declare i64 @grace_sim_race2(ptr, ptr)");
        let _ = writeln!(h, "declare noalias ptr @malloc(i64)");
        if self.checked_arith {
            let _ = writeln!(
                h,
                "declare %OverflowI64 @llvm.sadd.with.overflow.i64(i64, i64)"
            );
            let _ = writeln!(
                h,
                "declare %OverflowI64 @llvm.ssub.with.overflow.i64(i64, i64)"
            );
            let _ = writeln!(
                h,
                "declare %OverflowI64 @llvm.smul.with.overflow.i64(i64, i64)"
            );
        }
        h
    }

    /// Compiles Grace to a content-addressed cached native executable (zero redundant
    /// `grace_rt.c` recompilation, stdin IR piping, fast `llc -O0` + shared runtime for
    /// `--dev`, standalone `-O3` + cached `grace_rt.o` for `--release`, auto `mold`/`lld`).
    pub fn compile_to_cached_binary(
        &mut self,
        file: &SourceFile,
        opts: &LlvmBuildOptions,
    ) -> Result<(PathBuf, String), String> {
        self.checked_arith = opts.checked_arith;
        let ir = self.emit_module(file);
        static BUILD_SEQ: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
        let seq = BUILD_SEQ.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        let pid = std::process::id();

        let cache_root = grace_native_cache_dir();
        let rt_dir = cache_root.join("rt");
        let bin_dir = cache_root.join("bin");
        let _ = fs::create_dir_all(&rt_dir);
        let _ = fs::create_dir_all(&bin_dir);

        if opts.keep_ir {
            let tmp_dir = std::env::temp_dir().join(format!("grace_build_{pid}_{seq}"));
            let _ = fs::create_dir_all(&tmp_dir);
            let _ = fs::write(tmp_dir.join("module.ll"), &ir);
        }

        let no_bin_cache = std::env::var_os("GRACE_NO_CACHE").is_some();
        let use_fast_dev = opts.opt_level == 0 && !cfg!(target_os = "windows") && has_llc();
        let fast_linker = detect_fast_linker();
        let rt_artifact = ensure_cached_runtime(&rt_dir, use_fast_dev, pid, seq)?;

        // Compute content-addressed binary key over IR + runtime artifact + opt flags + linker
        let mut h = Hasher::with_domain("grace-native-bin-v1");
        h.write_str(&ir);
        h.write_str(&rt_artifact.to_string_lossy());
        h.write_tag(opts.opt_level);
        h.write_tag(if opts.checked_arith { 1 } else { 0 });
        h.write_tag(if use_fast_dev { 1 } else { 0 });
        h.write_str(fast_linker.unwrap_or("default"));
        let bin_hash = h.finish().to_hex();
        let cached_bin = bin_dir.join(&bin_hash[..32]);

        if !no_bin_cache && cached_bin.is_file() {
            return Ok((cached_bin, ir));
        }

        let tmp_bin = bin_dir.join(format!("{}.tmp.{pid}.{seq}", &bin_hash[..16]));

        if use_fast_dev {
            // Fast `--dev` path (~14-16 ms): `llc -O0 -relocation-model=pic` -> `cc` + cached shared runtime
            let tmp_obj = bin_dir.join(format!("{}.tmp.{pid}.{seq}.o", &bin_hash[..16]));
            let mut llc = Command::new("llc");
            llc.arg("-O0")
                .arg("-relocation-model=pic")
                .arg("-filetype=obj")
                .arg("-o")
                .arg(&tmp_obj)
                .stdin(Stdio::piped())
                .stdout(Stdio::piped())
                .stderr(Stdio::piped());
            let mut child = llc
                .spawn()
                .map_err(|e| format!("failed to invoke llc: {e}"))?;
            if let Some(mut stdin) = child.stdin.take() {
                let _ = stdin.write_all(ir.as_bytes());
            }
            let llc_out = child
                .wait_with_output()
                .map_err(|e| format!("failed waiting for llc: {e}"))?;
            if !llc_out.status.success() {
                let _ = fs::remove_file(&tmp_obj);
                return Err(format!(
                    "llc failed:\n{}\n--- IR ---\n{}",
                    String::from_utf8_lossy(&llc_out.stderr),
                    ir
                ));
            }

            let mut link = Command::new(detect_cc_linker());
            if let Some(ld_flag) = fast_linker {
                link.arg(ld_flag);
            }
            link.arg(&tmp_obj).arg(&rt_artifact);
            #[cfg(not(target_os = "macos"))]
            link.arg(format!("-Wl,-rpath,{}", rt_dir.display()));
            link.arg("-o").arg(&tmp_bin);
            let link_out = link
                .output()
                .map_err(|e| format!("failed to invoke linker: {e}"))?;
            let _ = fs::remove_file(&tmp_obj);
            if !link_out.status.success() {
                let _ = fs::remove_file(&tmp_bin);
                return Err(format!(
                    "linker failed:\n{}",
                    String::from_utf8_lossy(&link_out.stderr)
                ));
            }
        } else {
            // Standalone `--release` (or fallback) path (~28-35 ms): `clang -O<N>` stdin IR + cached `grace_rt.o`
            let opt_flag = format!("-O{}", opts.opt_level);
            let mut cmd = Command::new("clang");
            cmd.arg(&opt_flag);
            #[cfg(target_arch = "x86_64")]
            if opts.opt_level >= 3 {
                cmd.arg("-march=x86-64-v3");
            }
            if let Some(ld_flag) = fast_linker {
                cmd.arg(ld_flag);
            }
            #[cfg(target_os = "macos")]
            cmd.arg("-Wl,-dead_strip");
            #[cfg(not(target_os = "macos"))]
            cmd.arg("-Wl,--gc-sections");
            #[cfg(not(target_os = "windows"))]
            cmd.arg("-pthread");
            cmd.arg("-Wno-override-module")
                .arg("-x")
                .arg("ir")
                .arg("-")
                .arg("-x")
                .arg("none")
                .arg(&rt_artifact)
                .arg("-o")
                .arg(&tmp_bin)
                .stdin(Stdio::piped())
                .stdout(Stdio::piped())
                .stderr(Stdio::piped());

            let mut child = cmd
                .spawn()
                .map_err(|e| format!("failed to invoke clang: {e}"))?;
            if let Some(mut stdin) = child.stdin.take() {
                let _ = stdin.write_all(ir.as_bytes());
            }
            let out = child
                .wait_with_output()
                .map_err(|e| format!("failed waiting for clang: {e}"))?;
            if !out.status.success() {
                let _ = fs::remove_file(&tmp_bin);
                return Err(format!(
                    "clang failed:\n{}\n--- IR ---\n{}",
                    String::from_utf8_lossy(&out.stderr),
                    ir
                ));
            }
        }

        if no_bin_cache {
            return Ok((tmp_bin, ir));
        }

        if let Err(_) = fs::rename(&tmp_bin, &cached_bin) {
            if cached_bin.is_file() {
                let _ = fs::remove_file(&tmp_bin);
            } else {
                return Ok((tmp_bin, ir));
            }
        }
        Ok((cached_bin, ir))
    }

    pub fn compile_to_binary(
        &mut self,
        file: &SourceFile,
        output_bin: &Path,
        opts: &LlvmBuildOptions,
    ) -> Result<String, String> {
        let (cached_bin, ir) = self.compile_to_cached_binary(file, opts)?;
        let no_bin_cache = std::env::var_os("GRACE_NO_CACHE").is_some();
        if let Some(parent) = output_bin.parent() {
            if !parent.as_os_str().is_empty() {
                let _ = fs::create_dir_all(parent);
            }
        }
        if no_bin_cache {
            if fs::rename(&cached_bin, output_bin).is_err() {
                let _ = fs::remove_file(output_bin);
                fs::copy(&cached_bin, output_bin)
                    .map_err(|e| format!("failed to write {}: {e}", output_bin.display()))?;
                let _ = fs::remove_file(&cached_bin);
            }
        } else {
            // Avoid ETXTBSY & extra data copies: try hard_link first, fall back to copy across filesystems
            static COPY_SEQ: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
            let cseq = COPY_SEQ.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
            let tmp_out =
                output_bin.with_extension(format!("tmp.{}.{cseq}", std::process::id()));
            let _ = fs::remove_file(&tmp_out);
            if fs::hard_link(&cached_bin, &tmp_out).is_err() {
                fs::copy(&cached_bin, &tmp_out)
                    .map_err(|e| format!("failed to copy cached binary: {e}"))?;
            }
            if fs::rename(&tmp_out, output_bin).is_err() {
                let _ = fs::remove_file(output_bin);
                fs::rename(&tmp_out, output_bin)
                    .map_err(|e| format!("failed to place {}: {e}", output_bin.display()))?;
            }
        }
        Ok(ir)
    }

    fn next_tmp(&mut self) -> String {
        let n = self.tmp_id;
        self.tmp_id += 1;
        format!("%t{n}")
    }

    fn next_lbl(&mut self, prefix: &str) -> String {
        let n = self.lbl_id;
        self.lbl_id += 1;
        format!("{prefix}.{n}")
    }

    fn intern_cstr(&mut self, text: &str) -> String {
        let id = self.str_id;
        self.str_id += 1;
        let mut escaped = String::new();
        for b in text.as_bytes() {
            match b {
                b'\\' => escaped.push_str("\\5C"),
                b'"' => escaped.push_str("\\22"),
                b'\n' => escaped.push_str("\\0A"),
                b'\r' => escaped.push_str("\\0D"),
                b'\t' => escaped.push_str("\\09"),
                0x20..=0x7E => escaped.push(*b as char),
                _ => {
                    let _ = write!(escaped, "\\{:02X}", b);
                }
            }
        }
        let len = text.len() + 1;
        let sym = format!("@.str.{id}");
        let _ = writeln!(
            self.globals,
            "{sym} = private unnamed_addr constant [{len} x i8] c\"{escaped}\\00\""
        );
        sym
    }

    fn infer_type_kind(ty: &TypeExpr) -> LocalKind {
        match &ty.kind {
            TypeKind::Ref { inner, .. } => Self::infer_type_kind(inner),
            TypeKind::Slice(elem) => {
                if let TypeKind::Path { path, .. } = &elem.kind {
                    if path.last_name() == "u8" {
                        return LocalKind::Bytes;
                    }
                }
                LocalKind::Vec
            }
            TypeKind::Path { path, .. } => match path.last_name() {
                "bool" => LocalKind::Bool,
                "str" => LocalKind::Str,
                "Bytes" => LocalKind::Bytes,
                "Vec" => LocalKind::Vec,
                "Arena" => LocalKind::Arena,
                "HashMap" | "SecureMap" => LocalKind::HashMap,
                "HashSet" => LocalKind::HashSet,
                "StrMap" => LocalKind::StrMap,
                "BitSet" => LocalKind::BitSet,
                "Deque" => LocalKind::Deque,
                "BinaryHeap" => LocalKind::BinaryHeap,
                "StringBuilder" => LocalKind::StringBuilder,
                "Html" => LocalKind::Html,
                "UiNode" => LocalKind::UiNode,
                "HttpServer" => LocalKind::HttpServer,
                "JsonDoc" => LocalKind::JsonDoc,
                "Rng" => LocalKind::Rng,
                "AtomicI64" => LocalKind::AtomicI64,
                _ => LocalKind::Scalar,
            },
            _ => LocalKind::Scalar,
        }
    }

    fn infer_expr_kind(&self, expr: &Expr) -> (LocalKind, bool) {
        match &expr.kind {
            ExprKind::Literal(Literal::Bool(_)) => (LocalKind::Bool, false),
            ExprKind::Literal(Literal::Str(_) | Literal::CStr(_)) => (LocalKind::Str, false),
            ExprKind::InterpStr(_) => (LocalKind::OwnedStr, true),
            ExprKind::View { kind, nodes } => match kind {
                ViewKind::Html => {
                    let ops = crate::html_dsl::lower_html_nodes(nodes);
                    if crate::html_dsl::as_pure_static(&ops).is_some() {
                        (LocalKind::Str, false)
                    } else {
                        (LocalKind::OwnedStr, true)
                    }
                }
                ViewKind::Ui => (LocalKind::UiNode, true),
            },
            ExprKind::Array(_) => (LocalKind::Vec, true),
            ExprKind::Literal(Literal::ByteStr(_)) => (LocalKind::Vec, true),
            ExprKind::Call { callee, .. } => {
                if let ExprKind::Path { path, .. } = &callee.kind {
                    let cname = path.display();
                    if let Some(&rk) = self.fn_ret_kinds.get(&cname) {
                        let owned = rk.drop_fn().is_some();
                        return (rk, owned);
                    }
                }
                (LocalKind::Scalar, false)
            }
            ExprKind::MethodCall {
                receiver, method, ..
            } => {
                if let ExprKind::Path { path, .. } = &receiver.kind {
                    let p = path.display();
                    match (p.as_str(), method.name.as_str()) {
                        ("Vec", "new" | "with_capacity" | "zeroed") => return (LocalKind::Vec, true),
                        ("Bytes", "new" | "with_capacity" | "zeroed") => {
                            return (LocalKind::Bytes, true)
                        }
                        ("Arena", "new" | "with_capacity") => return (LocalKind::Arena, true),
                        ("HashMap" | "SecureMap", "new" | "with_capacity") => {
                            return (LocalKind::HashMap, true)
                        }
                        ("HashSet", "new" | "with_capacity") => return (LocalKind::HashSet, true),
                        ("StrMap", "new" | "with_capacity") => return (LocalKind::StrMap, true),
                        ("BitSet", "new") => return (LocalKind::BitSet, true),
                        ("Deque", "new" | "with_capacity") => return (LocalKind::Deque, true),
                        ("BinaryHeap", "new" | "with_capacity") => {
                            return (LocalKind::BinaryHeap, true)
                        }
                        ("StringBuilder", "new" | "with_capacity") => {
                            return (LocalKind::StringBuilder, true)
                        }
                        ("Html", "new" | "with_capacity") => return (LocalKind::Html, true),
                        ("HttpServer", "new") => return (LocalKind::HttpServer, true),
                        ("JsonDoc", "parse") => return (LocalKind::JsonDoc, true),
                        ("Rng", "seeded") => return (LocalKind::Rng, true),
                        ("AtomicI64", "new") => return (LocalKind::AtomicI64, true),
                        ("crypto", "sha256_raw")
                        | ("enc", "hex_decode" | "base64_decode")
                        | ("fs", "read_bytes") => return (LocalKind::Bytes, true),
                        ("crypto", "sha256_str" | "sha256_bytes" | "hmac_sha256_str")
                        | ("enc", "hex_encode_bytes" | "hex_encode_str" | "base64_encode_bytes" | "base64_encode_str" | "base64url_encode_bytes")
                        | ("text", "trim" | "to_ascii_lower" | "to_ascii_upper" | "from_i64")
                        | ("json", "minify" | "stringify_i64_vec")
                        | ("fs", "read_text")
                        | (
                            "web",
                            "escape_html"
                                | "escape_attr"
                                | "slugify"
                                | "minify_css"
                                | "highlight_grace"
                                | "markdown_to_html"
                                | "document"
                                | "islands_runtime_js"
                                | "island_tag"
                        ) => return (LocalKind::OwnedStr, true),
                        _ => {}
                    }
                }
                if matches!(
                    method.name.as_str(),
                    "finish" | "get_str" | "at_str" | "to_str" | "trim"
                        | "tag" | "id" | "class" | "text" | "prop" | "to_json" | "to_html"
                ) {
                    return (LocalKind::OwnedStr, true);
                }
                if matches!(method.name.as_str(), "child" | "find_id")
                    && self.infer_expr_kind(receiver).0 == LocalKind::UiNode
                {
                    return (LocalKind::UiNode, true);
                }
                if matches!(
                    method.name.as_str(),
                    "is_empty"
                        | "contains"
                        | "starts_with"
                        | "ends_with"
                        | "has_prop"
                        | "is_valid"
                        | "get_bool"
                        | "test"
                ) {
                    return (LocalKind::Bool, false);
                }
                (LocalKind::Scalar, false)
            }
            ExprKind::If { then_block, .. } => {
                if let Some(t) = &then_block.tail {
                    let (k, _) = self.infer_expr_kind(t);
                    return (if k == LocalKind::OwnedStr { LocalKind::Str } else { k }, false);
                }
                (LocalKind::Scalar, false)
            }
            ExprKind::Block(b) => {
                if let Some(t) = &b.tail {
                    return self.infer_expr_kind(t);
                }
                (LocalKind::Scalar, false)
            }
            ExprKind::Unary {
                op: UnaryOp::Not, ..
            } => (LocalKind::Bool, false),
            ExprKind::Binary {
                op:
                    BinaryOp::Eq
                    | BinaryOp::Ne
                    | BinaryOp::Lt
                    | BinaryOp::Le
                    | BinaryOp::Gt
                    | BinaryOp::Ge
                    | BinaryOp::And
                    | BinaryOp::Or,
                ..
            } => (LocalKind::Bool, false),
            ExprKind::Path { path, .. } => {
                let k = self
                    .var_kinds
                    .get(&path.display())
                    .copied()
                    .unwrap_or(LocalKind::Scalar);
                (k, false)
            }
            ExprKind::Unary {
                op: UnaryOp::Take | UnaryOp::Mut,
                expr: inner,
            } => {
                let (k, _) = self.infer_expr_kind(inner);
                (k, false)
            }
            _ => (LocalKind::Scalar, false),
        }
    }

    fn emit_drop_one(&mut self, kind: LocalKind, slot: &str) {
        let Some(free_fn) = kind.drop_fn() else {
            return;
        };
        let raw = self.next_tmp();
        let ptr = self.next_tmp();
        let _ = writeln!(self.ir, "  {raw} = load i64, ptr {slot}");
        let _ = writeln!(self.ir, "  {ptr} = inttoptr i64 {raw} to ptr");
        let _ = writeln!(self.ir, "  call void {free_fn}(ptr {ptr})");
    }

    fn emit_drops_from_depth(&mut self, from_depth: usize, skip_var: Option<&str>) {
        let frames: Vec<Vec<(String, LocalKind, String)>> = self.scope_drops[from_depth..].to_vec();
        for frame in frames.iter().rev() {
            for (name, kind, slot) in frame.iter().rev() {
                if skip_var == Some(name.as_str()) {
                    continue;
                }
                self.emit_drop_one(*kind, slot);
            }
        }
    }

    fn emit_alloc_struct(&mut self, bytes: i64) -> String {
        let aligned = (bytes + 7) & !7;
        let cur = self.next_tmp();
        let end = self.next_tmp();
        let has_cur = self.next_tmp();
        let next = self.next_tmp();
        let fits = self.next_tmp();
        let ok = self.next_tmp();
        let fast_lbl = self.next_lbl("alloc.fast");
        let slow_lbl = self.next_lbl("alloc.slow");
        let done_lbl = self.next_lbl("alloc.done");

        let _ = writeln!(self.ir, "  {cur} = load ptr, ptr @g_arena_cur");
        let _ = writeln!(self.ir, "  {end} = load ptr, ptr @g_arena_end");
        let _ = writeln!(self.ir, "  {has_cur} = icmp ne ptr {cur}, null");
        let _ = writeln!(self.ir, "  {next} = getelementptr i8, ptr {cur}, i64 {aligned}");
        let _ = writeln!(self.ir, "  {fits} = icmp ule ptr {next}, {end}");
        let _ = writeln!(self.ir, "  {ok} = and i1 {has_cur}, {fits}");
        let _ = writeln!(
            self.ir,
            "  br i1 {ok}, label %{fast_lbl}, label %{slow_lbl}, !prof !1"
        );

        let _ = writeln!(self.ir, "{fast_lbl}:");
        let _ = writeln!(self.ir, "  store ptr {next}, ptr @g_arena_cur");
        let _ = writeln!(self.ir, "  br label %{done_lbl}");

        let _ = writeln!(self.ir, "{slow_lbl}:");
        let slow_ptr = self.next_tmp();
        let _ = writeln!(
            self.ir,
            "  {slow_ptr} = call ptr @grace_alloc_struct_slow(i64 {aligned})"
        );
        let _ = writeln!(self.ir, "  br label %{done_lbl}");

        let _ = writeln!(self.ir, "{done_lbl}:");
        let mem = self.next_tmp();
        let _ = writeln!(
            self.ir,
            "  {mem} = phi ptr [ {cur}, %{fast_lbl} ], [ {slow_ptr}, %{slow_lbl} ]"
        );
        mem
    }

    fn emit_arith_op(&mut self, op: BinaryOp, l: &str, r: &str) -> String {
        if self.checked_arith && matches!(op, BinaryOp::Add | BinaryOp::Sub | BinaryOp::Mul) {
            let intr = match op {
                BinaryOp::Add => "@llvm.sadd.with.overflow.i64",
                BinaryOp::Sub => "@llvm.ssub.with.overflow.i64",
                BinaryOp::Mul => "@llvm.smul.with.overflow.i64",
                _ => unreachable!(),
            };
            let pair = self.next_tmp();
            let val = self.next_tmp();
            let ovf = self.next_tmp();
            let ok_lbl = self.next_lbl("ovf.ok");
            let trap_lbl = self.next_lbl("ovf.trap");
            let _ = writeln!(self.ir, "  {pair} = call %OverflowI64 {intr}(i64 {l}, i64 {r})");
            let _ = writeln!(self.ir, "  {val} = extractvalue %OverflowI64 {pair}, 0");
            let _ = writeln!(self.ir, "  {ovf} = extractvalue %OverflowI64 {pair}, 1");
            let _ = writeln!(
                self.ir,
                "  br i1 {ovf}, label %{trap_lbl}, label %{ok_lbl}, !prof !0"
            );
            let _ = writeln!(self.ir, "{trap_lbl}:");
            let k = self.intern_cstr("integer_overflow");
            let m = self.intern_cstr("signed 64-bit integer overflow");
            let _ = writeln!(self.ir, "  call void @grace_trap(ptr {k}, ptr {m})");
            let _ = writeln!(self.ir, "  unreachable");
            let _ = writeln!(self.ir, "{ok_lbl}:");
            return val;
        }
        let out = self.next_tmp();
        let instr = match op {
            BinaryOp::Add => "add",
            BinaryOp::Sub => "sub",
            BinaryOp::Mul => "mul",
            _ => unreachable!(),
        };
        let _ = writeln!(self.ir, "  {out} = {instr} i64 {l}, {r}");
        out
    }

    fn emit_fn(&mut self, f: &FnDecl, owner: Option<&str>) {
        let Some(body) = &f.body else { return };
        self.locals.clear();
        self.var_kinds.clear();
        self.returned_vars.clear();
        self.scope_drops.clear();
        self.array_lens.clear();
        self.loop_stack.clear();
        self.arena_depth = 0;
        self.cur_fn_throws = owner.is_none() && self.throwing_fns.contains(&f.name.name);
        self.cur_fn_fastcc = owner.is_none() && self.tail_fns.contains(&f.name.name);
        self.cur_fn_name = f.name.name.clone();

        // Pre-scan variables that may escape via `return` or block tail so stack-unboxing is 100% sound!
        match body {
            FnBody::Block(b) => collect_returned_vars_block(b, &mut self.returned_vars),
            FnBody::Expr(e) => collect_returned_vars_expr(e, &mut self.returned_vars),
        }

        let ret_ty = if self.cur_fn_throws {
            "%GraceResult"
        } else {
            "i64"
        };
        let cc = if self.cur_fn_fastcc { "fastcc " } else { "" };

        let params_sig: Vec<String> = f
            .params
            .iter()
            .enumerate()
            .map(|(i, _)| format!("i64 %arg.{i}"))
            .collect();

        let sym_name = match owner {
            Some(o) => format!("@grace_method_{o}_{}", f.name.name),
            None => format!("@grace_fn_{}", f.name.name),
        };

        let _ = writeln!(
            self.ir,
            "define {cc}{ret_ty} {sym_name}({}) {{",
            params_sig.join(", ")
        );
        let _ = writeln!(self.ir, "entry:");

        for (i, p) in f.params.iter().enumerate() {
            let slot = self.next_tmp();
            let _ = writeln!(self.ir, "  {slot} = alloca i64");
            let _ = writeln!(self.ir, "  store i64 %arg.{i}, ptr {slot}");
            self.locals.insert(p.name.name.clone(), slot);
            let kind = p
                .ty
                .as_ref()
                .map(Self::infer_type_kind)
                .unwrap_or(LocalKind::Scalar);
            self.var_kinds.insert(p.name.name.clone(), kind);
        }

        let val = match body {
            FnBody::Block(blk) => self.emit_block(blk),
            FnBody::Expr(expr) => self.emit_expr(expr),
        };

        if let Some(v) = val {
            self.emit_ret_ok(&v);
        } else {
            let _ = writeln!(self.ir, "  unreachable");
        }
        let _ = writeln!(self.ir, "}}\n");
    }

    fn emit_ret_ok(&mut self, val_reg: &str) {
        if self.cur_fn_throws {
            let r1 = self.next_tmp();
            let r2 = self.next_tmp();
            let _ = writeln!(self.ir, "  {r1} = insertvalue %GraceResult undef, i1 false, 0");
            let _ = writeln!(self.ir, "  {r2} = insertvalue %GraceResult {r1}, i64 {val_reg}, 1");
            let _ = writeln!(self.ir, "  ret %GraceResult {r2}");
        } else {
            let _ = writeln!(self.ir, "  ret i64 {val_reg}");
        }
    }

    fn emit_ret_err(&mut self, err_reg: &str) {
        if self.cur_fn_throws {
            let r1 = self.next_tmp();
            let r2 = self.next_tmp();
            let _ = writeln!(self.ir, "  {r1} = insertvalue %GraceResult undef, i1 true, 0");
            let _ = writeln!(self.ir, "  {r2} = insertvalue %GraceResult {r1}, i64 {err_reg}, 1");
            let _ = writeln!(self.ir, "  ret %GraceResult {r2}");
        } else {
            let k = self.intern_cstr("unhandled_error");
            let m = self.intern_cstr("uncaught error thrown in non-throwing function");
            let _ = writeln!(self.ir, "  call void @grace_trap(ptr {k}, ptr {m})");
            let _ = writeln!(self.ir, "  unreachable");
        }
    }

    fn emit_block(&mut self, blk: &Block) -> Option<String> {
        let saved_locals = self.locals.clone();
        let saved_kinds = self.var_kinds.clone();
        self.scope_drops.push(Vec::new());

        // Non-lexical last-use analysis: drop non-escaping, non-borrowed owned values
        // immediately after their final statement reference to minimize Peak RSS.
        let (last_use, pinned) = analyze_block_lifetimes(blk);

        for (stmt_idx, stmt) in blk.stmts.iter().enumerate() {
            if !self.emit_stmt(stmt) {
                self.scope_drops.pop();
                self.locals = saved_locals;
                self.var_kinds = saved_kinds;
                return None;
            }
            // Drop any local owned by this block whose last use was `stmt_idx`.
            let mut to_drop = Vec::new();
            if let Some(frame) = self.scope_drops.last_mut() {
                let mut i = 0;
                while i < frame.len() {
                    let (ref name, kind, _) = frame[i];
                    if kind != LocalKind::Arena
                        && !self.returned_vars.contains(name)
                        && !pinned.contains(name)
                        && last_use.get(name) == Some(&stmt_idx)
                    {
                        to_drop.push(frame.remove(i));
                    } else {
                        i += 1;
                    }
                }
            }
            for (_, kind, slot) in to_drop.into_iter().rev() {
                self.emit_drop_one(kind, &slot);
            }
        }
        let tail_skip = blk.tail.as_deref().and_then(|e| match &e.kind {
            ExprKind::Path { path, .. } => Some(path.display()),
            _ => None,
        });
        let res = if let Some(tail) = &blk.tail {
            self.emit_expr(tail)
        } else {
            Some("0".to_string())
        };
        let depth = self.scope_drops.len().saturating_sub(1);
        if res.is_some() {
            self.emit_drops_from_depth(depth, tail_skip.as_deref());
        }
        self.scope_drops.pop();
        self.locals = saved_locals;
        self.var_kinds = saved_kinds;
        res
    }

    /// Tries to emit stack-unboxed `%GraceVec` header initialization for non-escaping local `Vec`/`Bytes`.
    fn try_emit_stack_unboxed_init(
        &mut self,
        var_name: &str,
        init: &Expr,
    ) -> Option<(String, LocalKind)> {
        if self.returned_vars.contains(var_name) {
            return None;
        }
        if let ExprKind::MethodCall {
            receiver,
            method,
            args,
            ..
        } = &init.kind
        {
            if let ExprKind::Path { path, .. } = &receiver.kind {
                let p = path.display();
                if p == "Vec"
                    && matches!(method.name.as_str(), "new" | "with_capacity" | "zeroed")
                {
                    let hdr = self.next_tmp();
                    let _ = writeln!(self.ir, "  {hdr} = alloca %GraceVec");
                    match method.name.as_str() {
                        "new" => {
                            let _ = writeln!(self.ir, "  call void @grace_vec_init(ptr {hdr})");
                        }
                        "with_capacity" => {
                            let cap = args
                                .first()
                                .and_then(|a| self.emit_expr(&a.value))
                                .unwrap_or_else(|| "0".to_string());
                            let _ = writeln!(
                                self.ir,
                                "  call void @grace_vec_init_cap(ptr {hdr}, i64 {cap})"
                            );
                        }
                        "zeroed" => {
                            let n = args
                                .first()
                                .and_then(|a| self.emit_expr(&a.value))
                                .unwrap_or_else(|| "0".to_string());
                            let _ = writeln!(
                                self.ir,
                                "  call void @grace_vec_init_zeroed(ptr {hdr}, i64 {n})"
                            );
                        }
                        _ => unreachable!(),
                    }
                    let r = self.next_tmp();
                    let _ = writeln!(self.ir, "  {r} = ptrtoint ptr {hdr} to i64");
                    return Some((r, LocalKind::StackVec));
                }
                if p == "Bytes"
                    && matches!(method.name.as_str(), "new" | "with_capacity" | "zeroed")
                {
                    let hdr = self.next_tmp();
                    let _ = writeln!(self.ir, "  {hdr} = alloca %GraceVec");
                    match method.name.as_str() {
                        "new" => {
                            let _ = writeln!(self.ir, "  call void @grace_bytes_init(ptr {hdr})");
                        }
                        "with_capacity" => {
                            let cap = args
                                .first()
                                .and_then(|a| self.emit_expr(&a.value))
                                .unwrap_or_else(|| "0".to_string());
                            let _ = writeln!(
                                self.ir,
                                "  call void @grace_bytes_init_cap(ptr {hdr}, i64 {cap})"
                            );
                        }
                        "zeroed" => {
                            let n = args
                                .first()
                                .and_then(|a| self.emit_expr(&a.value))
                                .unwrap_or_else(|| "0".to_string());
                            let _ = writeln!(
                                self.ir,
                                "  call void @grace_bytes_init_zeroed(ptr {hdr}, i64 {n})"
                            );
                        }
                        _ => unreachable!(),
                    }
                    let r = self.next_tmp();
                    let _ = writeln!(self.ir, "  {r} = ptrtoint ptr {hdr} to i64");
                    return Some((r, LocalKind::StackBytes));
                }
            }
        }
        None
    }

    fn emit_stmt(&mut self, stmt: &Stmt) -> bool {
        match &stmt.kind {
            StmtKind::Let { pat, ty, init, .. } | StmtKind::Var { pat, ty, init, .. } => {
                if let PatternKind::Ident { name, .. } = &pat.kind {
                    if let Some((val, stack_kind)) =
                        self.try_emit_stack_unboxed_init(&name.name, init)
                    {
                        let slot = self.next_tmp();
                        let _ = writeln!(self.ir, "  {slot} = alloca i64");
                        let _ = writeln!(self.ir, "  store i64 {val}, ptr {slot}");
                        self.locals.insert(name.name.clone(), slot.clone());
                        self.var_kinds.insert(name.name.clone(), stack_kind);
                        if let Some(frame) = self.scope_drops.last_mut() {
                            frame.push((name.name.clone(), stack_kind, slot));
                        }
                        return true;
                    }
                }
                let (expr_kind, freshly_owned) = self.infer_expr_kind(init);
                let declared_kind = ty
                    .as_ref()
                    .map(Self::infer_type_kind)
                    .unwrap_or(LocalKind::Scalar);
                let kind = if expr_kind != LocalKind::Scalar {
                    expr_kind
                } else {
                    declared_kind
                };
                let Some(val) = self.emit_expr(init) else {
                    return false;
                };
                if let PatternKind::Ident { name, .. } = &pat.kind {
                    let slot = self.next_tmp();
                    let _ = writeln!(self.ir, "  {slot} = alloca i64");
                    let _ = writeln!(self.ir, "  store i64 {val}, ptr {slot}");
                    self.locals.insert(name.name.clone(), slot.clone());
                    self.var_kinds.insert(name.name.clone(), kind);
                    if freshly_owned && kind.drop_fn().is_some() {
                        if let Some(frame) = self.scope_drops.last_mut() {
                            frame.push((name.name.clone(), kind, slot));
                        }
                    }
                    if let ExprKind::Array(xs) = &init.kind {
                        self.array_lens.insert(name.name.clone(), xs.len());
                    } else if let ExprKind::Literal(Literal::ByteStr(b)) = &init.kind {
                        self.array_lens.insert(name.name.clone(), b.len());
                    }
                }
                true
            }
            StmtKind::Check { cond, else_expr } => {
                let Some(c) = self.emit_expr(cond) else {
                    return false;
                };
                let b = self.to_i1(&c);
                let ok_lbl = self.next_lbl("check.ok");
                let fail_lbl = self.next_lbl("check.fail");
                let _ = writeln!(
                    self.ir,
                    "  br i1 {b}, label %{ok_lbl}, label %{fail_lbl}, !prof !1"
                );
                let _ = writeln!(self.ir, "{fail_lbl}:");
                if self.emit_expr(else_expr).is_some() {
                    let _ = writeln!(self.ir, "  br label %{ok_lbl}");
                }
                let _ = writeln!(self.ir, "{ok_lbl}:");
                true
            }
            StmtKind::Assert { cond, .. } => {
                let Some(c) = self.emit_expr(cond) else {
                    return false;
                };
                let b = self.to_i1(&c);
                let ok_lbl = self.next_lbl("assert.ok");
                let fail_lbl = self.next_lbl("assert.fail");
                let _ = writeln!(
                    self.ir,
                    "  br i1 {b}, label %{ok_lbl}, label %{fail_lbl}, !prof !1"
                );
                let _ = writeln!(self.ir, "{fail_lbl}:");
                let msg = self.intern_cstr("assertion failed");
                let _ = writeln!(self.ir, "  call void @grace_assert_fail(ptr {msg})");
                let _ = writeln!(self.ir, "  unreachable");
                let _ = writeln!(self.ir, "{ok_lbl}:");
                true
            }
            StmtKind::Expr(e) => self.emit_expr(e).is_some(),
            _ => true,
        }
    }

    fn to_i1(&mut self, reg: &str) -> String {
        let t = self.next_tmp();
        let _ = writeln!(self.ir, "  {t} = icmp ne i64 {reg}, 0");
        t
    }

    fn to_ptr(&mut self, reg: &str) -> String {
        let p = self.next_tmp();
        let _ = writeln!(self.ir, "  {p} = inttoptr i64 {reg} to ptr");
        p
    }

    fn emit_index_addr(&mut self, base: &Expr, index: &Expr, span: Span) -> Option<(String, bool)> {
        let (base_kind, _) = self.infer_expr_kind(base);
        let is_byte = base_kind.is_bytes();
        let bv = self.emit_expr(base)?;
        let iv = self.emit_expr(index)?;
        let vp = self.to_ptr(&bv);

        if self
            .proof
            .discharged_bounds
            .contains(&(span.start, span.end))
        {
            self.elided_bounds_checks += 1;
            let _ = writeln!(
                self.ir,
                "  ; [PROVED BY DBM] bounds check elided at {}..{}",
                span.start, span.end
            );
        } else {
            let len_ptr = self.next_tmp();
            let len_val = self.next_tmp();
            let in_bounds = self.next_tmp();
            let ok_lbl = self.next_lbl("idx.ok");
            let oob_lbl = self.next_lbl("idx.oob");
            let _ = writeln!(self.ir, "  {len_ptr} = getelementptr i64, ptr {vp}, i64 1");
            let _ = writeln!(self.ir, "  {len_val} = load i64, ptr {len_ptr}");
            let _ = writeln!(self.ir, "  {in_bounds} = icmp ult i64 {iv}, {len_val}");
            let _ = writeln!(
                self.ir,
                "  br i1 {in_bounds}, label %{ok_lbl}, label %{oob_lbl}, !prof !1"
            );
            let _ = writeln!(self.ir, "{oob_lbl}:");
            let k = self.intern_cstr("bounds_check");
            let m = self.intern_cstr("index out of bounds");
            let _ = writeln!(self.ir, "  call void @grace_trap(ptr {k}, ptr {m})");
            let _ = writeln!(self.ir, "  unreachable");
            let _ = writeln!(self.ir, "{ok_lbl}:");
        }

        let data_ptr = self.next_tmp();
        let elem_ptr = self.next_tmp();
        let elem_ty = if is_byte { "i8" } else { "i64" };
        let _ = writeln!(self.ir, "  {data_ptr} = load ptr, ptr {vp}");
        let _ = writeln!(
            self.ir,
            "  {elem_ptr} = getelementptr inbounds {elem_ty}, ptr {data_ptr}, i64 {iv}"
        );
        Some((elem_ptr, is_byte))
    }

    fn emit_enum_construct(
        &mut self,
        enum_name: &str,
        vidx: usize,
        args: &[CallArg],
    ) -> Option<String> {
        let layout = self.enum_layouts.get(enum_name)?.clone();
        if layout.niche_opt {
            if vidx == 0 {
                return Some("0".to_string());
            }
            let arity = args.len().max(1);
            let mut vals = Vec::with_capacity(args.len());
            for a in args {
                vals.push(self.emit_expr(&a.value)?);
            }
            let mem = self.emit_alloc_struct((arity * 8) as i64);
            for (i, v) in vals.iter().enumerate() {
                let gep = self.next_tmp();
                let _ = writeln!(self.ir, "  {gep} = getelementptr i64, ptr {mem}, i64 {i}");
                let _ = writeln!(self.ir, "  store i64 {v}, ptr {gep}");
            }
            let r = self.next_tmp();
            let _ = writeln!(self.ir, "  {r} = ptrtoint ptr {mem} to i64");
            return Some(r);
        }

        if args.is_empty() {
            let enc = ((vidx as i64) << 1) | 1;
            return Some(enc.to_string());
        }
        let mut vals = Vec::with_capacity(args.len());
        for a in args {
            vals.push(self.emit_expr(&a.value)?);
        }
        let mem = self.emit_alloc_struct(((args.len() + 1) * 8) as i64);
        let _ = writeln!(self.ir, "  store i64 {vidx}, ptr {mem}");
        for (i, v) in vals.iter().enumerate() {
            let gep = self.next_tmp();
            let _ = writeln!(
                self.ir,
                "  {gep} = getelementptr i64, ptr {mem}, i64 {}",
                i + 1
            );
            let _ = writeln!(self.ir, "  store i64 {v}, ptr {gep}");
        }
        let r = self.next_tmp();
        let _ = writeln!(self.ir, "  {r} = ptrtoint ptr {mem} to i64");
        Some(r)
    }

    fn emit_stdlib_static_call(
        &mut self,
        module: &str,
        method: &str,
        args: &[CallArg],
    ) -> Option<String> {
        let mut a_vals = Vec::with_capacity(args.len());
        for a in args {
            a_vals.push(self.emit_expr(&a.value)?);
        }
        let a0 = a_vals.first().cloned().unwrap_or_else(|| "0".to_string());
        let a1 = a_vals.get(1).cloned().unwrap_or_else(|| "0".to_string());
        let a2 = a_vals.get(2).cloned().unwrap_or_else(|| "0".to_string());
        let a3 = a_vals.get(3).cloned().unwrap_or_else(|| "0".to_string());
        let a4 = a_vals.get(4).cloned().unwrap_or_else(|| "0".to_string());

        macro_rules! call_i64 {
            ($fn_name:expr $(, $t:expr => $v:expr)*) => {{
                let r = self.next_tmp();
                #[allow(unused_mut)]
                let mut params: Vec<String> = Vec::new();
                $(
                    let pv = if $t == "ptr" { self.to_ptr(&$v) } else { $v.clone() };
                    params.push(format!("{} {}", $t, pv));
                )*
                let _ = writeln!(self.ir, "  {r} = call i64 {}({})", $fn_name, params.join(", "));
                return Some(r);
            }};
        }
        macro_rules! call_ptr_as_i64 {
            ($fn_name:expr $(, $t:expr => $v:expr)*) => {{
                let p = self.next_tmp();
                let r = self.next_tmp();
                #[allow(unused_mut)]
                let mut params: Vec<String> = Vec::new();
                $(
                    let pv = if $t == "ptr" { self.to_ptr(&$v) } else { $v.clone() };
                    params.push(format!("{} {}", $t, pv));
                )*
                let _ = writeln!(self.ir, "  {p} = call ptr {}({})", $fn_name, params.join(", "));
                let _ = writeln!(self.ir, "  {r} = ptrtoint ptr {p} to i64");
                return Some(r);
            }};
        }
        macro_rules! call_void {
            ($fn_name:expr $(, $t:expr => $v:expr)*) => {{
                #[allow(unused_mut)]
                let mut params: Vec<String> = Vec::new();
                $(
                    let pv = if $t == "ptr" { self.to_ptr(&$v) } else { $v.clone() };
                    params.push(format!("{} {}", $t, pv));
                )*
                let _ = writeln!(self.ir, "  call void {}({})", $fn_name, params.join(", "));
                return Some("0".to_string());
            }};
        }

        match (module, method) {
            // Constructors
            ("HashMap", "new") => call_ptr_as_i64!("@grace_map_new"),
            ("HashMap", "with_capacity") => call_ptr_as_i64!("@grace_map_with_capacity", "i64" => a0),
            ("SecureMap", "new") => call_ptr_as_i64!("@grace_smap_new"),
            ("SecureMap", "with_capacity") => call_ptr_as_i64!("@grace_smap_with_capacity", "i64" => a0),
            ("HashSet", "new") => call_ptr_as_i64!("@grace_set_new"),
            ("HashSet", "with_capacity") => call_ptr_as_i64!("@grace_set_with_capacity", "i64" => a0),
            ("StrMap", "new") => call_ptr_as_i64!("@grace_strmap_new"),
            ("StrMap", "with_capacity") => call_ptr_as_i64!("@grace_strmap_with_capacity", "i64" => a0),
            ("BitSet", "new") => call_ptr_as_i64!("@grace_bitset_new", "i64" => a0),
            ("Deque", "new") => call_ptr_as_i64!("@grace_deque_new"),
            ("Deque", "with_capacity") => call_ptr_as_i64!("@grace_deque_with_capacity", "i64" => a0),
            ("BinaryHeap", "new") => call_ptr_as_i64!("@grace_heap_new"),
            ("BinaryHeap", "with_capacity") => call_ptr_as_i64!("@grace_heap_with_capacity", "i64" => a0),
            ("StringBuilder", "new") => call_ptr_as_i64!("@grace_sb_new"),
            ("StringBuilder", "with_capacity") => call_ptr_as_i64!("@grace_sb_with_capacity", "i64" => a0),
            ("Html", "new") => call_ptr_as_i64!("@grace_html_new"),
            ("Html", "with_capacity") => call_ptr_as_i64!("@grace_html_with_capacity", "i64" => a0),
            ("HttpServer", "new") => call_ptr_as_i64!("@grace_http_new"),
            ("JsonDoc", "parse") => call_ptr_as_i64!("@grace_json_parse", "ptr" => a0),
            ("Rng", "seeded") => call_ptr_as_i64!("@grace_rng_seeded", "i64" => a0),
            ("AtomicI64", "new") => call_ptr_as_i64!("@grace_atomic_new", "i64" => a0),
            // Math & Bits
            ("math", "popcnt") => call_i64!("@grace_math_popcnt", "i64" => a0),
            ("math", "clz") => call_i64!("@grace_math_clz", "i64" => a0),
            ("math", "ctz") => call_i64!("@grace_math_ctz", "i64" => a0),
            ("math", "rotl") => call_i64!("@grace_math_rotl", "i64" => a0, "i64" => a1),
            ("math", "rotr") => call_i64!("@grace_math_rotr", "i64" => a0, "i64" => a1),
            ("math", "saturating_add") => call_i64!("@grace_math_saturating_add", "i64" => a0, "i64" => a1),
            ("math", "saturating_sub") => call_i64!("@grace_math_saturating_sub", "i64" => a0, "i64" => a1),
            ("bits", "zigzag_decode") => call_i64!("@grace_bits_zigzag_decode", "i64" => a0),
            ("bits", "varint_len") => call_i64!("@grace_bits_varint_len", "i64" => a0),
            ("bits", "bswap64") => call_i64!("@grace_bits_bswap64", "i64" => a0),
            ("bits", "bswap32") => call_i64!("@grace_bits_bswap32", "i64" => a0),
            // Bytes module
            ("bytes", "find_byte") => call_i64!("@grace_bytes_find_byte", "ptr" => a0, "i64" => a1, "i64" => a2),
            ("bytes", "count_byte") => call_i64!("@grace_bytes_count_byte", "ptr" => a0, "i64" => a1),
            ("bytes", "eq") => call_i64!("@grace_bytes_eq", "ptr" => a0, "ptr" => a1),
            ("bytes", "fill") => call_void!("@grace_bytes_fill", "ptr" => a0, "i64" => a1),
            // Text module
            ("text", "len") => call_i64!("@grace_str_len", "ptr" => a0),
            ("text", "eq") => call_i64!("@grace_str_eq", "ptr" => a0, "ptr" => a1),
            ("text", "cmp") => call_i64!("@grace_str_cmp", "ptr" => a0, "ptr" => a1),
            ("text", "find") => call_i64!("@grace_str_find", "ptr" => a0, "ptr" => a1),
            ("text", "starts_with") => call_i64!("@grace_str_starts_with", "ptr" => a0, "ptr" => a1),
            ("text", "ends_with") => call_i64!("@grace_str_ends_with", "ptr" => a0, "ptr" => a1),
            ("text", "count_byte") => call_i64!("@grace_str_count_byte", "ptr" => a0, "i64" => a1),
            ("text", "is_valid_utf8") => call_i64!("@grace_str_is_valid_utf8", "ptr" => a0),
            ("text", "parse_i64_or") => call_i64!("@grace_str_parse_i64_or", "ptr" => a0, "i64" => a1),
            ("text", "trim") => call_ptr_as_i64!("@grace_str_trim", "ptr" => a0),
            ("text", "to_ascii_lower") => call_ptr_as_i64!("@grace_str_to_ascii_lower", "ptr" => a0),
            ("text", "to_ascii_upper") => call_ptr_as_i64!("@grace_str_to_ascii_upper", "ptr" => a0),
            ("text", "from_i64") => call_ptr_as_i64!("@grace_str_from_i64", "i64" => a0),
            // Sort module
            ("sort", "i64_asc") => call_void!("@grace_sort_i64_asc", "ptr" => a0),
            ("sort", "i64_desc") => call_void!("@grace_sort_i64_desc", "ptr" => a0),
            ("sort", "nth_i64") => call_i64!("@grace_sort_nth_i64", "ptr" => a0, "i64" => a1),
            // Hash module
            ("hash", "wyhash_u64") => call_i64!("@grace_hash_wyhash_u64", "i64" => a0, "i64" => a1),
            ("hash", "wyhash_bytes") => call_i64!("@grace_hash_wyhash_bytes", "ptr" => a0, "i64" => a1),
            ("hash", "wyhash_str") => call_i64!("@grace_hash_wyhash_str", "ptr" => a0, "i64" => a1),
            ("hash", "crc32c_bytes") => call_i64!("@grace_hash_crc32c_bytes", "ptr" => a0),
            ("hash", "crc32c_str") => call_i64!("@grace_hash_crc32c_str", "ptr" => a0),
            ("hash", "siphash13_bytes") => call_i64!("@grace_hash_siphash13_bytes", "ptr" => a0, "i64" => a1, "i64" => a2),
            ("hash", "fnv1a_bytes") => call_i64!("@grace_hash_fnv1a_bytes", "ptr" => a0),
            // Crypto module
            ("crypto", "sha256_str") => call_ptr_as_i64!("@grace_crypto_sha256_str", "ptr" => a0),
            ("crypto", "sha256_bytes") => call_ptr_as_i64!("@grace_crypto_sha256_bytes", "ptr" => a0),
            ("crypto", "sha256_raw") => call_ptr_as_i64!("@grace_crypto_sha256_raw", "ptr" => a0),
            ("crypto", "hmac_sha256_str") => call_ptr_as_i64!("@grace_crypto_hmac_sha256_str", "ptr" => a0, "ptr" => a1),
            ("crypto", "chacha20_xor") => call_void!("@grace_crypto_chacha20_xor", "ptr" => a0, "ptr" => a1, "ptr" => a2, "i64" => a3),
            ("crypto", "ct_eq_bytes") => call_i64!("@grace_crypto_ct_eq_bytes", "ptr" => a0, "ptr" => a1),
            ("crypto", "ct_eq_str") => call_i64!("@grace_crypto_ct_eq_str", "ptr" => a0, "ptr" => a1),
            // Enc module
            ("enc", "hex_encode_bytes") => call_ptr_as_i64!("@grace_enc_hex_encode_bytes", "ptr" => a0),
            ("enc", "hex_encode_str") => call_ptr_as_i64!("@grace_enc_hex_encode_str", "ptr" => a0),
            ("enc", "hex_decode") => call_ptr_as_i64!("@grace_enc_hex_decode", "ptr" => a0),
            ("enc", "base64_encode_bytes") => call_ptr_as_i64!("@grace_enc_base64_encode_bytes", "ptr" => a0),
            ("enc", "base64_encode_str") => call_ptr_as_i64!("@grace_enc_base64_encode_str", "ptr" => a0),
            ("enc", "base64url_encode_bytes") => call_ptr_as_i64!("@grace_enc_base64url_encode_bytes", "ptr" => a0),
            ("enc", "base64_decode") => call_ptr_as_i64!("@grace_enc_base64_decode", "ptr" => a0),
            // Json module
            ("json", "validate") => call_i64!("@grace_json_validate", "ptr" => a0),
            ("json", "minify") => call_ptr_as_i64!("@grace_json_minify", "ptr" => a0),
            ("json", "stringify_i64_vec") => call_ptr_as_i64!("@grace_json_stringify_i64_vec", "ptr" => a0),
            // IO, FS, Time, Rand
            ("io", "print") => call_void!("@grace_io_print", "ptr" => a0),
            ("io", "println") => call_void!("@grace_io_println", "ptr" => a0),
            ("io", "eprintln") => call_void!("@grace_io_eprintln", "ptr" => a0),
            ("io", "flush") => call_void!("@grace_io_flush"),
            ("fs", "read_text") => call_ptr_as_i64!("@grace_fs_read_text", "ptr" => a0),
            ("fs", "read_bytes") => call_ptr_as_i64!("@grace_fs_read_bytes", "ptr" => a0),
            ("fs", "write_text") => call_i64!("@grace_fs_write_text", "ptr" => a0, "ptr" => a1),
            ("fs", "write_bytes") => call_i64!("@grace_fs_write_bytes", "ptr" => a0, "ptr" => a1),
            ("fs", "exists") => call_i64!("@grace_fs_exists", "ptr" => a0),
            ("fs", "file_size") => call_i64!("@grace_fs_file_size", "ptr" => a0),
            ("fs", "remove") => call_i64!("@grace_fs_remove", "ptr" => a0),
            ("fs", "mkdir_all") => call_i64!("@grace_fs_mkdir_all", "ptr" => a0),
            ("fs", "copy_file") => call_i64!("@grace_fs_copy_file", "ptr" => a0, "ptr" => a1),
            // Web & HTTP modules
            ("web", "escape_html") => call_ptr_as_i64!("@grace_web_escape_html", "ptr" => a0),
            ("web", "escape_attr") => call_ptr_as_i64!("@grace_web_escape_attr", "ptr" => a0),
            ("web", "slugify") => call_ptr_as_i64!("@grace_web_slugify", "ptr" => a0),
            ("web", "minify_css") => call_ptr_as_i64!("@grace_web_minify_css", "ptr" => a0),
            ("web", "highlight_grace") => call_ptr_as_i64!("@grace_web_highlight_grace", "ptr" => a0),
            ("web", "markdown_to_html") => call_ptr_as_i64!("@grace_web_markdown_to_html", "ptr" => a0),
            ("web", "document") => call_ptr_as_i64!("@grace_web_document", "ptr" => a0, "ptr" => a1, "ptr" => a2, "ptr" => a3, "ptr" => a4),
            ("web", "islands_runtime_js") => call_ptr_as_i64!("@grace_web_islands_runtime_js"),
            ("web", "island_tag") => call_ptr_as_i64!("@grace_web_island_tag", "ptr" => a0, "ptr" => a1, "ptr" => a2, "ptr" => a3, "ptr" => a4),
            ("http", "serve_dir") => call_i64!("@grace_http_serve_dir", "i64" => a0, "ptr" => a1),
            ("time", "now_ns") => call_i64!("@grace_time_now_ns"),
            ("rand", "splitmix64") => call_i64!("@grace_rand_splitmix64", "i64" => a0),
            _ => None,
        }
    }

    fn emit_stdlib_instance_method(
        &mut self,
        recv_kind: LocalKind,
        rv: &str,
        method: &str,
        args: &[CallArg],
    ) -> Option<String> {
        let mut a_vals = Vec::with_capacity(args.len());
        for a in args {
            a_vals.push(self.emit_expr(&a.value)?);
        }
        let a0 = a_vals.first().cloned().unwrap_or_else(|| "0".to_string());
        let a1 = a_vals.get(1).cloned().unwrap_or_else(|| "0".to_string());
        let a2 = a_vals.get(2).cloned().unwrap_or_else(|| "0".to_string());
        let a3 = a_vals.get(3).cloned().unwrap_or_else(|| "0".to_string());
        let a4 = a_vals.get(4).cloned().unwrap_or_else(|| "0".to_string());

        macro_rules! m_i64 {
            ($fn_name:expr $(, $t:expr => $v:expr)*) => {{
                let rp = self.to_ptr(rv);
                let r = self.next_tmp();
                #[allow(unused_mut)]
                let mut params = vec![format!("ptr {rp}")];
                $(
                    let pv = if $t == "ptr" { self.to_ptr(&$v) } else { $v.clone() };
                    params.push(format!("{} {}", $t, pv));
                )*
                let _ = writeln!(self.ir, "  {r} = call i64 {}({})", $fn_name, params.join(", "));
                return Some(r);
            }};
        }
        macro_rules! m_ptr {
            ($fn_name:expr $(, $t:expr => $v:expr)*) => {{
                let rp = self.to_ptr(rv);
                let p = self.next_tmp();
                let r = self.next_tmp();
                #[allow(unused_mut)]
                let mut params = vec![format!("ptr {rp}")];
                $(
                    let pv = if $t == "ptr" { self.to_ptr(&$v) } else { $v.clone() };
                    params.push(format!("{} {}", $t, pv));
                )*
                let _ = writeln!(self.ir, "  {p} = call ptr {}({})", $fn_name, params.join(", "));
                let _ = writeln!(self.ir, "  {r} = ptrtoint ptr {p} to i64");
                return Some(r);
            }};
        }
        macro_rules! m_void {
            ($fn_name:expr $(, $t:expr => $v:expr)*) => {{
                let rp = self.to_ptr(rv);
                #[allow(unused_mut)]
                let mut params = vec![format!("ptr {rp}")];
                $(
                    let pv = if $t == "ptr" { self.to_ptr(&$v) } else { $v.clone() };
                    params.push(format!("{} {}", $t, pv));
                )*
                let _ = writeln!(self.ir, "  call void {}({})", $fn_name, params.join(", "));
                return Some("0".to_string());
            }};
        }

        match (recv_kind, method) {
            // HashMap / SecureMap
            (LocalKind::HashMap, "insert") => m_void!("@grace_map_insert", "i64" => a0, "i64" => a1),
            (LocalKind::HashMap, "get_or") => m_i64!("@grace_map_get_or", "i64" => a0, "i64" => a1),
            (LocalKind::HashMap, "contains") => m_i64!("@grace_map_contains", "i64" => a0),
            (LocalKind::HashMap, "remove") => m_i64!("@grace_map_remove", "i64" => a0),
            (LocalKind::HashMap, "len") => m_i64!("@grace_map_len"),
            (LocalKind::HashMap, "clear") => m_void!("@grace_map_clear"),
            (LocalKind::HashMap, "sum_values") => m_i64!("@grace_map_sum_values"),
            (LocalKind::HashMap, "is_empty") => {
                let rp = self.to_ptr(rv);
                let l = self.next_tmp();
                let z = self.next_tmp();
                let r = self.next_tmp();
                let _ = writeln!(self.ir, "  {l} = call i64 @grace_map_len(ptr {rp})");
                let _ = writeln!(self.ir, "  {z} = icmp eq i64 {l}, 0");
                let _ = writeln!(self.ir, "  {r} = zext i1 {z} to i64");
                return Some(r);
            }
            // HashSet
            (LocalKind::HashSet, "insert") => m_i64!("@grace_set_insert", "i64" => a0),
            (LocalKind::HashSet, "contains") => m_i64!("@grace_set_contains", "i64" => a0),
            (LocalKind::HashSet, "remove") => m_i64!("@grace_set_remove", "i64" => a0),
            (LocalKind::HashSet, "len") => m_i64!("@grace_set_len"),
            (LocalKind::HashSet, "clear") => m_void!("@grace_set_clear"),
            // StrMap
            (LocalKind::StrMap, "insert") => m_void!("@grace_strmap_insert", "ptr" => a0, "i64" => a1),
            (LocalKind::StrMap, "get_or") => m_i64!("@grace_strmap_get_or", "ptr" => a0, "i64" => a1),
            (LocalKind::StrMap, "contains") => m_i64!("@grace_strmap_contains", "ptr" => a0),
            (LocalKind::StrMap, "remove") => m_i64!("@grace_strmap_remove", "ptr" => a0),
            (LocalKind::StrMap, "len") => m_i64!("@grace_strmap_len"),
            (LocalKind::StrMap, "clear") => m_void!("@grace_strmap_clear"),
            // BitSet
            (LocalKind::BitSet, "set") => m_void!("@grace_bitset_set", "i64" => a0),
            (LocalKind::BitSet, "clear") => m_void!("@grace_bitset_clear", "i64" => a0),
            (LocalKind::BitSet, "test") => m_i64!("@grace_bitset_test", "i64" => a0),
            (LocalKind::BitSet, "toggle") => m_void!("@grace_bitset_toggle", "i64" => a0),
            (LocalKind::BitSet, "count") => m_i64!("@grace_bitset_count"),
            (LocalKind::BitSet, "next_set") => m_i64!("@grace_bitset_next_set", "i64" => a0),
            (LocalKind::BitSet, "clear_all") => m_void!("@grace_bitset_clear_all"),
            (LocalKind::BitSet, "union_with") => m_void!("@grace_bitset_union_with", "ptr" => a0),
            (LocalKind::BitSet, "intersect_with") => m_void!("@grace_bitset_intersect_with", "ptr" => a0),
            // Deque
            (LocalKind::Deque, "push_back") => m_void!("@grace_deque_push_back", "i64" => a0),
            (LocalKind::Deque, "push_front") => m_void!("@grace_deque_push_front", "i64" => a0),
            (LocalKind::Deque, "pop_back") => m_i64!("@grace_deque_pop_back"),
            (LocalKind::Deque, "pop_front") => m_i64!("@grace_deque_pop_front"),
            (LocalKind::Deque, "peek_front") => m_i64!("@grace_deque_peek_front"),
            (LocalKind::Deque, "peek_back") => m_i64!("@grace_deque_peek_back"),
            (LocalKind::Deque, "len") => m_i64!("@grace_deque_len"),
            (LocalKind::Deque, "clear") => m_void!("@grace_deque_clear"),
            // BinaryHeap
            (LocalKind::BinaryHeap, "push") => m_void!("@grace_heap_push", "i64" => a0),
            (LocalKind::BinaryHeap, "pop") => m_i64!("@grace_heap_pop"),
            (LocalKind::BinaryHeap, "peek") => m_i64!("@grace_heap_peek"),
            (LocalKind::BinaryHeap, "len") => m_i64!("@grace_heap_len"),
            (LocalKind::BinaryHeap, "clear") => m_void!("@grace_heap_clear"),
            // StringBuilder
            (LocalKind::StringBuilder, "push_str") => m_void!("@grace_sb_push_str", "ptr" => a0),
            (LocalKind::StringBuilder, "push_byte") => m_void!("@grace_sb_push_byte", "i64" => a0),
            (LocalKind::StringBuilder, "push_i64") => m_void!("@grace_sb_push_i64", "i64" => a0),
            (LocalKind::StringBuilder, "len") => m_i64!("@grace_sb_len"),
            (LocalKind::StringBuilder, "clear") => m_void!("@grace_sb_clear"),
            (LocalKind::StringBuilder, "finish") => m_ptr!("@grace_sb_finish"),
            // Html builder
            (LocalKind::Html, "raw") => m_void!("@grace_html_raw", "ptr" => a0),
            (LocalKind::Html, "text") => m_void!("@grace_html_text", "ptr" => a0),
            (LocalKind::Html, "i64") => m_void!("@grace_html_i64", "i64" => a0),
            (LocalKind::Html, "open") => m_void!("@grace_html_open", "ptr" => a0, "ptr" => a1),
            (LocalKind::Html, "open_id") => m_void!("@grace_html_open_id", "ptr" => a0, "ptr" => a1, "ptr" => a2),
            (LocalKind::Html, "open_attrs") => m_void!("@grace_html_open_attrs", "ptr" => a0, "ptr" => a1),
            (LocalKind::Html, "close") => m_void!("@grace_html_close", "ptr" => a0),
            (LocalKind::Html, "elem") => m_void!("@grace_html_elem", "ptr" => a0, "ptr" => a1, "ptr" => a2),
            (LocalKind::Html, "link") => m_void!("@grace_html_link", "ptr" => a0, "ptr" => a1, "ptr" => a2),
            (LocalKind::Html, "code_grace") => m_void!("@grace_html_code_grace", "ptr" => a0),
            (LocalKind::Html, "island") => m_void!("@grace_html_island", "ptr" => a0, "ptr" => a1, "ptr" => a2, "ptr" => a3, "ptr" => a4),
            (LocalKind::Html, "len") => m_i64!("@grace_html_len"),
            (LocalKind::Html, "clear") => m_void!("@grace_html_clear"),
            (LocalKind::Html, "finish") => m_ptr!("@grace_html_finish"),
            // UiNode (declarative native UI widget tree)
            (LocalKind::UiNode, "tag") => m_ptr!("@grace_ui_tag"),
            (LocalKind::UiNode, "id") => m_ptr!("@grace_ui_id"),
            (LocalKind::UiNode, "class") => m_ptr!("@grace_ui_class"),
            (LocalKind::UiNode, "text") => m_ptr!("@grace_ui_text"),
            (LocalKind::UiNode, "prop") => m_ptr!("@grace_ui_prop", "ptr" => a0),
            (LocalKind::UiNode, "has_prop") => m_i64!("@grace_ui_has_prop", "ptr" => a0),
            (LocalKind::UiNode, "child_count") => m_i64!("@grace_ui_child_count"),
            (LocalKind::UiNode, "child") => m_ptr!("@grace_ui_child", "i64" => a0),
            (LocalKind::UiNode, "find_id") => m_ptr!("@grace_ui_find_id", "ptr" => a0),
            (LocalKind::UiNode, "to_json") => m_ptr!("@grace_ui_to_json"),
            (LocalKind::UiNode, "to_html") => m_ptr!("@grace_ui_to_html"),
            (LocalKind::UiNode, "diff_count") => m_i64!("@grace_ui_diff_count", "ptr" => a0),
            // HttpServer
            (LocalKind::HttpServer, "get_html") => m_void!("@grace_http_get_html", "ptr" => a0, "ptr" => a1),
            (LocalKind::HttpServer, "get_json") => m_void!("@grace_http_get_json", "ptr" => a0, "ptr" => a1),
            (LocalKind::HttpServer, "get_text") => m_void!("@grace_http_get_text", "ptr" => a0, "ptr" => a1),
            (LocalKind::HttpServer, "static_dir") => m_void!("@grace_http_static_dir", "ptr" => a0),
            (LocalKind::HttpServer, "listen") => m_i64!("@grace_http_listen", "i64" => a0),
            // JsonDoc
            (LocalKind::JsonDoc, "is_valid") => m_i64!("@grace_json_is_valid"),
            (LocalKind::JsonDoc, "root_kind") => m_i64!("@grace_json_root_kind"),
            (LocalKind::JsonDoc, "len") => m_i64!("@grace_json_len"),
            (LocalKind::JsonDoc, "count_nodes") => m_i64!("@grace_json_count_nodes"),
            (LocalKind::JsonDoc, "get_i64") => m_i64!("@grace_json_get_i64", "ptr" => a0),
            (LocalKind::JsonDoc, "get_bool") => m_i64!("@grace_json_get_bool", "ptr" => a0),
            (LocalKind::JsonDoc, "get_str") => m_ptr!("@grace_json_get_str", "ptr" => a0),
            (LocalKind::JsonDoc, "at_i64") => m_i64!("@grace_json_at_i64", "i64" => a0),
            (LocalKind::JsonDoc, "at_str") => m_ptr!("@grace_json_at_str", "i64" => a0),
            // Bytes extra methods
            (LocalKind::Bytes | LocalKind::StackBytes, "push_str") => m_void!("@grace_bytes_push_str", "ptr" => a0),
            (LocalKind::Bytes | LocalKind::StackBytes, "push_u32_le") => m_void!("@grace_bytes_push_u32_le", "i64" => a0),
            (LocalKind::Bytes | LocalKind::StackBytes, "push_u32_be") => m_void!("@grace_bytes_push_u32_be", "i64" => a0),
            (LocalKind::Bytes | LocalKind::StackBytes, "push_u64_le") => m_void!("@grace_bytes_push_u64_le", "i64" => a0),
            (LocalKind::Bytes | LocalKind::StackBytes, "push_u64_be") => m_void!("@grace_bytes_push_u64_be", "i64" => a0),
            (LocalKind::Bytes | LocalKind::StackBytes, "read_u32_le") => m_i64!("@grace_bytes_read_u32_le", "i64" => a0),
            (LocalKind::Bytes | LocalKind::StackBytes, "read_u32_be") => m_i64!("@grace_bytes_read_u32_be", "i64" => a0),
            (LocalKind::Bytes | LocalKind::StackBytes, "read_u64_le") => m_i64!("@grace_bytes_read_u64_le", "i64" => a0),
            (LocalKind::Bytes | LocalKind::StackBytes, "read_u64_be") => m_i64!("@grace_bytes_read_u64_be", "i64" => a0),
            (LocalKind::Bytes | LocalKind::StackBytes, "find_byte") => m_i64!("@grace_bytes_find_byte", "i64" => a0, "i64" => a1),
            (LocalKind::Bytes | LocalKind::StackBytes, "count_byte") => m_i64!("@grace_bytes_count_byte", "i64" => a0),
            (LocalKind::Bytes | LocalKind::StackBytes, "fill") => m_void!("@grace_bytes_fill", "i64" => a0),
            (LocalKind::Bytes | LocalKind::StackBytes, "to_str") => m_ptr!("@grace_bytes_to_str"),
            // Str methods
            (LocalKind::Str | LocalKind::OwnedStr, "len") => m_i64!("@grace_str_len"),
            (LocalKind::Str | LocalKind::OwnedStr, "is_empty") => {
                let rp = self.to_ptr(rv);
                let l = self.next_tmp();
                let z = self.next_tmp();
                let r = self.next_tmp();
                let _ = writeln!(self.ir, "  {l} = call i64 @grace_str_len(ptr {rp})");
                let _ = writeln!(self.ir, "  {z} = icmp eq i64 {l}, 0");
                let _ = writeln!(self.ir, "  {r} = zext i1 {z} to i64");
                return Some(r);
            }
            (LocalKind::Str | LocalKind::OwnedStr, "starts_with") => m_i64!("@grace_str_starts_with", "ptr" => a0),
            (LocalKind::Str | LocalKind::OwnedStr, "ends_with") => m_i64!("@grace_str_ends_with", "ptr" => a0),
            (LocalKind::Str | LocalKind::OwnedStr, "trim") => m_ptr!("@grace_str_trim"),
            // Rng
            (LocalKind::Rng, "next_i64") => m_i64!("@grace_rng_next_i64"),
            (LocalKind::Rng, "range") => m_i64!("@grace_rng_range", "i64" => a0, "i64" => a1),
            (LocalKind::Rng, "fill_bytes") => m_void!("@grace_rng_fill_bytes", "ptr" => a0),
            // AtomicI64
            (LocalKind::AtomicI64, "load") => m_i64!("@grace_atomic_load"),
            (LocalKind::AtomicI64, "store") => m_void!("@grace_atomic_store", "i64" => a0),
            (LocalKind::AtomicI64, "fetch_add") => m_i64!("@grace_atomic_fetch_add", "i64" => a0),
            (LocalKind::AtomicI64, "fetch_sub") => m_i64!("@grace_atomic_fetch_sub", "i64" => a0),
            (LocalKind::AtomicI64, "cas") => m_i64!("@grace_atomic_cas", "i64" => a0, "i64" => a1),
            _ => None,
        }
    }

    fn emit_expr(&mut self, expr: &Expr) -> Option<String> {
        match &expr.kind {
            ExprKind::Literal(lit) => match lit {
                Literal::Int(v, _) => Some((*v as i64).to_string()),
                Literal::Bool(b) => Some(if *b { "1" } else { "0" }.to_string()),
                Literal::Char(c) => Some((*c as i64).to_string()),
                Literal::Byte(b) => Some((*b as i64).to_string()),
                Literal::Str(s) | Literal::CStr(s) => {
                    let sym = self.intern_cstr(s);
                    let r = self.next_tmp();
                    let _ = writeln!(self.ir, "  {r} = ptrtoint ptr {sym} to i64");
                    Some(r)
                }
                Literal::ByteStr(bs) => {
                    let v = self.next_tmp();
                    let _ = writeln!(
                        self.ir,
                        "  {v} = call ptr @grace_vec_with_capacity(i64 {})",
                        bs.len()
                    );
                    for &b in bs {
                        let _ = writeln!(
                            self.ir,
                            "  call void @grace_vec_push(ptr {v}, i64 {})",
                            b as i64
                        );
                    }
                    let r = self.next_tmp();
                    let _ = writeln!(self.ir, "  {r} = ptrtoint ptr {v} to i64");
                    Some(r)
                }
                Literal::Float(f, _) => Some((*f as i64).to_string()),
            },
            ExprKind::InterpStr(parts) => self.emit_interp_str(parts),
            ExprKind::View { kind, nodes } => match kind {
                ViewKind::Html => self.emit_html_view(nodes),
                ViewKind::Ui => self.emit_ui_view(nodes),
            },
            ExprKind::Unit => Some("0".to_string()),
            ExprKind::SelfVal => {
                if let Some(slot) = self.locals.get("self").cloned() {
                    let r = self.next_tmp();
                    let _ = writeln!(self.ir, "  {r} = load i64, ptr {slot}");
                    Some(r)
                } else {
                    Some("0".to_string())
                }
            }
            ExprKind::LeadingDot { variant, args, .. } => {
                if let Some((ename, vidx)) = self.variant_to_enum.get(&variant.name).cloned() {
                    let slice = args.as_deref().unwrap_or(&[]);
                    return self.emit_enum_construct(&ename, vidx, slice);
                }
                Some("0".to_string())
            }
            ExprKind::Path { path, .. } => {
                if path.segments.len() == 2 {
                    let ename = &path.segments[0].name;
                    let vname = &path.segments[1].name;
                    if let Some(layout) = self.enum_layouts.get(ename) {
                        if let Some(vidx) = layout.variants.iter().position(|(n, _)| n == vname) {
                            return self.emit_enum_construct(ename, vidx, &[]);
                        }
                    }
                }
                let name = path.display();
                if let Some(slot) = self.locals.get(&name).cloned() {
                    let r = self.next_tmp();
                    let _ = writeln!(self.ir, "  {r} = load i64, ptr {slot}");
                    Some(r)
                } else {
                    Some("0".to_string())
                }
            }
            ExprKind::Field { base, field } => {
                if let ExprKind::Path { path, .. } = &base.kind {
                    let ename = path.display();
                    if let Some(layout) = self.enum_layouts.get(&ename) {
                        if let Some(vidx) =
                            layout.variants.iter().position(|(n, _)| n == &field.name)
                        {
                            return self.emit_enum_construct(&ename, vidx, &[]);
                        }
                    }
                }
                if let ExprKind::Literal(Literal::Int(n, _)) = &base.kind {
                    match field.name.as_str() {
                        "ms" => return Some(((*n as i64) * 1_000_000).to_string()),
                        "ns" => return Some((*n as i64).to_string()),
                        "s" => return Some(((*n as i64) * 1_000_000_000).to_string()),
                        _ => {}
                    }
                }
                let base_i64 = self.emit_expr(base)?;
                let idx = self.find_field_index(&field.name);
                let ptr = self.to_ptr(&base_i64);
                let gep = self.next_tmp();
                let val = self.next_tmp();
                let _ = writeln!(self.ir, "  {gep} = getelementptr i64, ptr {ptr}, i64 {idx}");
                let _ = writeln!(self.ir, "  {val} = load i64, ptr {gep}");
                Some(val)
            }
            ExprKind::StructLit { path, fields, .. } => {
                let sname = path.last_name();
                let field_names = self
                    .struct_fields
                    .get(sname)
                    .cloned()
                    .unwrap_or_else(|| fields.iter().map(|f| f.name.name.clone()).collect());
                let mut fvals = Vec::with_capacity(fields.len());
                for f in fields {
                    let fv = self.emit_expr(&f.value)?;
                    let idx = field_names
                        .iter()
                        .position(|n| n == &f.name.name)
                        .unwrap_or(0);
                    fvals.push((idx, fv));
                }
                let bytes = (field_names.len().max(1) * 8) as i64;
                let mem = self.emit_alloc_struct(bytes);
                for (idx, fv) in fvals {
                    let gep = self.next_tmp();
                    let _ = writeln!(self.ir, "  {gep} = getelementptr i64, ptr {mem}, i64 {idx}");
                    let _ = writeln!(self.ir, "  store i64 {fv}, ptr {gep}");
                }
                let r = self.next_tmp();
                let _ = writeln!(self.ir, "  {r} = ptrtoint ptr {mem} to i64");
                Some(r)
            }
            ExprKind::Array(xs) => {
                let v = self.next_tmp();
                let _ = writeln!(
                    self.ir,
                    "  {v} = call ptr @grace_vec_with_capacity(i64 {})",
                    xs.len()
                );
                for x in xs {
                    let xv = self.emit_expr(x)?;
                    let _ = writeln!(self.ir, "  call void @grace_vec_push(ptr {v}, i64 {xv})");
                }
                let r = self.next_tmp();
                let _ = writeln!(self.ir, "  {r} = ptrtoint ptr {v} to i64");
                Some(r)
            }
            ExprKind::Index { base, index } => {
                let (elem_ptr, is_byte) = self.emit_index_addr(base, index, expr.span)?;
                if is_byte {
                    let b = self.next_tmp();
                    let r = self.next_tmp();
                    let _ = writeln!(self.ir, "  {b} = load i8, ptr {elem_ptr}");
                    let _ = writeln!(self.ir, "  {r} = zext i8 {b} to i64");
                    Some(r)
                } else {
                    let r = self.next_tmp();
                    let _ = writeln!(self.ir, "  {r} = load i64, ptr {elem_ptr}");
                    Some(r)
                }
            }
            ExprKind::Unary { op, expr: inner } => {
                let v = self.emit_expr(inner)?;
                match op {
                    UnaryOp::Neg => Some(self.emit_arith_op(BinaryOp::Sub, "0", &v)),
                    UnaryOp::Not => {
                        let b = self.next_tmp();
                        let r = self.next_tmp();
                        let _ = writeln!(self.ir, "  {b} = icmp eq i64 {v}, 0");
                        let _ = writeln!(self.ir, "  {r} = zext i1 {b} to i64");
                        Some(r)
                    }
                    UnaryOp::BitNot => {
                        let r = self.next_tmp();
                        let _ = writeln!(self.ir, "  {r} = xor i64 {v}, -1");
                        Some(r)
                    }
                    UnaryOp::Take => {
                        if let ExprKind::Path { path, .. } = &inner.kind {
                            if let Some(slot) = self.locals.get(&path.display()).cloned() {
                                let _ = writeln!(self.ir, "  store i64 0, ptr {slot}");
                            }
                        }
                        Some(v)
                    }
                    UnaryOp::Mut => Some(v),
                }
            }
            ExprKind::Binary { op, lhs, rhs } => {
                if matches!(op, BinaryOp::And | BinaryOp::Or) {
                    let l = self.emit_expr(lhs)?;
                    let lb = self.to_i1(&l);
                    let res_slot = self.next_tmp();
                    let _ = writeln!(self.ir, "  {res_slot} = alloca i64");
                    let rhs_lbl = self.next_lbl("sc.rhs");
                    let short_lbl = self.next_lbl("sc.short");
                    let end_lbl = self.next_lbl("sc.end");
                    if *op == BinaryOp::And {
                        let _ = writeln!(
                            self.ir,
                            "  br i1 {lb}, label %{rhs_lbl}, label %{short_lbl}"
                        );
                    } else {
                        let _ = writeln!(
                            self.ir,
                            "  br i1 {lb}, label %{short_lbl}, label %{rhs_lbl}"
                        );
                    }
                    let _ = writeln!(self.ir, "{short_lbl}:");
                    let short_val = if *op == BinaryOp::And { "0" } else { "1" };
                    let _ = writeln!(self.ir, "  store i64 {short_val}, ptr {res_slot}");
                    let _ = writeln!(self.ir, "  br label %{end_lbl}");
                    let _ = writeln!(self.ir, "{rhs_lbl}:");
                    if let Some(rv) = self.emit_expr(rhs) {
                        let rb = self.to_i1(&rv);
                        let rz = self.next_tmp();
                        let _ = writeln!(self.ir, "  {rz} = zext i1 {rb} to i64");
                        let _ = writeln!(self.ir, "  store i64 {rz}, ptr {res_slot}");
                        let _ = writeln!(self.ir, "  br label %{end_lbl}");
                    }
                    let _ = writeln!(self.ir, "{end_lbl}:");
                    let out = self.next_tmp();
                    let _ = writeln!(self.ir, "  {out} = load i64, ptr {res_slot}");
                    return Some(out);
                }

                // String equality (`s == "foo"`, `s != "bar"`)!
                if matches!(op, BinaryOp::Eq | BinaryOp::Ne) {
                    let (lk, _) = self.infer_expr_kind(lhs);
                    let (rk, _) = self.infer_expr_kind(rhs);
                    if lk.is_str() || rk.is_str() {
                        let l = self.emit_expr(lhs)?;
                        let r = self.emit_expr(rhs)?;
                        let lp = self.to_ptr(&l);
                        let rp = self.to_ptr(&r);
                        let eq = self.next_tmp();
                        let _ = writeln!(self.ir, "  {eq} = call i64 @grace_str_eq(ptr {lp}, ptr {rp})");
                        if *op == BinaryOp::Ne {
                            let out = self.next_tmp();
                            let _ = writeln!(self.ir, "  {out} = xor i64 {eq}, 1");
                            return Some(out);
                        }
                        return Some(eq);
                    }
                }

                let l = self.emit_expr(lhs)?;
                let r = self.emit_expr(rhs)?;
                if matches!(op, BinaryOp::Div | BinaryOp::Rem) {
                    if self
                        .proof
                        .discharged_div0
                        .contains(&(expr.span.start, expr.span.end))
                    {
                        self.elided_div0_checks += 1;
                        let _ = writeln!(self.ir, "  ; [PROVED BY DBM] div-by-zero check elided");
                    } else {
                        let is_z = self.next_tmp();
                        let ok = self.next_lbl("div.ok");
                        let bad = self.next_lbl("div.zero");
                        let _ = writeln!(self.ir, "  {is_z} = icmp eq i64 {r}, 0");
                        let _ = writeln!(
                            self.ir,
                            "  br i1 {is_z}, label %{bad}, label %{ok}, !prof !0"
                        );
                        let _ = writeln!(self.ir, "{bad}:");
                        let k = self.intern_cstr("division_by_zero");
                        let m = self.intern_cstr("integer division by zero");
                        let _ = writeln!(self.ir, "  call void @grace_trap(ptr {k}, ptr {m})");
                        let _ = writeln!(self.ir, "  unreachable");
                        let _ = writeln!(self.ir, "{ok}:");
                    }
                }
                if matches!(op, BinaryOp::Add | BinaryOp::Sub | BinaryOp::Mul) {
                    return Some(self.emit_arith_op(*op, &l, &r));
                }
                let out = self.next_tmp();
                match op {
                    BinaryOp::Div => {
                        let _ = writeln!(self.ir, "  {out} = sdiv i64 {l}, {r}");
                    }
                    BinaryOp::Rem => {
                        let _ = writeln!(self.ir, "  {out} = srem i64 {l}, {r}");
                    }
                    BinaryOp::BitAnd => {
                        let _ = writeln!(self.ir, "  {out} = and i64 {l}, {r}");
                    }
                    BinaryOp::BitOr => {
                        let _ = writeln!(self.ir, "  {out} = or i64 {l}, {r}");
                    }
                    BinaryOp::BitXor => {
                        let _ = writeln!(self.ir, "  {out} = xor i64 {l}, {r}");
                    }
                    BinaryOp::Shl => {
                        let _ = writeln!(self.ir, "  {out} = shl i64 {l}, {r}");
                    }
                    BinaryOp::Shr => {
                        let _ = writeln!(self.ir, "  {out} = ashr i64 {l}, {r}");
                    }
                    BinaryOp::Eq
                    | BinaryOp::Ne
                    | BinaryOp::Lt
                    | BinaryOp::Le
                    | BinaryOp::Gt
                    | BinaryOp::Ge => {
                        let pred = match op {
                            BinaryOp::Eq => "eq",
                            BinaryOp::Ne => "ne",
                            BinaryOp::Lt => "slt",
                            BinaryOp::Le => "sle",
                            BinaryOp::Gt => "sgt",
                            BinaryOp::Ge => "sge",
                            _ => unreachable!(),
                        };
                        let cmp = self.next_tmp();
                        let _ = writeln!(self.ir, "  {cmp} = icmp {pred} i64 {l}, {r}");
                        let _ = writeln!(self.ir, "  {out} = zext i1 {cmp} to i64");
                    }
                    BinaryOp::Coalesce => {
                        let _ = writeln!(self.ir, "  {out} = add i64 {l}, 0");
                    }
                    BinaryOp::Add | BinaryOp::Sub | BinaryOp::Mul | BinaryOp::And | BinaryOp::Or => {
                        unreachable!()
                    }
                }
                Some(out)
            }
            ExprKind::Assign { op, target, value } => {
                let rhs = self.emit_expr(value)?;
                match &target.kind {
                    ExprKind::Path { path, .. } => {
                        if let Some(slot) = self.locals.get(&path.display()).cloned() {
                            let final_v = if *op == AssignOp::Assign {
                                rhs
                            } else {
                                let cur = self.next_tmp();
                                let _ = writeln!(self.ir, "  {cur} = load i64, ptr {slot}");
                                self.emit_compound_op(*op, &cur, &rhs)
                            };
                            let _ = writeln!(self.ir, "  store i64 {final_v}, ptr {slot}");
                        }
                    }
                    ExprKind::Index { base, index } => {
                        let (elem_ptr, is_byte) =
                            self.emit_index_addr(base, index, target.span)?;
                        if is_byte {
                            let final_v = if *op == AssignOp::Assign {
                                rhs
                            } else {
                                let cur_b = self.next_tmp();
                                let cur = self.next_tmp();
                                let _ = writeln!(self.ir, "  {cur_b} = load i8, ptr {elem_ptr}");
                                let _ = writeln!(self.ir, "  {cur} = zext i8 {cur_b} to i64");
                                self.emit_compound_op(*op, &cur, &rhs)
                            };
                            let b = self.next_tmp();
                            let _ = writeln!(self.ir, "  {b} = trunc i64 {final_v} to i8");
                            let _ = writeln!(self.ir, "  store i8 {b}, ptr {elem_ptr}");
                        } else {
                            let final_v = if *op == AssignOp::Assign {
                                rhs
                            } else {
                                let cur = self.next_tmp();
                                let _ = writeln!(self.ir, "  {cur} = load i64, ptr {elem_ptr}");
                                self.emit_compound_op(*op, &cur, &rhs)
                            };
                            let _ = writeln!(self.ir, "  store i64 {final_v}, ptr {elem_ptr}");
                        }
                    }
                    ExprKind::Field { base, field } => {
                        let base_i64 = self.emit_expr(base)?;
                        let idx = self.find_field_index(&field.name);
                        let ptr = self.to_ptr(&base_i64);
                        let gep = self.next_tmp();
                        let _ =
                            writeln!(self.ir, "  {gep} = getelementptr i64, ptr {ptr}, i64 {idx}");
                        let final_v = if *op == AssignOp::Assign {
                            rhs
                        } else {
                            let cur = self.next_tmp();
                            let _ = writeln!(self.ir, "  {cur} = load i64, ptr {gep}");
                            self.emit_compound_op(*op, &cur, &rhs)
                        };
                        let _ = writeln!(self.ir, "  store i64 {final_v}, ptr {gep}");
                    }
                    _ => {}
                }
                Some("0".to_string())
            }
            ExprKind::If {
                cond,
                then_block,
                else_branch,
            } => {
                let c = self.emit_expr(cond)?;
                let b = self.to_i1(&c);
                let res_slot = self.next_tmp();
                let _ = writeln!(self.ir, "  {res_slot} = alloca i64");
                let _ = writeln!(self.ir, "  store i64 0, ptr {res_slot}");

                let then_lbl = self.next_lbl("if.then");
                let else_lbl = self.next_lbl("if.else");
                let end_lbl = self.next_lbl("if.end");
                let _ = writeln!(
                    self.ir,
                    "  br i1 {b}, label %{then_lbl}, label %{else_lbl}"
                );

                let _ = writeln!(self.ir, "{then_lbl}:");
                let then_falls = if let Some(tv) = self.emit_block(then_block) {
                    let _ = writeln!(self.ir, "  store i64 {tv}, ptr {res_slot}");
                    let _ = writeln!(self.ir, "  br label %{end_lbl}");
                    true
                } else {
                    false
                };

                let _ = writeln!(self.ir, "{else_lbl}:");
                let else_falls = if let Some(eb) = else_branch {
                    if let Some(ev) = self.emit_expr(eb) {
                        let _ = writeln!(self.ir, "  store i64 {ev}, ptr {res_slot}");
                        let _ = writeln!(self.ir, "  br label %{end_lbl}");
                        true
                    } else {
                        false
                    }
                } else {
                    let _ = writeln!(self.ir, "  br label %{end_lbl}");
                    true
                };

                if !then_falls && !else_falls {
                    return None;
                }
                let _ = writeln!(self.ir, "{end_lbl}:");
                let out = self.next_tmp();
                let _ = writeln!(self.ir, "  {out} = load i64, ptr {res_slot}");
                Some(out)
            }
            ExprKind::Match {
                scrutinee, arms, ..
            } => {
                let sv = self.emit_expr(scrutinee)?;
                let res_slot = self.next_tmp();
                let _ = writeln!(self.ir, "  {res_slot} = alloca i64");
                let _ = writeln!(self.ir, "  store i64 0, ptr {res_slot}");
                let end_lbl = self.next_lbl("match.end");
                let mut any_falls = false;

                for (i, arm) in arms.iter().enumerate() {
                    let is_last = i + 1 == arms.len();
                    let arm_lbl = self.next_lbl("match.arm");
                    let next_lbl = if is_last {
                        end_lbl.clone()
                    } else {
                        self.next_lbl("match.next")
                    };

                    let saved_locals = self.locals.clone();
                    let saved_kinds = self.var_kinds.clone();

                    match &arm.pat.kind {
                        PatternKind::Wildcard => {
                            let _ = writeln!(self.ir, "  br label %{arm_lbl}");
                            let _ = writeln!(self.ir, "{arm_lbl}:");
                        }
                        PatternKind::Ident { name, .. } => {
                            let _ = writeln!(self.ir, "  br label %{arm_lbl}");
                            let _ = writeln!(self.ir, "{arm_lbl}:");
                            let slot = self.next_tmp();
                            let _ = writeln!(self.ir, "  {slot} = alloca i64");
                            let _ = writeln!(self.ir, "  store i64 {sv}, ptr {slot}");
                            self.locals.insert(name.name.clone(), slot);
                            self.var_kinds.insert(name.name.clone(), LocalKind::Scalar);
                        }
                        PatternKind::Literal(Literal::Int(n, _)) => {
                            let cmp = self.next_tmp();
                            let _ = writeln!(self.ir, "  {cmp} = icmp eq i64 {sv}, {}", *n as i64);
                            let _ = writeln!(
                                self.ir,
                                "  br i1 {cmp}, label %{arm_lbl}, label %{next_lbl}"
                            );
                            let _ = writeln!(self.ir, "{arm_lbl}:");
                        }
                        PatternKind::Variant {
                            path,
                            variant,
                            args,
                        } => {
                            let resolved = path
                                .as_ref()
                                .and_then(|p| {
                                    let ename = p.last_name();
                                    self.enum_layouts.get(ename).and_then(|l| {
                                        l.variants
                                            .iter()
                                            .position(|(n, _)| n == &variant.name)
                                            .map(|idx| (ename.to_string(), idx))
                                    })
                                })
                                .or_else(|| self.variant_to_enum.get(&variant.name).cloned());

                            if let Some((ename, vidx)) = resolved {
                                let layout = self.enum_layouts.get(&ename).cloned();
                                let niche_opt = layout.as_ref().is_some_and(|l| l.niche_opt);
                                if niche_opt {
                                    let cmp = self.next_tmp();
                                    if vidx == 0 {
                                        let _ = writeln!(self.ir, "  {cmp} = icmp eq i64 {sv}, 0");
                                    } else {
                                        let _ = writeln!(self.ir, "  {cmp} = icmp ne i64 {sv}, 0");
                                    }
                                    let _ = writeln!(
                                        self.ir,
                                        "  br i1 {cmp}, label %{arm_lbl}, label %{next_lbl}"
                                    );
                                    let _ = writeln!(self.ir, "{arm_lbl}:");
                                    if vidx == 1 {
                                        if let VariantPatArgs::Tuple(pats) = args {
                                            let ptr = self.to_ptr(&sv);
                                            for (fi, p) in pats.iter().enumerate() {
                                                if let PatternKind::Ident { name, .. } = &p.kind {
                                                    let gep = self.next_tmp();
                                                    let fv = self.next_tmp();
                                                    let slot = self.next_tmp();
                                                    let _ = writeln!(
                                                        self.ir,
                                                        "  {gep} = getelementptr i64, ptr {ptr}, i64 {fi}"
                                                    );
                                                    let _ = writeln!(
                                                        self.ir,
                                                        "  {fv} = load i64, ptr {gep}"
                                                    );
                                                    let _ = writeln!(self.ir, "  {slot} = alloca i64");
                                                    let _ = writeln!(
                                                        self.ir,
                                                        "  store i64 {fv}, ptr {slot}"
                                                    );
                                                    self.locals.insert(name.name.clone(), slot);
                                                    self.var_kinds
                                                        .insert(name.name.clone(), LocalKind::Scalar);
                                                }
                                            }
                                        }
                                    }
                                } else {
                                    let is_unit = matches!(args, VariantPatArgs::Unit);
                                    if is_unit {
                                        let enc = ((vidx as i64) << 1) | 1;
                                        let cmp = self.next_tmp();
                                        let _ =
                                            writeln!(self.ir, "  {cmp} = icmp eq i64 {sv}, {enc}");
                                        let _ = writeln!(
                                            self.ir,
                                            "  br i1 {cmp}, label %{arm_lbl}, label %{next_lbl}"
                                        );
                                        let _ = writeln!(self.ir, "{arm_lbl}:");
                                    } else {
                                        let low = self.next_tmp();
                                        let is_ptr = self.next_tmp();
                                        let nz = self.next_tmp();
                                        let ok_ptr = self.next_tmp();
                                        let chk_tag = self.next_lbl("match.tag");
                                        let _ = writeln!(self.ir, "  {low} = and i64 {sv}, 1");
                                        let _ = writeln!(self.ir, "  {is_ptr} = icmp eq i64 {low}, 0");
                                        let _ = writeln!(self.ir, "  {nz} = icmp ne i64 {sv}, 0");
                                        let _ = writeln!(
                                            self.ir,
                                            "  {ok_ptr} = and i1 {is_ptr}, {nz}"
                                        );
                                        let _ = writeln!(
                                            self.ir,
                                            "  br i1 {ok_ptr}, label %{chk_tag}, label %{next_lbl}"
                                        );
                                        let _ = writeln!(self.ir, "{chk_tag}:");
                                        let ptr = self.to_ptr(&sv);
                                        let tag = self.next_tmp();
                                        let tcmp = self.next_tmp();
                                        let _ = writeln!(self.ir, "  {tag} = load i64, ptr {ptr}");
                                        let _ = writeln!(
                                            self.ir,
                                            "  {tcmp} = icmp eq i64 {tag}, {vidx}"
                                        );
                                        let _ = writeln!(
                                            self.ir,
                                            "  br i1 {tcmp}, label %{arm_lbl}, label %{next_lbl}"
                                        );
                                        let _ = writeln!(self.ir, "{arm_lbl}:");
                                        if let VariantPatArgs::Tuple(pats) = args {
                                            for (fi, p) in pats.iter().enumerate() {
                                                if let PatternKind::Ident { name, .. } = &p.kind {
                                                    let gep = self.next_tmp();
                                                    let fv = self.next_tmp();
                                                    let slot = self.next_tmp();
                                                    let _ = writeln!(
                                                        self.ir,
                                                        "  {gep} = getelementptr i64, ptr {ptr}, i64 {}",
                                                        fi + 1
                                                    );
                                                    let _ = writeln!(
                                                        self.ir,
                                                        "  {fv} = load i64, ptr {gep}"
                                                    );
                                                    let _ = writeln!(self.ir, "  {slot} = alloca i64");
                                                    let _ = writeln!(
                                                        self.ir,
                                                        "  store i64 {fv}, ptr {slot}"
                                                    );
                                                    self.locals.insert(name.name.clone(), slot);
                                                    self.var_kinds
                                                        .insert(name.name.clone(), LocalKind::Scalar);
                                                }
                                            }
                                        }
                                    }
                                }
                            } else {
                                let _ = writeln!(self.ir, "  br label %{arm_lbl}");
                                let _ = writeln!(self.ir, "{arm_lbl}:");
                            }
                        }
                        _ => {
                            let _ = writeln!(self.ir, "  br label %{arm_lbl}");
                            let _ = writeln!(self.ir, "{arm_lbl}:");
                        }
                    }

                    if let Some(av) = self.emit_expr(&arm.body) {
                        let _ = writeln!(self.ir, "  store i64 {av}, ptr {res_slot}");
                        let _ = writeln!(self.ir, "  br label %{end_lbl}");
                        any_falls = true;
                    }
                    self.locals = saved_locals;
                    self.var_kinds = saved_kinds;

                    if !is_last {
                        let _ = writeln!(self.ir, "{next_lbl}:");
                    }
                }

                if !any_falls {
                    return None;
                }
                let _ = writeln!(self.ir, "{end_lbl}:");
                let out = self.next_tmp();
                let _ = writeln!(self.ir, "  {out} = load i64, ptr {res_slot}");
                Some(out)
            }
            ExprKind::While { cond, body } => {
                let hdr = self.next_lbl("while.cond");
                let bdy = self.next_lbl("while.body");
                let end = self.next_lbl("while.end");
                let _ = writeln!(self.ir, "  br label %{hdr}");
                let _ = writeln!(self.ir, "{hdr}:");
                let c = self.emit_expr(cond)?;
                let b = self.to_i1(&c);
                let _ = writeln!(self.ir, "  br i1 {b}, label %{bdy}, label %{end}");
                let _ = writeln!(self.ir, "{bdy}:");
                self.loop_stack
                    .push((hdr.clone(), end.clone(), self.scope_drops.len()));
                if self.emit_block(body).is_some() {
                    let _ = writeln!(self.ir, "  br label %{hdr}");
                }
                self.loop_stack.pop();
                let _ = writeln!(self.ir, "{end}:");
                Some("0".to_string())
            }
            ExprKind::Loop { body } => {
                let hdr = self.next_lbl("loop.body");
                let end = self.next_lbl("loop.end");
                let _ = writeln!(self.ir, "  br label %{hdr}");
                let _ = writeln!(self.ir, "{hdr}:");
                self.loop_stack
                    .push((hdr.clone(), end.clone(), self.scope_drops.len()));
                if self.emit_block(body).is_some() {
                    let _ = writeln!(self.ir, "  br label %{hdr}");
                }
                self.loop_stack.pop();
                let _ = writeln!(self.ir, "{end}:");
                Some("0".to_string())
            }
            ExprKind::For {
                pat, iter, body, ..
            } => {
                if let ExprKind::Range {
                    start,
                    end,
                    inclusive,
                } = &iter.kind
                {
                    let lo = match start {
                        Some(s) => self.emit_expr(s)?,
                        None => "0".to_string(),
                    };
                    let hi = match end {
                        Some(e) => self.emit_expr(e)?,
                        None => "0".to_string(),
                    };
                    let saved_locals = self.locals.clone();
                    let saved_kinds = self.var_kinds.clone();
                    let slot = self.next_tmp();
                    let _ = writeln!(self.ir, "  {slot} = alloca i64");
                    let _ = writeln!(self.ir, "  store i64 {lo}, ptr {slot}");
                    if let PatternKind::Ident { name, .. } = &pat.kind {
                        self.locals.insert(name.name.clone(), slot.clone());
                        self.var_kinds.insert(name.name.clone(), LocalKind::Scalar);
                    }
                    let hdr = self.next_lbl("for.cond");
                    let bdy = self.next_lbl("for.body");
                    let step = self.next_lbl("for.step");
                    let done = self.next_lbl("for.end");
                    let _ = writeln!(self.ir, "  br label %{hdr}");
                    let _ = writeln!(self.ir, "{hdr}:");
                    let iv = self.next_tmp();
                    let _ = writeln!(self.ir, "  {iv} = load i64, ptr {slot}");
                    let cmp = self.next_tmp();
                    let pred = if *inclusive { "sle" } else { "slt" };
                    let _ = writeln!(self.ir, "  {cmp} = icmp {pred} i64 {iv}, {hi}");
                    let _ = writeln!(self.ir, "  br i1 {cmp}, label %{bdy}, label %{done}");
                    let _ = writeln!(self.ir, "{bdy}:");
                    self.loop_stack
                        .push((step.clone(), done.clone(), self.scope_drops.len()));
                    if self.emit_block(body).is_some() {
                        let _ = writeln!(self.ir, "  br label %{step}");
                    }
                    self.loop_stack.pop();
                    let _ = writeln!(self.ir, "{step}:");
                    let cur = self.next_tmp();
                    let nxt = self.next_tmp();
                    let _ = writeln!(self.ir, "  {cur} = load i64, ptr {slot}");
                    let _ = writeln!(self.ir, "  {nxt} = add nsw i64 {cur}, 1");
                    let _ = writeln!(self.ir, "  store i64 {nxt}, ptr {slot}");
                    let _ = writeln!(self.ir, "  br label %{hdr}");
                    let _ = writeln!(self.ir, "{done}:");
                    self.locals = saved_locals;
                    self.var_kinds = saved_kinds;
                }
                Some("0".to_string())
            }
            ExprKind::Break(_) => {
                if let Some((_, exit, depth)) = self.loop_stack.last().cloned() {
                    self.emit_drops_from_depth(depth, None);
                    let _ = writeln!(self.ir, "  br label %{exit}");
                    return None;
                }
                Some("0".to_string())
            }
            ExprKind::Continue => {
                if let Some((cont, _, depth)) = self.loop_stack.last().cloned() {
                    self.emit_drops_from_depth(depth, None);
                    let _ = writeln!(self.ir, "  br label %{cont}");
                    return None;
                }
                Some("0".to_string())
            }
            ExprKind::Return(v) => {
                let skip = v.as_deref().and_then(|e| match &e.kind {
                    ExprKind::Path { path, .. } => Some(path.display()),
                    _ => None,
                });
                let rv = match v {
                    Some(e) => self.emit_expr(e)?,
                    None => "0".to_string(),
                };
                self.emit_drops_from_depth(0, skip.as_deref());
                for _ in 0..self.arena_depth {
                    let _ = writeln!(self.ir, "  call void @grace_arena_pop()");
                }
                self.emit_ret_ok(&rv);
                None
            }
            ExprKind::Throw(e) => {
                let ev = self.emit_expr(e)?;
                self.emit_drops_from_depth(0, None);
                for _ in 0..self.arena_depth {
                    let _ = writeln!(self.ir, "  call void @grace_arena_pop()");
                }
                self.emit_ret_err(&ev);
                None
            }
            ExprKind::Become(call_expr) => {
                if let ExprKind::Call { callee, args, .. } = &call_expr.kind {
                    if let ExprKind::Path { path, .. } = &callee.kind {
                        let target = path.display();
                        let mut arg_regs = Vec::new();
                        for a in args {
                            arg_regs.push(format!("i64 {}", self.emit_expr(&a.value)?));
                        }
                        let ret_ty = if self.cur_fn_throws {
                            "%GraceResult"
                        } else {
                            "i64"
                        };
                        let r = self.next_tmp();
                        let _ = writeln!(
                            self.ir,
                            "  {r} = musttail call fastcc {ret_ty} @grace_fn_{target}({})",
                            arg_regs.join(", ")
                        );
                        let _ = writeln!(self.ir, "  ret {ret_ty} {r}");
                        return None;
                    }
                }
                let v = self.emit_expr(call_expr)?;
                self.emit_ret_ok(&v);
                None
            }
            ExprKind::TryOp(inner) => self.emit_expr(inner),
            ExprKind::With { bindings, body } => {
                let mut sim_entered = false;
                let mut arena_pushed = false;
                for b in bindings {
                    if let Some(ep) = &b.effect_path {
                        if ep.last_name() == "Arena" || ep.last_name() == "arena" {
                            let _ = writeln!(self.ir, "  call void @grace_arena_push()");
                            arena_pushed = true;
                            self.arena_depth += 1;
                            continue;
                        }
                    }
                    match &b.handler.kind {
                        ExprKind::Path { path, .. }
                            if matches!(path.last_name(), "arena" | "Arena") =>
                        {
                            let _ = writeln!(self.ir, "  call void @grace_arena_push()");
                            arena_pushed = true;
                            self.arena_depth += 1;
                        }
                        ExprKind::MethodCall {
                            receiver,
                            method,
                            args,
                            ..
                        } => {
                            if let ExprKind::Path { path, .. } = &receiver.kind {
                                if path.display() == "task" && method.name == "deterministic" {
                                    let seed = args
                                        .first()
                                        .and_then(|a| self.emit_expr(&a.value))
                                        .unwrap_or_else(|| "0".to_string());
                                    let _ = writeln!(
                                        self.ir,
                                        "  call void @grace_sim_enter(i64 {seed})"
                                    );
                                    sim_entered = true;
                                } else if path.last_name() == "Arena"
                                    && matches!(method.name.as_str(), "new" | "with_capacity")
                                {
                                    let _ = writeln!(self.ir, "  call void @grace_arena_push()");
                                    arena_pushed = true;
                                    self.arena_depth += 1;
                                }
                            }
                        }
                        _ => {}
                    }
                }
                let res = self.emit_block(body);
                if arena_pushed {
                    self.arena_depth = self.arena_depth.saturating_sub(1);
                    if res.is_some() {
                        let _ = writeln!(self.ir, "  call void @grace_arena_pop()");
                    }
                }
                if sim_entered && res.is_some() {
                    let _ = writeln!(self.ir, "  call void @grace_sim_leave()");
                }
                res
            }
            ExprKind::Call { callee, args, .. } => {
                if let ExprKind::Path { path, .. } = &callee.kind {
                    if path.segments.len() == 2 {
                        let ename = &path.segments[0].name;
                        let vname = &path.segments[1].name;
                        if let Some(layout) = self.enum_layouts.get(ename) {
                            if let Some(vidx) = layout.variants.iter().position(|(n, _)| n == vname)
                            {
                                return self.emit_enum_construct(ename, vidx, args);
                            }
                        }
                    }
                    let cname = path.display();
                    if cname == "println" || cname == "println_i64" {
                        if let Some(a) = args.first() {
                            let (ak, _) = self.infer_expr_kind(&a.value);
                            let is_str = cname == "println" && ak.is_str();
                            let v = self.emit_expr(&a.value)?;
                            if is_str {
                                let p = self.to_ptr(&v);
                                let _ =
                                    writeln!(self.ir, "  call void @grace_println_str(ptr {p})");
                            } else {
                                let _ =
                                    writeln!(self.ir, "  call void @grace_println_i64(i64 {v})");
                            }
                        }
                        return Some("0".to_string());
                    }
                    let mut arg_regs = Vec::new();
                    for a in args {
                        arg_regs.push(format!("i64 {}", self.emit_expr(&a.value)?));
                    }
                    let cc = if self.tail_fns.contains(&cname) {
                        "fastcc "
                    } else {
                        ""
                    };
                    if self.throwing_fns.contains(&cname) {
                        let res = self.next_tmp();
                        let is_err = self.next_tmp();
                        let val = self.next_tmp();
                        let _ = writeln!(
                            self.ir,
                            "  {res} = call {cc}%GraceResult @grace_fn_{cname}({})",
                            arg_regs.join(", ")
                        );
                        let _ =
                            writeln!(self.ir, "  {is_err} = extractvalue %GraceResult {res}, 0");
                        let _ = writeln!(self.ir, "  {val} = extractvalue %GraceResult {res}, 1");
                        let ok_lbl = self.next_lbl("call.ok");
                        let err_lbl = self.next_lbl("call.err");
                        let _ = writeln!(
                            self.ir,
                            "  br i1 {is_err}, label %{err_lbl}, label %{ok_lbl}, !prof !0"
                        );
                        let _ = writeln!(self.ir, "{err_lbl}:");
                        self.emit_ret_err(&val);
                        let _ = writeln!(self.ir, "{ok_lbl}:");
                        return Some(val);
                    } else {
                        let r = self.next_tmp();
                        let _ = writeln!(
                            self.ir,
                            "  {r} = call {cc}i64 @grace_fn_{cname}({})",
                            arg_regs.join(", ")
                        );
                        return Some(r);
                    }
                }
                Some("0".to_string())
            }
            ExprKind::MethodCall {
                receiver,
                method,
                args,
                ..
            } => {
                if let ExprKind::Path { path, .. } = &receiver.kind {
                    let pname = path.display();
                    // Enum payload constructor `Tree.Node(l, r)`
                    if let Some(layout) = self.enum_layouts.get(&pname) {
                        if let Some(vidx) =
                            layout.variants.iter().position(|(n, _)| n == &method.name)
                        {
                            return self.emit_enum_construct(&pname, vidx, args);
                        }
                    }
                    // Deterministic concurrency intrinsics
                    if pname == "task" && method.name == "sleep" {
                        let dur = args
                            .first()
                            .and_then(|a| self.emit_expr(&a.value))
                            .unwrap_or_else(|| "0".to_string());
                        let _ = writeln!(self.ir, "  call void @grace_task_sleep_ns(i64 {dur})");
                        return Some("0".to_string());
                    }
                    if pname == "Clock" && method.name == "now" {
                        let r = self.next_tmp();
                        let _ = writeln!(self.ir, "  {r} = call i64 @grace_clock_now_ns()");
                        return Some(r);
                    }
                    if pname == "task" && method.name == "race" && args.len() == 2 {
                        let f0 = self.emit_fiber_closure_helper(&args[0].value);
                        let f1 = self.emit_fiber_closure_helper(&args[1].value);
                        let r = self.next_tmp();
                        let _ = writeln!(
                            self.ir,
                            "  {r} = call i64 @grace_sim_race2(ptr @{f0}, ptr @{f1})"
                        );
                        return Some(r);
                    }
                    // Vec & Bytes heap constructors (when escaping / non-stack-unboxed)
                    if pname == "Vec" {
                        match method.name.as_str() {
                            "new" => {
                                let vp = self.next_tmp();
                                let r = self.next_tmp();
                                let _ = writeln!(self.ir, "  {vp} = call ptr @grace_vec_new()");
                                let _ = writeln!(self.ir, "  {r} = ptrtoint ptr {vp} to i64");
                                return Some(r);
                            }
                            "with_capacity" => {
                                let cap = args
                                    .first()
                                    .and_then(|a| self.emit_expr(&a.value))
                                    .unwrap_or_else(|| "0".to_string());
                                let vp = self.next_tmp();
                                let r = self.next_tmp();
                                let _ = writeln!(
                                    self.ir,
                                    "  {vp} = call ptr @grace_vec_with_capacity(i64 {cap})"
                                );
                                let _ = writeln!(self.ir, "  {r} = ptrtoint ptr {vp} to i64");
                                return Some(r);
                            }
                            "zeroed" => {
                                let n = args
                                    .first()
                                    .and_then(|a| self.emit_expr(&a.value))
                                    .unwrap_or_else(|| "0".to_string());
                                let vp = self.next_tmp();
                                let r = self.next_tmp();
                                let _ = writeln!(
                                    self.ir,
                                    "  {vp} = call ptr @grace_vec_zeroed(i64 {n})"
                                );
                                let _ = writeln!(self.ir, "  {r} = ptrtoint ptr {vp} to i64");
                                return Some(r);
                            }
                            _ => {}
                        }
                    }
                    if pname == "Bytes" {
                        match method.name.as_str() {
                            "new" => {
                                let bp = self.next_tmp();
                                let r = self.next_tmp();
                                let _ = writeln!(self.ir, "  {bp} = call ptr @grace_bytes_new()");
                                let _ = writeln!(self.ir, "  {r} = ptrtoint ptr {bp} to i64");
                                return Some(r);
                            }
                            "with_capacity" => {
                                let cap = args
                                    .first()
                                    .and_then(|a| self.emit_expr(&a.value))
                                    .unwrap_or_else(|| "0".to_string());
                                let bp = self.next_tmp();
                                let r = self.next_tmp();
                                let _ = writeln!(
                                    self.ir,
                                    "  {bp} = call ptr @grace_bytes_with_capacity(i64 {cap})"
                                );
                                let _ = writeln!(self.ir, "  {r} = ptrtoint ptr {bp} to i64");
                                return Some(r);
                            }
                            "zeroed" => {
                                let n = args
                                    .first()
                                    .and_then(|a| self.emit_expr(&a.value))
                                    .unwrap_or_else(|| "0".to_string());
                                let bp = self.next_tmp();
                                let r = self.next_tmp();
                                let _ = writeln!(
                                    self.ir,
                                    "  {bp} = call ptr @grace_bytes_zeroed(i64 {n})"
                                );
                                let _ = writeln!(self.ir, "  {r} = ptrtoint ptr {bp} to i64");
                                return Some(r);
                            }
                            _ => {}
                        }
                    }
                    if pname == "Arena" && matches!(method.name.as_str(), "new" | "with_capacity") {
                        let ap = self.next_tmp();
                        let r = self.next_tmp();
                        let _ = writeln!(self.ir, "  {ap} = call ptr @grace_arena_new()");
                        let _ = writeln!(self.ir, "  {r} = ptrtoint ptr {ap} to i64");
                        return Some(r);
                    }
                    // All stdlib static modules & container constructors!
                    if let Some(res) = self.emit_stdlib_static_call(&pname, &method.name, args) {
                        return Some(res);
                    }
                    // Static user method `Struct.new(...)`
                    if self.struct_fields.contains_key(&pname) {
                        let mut arg_regs = Vec::new();
                        for a in args {
                            arg_regs.push(format!("i64 {}", self.emit_expr(&a.value)?));
                        }
                        let r = self.next_tmp();
                        let _ = writeln!(
                            self.ir,
                            "  {r} = call i64 @grace_method_{pname}_{}({})",
                            method.name,
                            arg_regs.join(", ")
                        );
                        return Some(r);
                    }
                }

                // Instance methods on stdlib containers, Vec, Bytes, or user structs
                let (recv_kind, _) = self.infer_expr_kind(receiver);
                let rv = self.emit_expr(receiver)?;

                if let Some(res) =
                    self.emit_stdlib_instance_method(recv_kind, &rv, &method.name, args)
                {
                    return Some(res);
                }

                match method.name.as_str() {
                    "len" => {
                        let vp = self.to_ptr(&rv);
                        let lp = self.next_tmp();
                        let r = self.next_tmp();
                        let _ = writeln!(self.ir, "  {lp} = getelementptr i64, ptr {vp}, i64 1");
                        let _ = writeln!(self.ir, "  {r} = load i64, ptr {lp}");
                        Some(r)
                    }
                    "is_empty" => {
                        let vp = self.to_ptr(&rv);
                        let lp = self.next_tmp();
                        let l = self.next_tmp();
                        let z = self.next_tmp();
                        let r = self.next_tmp();
                        let _ = writeln!(self.ir, "  {lp} = getelementptr i64, ptr {vp}, i64 1");
                        let _ = writeln!(self.ir, "  {l} = load i64, ptr {lp}");
                        let _ = writeln!(self.ir, "  {z} = icmp eq i64 {l}, 0");
                        let _ = writeln!(self.ir, "  {r} = zext i1 {z} to i64");
                        Some(r)
                    }
                    "clear" => {
                        let vp = self.to_ptr(&rv);
                        let lp = self.next_tmp();
                        let _ = writeln!(self.ir, "  {lp} = getelementptr i64, ptr {vp}, i64 1");
                        let _ = writeln!(self.ir, "  store i64 0, ptr {lp}");
                        Some("0".to_string())
                    }
                    "push" | "push_byte" => {
                        let xv = args
                            .first()
                            .and_then(|a| self.emit_expr(&a.value))
                            .unwrap_or_else(|| "0".to_string());
                        let vp = self.to_ptr(&rv);
                        if recv_kind.is_bytes() || method.name == "push_byte" {
                            let _ = writeln!(
                                self.ir,
                                "  call void @grace_bytes_push(ptr {vp}, i64 {xv})"
                            );
                        } else {
                            let lp = self.next_tmp();
                            let cp = self.next_tmp();
                            let len = self.next_tmp();
                            let cap = self.next_tmp();
                            let fits = self.next_tmp();
                            let fast_lbl = self.next_lbl("push.fast");
                            let grow_lbl = self.next_lbl("push.grow");
                            let done_lbl = self.next_lbl("push.done");
                            let _ = writeln!(self.ir, "  {lp} = getelementptr i64, ptr {vp}, i64 1");
                            let _ = writeln!(self.ir, "  {cp} = getelementptr i64, ptr {vp}, i64 2");
                            let _ = writeln!(self.ir, "  {len} = load i64, ptr {lp}");
                            let _ = writeln!(self.ir, "  {cap} = load i64, ptr {cp}");
                            let _ = writeln!(self.ir, "  {fits} = icmp slt i64 {len}, {cap}");
                            let _ = writeln!(
                                self.ir,
                                "  br i1 {fits}, label %{fast_lbl}, label %{grow_lbl}, !prof !1"
                            );
                            let _ = writeln!(self.ir, "{fast_lbl}:");
                            let dp = self.next_tmp();
                            let ep = self.next_tmp();
                            let nlen = self.next_tmp();
                            let _ = writeln!(self.ir, "  {dp} = load ptr, ptr {vp}");
                            let _ = writeln!(
                                self.ir,
                                "  {ep} = getelementptr inbounds i64, ptr {dp}, i64 {len}"
                            );
                            let _ = writeln!(self.ir, "  store i64 {xv}, ptr {ep}");
                            let _ = writeln!(self.ir, "  {nlen} = add nsw i64 {len}, 1");
                            let _ = writeln!(self.ir, "  store i64 {nlen}, ptr {lp}");
                            let _ = writeln!(self.ir, "  br label %{done_lbl}");
                            let _ = writeln!(self.ir, "{grow_lbl}:");
                            let _ = writeln!(
                                self.ir,
                                "  call void @grace_vec_grow(ptr {vp}, i64 {xv})"
                            );
                            let _ = writeln!(self.ir, "  br label %{done_lbl}");
                            let _ = writeln!(self.ir, "{done_lbl}:");
                        }
                        Some("0".to_string())
                    }
                    "pop" => {
                        let vp = self.to_ptr(&rv);
                        let r = self.next_tmp();
                        let _ = writeln!(self.ir, "  {r} = call i64 @grace_vec_pop(ptr {vp})");
                        Some(r)
                    }
                    mname => {
                        if let Some(owner) = self.find_method_owner(mname) {
                            let mut arg_regs = vec![format!("i64 {rv}")];
                            for a in args {
                                arg_regs.push(format!("i64 {}", self.emit_expr(&a.value)?));
                            }
                            let r = self.next_tmp();
                            let _ = writeln!(
                                self.ir,
                                "  {r} = call i64 @grace_method_{owner}_{mname}({})",
                                arg_regs.join(", ")
                            );
                            Some(r)
                        } else {
                            Some("0".to_string())
                        }
                    }
                }
            }
            ExprKind::Block(b) => self.emit_block(b),
            _ => Some("0".to_string()),
        }
    }

    fn emit_fiber_closure_helper(&mut self, expr: &Expr) -> String {
        let id = self.helper_id;
        self.helper_id += 1;
        let fname = format!("grace_fiber_{id}");
        let body = match &expr.kind {
            ExprKind::Closure { body, .. } => (**body).clone(),
            _ => expr.clone(),
        };
        let saved_ir = std::mem::take(&mut self.ir);
        let saved_locals = std::mem::take(&mut self.locals);
        let saved_kinds = std::mem::take(&mut self.var_kinds);
        let saved_drops = std::mem::take(&mut self.scope_drops);
        let saved_throws = self.cur_fn_throws;
        let saved_fastcc = self.cur_fn_fastcc;
        let saved_arena_depth = self.arena_depth;
        self.cur_fn_throws = false;
        self.cur_fn_fastcc = false;
        self.arena_depth = 0;

        let _ = writeln!(self.ir, "define i64 @{fname}() {{");
        let _ = writeln!(self.ir, "entry:");
        if let Some(v) = self.emit_expr(&body) {
            let _ = writeln!(self.ir, "  ret i64 {v}");
        } else {
            let _ = writeln!(self.ir, "  unreachable");
        }
        let _ = writeln!(self.ir, "}}\n");

        let helper_code = std::mem::replace(&mut self.ir, saved_ir);
        self.helpers.push_str(&helper_code);
        self.locals = saved_locals;
        self.var_kinds = saved_kinds;
        self.scope_drops = saved_drops;
        self.cur_fn_throws = saved_throws;
        self.cur_fn_fastcc = saved_fastcc;
        self.arena_depth = saved_arena_depth;
        fname
    }

    fn emit_compound_op(&mut self, op: AssignOp, cur: &str, rhs: &str) -> String {
        match op {
            AssignOp::AddAssign => return self.emit_arith_op(BinaryOp::Add, cur, rhs),
            AssignOp::SubAssign => return self.emit_arith_op(BinaryOp::Sub, cur, rhs),
            AssignOp::MulAssign => return self.emit_arith_op(BinaryOp::Mul, cur, rhs),
            _ => {}
        }
        let res = self.next_tmp();
        let instr = match op {
            AssignOp::DivAssign => "sdiv",
            AssignOp::RemAssign => "srem",
            AssignOp::BitAndAssign => "and",
            AssignOp::BitOrAssign => "or",
            AssignOp::BitXorAssign => "xor",
            AssignOp::ShlAssign => "shl",
            AssignOp::ShrAssign => "ashr",
            _ => "add",
        };
        let _ = writeln!(self.ir, "  {res} = {instr} i64 {cur}, {rhs}");
        res
    }

    fn find_method_owner(&self, method: &str) -> Option<String> {
        let needle = "@grace_method_";
        let suffix = format!("_{method}(");
        for line in self.ir.lines() {
            if let Some(start) = line.find(needle) {
                let rest = &line[start + needle.len()..];
                if let Some(end) = rest.find(&suffix) {
                    return Some(rest[..end].to_string());
                }
            }
        }
        self.struct_fields.keys().next().cloned()
    }

    fn find_field_index(&self, field: &str) -> usize {
        for fields in self.struct_fields.values() {
            if let Some(pos) = fields.iter().position(|f| f == field) {
                return pos;
            }
        }
        0
    }

    fn emit_interp_str(&mut self, parts: &[InterpPart]) -> Option<String> {
        let mut cap = 32usize;
        for p in parts {
            match p {
                InterpPart::Literal(s) => cap += s.len(),
                InterpPart::Expr(_) => cap += 32,
            }
        }
        let sb = self.next_tmp();
        let _ = writeln!(self.ir, "  {sb} = call ptr @grace_sb_with_capacity(i64 {cap})");
        for p in parts {
            match p {
                InterpPart::Literal(s) => {
                    if !s.is_empty() {
                        let sym = self.intern_cstr(s);
                        let _ = writeln!(
                            self.ir,
                            "  call void @grace_html_raw_len(ptr {sb}, ptr {sym}, i64 {})",
                            s.len()
                        );
                    }
                }
                InterpPart::Expr(e) => {
                    let (k, owned) = self.infer_expr_kind(e);
                    let v = self.emit_expr(e)?;
                    if k.is_str() {
                        let ptr = self.to_ptr(&v);
                        let _ = writeln!(self.ir, "  call void @grace_sb_push_str(ptr {sb}, ptr {ptr})");
                        if owned && k == LocalKind::OwnedStr {
                            let _ = writeln!(self.ir, "  call void @grace_str_free(ptr {ptr})");
                        }
                    } else if k == LocalKind::Bool {
                        let _ = writeln!(self.ir, "  call void @grace_html_bool(ptr {sb}, i64 {v})");
                    } else {
                        let _ = writeln!(self.ir, "  call void @grace_sb_push_i64(ptr {sb}, i64 {v})");
                    }
                }
            }
        }
        let sp = self.next_tmp();
        let r = self.next_tmp();
        let _ = writeln!(self.ir, "  {sp} = call ptr @grace_html_into_str(ptr {sb})");
        let _ = writeln!(self.ir, "  {r} = ptrtoint ptr {sp} to i64");
        Some(r)
    }

    fn emit_html_view(&mut self, nodes: &[ViewNode]) -> Option<String> {
        let ops = crate::html_dsl::lower_html_nodes(nodes);
        if let Some(st) = crate::html_dsl::as_pure_static(&ops) {
            let sym = self.intern_cstr(st);
            let r = self.next_tmp();
            let _ = writeln!(self.ir, "  {r} = ptrtoint ptr {sym} to i64");
            return Some(r);
        }
        let cap = crate::html_dsl::estimate_capacity(&ops);
        let buf = self.next_tmp();
        let _ = writeln!(
            self.ir,
            "  {buf} = call ptr @grace_html_with_capacity(i64 {cap})"
        );
        let saved_locals = self.locals.clone();
        let saved_kinds = self.var_kinds.clone();
        self.scope_drops.push(Vec::new());
        self.emit_html_ops(&buf, &ops);
        let frame = self.scope_drops.pop().unwrap_or_default();
        for (_, kind, slot) in frame.into_iter().rev() {
            self.emit_drop_one(kind, &slot);
        }
        self.locals = saved_locals;
        self.var_kinds = saved_kinds;
        let sp = self.next_tmp();
        let r = self.next_tmp();
        let _ = writeln!(self.ir, "  {sp} = call ptr @grace_html_into_str(ptr {buf})");
        let _ = writeln!(self.ir, "  {r} = ptrtoint ptr {sp} to i64");
        Some(r)
    }

    fn emit_html_static(&mut self, buf: &str, s: &str) {
        if s.is_empty() {
            return;
        }
        let sym = self.intern_cstr(s);
        let _ = writeln!(
            self.ir,
            "  call void @grace_html_raw_len(ptr {buf}, ptr {sym}, i64 {})",
            s.len()
        );
    }

    fn emit_html_ops(&mut self, buf: &str, ops: &[crate::html_dsl::HtmlOp<'_>]) {
        use crate::html_dsl::{escape_html_str, HtmlOp};
        for op in ops {
            match op {
                HtmlOp::Static(s) => self.emit_html_static(buf, s),
                HtmlOp::DynamicText(e) => {
                    let (k, owned) = self.infer_expr_kind(e);
                    if let Some(v) = self.emit_expr(e) {
                        if k.is_str() {
                            let p = self.to_ptr(&v);
                            let _ = writeln!(self.ir, "  call void @grace_html_text(ptr {buf}, ptr {p})");
                            if owned && k == LocalKind::OwnedStr {
                                let _ = writeln!(self.ir, "  call void @grace_str_free(ptr {p})");
                            }
                        } else if k == LocalKind::Bool {
                            let _ = writeln!(self.ir, "  call void @grace_html_bool(ptr {buf}, i64 {v})");
                        } else {
                            let _ = writeln!(self.ir, "  call void @grace_html_i64(ptr {buf}, i64 {v})");
                        }
                    }
                }
                HtmlOp::DynamicAttr {
                    name,
                    value,
                    static_prefix,
                } => {
                    let (k, owned) = self.infer_expr_kind(value);
                    if let Some(v) = self.emit_expr(value) {
                        if k == LocalKind::Bool {
                            let b = self.to_i1(&v);
                            let t_lbl = self.next_lbl("hattr.t");
                            let f_lbl = self.next_lbl("hattr.f");
                            let end_lbl = self.next_lbl("hattr.end");
                            let _ = writeln!(
                                self.ir,
                                "  br i1 {b}, label %{t_lbl}, label %{f_lbl}"
                            );
                            let _ = writeln!(self.ir, "{t_lbl}:");
                            self.emit_html_static(buf, &format!(" {name}"));
                            let _ = writeln!(self.ir, "  br label %{end_lbl}");
                            let _ = writeln!(self.ir, "{f_lbl}:");
                            if let Some(pref) = static_prefix {
                                self.emit_html_static(
                                    buf,
                                    &format!(" {name}=\"{}\"", escape_html_str(pref)),
                                );
                            }
                            let _ = writeln!(self.ir, "  br label %{end_lbl}");
                            let _ = writeln!(self.ir, "{end_lbl}:");
                        } else if k.is_str() {
                            let p = self.to_ptr(&v);
                            if let Some(pref) = static_prefix {
                                self.emit_html_static(
                                    buf,
                                    &format!(" {name}=\"{}", escape_html_str(pref)),
                                );
                                // Only insert space separator if dynamic string is non-empty
                                let first_ch = self.next_tmp();
                                let non_empty = self.next_tmp();
                                let sp_lbl = self.next_lbl("hcls.sp");
                                let sk_lbl = self.next_lbl("hcls.sk");
                                let _ = writeln!(self.ir, "  {first_ch} = load i8, ptr {p}");
                                let _ = writeln!(self.ir, "  {non_empty} = icmp ne i8 {first_ch}, 0");
                                let _ = writeln!(
                                    self.ir,
                                    "  br i1 {non_empty}, label %{sp_lbl}, label %{sk_lbl}"
                                );
                                let _ = writeln!(self.ir, "{sp_lbl}:");
                                self.emit_html_static(buf, " ");
                                let _ = writeln!(self.ir, "  call void @grace_html_text(ptr {buf}, ptr {p})");
                                let _ = writeln!(self.ir, "  br label %{sk_lbl}");
                                let _ = writeln!(self.ir, "{sk_lbl}:");
                                self.emit_html_static(buf, "\"");
                            } else {
                                self.emit_html_static(buf, &format!(" {name}=\""));
                                let _ = writeln!(self.ir, "  call void @grace_html_text(ptr {buf}, ptr {p})");
                                self.emit_html_static(buf, "\"");
                            }
                            if owned && k == LocalKind::OwnedStr {
                                let _ = writeln!(self.ir, "  call void @grace_str_free(ptr {p})");
                            }
                        } else {
                            if let Some(pref) = static_prefix {
                                self.emit_html_static(
                                    buf,
                                    &format!(" {name}=\"{} ", escape_html_str(pref)),
                                );
                            } else {
                                self.emit_html_static(buf, &format!(" {name}=\""));
                            }
                            let _ = writeln!(self.ir, "  call void @grace_html_i64(ptr {buf}, i64 {v})");
                            self.emit_html_static(buf, "\"");
                        }
                    }
                }
                HtmlOp::Raw(e) => {
                    let (k, owned) = self.infer_expr_kind(e);
                    if let Some(v) = self.emit_expr(e) {
                        let p = self.to_ptr(&v);
                        let _ = writeln!(self.ir, "  call void @grace_html_raw(ptr {buf}, ptr {p})");
                        if owned && k == LocalKind::OwnedStr {
                            let _ = writeln!(self.ir, "  call void @grace_str_free(ptr {p})");
                        }
                    }
                }
                HtmlOp::CodeGrace(e) => {
                    let (k, owned) = self.infer_expr_kind(e);
                    if let Some(v) = self.emit_expr(e) {
                        let p = self.to_ptr(&v);
                        let _ = writeln!(self.ir, "  call void @grace_html_code_grace(ptr {buf}, ptr {p})");
                        if owned && k == LocalKind::OwnedStr {
                            let _ = writeln!(self.ir, "  call void @grace_str_free(ptr {p})");
                        }
                    }
                }
                HtmlOp::If {
                    cond,
                    then_ops,
                    else_ops,
                } => {
                    if let Some(c) = self.emit_expr(cond) {
                        let b = self.to_i1(&c);
                        let t_lbl = self.next_lbl("hif.then");
                        let e_lbl = self.next_lbl("hif.else");
                        let end_lbl = self.next_lbl("hif.end");
                        let _ = writeln!(self.ir, "  br i1 {b}, label %{t_lbl}, label %{e_lbl}");

                        let _ = writeln!(self.ir, "{t_lbl}:");
                        let sl = self.locals.clone();
                        let sk = self.var_kinds.clone();
                        self.scope_drops.push(Vec::new());
                        self.emit_html_ops(buf, then_ops);
                        for (_, kind, slot) in self.scope_drops.pop().unwrap_or_default().into_iter().rev() {
                            self.emit_drop_one(kind, &slot);
                        }
                        self.locals = sl;
                        self.var_kinds = sk;
                        let _ = writeln!(self.ir, "  br label %{end_lbl}");

                        let _ = writeln!(self.ir, "{e_lbl}:");
                        let sl2 = self.locals.clone();
                        let sk2 = self.var_kinds.clone();
                        self.scope_drops.push(Vec::new());
                        self.emit_html_ops(buf, else_ops);
                        for (_, kind, slot) in self.scope_drops.pop().unwrap_or_default().into_iter().rev() {
                            self.emit_drop_one(kind, &slot);
                        }
                        self.locals = sl2;
                        self.var_kinds = sk2;
                        let _ = writeln!(self.ir, "  br label %{end_lbl}");
                        let _ = writeln!(self.ir, "{end_lbl}:");
                    }
                }
                HtmlOp::For {
                    pat,
                    iter,
                    body_ops,
                } => {
                    if let ExprKind::Range {
                        start,
                        end,
                        inclusive,
                    } = &iter.kind
                    {
                        let lo = match start {
                            Some(s) => self.emit_expr(s).unwrap_or_else(|| "0".to_string()),
                            None => "0".to_string(),
                        };
                        let hi = match end {
                            Some(e) => self.emit_expr(e).unwrap_or_else(|| "0".to_string()),
                            None => "0".to_string(),
                        };
                        let saved_locals = self.locals.clone();
                        let saved_kinds = self.var_kinds.clone();
                        let slot = self.next_tmp();
                        let _ = writeln!(self.ir, "  {slot} = alloca i64");
                        let _ = writeln!(self.ir, "  store i64 {lo}, ptr {slot}");
                        if let PatternKind::Ident { name, .. } = &pat.kind {
                            self.locals.insert(name.name.clone(), slot.clone());
                            self.var_kinds.insert(name.name.clone(), LocalKind::Scalar);
                        }
                        let hdr = self.next_lbl("hfor.cond");
                        let bdy = self.next_lbl("hfor.body");
                        let step = self.next_lbl("hfor.step");
                        let done = self.next_lbl("hfor.end");
                        let _ = writeln!(self.ir, "  br label %{hdr}");
                        let _ = writeln!(self.ir, "{hdr}:");
                        let iv = self.next_tmp();
                        let _ = writeln!(self.ir, "  {iv} = load i64, ptr {slot}");
                        let cmp = self.next_tmp();
                        let pred = if *inclusive { "sle" } else { "slt" };
                        let _ = writeln!(self.ir, "  {cmp} = icmp {pred} i64 {iv}, {hi}");
                        let _ = writeln!(self.ir, "  br i1 {cmp}, label %{bdy}, label %{done}");
                        let _ = writeln!(self.ir, "{bdy}:");
                        self.scope_drops.push(Vec::new());
                        self.emit_html_ops(buf, body_ops);
                        for (_, kind, s) in self.scope_drops.pop().unwrap_or_default().into_iter().rev() {
                            self.emit_drop_one(kind, &s);
                        }
                        let _ = writeln!(self.ir, "  br label %{step}");
                        let _ = writeln!(self.ir, "{step}:");
                        let cur = self.next_tmp();
                        let nxt = self.next_tmp();
                        let _ = writeln!(self.ir, "  {cur} = load i64, ptr {slot}");
                        let _ = writeln!(self.ir, "  {nxt} = add nsw i64 {cur}, 1");
                        let _ = writeln!(self.ir, "  store i64 {nxt}, ptr {slot}");
                        let _ = writeln!(self.ir, "  br label %{hdr}");
                        let _ = writeln!(self.ir, "{done}:");
                        self.locals = saved_locals;
                        self.var_kinds = saved_kinds;
                    } else if let Some(vec_val) = self.emit_expr(iter) {
                        let vp = self.to_ptr(&vec_val);
                        let len = self.next_tmp();
                        let _ = writeln!(self.ir, "  {len} = call i64 @grace_vec_len(ptr {vp})");
                        let idx_slot = self.next_tmp();
                        let item_slot = self.next_tmp();
                        let _ = writeln!(self.ir, "  {idx_slot} = alloca i64");
                        let _ = writeln!(self.ir, "  store i64 0, ptr {idx_slot}");
                        let _ = writeln!(self.ir, "  {item_slot} = alloca i64");
                        let saved_locals = self.locals.clone();
                        let saved_kinds = self.var_kinds.clone();
                        if let PatternKind::Ident { name, .. } = &pat.kind {
                            self.locals.insert(name.name.clone(), item_slot.clone());
                            self.var_kinds.insert(name.name.clone(), LocalKind::Scalar);
                        }
                        let hdr = self.next_lbl("hvfor.cond");
                        let bdy = self.next_lbl("hvfor.body");
                        let done = self.next_lbl("hvfor.end");
                        let _ = writeln!(self.ir, "  br label %{hdr}");
                        let _ = writeln!(self.ir, "{hdr}:");
                        let iv = self.next_tmp();
                        let cmp = self.next_tmp();
                        let _ = writeln!(self.ir, "  {iv} = load i64, ptr {idx_slot}");
                        let _ = writeln!(self.ir, "  {cmp} = icmp slt i64 {iv}, {len}");
                        let _ = writeln!(self.ir, "  br i1 {cmp}, label %{bdy}, label %{done}");
                        let _ = writeln!(self.ir, "{bdy}:");
                        let elem = self.next_tmp();
                        let _ = writeln!(
                            self.ir,
                            "  {elem} = call i64 @grace_vec_get_unchecked(ptr {vp}, i64 {iv})"
                        );
                        let _ = writeln!(self.ir, "  store i64 {elem}, ptr {item_slot}");
                        self.scope_drops.push(Vec::new());
                        self.emit_html_ops(buf, body_ops);
                        for (_, kind, s) in self.scope_drops.pop().unwrap_or_default().into_iter().rev() {
                            self.emit_drop_one(kind, &s);
                        }
                        let nxt = self.next_tmp();
                        let _ = writeln!(self.ir, "  {nxt} = add nsw i64 {iv}, 1");
                        let _ = writeln!(self.ir, "  store i64 {nxt}, ptr {idx_slot}");
                        let _ = writeln!(self.ir, "  br label %{hdr}");
                        let _ = writeln!(self.ir, "{done}:");
                        self.locals = saved_locals;
                        self.var_kinds = saved_kinds;
                    }
                }
                HtmlOp::Stmt(stmt) => {
                    let _ = self.emit_stmt(stmt);
                }
            }
        }
    }

    fn emit_ui_view(&mut self, nodes: &[ViewNode]) -> Option<String> {
        let root = self.next_tmp();
        let _ = writeln!(self.ir, "  {root} = call ptr @grace_ui_fragment()");
        let saved_locals = self.locals.clone();
        let saved_kinds = self.var_kinds.clone();
        self.scope_drops.push(Vec::new());
        self.emit_ui_nodes(&root, nodes);
        for (_, kind, slot) in self.scope_drops.pop().unwrap_or_default().into_iter().rev() {
            self.emit_drop_one(kind, &slot);
        }
        self.locals = saved_locals;
        self.var_kinds = saved_kinds;

        // Unwrap single-child fragment so `ui { VStack { ... } }` returns the VStack directly
        let cnt = self.next_tmp();
        let is_one = self.next_tmp();
        let res_slot = self.next_tmp();
        let unwrap_lbl = self.next_lbl("ui.unwrap");
        let keep_lbl = self.next_lbl("ui.keep");
        let done_lbl = self.next_lbl("ui.done");
        let _ = writeln!(self.ir, "  {res_slot} = alloca ptr");
        let _ = writeln!(self.ir, "  {cnt} = call i64 @grace_ui_child_count(ptr {root})");
        let _ = writeln!(self.ir, "  {is_one} = icmp eq i64 {cnt}, 1");
        let _ = writeln!(self.ir, "  br i1 {is_one}, label %{unwrap_lbl}, label %{keep_lbl}");
        let _ = writeln!(self.ir, "{unwrap_lbl}:");
        let first = self.next_tmp();
        let _ = writeln!(self.ir, "  {first} = call ptr @grace_ui_child(ptr {root}, i64 0)");
        let _ = writeln!(self.ir, "  call void @grace_ui_free(ptr {root})");
        let _ = writeln!(self.ir, "  store ptr {first}, ptr {res_slot}");
        let _ = writeln!(self.ir, "  br label %{done_lbl}");
        let _ = writeln!(self.ir, "{keep_lbl}:");
        let _ = writeln!(self.ir, "  store ptr {root}, ptr {res_slot}");
        let _ = writeln!(self.ir, "  br label %{done_lbl}");
        let _ = writeln!(self.ir, "{done_lbl}:");
        let out_ptr = self.next_tmp();
        let out_i64 = self.next_tmp();
        let _ = writeln!(self.ir, "  {out_ptr} = load ptr, ptr {res_slot}");
        let _ = writeln!(self.ir, "  {out_i64} = ptrtoint ptr {out_ptr} to i64");
        Some(out_i64)
    }

    fn emit_ui_nodes(&mut self, parent: &str, nodes: &[ViewNode]) {
        for n in nodes {
            match n {
                ViewNode::Element(el) => {
                    let tag_sym = self.intern_cstr(&el.tag);
                    let id_sym = self.intern_cstr(el.id.as_deref().unwrap_or(""));
                    let cls_sym = self.intern_cstr(&el.classes.join(" "));
                    let child = self.next_tmp();
                    let _ = writeln!(
                        self.ir,
                        "  {child} = call ptr @grace_ui_elem(ptr {tag_sym}, ptr {id_sym}, ptr {cls_sym})"
                    );
                    for a in &el.attrs {
                        let ksym = self.intern_cstr(&a.name);
                        match &a.value {
                            ViewAttrValue::Flag => {
                                let tsym = self.intern_cstr("true");
                                let _ = writeln!(
                                    self.ir,
                                    "  call void @grace_ui_set_prop_str(ptr {child}, ptr {ksym}, ptr {tsym})"
                                );
                            }
                            ViewAttrValue::Expr(e) => {
                                let (k, owned) = self.infer_expr_kind(e);
                                if let Some(v) = self.emit_expr(e) {
                                    if k.is_str() {
                                        let p = self.to_ptr(&v);
                                        let _ = writeln!(
                                            self.ir,
                                            "  call void @grace_ui_set_prop_str(ptr {child}, ptr {ksym}, ptr {p})"
                                        );
                                        if owned && k == LocalKind::OwnedStr {
                                            let _ = writeln!(self.ir, "  call void @grace_str_free(ptr {p})");
                                        }
                                    } else if k == LocalKind::Bool {
                                        let _ = writeln!(
                                            self.ir,
                                            "  call void @grace_ui_set_prop_bool(ptr {child}, ptr {ksym}, i64 {v})"
                                        );
                                    } else {
                                        let _ = writeln!(
                                            self.ir,
                                            "  call void @grace_ui_set_prop_i64(ptr {child}, ptr {ksym}, i64 {v})"
                                        );
                                    }
                                }
                            }
                        }
                    }
                    let sl = self.locals.clone();
                    let sk = self.var_kinds.clone();
                    self.scope_drops.push(Vec::new());
                    self.emit_ui_nodes(&child, &el.children);
                    for (_, kind, slot) in self.scope_drops.pop().unwrap_or_default().into_iter().rev() {
                        self.emit_drop_one(kind, &slot);
                    }
                    self.locals = sl;
                    self.var_kinds = sk;
                    let _ = writeln!(
                        self.ir,
                        "  call void @grace_ui_append_child(ptr {parent}, ptr {child})"
                    );
                    let _ = writeln!(self.ir, "  call void @grace_ui_free(ptr {child})");
                }
                ViewNode::Text(e) | ViewNode::Expr(e) | ViewNode::Raw(e) | ViewNode::CodeGrace(e) => {
                    let (k, owned) = self.infer_expr_kind(e);
                    if let Some(v) = self.emit_expr(e) {
                        if k.is_str() {
                            let p = self.to_ptr(&v);
                            let _ = writeln!(self.ir, "  call void @grace_ui_append_text(ptr {parent}, ptr {p})");
                            if owned && k == LocalKind::OwnedStr {
                                let _ = writeln!(self.ir, "  call void @grace_str_free(ptr {p})");
                            }
                        } else if k == LocalKind::Bool {
                            let _ = writeln!(self.ir, "  call void @grace_ui_append_bool(ptr {parent}, i64 {v})");
                        } else {
                            let _ = writeln!(self.ir, "  call void @grace_ui_append_i64(ptr {parent}, i64 {v})");
                        }
                    }
                }
                ViewNode::Component(e) => {
                    let (k, owned) = self.infer_expr_kind(e);
                    if let Some(v) = self.emit_expr(e) {
                        let p = self.to_ptr(&v);
                        if k == LocalKind::UiNode {
                            let _ = writeln!(
                                self.ir,
                                "  call void @grace_ui_append_child(ptr {parent}, ptr {p})"
                            );
                            if owned {
                                let _ = writeln!(self.ir, "  call void @grace_ui_free(ptr {p})");
                            }
                        } else if k.is_str() {
                            let _ = writeln!(self.ir, "  call void @grace_ui_append_text(ptr {parent}, ptr {p})");
                            if owned && k == LocalKind::OwnedStr {
                                let _ = writeln!(self.ir, "  call void @grace_str_free(ptr {p})");
                            }
                        }
                    }
                }
                ViewNode::If {
                    cond,
                    then_nodes,
                    else_nodes,
                    ..
                } => {
                    if let Some(c) = self.emit_expr(cond) {
                        let b = self.to_i1(&c);
                        let t_lbl = self.next_lbl("uif.then");
                        let e_lbl = self.next_lbl("uif.else");
                        let end_lbl = self.next_lbl("uif.end");
                        let _ = writeln!(self.ir, "  br i1 {b}, label %{t_lbl}, label %{e_lbl}");

                        let _ = writeln!(self.ir, "{t_lbl}:");
                        let sl = self.locals.clone();
                        let sk = self.var_kinds.clone();
                        self.scope_drops.push(Vec::new());
                        self.emit_ui_nodes(parent, then_nodes);
                        for (_, kind, slot) in self.scope_drops.pop().unwrap_or_default().into_iter().rev() {
                            self.emit_drop_one(kind, &slot);
                        }
                        self.locals = sl;
                        self.var_kinds = sk;
                        let _ = writeln!(self.ir, "  br label %{end_lbl}");

                        let _ = writeln!(self.ir, "{e_lbl}:");
                        let sl2 = self.locals.clone();
                        let sk2 = self.var_kinds.clone();
                        self.scope_drops.push(Vec::new());
                        self.emit_ui_nodes(parent, else_nodes);
                        for (_, kind, slot) in self.scope_drops.pop().unwrap_or_default().into_iter().rev() {
                            self.emit_drop_one(kind, &slot);
                        }
                        self.locals = sl2;
                        self.var_kinds = sk2;
                        let _ = writeln!(self.ir, "  br label %{end_lbl}");
                        let _ = writeln!(self.ir, "{end_lbl}:");
                    }
                }
                ViewNode::For { pat, iter, body, .. } => {
                    if let ExprKind::Range {
                        start,
                        end,
                        inclusive,
                    } = &iter.kind
                    {
                        let lo = match start {
                            Some(s) => self.emit_expr(s).unwrap_or_else(|| "0".to_string()),
                            None => "0".to_string(),
                        };
                        let hi = match end {
                            Some(e) => self.emit_expr(e).unwrap_or_else(|| "0".to_string()),
                            None => "0".to_string(),
                        };
                        let saved_locals = self.locals.clone();
                        let saved_kinds = self.var_kinds.clone();
                        let slot = self.next_tmp();
                        let _ = writeln!(self.ir, "  {slot} = alloca i64");
                        let _ = writeln!(self.ir, "  store i64 {lo}, ptr {slot}");
                        if let PatternKind::Ident { name, .. } = &pat.kind {
                            self.locals.insert(name.name.clone(), slot.clone());
                            self.var_kinds.insert(name.name.clone(), LocalKind::Scalar);
                        }
                        let hdr = self.next_lbl("ufor.cond");
                        let bdy = self.next_lbl("ufor.body");
                        let step = self.next_lbl("ufor.step");
                        let done = self.next_lbl("ufor.end");
                        let _ = writeln!(self.ir, "  br label %{hdr}");
                        let _ = writeln!(self.ir, "{hdr}:");
                        let iv = self.next_tmp();
                        let _ = writeln!(self.ir, "  {iv} = load i64, ptr {slot}");
                        let cmp = self.next_tmp();
                        let pred = if *inclusive { "sle" } else { "slt" };
                        let _ = writeln!(self.ir, "  {cmp} = icmp {pred} i64 {iv}, {hi}");
                        let _ = writeln!(self.ir, "  br i1 {cmp}, label %{bdy}, label %{done}");
                        let _ = writeln!(self.ir, "{bdy}:");
                        self.scope_drops.push(Vec::new());
                        self.emit_ui_nodes(parent, body);
                        for (_, kind, s) in self.scope_drops.pop().unwrap_or_default().into_iter().rev() {
                            self.emit_drop_one(kind, &s);
                        }
                        let _ = writeln!(self.ir, "  br label %{step}");
                        let _ = writeln!(self.ir, "{step}:");
                        let cur = self.next_tmp();
                        let nxt = self.next_tmp();
                        let _ = writeln!(self.ir, "  {cur} = load i64, ptr {slot}");
                        let _ = writeln!(self.ir, "  {nxt} = add nsw i64 {cur}, 1");
                        let _ = writeln!(self.ir, "  store i64 {nxt}, ptr {slot}");
                        let _ = writeln!(self.ir, "  br label %{hdr}");
                        let _ = writeln!(self.ir, "{done}:");
                        self.locals = saved_locals;
                        self.var_kinds = saved_kinds;
                    }
                }
                ViewNode::Stmt(stmt) => {
                    let _ = self.emit_stmt(stmt);
                }
            }
        }
    }
}

fn collect_returned_vars_block(b: &Block, out: &mut HashSet<String>) {
    for s in &b.stmts {
        match &s.kind {
            StmtKind::Expr(e) | StmtKind::Let { init: e, .. } | StmtKind::Var { init: e, .. } => {
                collect_returned_vars_expr(e, out);
            }
            StmtKind::Check { cond, else_expr } => {
                collect_returned_vars_expr(cond, out);
                collect_returned_vars_expr(else_expr, out);
            }
            _ => {}
        }
    }
    if let Some(tail) = &b.tail {
        if let ExprKind::Path { path, .. } = &tail.kind {
            out.insert(path.display());
        }
        collect_returned_vars_expr(tail, out);
    }
}

fn collect_returned_vars_expr(e: &Expr, out: &mut HashSet<String>) {
    match &e.kind {
        ExprKind::Return(Some(inner)) => {
            if let ExprKind::Path { path, .. } = &inner.kind {
                out.insert(path.display());
            }
            collect_returned_vars_expr(inner, out);
        }
        ExprKind::Unary {
            op: UnaryOp::Take,
            expr,
        } => {
            if let ExprKind::Path { path, .. } = &expr.kind {
                out.insert(path.display());
            }
            collect_returned_vars_expr(expr, out);
        }
        ExprKind::Block(b) | ExprKind::Loop { body: b } | ExprKind::With { body: b, .. } => {
            collect_returned_vars_block(b, out);
        }
        ExprKind::If {
            cond,
            then_block,
            else_branch,
        } => {
            collect_returned_vars_expr(cond, out);
            collect_returned_vars_block(then_block, out);
            if let Some(eb) = else_branch {
                collect_returned_vars_expr(eb, out);
            }
        }
        ExprKind::While { cond, body } => {
            collect_returned_vars_expr(cond, out);
            collect_returned_vars_block(body, out);
        }
        ExprKind::For { body, .. } => collect_returned_vars_block(body, out),
        ExprKind::Match { arms, .. } => {
            for a in arms {
                collect_returned_vars_expr(&a.body, out);
            }
        }
        _ => {}
    }
}

fn fn_uses_become(f: &FnDecl) -> bool {
    match &f.body {
        Some(FnBody::Block(b)) => block_uses_become(b),
        Some(FnBody::Expr(e)) => expr_uses_become(e),
        None => false,
    }
}

fn block_uses_become(b: &Block) -> bool {
    b.stmts.iter().any(|s| match &s.kind {
        StmtKind::Expr(e) => expr_uses_become(e),
        _ => false,
    }) || b.tail.as_deref().is_some_and(expr_uses_become)
}

fn expr_uses_become(e: &Expr) -> bool {
    match &e.kind {
        ExprKind::Become(_) => true,
        ExprKind::Block(b) | ExprKind::Loop { body: b } => block_uses_become(b),
        ExprKind::If {
            then_block,
            else_branch,
            ..
        } => block_uses_become(then_block) || else_branch.as_deref().is_some_and(expr_uses_become),
        ExprKind::Match { arms, .. } => arms.iter().any(|a| expr_uses_become(&a.body)),
        ExprKind::While { body, .. } | ExprKind::For { body, .. } => block_uses_become(body),
        _ => false,
    }
}

fn expr_is_owned_str_intrinsic(e: &Expr) -> bool {
    if let ExprKind::MethodCall {
        receiver, method, ..
    } = &e.kind
    {
        if let ExprKind::Path { path, .. } = &receiver.kind {
            let p = path.display();
            if matches!(
                (p.as_str(), method.name.as_str()),
                ("crypto", "sha256_str" | "sha256_bytes" | "hmac_sha256_str")
                    | (
                        "enc",
                        "hex_encode_bytes"
                            | "hex_encode_str"
                            | "base64_encode_bytes"
                            | "base64_encode_str"
                            | "base64url_encode_bytes"
                    )
                    | ("text", "trim" | "to_ascii_lower" | "to_ascii_upper" | "from_i64")
                    | ("json", "minify" | "stringify_i64_vec")
                    | ("fs", "read_text")
                    | (
                        "web",
                        "escape_html"
                            | "escape_attr"
                            | "slugify"
                            | "minify_css"
                            | "highlight_grace"
                            | "markdown_to_html"
                            | "document"
                            | "islands_runtime_js"
                            | "island_tag"
                    )
            ) {
                return true;
            }
        }
        if matches!(
            method.name.as_str(),
            "finish" | "get_str" | "at_str" | "to_str" | "trim"
        ) {
            return true;
        }
    }
    false
}

fn fn_returns_owned_str(f: &FnDecl) -> bool {
    match &f.body {
        Some(FnBody::Expr(e)) => expr_is_owned_str_intrinsic(e),
        Some(FnBody::Block(b)) => {
            b.stmts.is_empty() && b.tail.as_deref().is_some_and(expr_is_owned_str_intrinsic)
        }
        None => false,
    }
}

fn analyze_block_lifetimes(blk: &Block) -> (HashMap<String, usize>, HashSet<String>) {
    let mut last_use: HashMap<String, usize> = HashMap::new();
    let mut pinned: HashSet<String> = HashSet::new();
    let mut declared: HashSet<String> = HashSet::new();

    for (idx, stmt) in blk.stmts.iter().enumerate() {
        match &stmt.kind {
            StmtKind::Let { pat, init, .. } | StmtKind::Var { pat, init, .. } => {
                if let PatternKind::Ident { name, .. } = &pat.kind {
                    if !declared.insert(name.name.clone()) {
                        // Shadowed in same block: keep conservative lexical drop
                        pinned.insert(name.name.clone());
                    }
                }
                // Direct aliasing `let y = x` pins `x`
                if let ExprKind::Path { path, .. } = &init.kind {
                    pinned.insert(path.display());
                }
                scan_expr_uses(init, idx, &mut last_use, &mut pinned);
            }
            StmtKind::Check { cond, else_expr } => {
                scan_expr_uses(cond, idx, &mut last_use, &mut pinned);
                scan_expr_uses(else_expr, idx, &mut last_use, &mut pinned);
            }
            StmtKind::Assert { cond, message } => {
                scan_expr_uses(cond, idx, &mut last_use, &mut pinned);
                if let Some(m) = message {
                    scan_expr_uses(m, idx, &mut last_use, &mut pinned);
                }
            }
            StmtKind::Expr(e) => scan_expr_uses(e, idx, &mut last_use, &mut pinned),
            _ => {}
        }
    }
    if let Some(tail) = &blk.tail {
        scan_expr_uses(tail, usize::MAX, &mut last_use, &mut pinned);
    }
    (last_use, pinned)
}

fn scan_block_uses(
    blk: &Block,
    stmt_idx: usize,
    last_use: &mut HashMap<String, usize>,
    pinned: &mut HashSet<String>,
) {
    for s in &blk.stmts {
        match &s.kind {
            StmtKind::Let { init, .. } | StmtKind::Var { init, .. } => {
                if let ExprKind::Path { path, .. } = &init.kind {
                    pinned.insert(path.display());
                }
                scan_expr_uses(init, stmt_idx, last_use, pinned);
            }
            StmtKind::Check { cond, else_expr } => {
                scan_expr_uses(cond, stmt_idx, last_use, pinned);
                scan_expr_uses(else_expr, stmt_idx, last_use, pinned);
            }
            StmtKind::Assert { cond, message } => {
                scan_expr_uses(cond, stmt_idx, last_use, pinned);
                if let Some(m) = message {
                    scan_expr_uses(m, stmt_idx, last_use, pinned);
                }
            }
            StmtKind::Expr(e) => scan_expr_uses(e, stmt_idx, last_use, pinned),
            _ => {}
        }
    }
    if let Some(t) = &blk.tail {
        scan_expr_uses(t, stmt_idx, last_use, pinned);
    }
}

fn scan_expr_uses(
    e: &Expr,
    stmt_idx: usize,
    last_use: &mut HashMap<String, usize>,
    pinned: &mut HashSet<String>,
) {
    match &e.kind {
        ExprKind::Path { path, .. } => {
            if path.segments.len() == 1 {
                let name = path.display();
                if stmt_idx == usize::MAX {
                    pinned.insert(name);
                } else {
                    last_use.insert(name, stmt_idx);
                }
            }
        }
        ExprKind::Unary { op, expr } => {
            if matches!(op, UnaryOp::Take) {
                if let ExprKind::Path { path, .. } = &expr.kind {
                    pinned.insert(path.display());
                }
            }
            scan_expr_uses(expr, stmt_idx, last_use, pinned);
        }
        ExprKind::Binary { lhs, rhs, .. } => {
            scan_expr_uses(lhs, stmt_idx, last_use, pinned);
            scan_expr_uses(rhs, stmt_idx, last_use, pinned);
        }
        ExprKind::Assign { target, value, .. } => {
            if let ExprKind::Path { path, .. } = &target.kind {
                pinned.insert(path.display());
            }
            if let ExprKind::Path { path, .. } = &value.kind {
                pinned.insert(path.display());
            }
            scan_expr_uses(target, stmt_idx, last_use, pinned);
            scan_expr_uses(value, stmt_idx, last_use, pinned);
        }
        ExprKind::Field { base, .. } => scan_expr_uses(base, stmt_idx, last_use, pinned),
        ExprKind::Index { base, index } => {
            scan_expr_uses(base, stmt_idx, last_use, pinned);
            scan_expr_uses(index, stmt_idx, last_use, pinned);
        }
        ExprKind::Call { callee, args, .. } => {
            let is_borrowing_call = if let ExprKind::Path { path, .. } = &callee.kind {
                matches!(path.last_name(), "json_parse")
            } else {
                false
            };
            scan_expr_uses(callee, stmt_idx, last_use, pinned);
            for a in args {
                if is_borrowing_call {
                    if let ExprKind::Path { path, .. } = &a.value.kind {
                        pinned.insert(path.display());
                    }
                }
                scan_expr_uses(&a.value, stmt_idx, last_use, pinned);
            }
        }
        ExprKind::MethodCall {
            receiver,
            method,
            args,
            ..
        } => {
            let is_borrowing = method.name == "parse"
                && matches!(&receiver.kind, ExprKind::Path { path, .. } if path.last_name() == "JsonDoc");
            scan_expr_uses(receiver, stmt_idx, last_use, pinned);
            for a in args {
                if is_borrowing {
                    if let ExprKind::Path { path, .. } = &a.value.kind {
                        pinned.insert(path.display());
                    }
                }
                scan_expr_uses(&a.value, stmt_idx, last_use, pinned);
            }
        }
        ExprKind::StructLit { fields, .. } => {
            for f in fields {
                if let ExprKind::Path { path, .. } = &f.value.kind {
                    pinned.insert(path.display());
                }
                scan_expr_uses(&f.value, stmt_idx, last_use, pinned);
            }
        }
        ExprKind::Array(xs) | ExprKind::Tuple(xs) => {
            for x in xs {
                if let ExprKind::Path { path, .. } = &x.kind {
                    pinned.insert(path.display());
                }
                scan_expr_uses(x, stmt_idx, last_use, pinned);
            }
        }
        ExprKind::LeadingDot { args: Some(xs), .. } => {
            for a in xs {
                if let ExprKind::Path { path, .. } = &a.value.kind {
                    pinned.insert(path.display());
                }
                scan_expr_uses(&a.value, stmt_idx, last_use, pinned);
            }
        }
        ExprKind::Block(b) | ExprKind::Loop { body: b } => {
            scan_block_uses(b, stmt_idx, last_use, pinned);
        }
        ExprKind::With { bindings, body } => {
            for b in bindings {
                scan_expr_uses(&b.handler, stmt_idx, last_use, pinned);
            }
            scan_block_uses(body, stmt_idx, last_use, pinned);
        }
        ExprKind::If {
            cond,
            then_block,
            else_branch,
        } => {
            scan_expr_uses(cond, stmt_idx, last_use, pinned);
            scan_block_uses(then_block, stmt_idx, last_use, pinned);
            if let Some(eb) = else_branch {
                scan_expr_uses(eb, stmt_idx, last_use, pinned);
            }
        }
        ExprKind::While { cond, body } => {
            scan_expr_uses(cond, stmt_idx, last_use, pinned);
            scan_block_uses(body, stmt_idx, last_use, pinned);
        }
        ExprKind::For { iter, body, .. } => {
            scan_expr_uses(iter, stmt_idx, last_use, pinned);
            scan_block_uses(body, stmt_idx, last_use, pinned);
        }
        ExprKind::Range { start, end, .. } => {
            if let Some(s) = start {
                scan_expr_uses(s, stmt_idx, last_use, pinned);
            }
            if let Some(en) = end {
                scan_expr_uses(en, stmt_idx, last_use, pinned);
            }
        }
        ExprKind::Match {
            scrutinee, arms, ..
        } => {
            scan_expr_uses(scrutinee, stmt_idx, last_use, pinned);
            for a in arms {
                if let Some(g) = &a.guard {
                    scan_expr_uses(g, stmt_idx, last_use, pinned);
                }
                scan_expr_uses(&a.body, stmt_idx, last_use, pinned);
            }
        }
        ExprKind::Return(Some(v)) | ExprKind::Break(Some(v)) | ExprKind::Throw(v) | ExprKind::Become(v) | ExprKind::TryOp(v) => {
            if let ExprKind::Path { path, .. } = &v.kind {
                pinned.insert(path.display());
            }
            scan_expr_uses(v, stmt_idx, last_use, pinned);
        }
        ExprKind::Closure { body, .. } => {
            scan_expr_uses(body, usize::MAX, last_use, pinned);
        }
        ExprKind::InterpStr(parts) | ExprKind::TaggedStr { parts, .. } => {
            for p in parts {
                if let InterpPart::Expr(e) = p {
                    scan_expr_uses(e, stmt_idx, last_use, pinned);
                }
            }
        }
        ExprKind::View { nodes, .. } => {
            scan_view_uses(nodes, stmt_idx, last_use, pinned);
        }
        _ => {}
    }
}

fn scan_view_uses(
    nodes: &[ViewNode],
    stmt_idx: usize,
    last_use: &mut HashMap<String, usize>,
    pinned: &mut HashSet<String>,
) {
    for n in nodes {
        match n {
            ViewNode::Element(el) => {
                for a in &el.attrs {
                    if let ViewAttrValue::Expr(e) = &a.value {
                        scan_expr_uses(e, stmt_idx, last_use, pinned);
                    }
                }
                scan_view_uses(&el.children, stmt_idx, last_use, pinned);
            }
            ViewNode::Text(e)
            | ViewNode::Expr(e)
            | ViewNode::Raw(e)
            | ViewNode::CodeGrace(e)
            | ViewNode::Component(e) => scan_expr_uses(e, stmt_idx, last_use, pinned),
            ViewNode::If {
                cond,
                then_nodes,
                else_nodes,
                ..
            } => {
                scan_expr_uses(cond, stmt_idx, last_use, pinned);
                scan_view_uses(then_nodes, stmt_idx, last_use, pinned);
                scan_view_uses(else_nodes, stmt_idx, last_use, pinned);
            }
            ViewNode::For { iter, body, .. } => {
                scan_expr_uses(iter, stmt_idx, last_use, pinned);
                scan_view_uses(body, stmt_idx, last_use, pinned);
            }
            ViewNode::Stmt(s) => match &s.kind {
                StmtKind::Let { init, .. } | StmtKind::Var { init, .. } => {
                    scan_expr_uses(init, stmt_idx, last_use, pinned);
                }
                StmtKind::Expr(e) => scan_expr_uses(e, stmt_idx, last_use, pinned),
                _ => {}
            },
        }
    }
}

// ---------- Native Runtime & Toolchain Cache Helpers ----------

fn grace_native_cache_dir() -> PathBuf {
    if let Some(dir) = std::env::var_os("GRACE_CACHE_DIR") {
        let p = PathBuf::from(dir);
        if fs::create_dir_all(&p).is_ok() {
            return p;
        }
    }
    if let Some(xdg) = std::env::var_os("XDG_CACHE_HOME") {
        let p = PathBuf::from(xdg).join("grace");
        if fs::create_dir_all(&p).is_ok() {
            return p;
        }
    }
    if let Some(home) = std::env::var_os("HOME") {
        let p = PathBuf::from(home).join(".cache").join("grace");
        if fs::create_dir_all(&p).is_ok() {
            return p;
        }
    }
    let fallback = std::env::temp_dir().join("grace-cache");
    let _ = fs::create_dir_all(&fallback);
    fallback
}

fn find_in_path(name: &str) -> Option<PathBuf> {
    let path_var = std::env::var_os("PATH")?;
    for dir in std::env::split_paths(&path_var) {
        let cand = dir.join(name);
        if cand.is_file() {
            return Some(cand);
        }
    }
    None
}

fn clang_version_sig() -> &'static str {
    static SIG: OnceLock<String> = OnceLock::new();
    SIG.get_or_init(|| {
        let cache_file = grace_native_cache_dir().join("clang_sig.txt");
        let meta_stamp = find_in_path("clang")
            .and_then(|p| fs::metadata(&p).ok().map(|m| (p, m)))
            .map(|(p, m)| {
                let mtime = m
                    .modified()
                    .ok()
                    .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
                    .map(|d| d.as_secs())
                    .unwrap_or(0);
                format!("{}|{}|{}", p.display(), m.len(), mtime)
            });
        if let (Some(stamp), Ok(cached)) = (&meta_stamp, fs::read_to_string(&cache_file)) {
            if let Some((saved_stamp, saved_ver)) = cached.split_once('\n') {
                if saved_stamp == stamp && !saved_ver.trim().is_empty() {
                    return saved_ver.trim().to_string();
                }
            }
        }
        let ver = Command::new("clang")
            .arg("--version")
            .output()
            .ok()
            .and_then(|o| String::from_utf8(o.stdout).ok())
            .and_then(|s| s.lines().next().map(|l| l.trim().to_string()))
            .unwrap_or_else(|| "clang-unknown".to_string());
        if let Some(stamp) = meta_stamp {
            let _ = fs::write(&cache_file, format!("{stamp}\n{ver}\n"));
        }
        ver
    })
}

fn has_llc() -> bool {
    static HAS: OnceLock<bool> = OnceLock::new();
    *HAS.get_or_init(|| find_in_path("llc").is_some())
}

fn detect_fast_linker() -> Option<&'static str> {
    static LD: OnceLock<Option<&'static str>> = OnceLock::new();
    *LD.get_or_init(|| {
        if cfg!(target_os = "macos") || cfg!(target_os = "windows") {
            return None;
        }
        for (bin, flag) in [("mold", "-fuse-ld=mold"), ("ld.lld", "-fuse-ld=lld")] {
            if find_in_path(bin).is_some() {
                return Some(flag);
            }
        }
        None
    })
}

fn detect_cc_linker() -> &'static str {
    static CC: OnceLock<&'static str> = OnceLock::new();
    *CC.get_or_init(|| {
        if find_in_path("cc").is_some() {
            "cc"
        } else {
            "clang"
        }
    })
}

/// Ensures the precompiled `-O3` Grace C runtime artifact (`grace_rt_<hash>.o` for
/// standalone release binaries, or `libgrace_rt_<hash>.so`/`.dylib` for ultra-fast dev links)
/// exists in `rt_dir`. Compiled ONCE per Grace runtime + clang version; 0 ms thereafter.
fn ensure_cached_runtime(
    rt_dir: &Path,
    shared: bool,
    pid: u32,
    seq: u64,
) -> Result<PathBuf, String> {
    let rt_src = full_runtime_c();
    let mut h = Hasher::with_domain("grace-rt-v1");
    h.write_str(&rt_src);
    h.write_str(std::env::consts::ARCH);
    h.write_str(std::env::consts::OS);
    h.write_str(clang_version_sig());
    h.write_tag(if shared { 1 } else { 0 });
    let rt_hash = &h.finish().to_hex()[..24];

    let dest = if shared {
        #[cfg(target_os = "macos")]
        let fname = format!("libgrace_rt_{rt_hash}.dylib");
        #[cfg(not(target_os = "macos"))]
        let fname = format!("libgrace_rt_{rt_hash}.so");
        rt_dir.join(fname)
    } else {
        rt_dir.join(format!("grace_rt_{rt_hash}.o"))
    };

    if std::env::var_os("GRACE_NO_RT_CACHE").is_none() && dest.is_file() {
        return Ok(dest);
    }

    let tmp_out = rt_dir.join(format!("rt_{rt_hash}.tmp.{pid}.{seq}"));
    let mut cmd = Command::new("clang");
    cmd.arg("-O3");
    #[cfg(target_arch = "x86_64")]
    cmd.arg("-march=x86-64-v3");
    cmd.arg("-fPIC");
    if shared {
        #[cfg(target_os = "macos")]
        {
            cmd.arg("-dynamiclib")
                .arg("-install_name")
                .arg(&dest);
        }
        #[cfg(not(target_os = "macos"))]
        cmd.arg("-shared");
        #[cfg(not(target_os = "windows"))]
        cmd.arg("-pthread");
    } else {
        cmd.arg("-ffunction-sections")
            .arg("-fdata-sections")
            .arg("-c");
    }
    cmd.arg("-x")
        .arg("c")
        .arg("-")
        .arg("-o")
        .arg(&tmp_out)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());

    let mut child = cmd
        .spawn()
        .map_err(|e| format!("failed to invoke clang for runtime cache: {e}"))?;
    if let Some(mut stdin) = child.stdin.take() {
        let _ = stdin.write_all(rt_src.as_bytes());
    }
    let out = child
        .wait_with_output()
        .map_err(|e| format!("failed waiting for runtime clang: {e}"))?;
    if !out.status.success() {
        let _ = fs::remove_file(&tmp_out);
        return Err(format!(
            "clang failed compiling Grace runtime:\n{}",
            String::from_utf8_lossy(&out.stderr)
        ));
    }

    if let Err(_) = fs::rename(&tmp_out, &dest) {
        if dest.is_file() {
            let _ = fs::remove_file(&tmp_out);
        } else {
            return Ok(tmp_out);
        }
    }
    Ok(dest)
}
