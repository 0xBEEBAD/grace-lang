# Grace Standard Library (`std`)

Grace ships a cohesive, zero-hidden-copy, capability-safe standard library (**24 embedded modules**) compiled directly into the self-hosted `grace` binary (`use std.<module>`) — zero external package manager or C dependencies required.

## Design Principles

1. **Zero Hidden Allocation & Deterministic RAII**:
   - Non-escaping `Vec` and `Bytes` headers are stack-unboxed (`alloca %GraceVec`), eliminating heap header indirection.
   - All owned containers (`Vec`, `Bytes`, `HashMap`, `SecureMap`, `HashSet`, `StrMap`, `Dict`, `BitSet`, `Deque`, `BinaryHeap`, `StringBuilder`, `StrVec`, `JsonDoc`, `JsonBuilder`, `Regex`, `Cli`, `HttpServer`, `Response`, `HttpResp`, `Rng`, `AtomicI64`) and heap-allocated strings (`OwnedStr`) are deterministically freed via **non-lexical last-use drops (NLL drops)** right after their final reference, minimizing Peak RSS without a garbage collector.
   - Unused stdlib kernels are dead-stripped via `-ffunction-sections -fdata-sections -Wl,--gc-sections` (`-Wl,-dead_strip` on macOS).
2. **Explicit Capabilities & Effects**:
   - Pure computation (`math`, `bits`, `bytes`, `str`, `collections`, `sort`, `hash`, `crypto`, `enc`, `json`) has zero ambient authority.
   - Effectful modules (`io`, `fs`, `time`, `rand`, `sync`) declare algebraic capabilities (`io.Stdout`, `fs.Read`, `fs.Write`, `time.Clock`, `rand.Entropy`) enforced statically by Grace's effect checker.
3. **Hardware-Accelerated Systems Kernels**:
   - **SSE2 SwissTable** (`HashMap`, `SecureMap`, `HashSet`, `StrMap`) with single-cache-line AoS `GraceMapEntry` layout and Lemire `fastrange` exact multiple-of-16 capacity sizing (35% lower memory than power-of-2 tables, fitting 1M entries inside L3).
   - **Hybrid IPS4o + L2-Hot Multi-Pass LSD Radix Sort** (`std.sort`) with O(n) presorted/constant-high-byte detection and Branchless Block-pdqsort fallback (`<= 512 KiB` bounded scratch).
   - **SHA-NI** runtime-dispatched SHA-256 & HMAC-SHA256 (`std.crypto`) + RFC 8439 ChaCha20 + constant-time equality.
   - **SSE4.2** hardware CRC-32C (`_mm_crc32_u64`), WyHash, SipHash-1-3, and FNV-1a (`std.hash`).
   - **Muła & Lemire AVX2** Base64 encoder & decoder (`std.enc`).
   - **8-byte Compact Flat-Tape Iterative SSE2 RFC 8259 JSON Parser** (`std.json`) with register-cached tape state and zero source copying.
   - **Transparent Huge Page Hints (`MADV_HUGEPAGE`)** on interior 2 MiB-aligned spans of large buffers (`>= 2 MiB`) with zero RSS rounding overhead.

---

## Module Catalog (24 Embedded Modules)

| Module | File | Key Types & APIs | Notes |
|---|---|---|---|
| `std.prelude` | [std/prelude.grace](std/prelude.grace) | Core traits (`Eq`, `Ord`, `Hash`, `Close`, `Display`), `Option`, `Result` | Auto-available core abstractions |
| `std.effects` | [std/effects.grace](std/effects.grace) | `io`, `fs`, `time`, `rand`, `env`, `task` capability signatures | Algebraic effect definitions |
| `std.mem` | [std/mem.grace](std/mem.grace) | `align_up`, `align_down`, `is_pow2`, `next_pow2`, `Arena` helpers | DBM-proved alignment contracts |
| `std.math` | [std/math.grace](std/math.grace) | `abs`, `min`, `max`, `clamp`, `gcd`, `lcm`, `isqrt`, `pow_i64`, `popcnt`, `clz`, `ctz`, `rotl`, `rotr`, `saturating_add/sub` | Hardware bit intrinsics + DBM preconditions |
| `std.bits` | [std/bits.grace](std/bits.grace) | `BitSet`, `zigzag_encode/decode`, `varint_len`, `bswap32/64` | 64-bit word `BitSet` with `ctz`/`popcnt` |
| `std.bytes` | [std/bytes.grace](std/bytes.grace) | `Bytes` (`with_capacity`, `zeroed`, `push_u32/u64_le/be`, `read_u32/u64_le/be`), `find_byte`, `count_byte`, `bytes_eq`, `bytes_fill` | Compact 1-byte buffer + SIMD scans |
| `std.str` | [std/str.grace](std/str.grace) | `StringBuilder`, `StrVec`, native `str` ops (`==`, `!=`, `<`, `+`, `+=`) & methods (`.split`, `.lines`, `.contains`, `.replace`, `.to_lower/upper`, `.slice`, `.strip_prefix/suffix`, `.repeat`, `.find/rfind`, `.parse_i64/f64`), `f64_to_str`, `parse_f64_or`, `str_pad_left/right` | UTF-8 validator + zero-churn builder |
| `std.collections` | [std/collections.grace](std/collections.grace) | `Vec`, `HashMap`, `SecureMap`, `HashSet`, `StrMap`, `Dict` (`str -> str`), `Deque`, `BinaryHeap`, `vec_sum/min/max/reverse` | AoS fastrange SwissTable, 4-ary max-heap, pow2 ring deque, string KV `Dict` |
| `std.sort` | [std/sort.grace](std/sort.grace) | `sort_i64`, `sort_i64_desc`, `nth_element_i64`, `is_sorted_i64`, `binary_search_i64`, `lower_bound_i64`, `upper_bound_i64` | Hybrid IPS4o+LSD Radix & Block-pdqsort |
| `std.hash` | [std/hash.grace](std/hash.grace) | `wyhash_u64/bytes/str`, `crc32c_bytes/str`, `siphash13_bytes`, `fnv1a_bytes` | SSE4.2 hardware CRC-32C + DoS-safe SipHash-1-3 |
| `std.crypto` | [std/crypto.grace](std/crypto.grace) | `sha256_str/bytes/raw`, `hmac_sha256_str`, `chacha20_xor`, `ct_eq_bytes/str` | NIST FIPS 180-4 / RFC 4231 / RFC 8439 verified |
| `std.enc` | [std/enc.grace](std/enc.grace) | `hex_encode/decode`, `base64_encode_bytes/str`, `base64url_encode_bytes`, `base64_decode` | Muła-Lemire AVX2 24↔32B codecs |
| `std.json` | [std/json.grace](std/json.grace) | `JsonDoc` (`parse`, `is_valid`, `has_key`, `get_i64/bool/str`, `get_path`, `get_path_i64`, `at_i64/str`), `JsonBuilder` (`begin_obj/arr`, `kv_str/i64/f64/bool/null/raw`, `push_*`, `finish`), `json_validate`, `json_minify` | 8B flat-tape iterative SSE2 RFC 8259 parser + streaming escaped builder |
| `std.io` | [std/io.grace](std/io.grace) | `io_print`, `io_println`, `io_eprint`, `io_eprintln`, `io_flush` + built-in `print`/`println`/`eprint`/`eprintln` | Capability-checked stdio |
| `std.fs` | [std/fs.grace](std/fs.grace) | `fs_read_text/bytes/lines`, `fs_write_text/bytes`, `fs_append_text`, `fs_walk_dir`, `fs_list_dir`, `fs_glob_match`, `fs_abs_path`, `fs_mkdir_all`, `fs_copy_file`, `fs_rename`, `fs_remove_all`, `path_join/parent/stem/ext` | Direct POSIX FS + recursive walker & glob matcher |
| `std.sys` | [std/sys.grace](std/sys.grace) | `sys_argc/arg`, `sys_env/has_env/set_env/unset_env`, `sys_cwd/chdir/home_dir/temp_dir`, `sys_find_in_path`, `sys_exec_argv/capture/capture_stdin`, `sys_read_stdin_line/bytes/all`, `sys_pid/arch/os/exit` | Full POSIX OS, process capture, and stdio |
| `std.time` | [std/time.grace](std/time.grace) | `monotonic_now_ns`, `unix_now_sec`, `unix_now_ms`, `format_iso8601_utc`, `format_http_date`, `sleep_ms` | Monotonic + UTC wall-clock + ISO-8601 & RFC 7231 |
| `std.rand` | [std/rand.grace](std/rand.grace) | `Rng.seeded`, `next_i64`, `range`, `fill_bytes`, `splitmix64` | Xoshiro256++ deterministic PRNG |
| `std.sync` | [std/sync.grace](std/sync.grace) | `AtomicI64` (`new`, `load`, `store`, `fetch_add`, `fetch_sub`, `cas`) | Lock-free `stdatomic` sequentially consistent atomics |
| `std.test` | [std/test.grace](std/test.grace) | `assert_eq_i64`, `assert_ne_i64`, `assert_true`, `assert_false`, `assert_ge_i64`, `assert_le_i64` | Zero-dependency assertion helpers |
| `std.web` | [std/web.grace](std/web.grace) | `Html` builder, `UiNode`, `web_escape_html`, `web_minify_css`, `web_highlight_grace`, `web_markdown_to_html`, `web_document`, `web_islands_runtime_js` | Zero-Node SSR + auto-XSS + pure-Grace Wasm32 islands |
| `std.http` | [std/http.grace](std/http.grace) | `HttpServer` (`.get/post/put/patch/delete/any/route`, `:param`, `*wild`, `.cors`, `.logger`, `.static_dir`, `.listen_host`, `.start_bg`, `.stop`), `Request`, `Response`, `HttpResp`, `http_get/post/post_json/request`, `url_encode/decode` | Zero-dependency concurrent POSIX HTTP/1.1 server & client |
| `std.cli` | [std/cli.grace](std/cli.grace) | `Cli` (`.flag`, `.opt`, `.parse`, `.parse_args`, `.has`, `.get`, `.get_i64`, `.subcommand`, `.pos`, `.help_text`), `term_is_tty/width/color_enabled`, `ansi_bold/dim/red/green/yellow/blue/cyan/gray/strip`, `cli_prompt/confirm` | Declarative CLI parser + TTY/NO_COLOR-aware ANSI styling |
| `std.regex` | [std/regex.grace](std/regex.grace) | `Regex.compile`, `.is_valid/is_match/find/find_start/find_end/group/find_all/replace_all`, `regex_is_match/find/replace_all` | Zero-dependency POSIX ERE engine with RAII `regfree` |

---

## Verified Benchmark Results vs Blood `v0.0.25`

Measured on **AMD Ryzen 7 9700X (Linux x86_64)** using `bench/run_stdlib.py`:
- **Methodology**: ABBA-interleaved execution (1 warmup + 5 timed runs, median reported), native `--release` binaries for both Grace (`grace build --release`) and Blood (`blood build --release`), using Blood's fastest idiomatic stdlib APIs (`std.slice.sort_unstable`, `std.Map`, `std.BinaryHeap`, `std.crypto.sha256`, `std.hash.crc32c`, `std.enc.base64_encode_into`/`base64_decode_vec`, `std.json.Doc.parse_bytes`).
- **Peak RSS**: Exact per-process `wait4().ru_maxrss` via minimal C `vfork()+execvp()` harness (`bench/measure.c`) — zero parent-RSS inflation.
- **Correctness**: Bit-for-bit identical stdout checksums verified on every single run.

| Workload | Grace std (median) | Blood `v0.0.25` (median) | Speedup | Grace Peak RSS | Blood Peak RSS |
|---|---:|---:|---:|---:|---:|
| **`std.hash.crc32c`** (100 MB) | **12.58 ms** | 37.76 ms | **3.00× faster** | **96.79 MiB** | 97.34 MiB |
| **`std.enc.base64`** (32 MiB enc + dec) | **9.43 ms** | 19.32 ms | **2.05× faster** | **76.19 MiB** | 76.57 MiB |
| **`std.sort`** (2M `i64`) | **11.67 ms** | 21.03 ms | **1.80× faster** | **16.78 MiB** | 17.20 MiB |
| **`std.collections.HashMap`** (1M ins + 1M get + 500k del) | **13.55 ms** | 22.40 ms | **1.65× faster** | **20.18 MiB** | 31.05 MiB (**-35% RAM**) |
| **`std.collections.BinaryHeap`** (1M push + 1M pop) | **44.09 ms** | 68.93 ms | **1.56× faster** | **9.04 MiB** | 9.51 MiB |
| **`std.crypto.sha256`** (64 MiB digest) | **27.75 ms** | 38.31 ms | **1.38× faster** | **65.44 MiB** | 65.82 MiB |
| **`std.json.parse`** (100k objects, 7.8 MB) | **5.56 ms** | 7.00 ms | **1.26× faster** | **20.66 MiB** | 21.79 MiB |
| **`Vec` 4.0 GB Heap Churn** (500 × 1M push) | **259.08 ms** | 319.19 ms *(257.66 ms `@overflow(wrap)`)* | **1.23× faster** *(1.00× vs wrap)* | **9.37 MiB** | 9.57 MiB |

> **Honest note on `churn`**: Blood enables signed integer overflow checks by default (`319.19 ms`); when opting out via `@overflow(wrap)`, Blood achieves `257.66 ms` (`9.54 MiB`) — virtually identical to Grace's `259.08 ms` (`9.37 MiB`), while Grace also supports `--checked-arith` when overflow trapping is desired.

### Reproduce Benchmarks

```bash
sh bootstrap/build.sh --verify
python3 bench/run_stdlib.py
```
