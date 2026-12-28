# Guide: Data Formats (JSON, TOML, YAML) & SIMD Stdlib

Grace ships a **26-module embedded standard library** with zero external dependencies and hardware-accelerated SIMD kernels across **both x86_64 and ARM64** (runtime-dispatched SSE4.2/AVX2/SHA-NI and ARMv8 NEON/CRC/Crypto).

All three major structured data formats — **JSON**, **TOML v1.0.0**, and **YAML 1.2** — share one consistent, zero-copy flat-tape API with dotted path queries, streaming builders, and deterministic RAII cleanup.

## 1. TOML v1.0.0 (`std.toml` — 1.55 GB/s Zero-Copy SIMD)

Import `TomlDoc` and `TomlBuilder` from [std.toml](../std/toml.html) to parse configuration files, manifests, and multi-megabyte tables with a compact 16-byte flat-node tape, automatic lazy O(1) hash indexing on large tables, strict RFC/v1.0.0 validation, and zero-copy JSON transcoding:

```grace
use std.toml
use std.toml.{TomlDoc, TomlBuilder}
use std.str

fn main() -> i64 {
    let raw = """
title = "Grace Service"
ports = [8080, 8443]

[database]
host = "127.0.0.1"
max_conns = 64
tls = true

[[routes]]
path = "/health"
[[routes]]
path = "/api"
"""

    let doc = TomlDoc.parse(raw)
    assert doc.is_valid()
    assert doc.get_str("title") == "Grace Service"
    assert doc.get_path("database.host") == "127.0.0.1"
    assert doc.get_path_i64("database.max_conns") == 64
    assert doc.get_path_bool("database.tls")
    assert doc.path_len("routes") == 2
    assert doc.get_path("routes.1.path") == "/api"

    // Transcode directly to RFC 8259 JSON
    assert doc.to_json().contains("\"max_conns\":64")

    // Strict validation catches duplicate keys, bad numbers, or mutating inline tables
    assert !toml.validate("a = 1\na = 2\n")

    // Build TOML cleanly with TomlBuilder
    var tb = TomlBuilder.new()
    tb.comment("Generated config")
    tb.kv_str("name", "grace")
    tb.table("server")
    tb.kv_i64("port", 3000)
    let emitted = tb.finish()
    assert TomlDoc.parse(emitted).get_path_i64("server.port") == 3000
    0
}
```

## 2. YAML 1.2 (`std.yaml` — 1.21 GB/s Zero-Copy SIMD)

Import `YamlDoc` and `YamlBuilder` from [std.yaml](../std/yaml.html) for full YAML 1.2 support — block & flow collections, literal (`|`, `|-`) and folded (`>`, `>-`) block scalars, anchors (`&base`), aliases (`*base`), merge keys (`<<: *base`), and safe auto-quoting output:

```grace
use std.yaml
use std.yaml.{YamlDoc, YamlBuilder}
use std.str

fn main() -> i64 {
    let raw = """
defaults: &base
  retries: 3
  timeout: 1.5
  tls: true

service:
  <<: *base
  name: grace-api
  retries: 5
  ports: [8080, 9090]
"""

    let doc = YamlDoc.parse(raw)
    assert doc.is_valid()
    assert doc.get_path("service.name") == "grace-api"
    assert doc.get_path_i64("service.retries") == 5   // overrides anchor default
    assert doc.get_path_bool("service.tls")           // inherited via `<<: *base`
    assert doc.get_path_i64("service.ports.1") == 9090
    assert doc.to_json().contains("\"grace-api\"")

    // Streaming YamlBuilder auto-quotes ambiguous scalars like `"true"`
    var yb = YamlBuilder.new()
    yb.kv_str("app", "grace")
    yb.begin_seq("tags")
    yb.item_str("fast")
    yb.item_str("safe")
    yb.end_seq()
    let out = yb.finish()
    assert yaml.parse(out).get_path("tags.1") == "safe"
    0
}
```

## 3. RFC 8259 JSON (`std.json` — 8-Byte Flat-Tape SIMD)

Import `JsonDoc` and `JsonBuilder` from [std.json](../std/json.html) for iterative SSE2/NEON JSON parsing, dotted path traversal, minification, and escaped JSON generation:

```grace
use std.json
use std.json.{JsonDoc, JsonBuilder}
use std.str

fn main() -> i64 {
    var jb = JsonBuilder.new()
    jb.begin_obj()
    jb.kv_str("lang", "Grace")
    jb.kv_i64("modules", 26)
    jb.key("features")
    jb.begin_arr()
    jb.push_str("comptime")
    jb.push_str("dbm")
    jb.push_str("effects")
    jb.end_arr()
    jb.end_obj()

    let payload = jb.finish()
    assert json.validate(payload)

    let doc = JsonDoc.parse(payload)
    assert doc.is_valid()
    assert doc.get_str("lang") == "Grace"
    assert doc.get_i64("modules") == 26
    assert doc.get_path("features.0") == "comptime"
    0
}
```

## 4. Hardware-Accelerated Systems Stdlib (x86_64 + ARM64)

Every performance-critical kernel in Grace's standard library uses runtime CPU feature detection (`__get_cpuid` / `getauxval` / `sysctlbyname` / `IsProcessorFeaturePresent`), delivering portable release binaries with full hardware acceleration on **both x86_64 and Apple Silicon / ARM64**:

| Module | Key Types & APIs | Hardware Acceleration |
|---|---|---|
| [std.collections](../std/collections.html) | `Vec`, `HashMap`, `SecureMap`, `HashSet`, `StrMap`, `Dict`, `Deque`, `BinaryHeap` | SSE2 / NEON 16-way SwissTable with `fastrange`, 4-ary prefetched Floyd heap |
| [std.sort](../std/sort.html) | `sort.asc`, `sort.desc`, `sort.nth_element`, `sort.binary_search` | L1-hot 128-way IPS4o + 2-pass LSD radix sort |
| [std.crypto](../std/crypto.html) | `crypto.sha256_str/bytes`, `crypto.hmac_sha256_str`, `crypto.chacha20_xor`, `crypto.ct_eq_str` | x86_64 SHA-NI + ARMv8 Crypto (`vsha256*`) |
| [std.hash](../std/hash.html) | `hash.crc32c_bytes/str`, `hash.wyhash_bytes/str`, `hash.siphash13_bytes`, `hash.fnv1a_bytes` | 4-way SSE4.2 `_mm_crc32_u64` + ARMv8 `crc32cx` |
| [std.enc](../std/enc.html) | `enc.base64_encode/decode`, `enc.base64url_encode`, `enc.hex_encode/decode` | Muła-Lemire AVX2 + ARM64 NEON 48B↔64B codecs |
| [std.bits](../std/bits.html) & [std.math](../std/math.html) | `BitSet`, `popcnt`, `clz`, `ctz`, `rotl`, `rotr`, `bswap32/64`, `zigzag_encode` | Hardware bit-manipulation intrinsics |
| [std.sync](../std/sync.html) | `AtomicI64` (`load`, `store`, `fetch_add`, `fetch_sub`, `cas`) | Lock-free sequentially consistent `stdatomic` |

```grace
use std.crypto
use std.hash
use std.enc
use std.sort
use std.collections.{HashMap, BinaryHeap}

fn main() -> i64 {
    // Hardware-accelerated SHA-256, CRC-32C, and Base64
    let digest = crypto.sha256_str("grace")
    assert digest.len() == 64
    assert hash.crc32c_str("123456789") == 0xE3069283

    let b64 = enc.base64_encode_str("zero-gc")
    assert b64 == "emVyby1nYw=="

    // SIMD SwissTable + Hybrid IPS4o/Radix Sort + 4-ary Floyd BinaryHeap
    var m = HashMap.new()
    m[1] = 40
    m[1] += 2
    assert m[1] == 42

    var xs = Vec.new()
    xs.push(30); xs.push(10); xs.push(20)
    sort.asc(mut xs)
    assert xs[0] == 10 && xs[2] == 30

    var h = BinaryHeap.new()
    h.push(5); h.push(42); h.push(12)
    assert h.pop() == 42
    0
}
```

See verified head-to-head throughput and peak RSS benchmarks in [Standard Library Overview & Benchmarks](../stdlib.html) and [Grace vs Ichor](../ichor.html), or browse every function signature in the [Searchable Stdlib API Reference](../std/index.html).
