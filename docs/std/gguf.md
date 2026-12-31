# `std.gguf`

```grace
use std.gguf
```

Grace Pure-Grace GGUF v3 Parser & Quantized (Q4_0 / Q8_0 / F32) Qwen3.5 Inference Engine (`std.gguf`).

100% pure Grace — zero C++ runtime, zero Python, zero external dependencies:
- Exact `@packed` llama.cpp binary layouts (`GgufHeader` 24B, `BlockQ4_0` 18B, `BlockQ8_0` 34B, `GgufTensorInfo` 64B)
- Full zero-copy GGUF v2/v3 parser (all 13 metadata types, aligned tensor directory) & spec-compliant `GgufWriter`
- 4-row cache-line-aligned quantized GEMV (`Q4_0 × Q8_0`, `Q8_0 × Q8_0`, `F32`) with zero-hsum `i32x16 -> f32x16`
  accumulation (AVX-512 `vpmaddwd zmm`, AVX2 `vpmaddwd ymm`, ARM64 NEON `sdot`) and 100% DBM-elided bounds checks
- Complete zero-alloc Qwen3.5 Hybrid Transformer (`Qwen35Model`, `general.architecture == "qwen35"`):
  3:1 Gated DeltaNet linear-attention layers (fused single-pass register-resident SIMD recurrence, tap-major
  `f32x16` causal depthwise Conv1D + SiLU, L2-norm, gated RMSNorm) interleaved with Gated Full Attention layers
  (per-head QK-RMSNorm, partial NeoX/IMRoPE, sigmoid output gating, compact KV cache), SwiGLU FFN, BPE tokenizer,
  and dense embeddings for `std.ann`.

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/gguf.grace)

## Types & Structs

### `GgufHeader` · [L52](https://github.com/egoist/grace/blob/master/std/gguf.grace#L52)

```grace
pub struct GgufHeader {
    pub magic: u32,
    pub version: u32,
    pub tensor_count: u64,
    pub kv_count: u64,
}
```

Exact 24-byte `@packed` GGUF binary file header (`sizeof(GgufHeader) == 24`).

### `BlockQ4_0` · [L62](https://github.com/egoist/grace/blob/master/std/gguf.grace#L62)

```grace
pub struct BlockQ4_0 {
    pub d: u16,
    pub q0: u64,
    pub q1: u64,
}
```

Exact 18-byte `@packed` Q4_0 quantization block (`sizeof(BlockQ4_0) == 18`, `alignof == 1`).
Matches llama.cpp `block_q4_0`: 2B IEEE-754 `f16` scale `d` + 16B packed 4-bit nibbles (32 weights).

### `BlockQ8_0` · [L71](https://github.com/egoist/grace/blob/master/std/gguf.grace#L71)

```grace
pub struct BlockQ8_0 {
    pub d: u16,
    pub q0: u64,
    pub q1: u64,
    pub q2: u64,
    pub q3: u64,
}
```

Exact 34-byte `@packed` Q8_0 quantization block (`sizeof(BlockQ8_0) == 34`, `alignof == 1`).
Matches llama.cpp `block_q8_0`: 2B IEEE-754 `f16` scale `d` + 32B signed `i8` weights.

### `GgufTensorInfo` · [L81](https://github.com/egoist/grace/blob/master/std/gguf.grace#L81)

```grace
pub struct GgufTensorInfo {
    pub name_off: u32,
    pub name_len: u32,
    pub n_dims: u32,
    pub qtype: u32,
    pub d0: u64,
    pub d1: u64,
    pub d2: u64,
    pub d3: u64,
    pub data_off: u64,
    pub nbytes: u64,
}
```

64-byte cache-line-aligned tensor directory entry (`sizeof(GgufTensorInfo) == 64`).

### `GgufFile` · [L1835](https://github.com/egoist/grace/blob/master/std/gguf.grace#L1835)

```grace
pub struct GgufFile {
    pub valid: i64,
    pub version: i64,
    pub alignment: i64,
    pub data_start: i64,
    pub data: Bytes,
    pub kv_i64: StrMap,
    pub kv_f64_bits: StrMap,
    pub kv_str: Dict,
    pub kv_arr_off: StrMap,
    pub kv_arr_len: StrMap,
    pub kv_arr_type: StrMap,
    pub tensors: Vec[GgufTensorInfo],
    pub tensor_map: StrMap,
}
```

Zero-copy parsed GGUF v2/v3 file holding metadata indexes and aligned tensor byte offsets.

### `GgufWriter` · [L2117](https://github.com/egoist/grace/blob/master/std/gguf.grace#L2117)

```grace
pub struct GgufWriter {
    kv_count: i64,
    kv_buf: Bytes,
    t_names: StrVec,
    t_ndims: Vec[u32],
    t_d0: Vec[u64],
    t_d1: Vec[u64],
    t_qtype: Vec[u32],
    t_offs: Vec[u64],
    t_data: Bytes,
}
```

Builds standards-compliant GGUF v3 binary files with `F32`, `Q8_0`, or `Q4_0` tensors.

### `BpeTokenizer` · [L2308](https://github.com/egoist/grace/blob/master/std/gguf.grace#L2308)

```grace
pub struct BpeTokenizer {
    pub vocab: StrVec,
    pub scores: Vec[f32],
    pub token_to_id: StrMap,
    pub bos_id: i64,
    pub eos_id: i64,
}
```

Zero-dependency SentencePiece / BPE tokenizer hydrated directly from GGUF metadata.

### `Qwen35Model` · [L2467](https://github.com/egoist/grace/blob/master/std/gguf.grace#L2467)

```grace
pub struct Qwen35Model {
    pub valid: i64,
    pub vocab_size: i64,
    pub dim: i64,
    pub q_dim: i64,
    pub hidden_dim: i64,
    pub n_layers: i64,
    pub n_attn_layers: i64,
    pub n_recr_layers: i64,
    pub n_heads: i64,
    pub n_kv_heads: i64,
    pub head_dim: i64,
    pub rope_dim: i64,
    pub kv_dim: i64,
    pub max_seq_len: i64,
    pub rms_eps: f64,
    pub rope_freq_base: f64,
    // Gated DeltaNet dimensions
    pub ssm_d_conv: i64,
    pub ssm_d_state: i64,
    pub ssm_n_group: i64,
    pub ssm_dt_rank: i64,
    pub ssm_key_dim: i64,
    pub ssm_val_dim: i64,
    pub ssm_conv_dim: i64,
    pub data: Bytes,
    // Global tensor offsets & qtypes
    tok_emb_off: i64,
    tok_emb_qt: i64,
    out_norm_off: i64,
    out_norm_qt: i64,
    out_proj_off: i64,
    out_proj_qt: i64,
    out_proj_pq: i64,
    out_proj_ps: i64,
    // Single contiguous 4-row packed weight arena (`Q4_0`: 64B/tile, `Q8_0`: 128B/tile) + pre-converted f32 scales
    p_qs: Bytes,
    p_ds: Vec[f32],
    // Flat layer table
    layers: Vec[LayerWeights],
    // Pre-extracted tap-major Conv1D kernels `[n_recr * d_conv * conv_dim]` + `ssm_dt` & `ssm_a`
    conv_w: Vec[f32],
    ssm_dt: Vec[f32],
    ssm_a: Vec[f32],
    // Precomputed partial NeoX/IMRoPE cos/sin tables `[max_seq_len * (rope_dim / 2)]`
    rope_cos: Vec[f32],
    rope_sin: Vec[f32],
    // Compact KV Cache ONLY for full-attention layers `[n_attn_layers * max_seq_len * kv_dim]`
    key_cache: Vec[f32],
    val_cache: Vec[f32],
    // Fixed-size Gated DeltaNet recurrent states (O(1) memory regardless of context length!)
    conv_state: Vec[f32],
    ssm_state: Vec[f32],
    // Zero-alloc reusable forward-pass scratch buffers
    x: Vec[f32],
    xb: Vec[f32],
    xb2: Vec[f32],
    q_full: Vec[f32],
    q: Vec[f32],
    q_gate: Vec[f32],
    k: Vec[f32],
    v: Vec[f32],
    att: Vec[f32],
    qkvz: Vec[f32],
    z_sep: Vec[f32],
    ba_buf: Vec[f32],
    alpha_sep: Vec[f32],
    ssm_out_buf: Vec[f32],
    hb: Vec[f32],
    hb2: Vec[f32],
    pub logits: Vec[f32],
    x_q8: Bytes,
    x_qs: Bytes,
    x_q4: Bytes,
    x_meta: Vec[f32],
}
```

Complete Qwen3.5 Hybrid Inference Runtime (`general.architecture == "qwen35"`):
Interleaves 3:1 Gated DeltaNet recurrent linear-attention layers (fixed-size state matrix,
tap-major SIMD Conv1D + SiLU, L2-norm, gated RMSNorm) with Gated Full-Attention layers
(per-head QK-RMSNorm, partial NeoX/IMRoPE, sigmoid output gate, compact KV cache) and SwiGLU FFN.

## Constants

### `GGUF_MAGIC` · [L21](https://github.com/egoist/grace/blob/master/std/gguf.grace#L21)

```grace
pub const GGUF_MAGIC: i64       = 0x46554747
```

GGUF magic header (`"GGUF"` in little-endian: 0x46554747).

### `GGUF_VERSION` · [L22](https://github.com/egoist/grace/blob/master/std/gguf.grace#L22)

```grace
pub const GGUF_VERSION: i64     = 3
```

### `GGML_TYPE_F32` · [L25](https://github.com/egoist/grace/blob/master/std/gguf.grace#L25)

```grace
pub const GGML_TYPE_F32: i64    = 0
```

GGML tensor quantization types (matching llama.cpp `ggml_type`).

### `GGML_TYPE_F16` · [L26](https://github.com/egoist/grace/blob/master/std/gguf.grace#L26)

```grace
pub const GGML_TYPE_F16: i64    = 1
```

### `GGML_TYPE_Q4_0` · [L27](https://github.com/egoist/grace/blob/master/std/gguf.grace#L27)

```grace
pub const GGML_TYPE_Q4_0: i64   = 2
```

### `GGML_TYPE_Q8_0` · [L28](https://github.com/egoist/grace/blob/master/std/gguf.grace#L28)

```grace
pub const GGML_TYPE_Q8_0: i64   = 8
```

### `QK4_0` · [L30](https://github.com/egoist/grace/blob/master/std/gguf.grace#L30)

```grace
pub const QK4_0: i64            = 32
```

### `Q4_0_BLOCK_BYTES` · [L31](https://github.com/egoist/grace/blob/master/std/gguf.grace#L31)

```grace
pub const Q4_0_BLOCK_BYTES: i64 = 18
```

### `QK8_0` · [L32](https://github.com/egoist/grace/blob/master/std/gguf.grace#L32)

```grace
pub const QK8_0: i64            = 32
```

### `Q8_0_BLOCK_BYTES` · [L33](https://github.com/egoist/grace/blob/master/std/gguf.grace#L33)

```grace
pub const Q8_0_BLOCK_BYTES: i64 = 34
```

### `GGUF_TYPE_UINT8` · [L36](https://github.com/egoist/grace/blob/master/std/gguf.grace#L36)

```grace
pub const GGUF_TYPE_UINT8: i64   = 0
```

GGUF metadata value type tags (`gguf_metadata_value_type`).

### `GGUF_TYPE_INT8` · [L37](https://github.com/egoist/grace/blob/master/std/gguf.grace#L37)

```grace
pub const GGUF_TYPE_INT8: i64    = 1
```

### `GGUF_TYPE_UINT16` · [L38](https://github.com/egoist/grace/blob/master/std/gguf.grace#L38)

```grace
pub const GGUF_TYPE_UINT16: i64  = 2
```

### `GGUF_TYPE_INT16` · [L39](https://github.com/egoist/grace/blob/master/std/gguf.grace#L39)

```grace
pub const GGUF_TYPE_INT16: i64   = 3
```

### `GGUF_TYPE_UINT32` · [L40](https://github.com/egoist/grace/blob/master/std/gguf.grace#L40)

```grace
pub const GGUF_TYPE_UINT32: i64  = 4
```

### `GGUF_TYPE_INT32` · [L41](https://github.com/egoist/grace/blob/master/std/gguf.grace#L41)

```grace
pub const GGUF_TYPE_INT32: i64   = 5
```

### `GGUF_TYPE_FLOAT32` · [L42](https://github.com/egoist/grace/blob/master/std/gguf.grace#L42)

```grace
pub const GGUF_TYPE_FLOAT32: i64 = 6
```

### `GGUF_TYPE_BOOL` · [L43](https://github.com/egoist/grace/blob/master/std/gguf.grace#L43)

```grace
pub const GGUF_TYPE_BOOL: i64    = 7
```

### `GGUF_TYPE_STRING` · [L44](https://github.com/egoist/grace/blob/master/std/gguf.grace#L44)

```grace
pub const GGUF_TYPE_STRING: i64  = 8
```

### `GGUF_TYPE_ARRAY` · [L45](https://github.com/egoist/grace/blob/master/std/gguf.grace#L45)

```grace
pub const GGUF_TYPE_ARRAY: i64   = 9
```

### `GGUF_TYPE_UINT64` · [L46](https://github.com/egoist/grace/blob/master/std/gguf.grace#L46)

```grace
pub const GGUF_TYPE_UINT64: i64  = 10
```

### `GGUF_TYPE_INT64` · [L47](https://github.com/egoist/grace/blob/master/std/gguf.grace#L47)

```grace
pub const GGUF_TYPE_INT64: i64   = 11
```

### `GGUF_TYPE_FLOAT64` · [L48](https://github.com/egoist/grace/blob/master/std/gguf.grace#L48)

```grace
pub const GGUF_TYPE_FLOAT64: i64 = 12
```

## Functions

### `row_bytes` · [L96](https://github.com/egoist/grace/blob/master/std/gguf.grace#L96)

```grace
pub fn row_bytes(qtype: i64, n: i64) -> i64
```

Returns the exact byte size of one row of `n` elements quantized with `qtype`.

### `quantize_row_q8_0` · [L117](https://github.com/egoist/grace/blob/master/std/gguf.grace#L117)

```grace
pub fn quantize_row_q8_0(src: Vec[f32], src_off: i64, n: i64, mut dst: Bytes, dst_off: i64)
```

Quantizes `n` floats (multiple of 32) from `src[src_off..]` into `Q8_0` blocks in `dst[dst_off..]`.
100% SIMD `f32x8` absmax + bit-exact round-half-away-from-zero + `u8x32.pack_i32x8` (zero scalar `libm` calls).

### `dequantize_row_q8_0` · [L264](https://github.com/egoist/grace/blob/master/std/gguf.grace#L264)

```grace
pub fn dequantize_row_q8_0(src: Bytes, src_off: i64, n: i64, mut dst: Vec[f32], dst_off: i64)
```

Dequantizes `n` floats (multiple of 32) from `Q8_0` blocks using `i32x8.load_i8` + `to_f32x8`.

### `quantize_row_q4_0` · [L289](https://github.com/egoist/grace/blob/master/std/gguf.grace#L289)

```grace
pub fn quantize_row_q4_0(src: Vec[f32], src_off: i64, n: i64, mut dst: Bytes, dst_off: i64)
```

Quantizes `n` floats (multiple of 32) into llama.cpp-exact `Q4_0` 18-byte blocks.
Low nibbles store elements `0..15`, high nibbles store elements `16..31`, biased by `+8`.

### `dequantize_row_q4_0` · [L334](https://github.com/egoist/grace/blob/master/std/gguf.grace#L334)

```grace
pub fn dequantize_row_q4_0(src: Bytes, src_off: i64, n: i64, mut dst: Vec[f32], dst_off: i64)
```

Dequantizes `n` floats (multiple of 32) from `Q4_0` 18-byte blocks into `dst[dst_off..]`.

### `vec_dot_q4_0_q8_0` · [L365](https://github.com/egoist/grace/blob/master/std/gguf.grace#L365)

```grace
pub fn vec_dot_q4_0_q8_0(w: Bytes, w_off: i64, x: Bytes, x_off: i64, n: i64) -> f64
```

4x-block-unrolled SIMD `Q4_0 × Q8_0` dot product (`u8x16` nibble unpack + `u8x32.dot_i8` -> AVX2 `vpmaddwd` / NEON `sdot`).
100% DBM-elided inner loop — processes 128 weights per iteration with hardware `vcvtph2ps` + `vfmadd213pd`!

### `vec_dot_q8_0_q8_0` · [L424](https://github.com/egoist/grace/blob/master/std/gguf.grace#L424)

```grace
pub fn vec_dot_q8_0_q8_0(w: Bytes, w_off: i64, x: Bytes, x_off: i64, n: i64) -> f64
```

4x-block-unrolled SIMD `Q8_0 × Q8_0` dot product (`u8x32.dot_i8` -> AVX2 `vpmaddwd` / NEON `sdot`, 128 MACs/iter).

### `vec_dot_q8_0_f32` · [L474](https://github.com/egoist/grace/blob/master/std/gguf.grace#L474)

```grace
pub fn vec_dot_q8_0_f32(w: Bytes, w_off: i64, x: Vec[f32], x_off: i64, n: i64) -> f64
```

SIMD `Q8_0 × F32` dot product (`i32x8.load_i8` -> `to_f32x8` -> `f32x8.fma`).

### `vec_dot_q4_0_f32` · [L502](https://github.com/egoist/grace/blob/master/std/gguf.grace#L502)

```grace
pub fn vec_dot_q4_0_f32(w: Bytes, w_off: i64, x: Vec[f32], x_off: i64, n: i64) -> f64
```

Direct `Q4_0 × F32` dot product (useful when `x` is not pre-quantized to Q8_0).

### `vec_dot_f32_bytes` · [L532](https://github.com/egoist/grace/blob/master/std/gguf.grace#L532)

```grace
pub fn vec_dot_f32_bytes(w: Bytes, w_off: i64, x: Vec[f32], x_off: i64, n: i64) -> f64
```

Zero-copy `F32(Bytes) × F32(Vec)` 4x-unrolled `f32x8` FMA dot product.

### `vec_dot_f16_f32` · [L568](https://github.com/egoist/grace/blob/master/std/gguf.grace#L568)

```grace
pub fn vec_dot_f16_f32(w: Bytes, w_off: i64, x: Vec[f32], x_off: i64, n: i64) -> f64
```

Zero-copy `F16(Bytes) × F32(Vec)` dot product.

### `matvec_q4_0` · [L586](https://github.com/egoist/grace/blob/master/std/gguf.grace#L586)

```grace
pub fn matvec_q4_0(mut out: Vec[f32], w: Bytes, w_base: i64, x_q8: Bytes, rows: i64, cols: i64)
```

4-row register-blocked, zero-hsum, zero-spill `Q4_0 × Q8_0` GEMV over raw GGUF `Bytes` (100% DBM-elided).

### `matvec_q8_0` · [L682](https://github.com/egoist/grace/blob/master/std/gguf.grace#L682)

```grace
pub fn matvec_q8_0(mut out: Vec[f32], w: Bytes, w_base: i64, x_q8: Bytes, rows: i64, cols: i64)
```

4-row register-blocked, zero-hsum, zero-spill `Q8_0 × Q8_0` GEMV over raw GGUF `Bytes` (100% DBM-elided).

### `matvec_f32` · [L1004](https://github.com/egoist/grace/blob/master/std/gguf.grace#L1004)

```grace
pub fn matvec_f32(mut out: Vec[f32], w: Bytes, w_base: i64, x: Vec[f32], rows: i64, cols: i64)
```

2-row register-blocked `F32 × F32` SIMD matrix-vector multiply directly over zero-copy GGUF bytes.

### `matvec_dispatch` · [L1086](https://github.com/egoist/grace/blob/master/std/gguf.grace#L1086)

```grace
pub fn matvec_dispatch(mut out: Vec[f32], w: Bytes, w_base: i64, qtype: i64, x: Vec[f32], x_q8: Bytes, rows: i64, cols: i64)
```

Dispatched quantized matrix-vector multiply supporting `Q4_0`, `Q8_0`, `F32`, and `F16`.

### `rmsnorm` · [L1115](https://github.com/egoist/grace/blob/master/std/gguf.grace#L1115)

```grace
pub fn rmsnorm(mut out: Vec[f32], x: Vec[f32], w: Bytes, w_off: i64, w_qtype: i64, n: i64, eps: f64)
```

`f32x16` SIMD RMSNorm: `out[i] = (x[i] / sqrt(mean(x^2) + eps)) * weight[i]`.

### `softmax_inplace` · [L1164](https://github.com/egoist/grace/blob/master/std/gguf.grace#L1164)

```grace
pub fn softmax_inplace(mut x: Vec[f32], off: i64, n: i64)
```

Numerically stable in-place softmax over `x[off .. off + n]`.

### `rmsnorm_heads` · [L1198](https://github.com/egoist/grace/blob/master/std/gguf.grace#L1198)

```grace
pub fn rmsnorm_heads(mut v: Vec[f32], n_heads: i64, head_dim: i64, w: Bytes, w_off: i64, w_qtype: i64, eps: f64)
```

Per-head `f32x16` SIMD RMSNorm for Qwen3 QK-Norm (`attn_q_norm` / `attn_k_norm`), in-place over `n_heads * head_dim`.

### `rope_apply_partial` · [L1252](https://github.com/egoist/grace/blob/master/std/gguf.grace#L1252)

```grace
pub fn rope_apply_partial(mut v: Vec[f32], n_heads: i64, head_dim: i64, rope_dim: i64, pos: i64, rope_cos: Vec[f32], rope_sin: Vec[f32])
```

Applies SIMD `f32x16` partial NeoX/IMRoPE split-half Rotary Positional Embedding (Qwen3.5 `LLAMA_ROPE_TYPE_IMROPE`).
Rotates only the first `rope_dim` elements (`0..rope_dim`) of each `head_dim`-wide head, leaving `rope_dim..head_dim` untouched.

### `rope_apply` · [L1295](https://github.com/egoist/grace/blob/master/std/gguf.grace#L1295)

```grace
pub fn rope_apply(mut v: Vec[f32], n_heads: i64, head_dim: i64, pos: i64, rope_cos: Vec[f32], rope_sin: Vec[f32])
```

Applies full-head SIMD `f32x16` NeoX split-half RoPE (`rope_dim == head_dim`).

### `swiglu_inplace` · [L1329](https://github.com/egoist/grace/blob/master/std/gguf.grace#L1329)

```grace
pub fn swiglu_inplace(mut hb: Vec[f32], hb2: Vec[f32], n: i64)
```

SIMD `f32x16` SwiGLU activation `hb[i] = silu(hb[i]) * hb2[i]` with Cody-Waite minimax `exp(-x)` (0 libm calls).

### `load_tensor_row` · [L1769](https://github.com/egoist/grace/blob/master/std/gguf.grace#L1769)

```grace
pub fn load_tensor_row(data: Bytes, base: i64, qtype: i64, row: i64, cols: i64, mut dst: Vec[f32], dst_off: i64)
```

Extracts a dequantized row (`token_id`) from an embedding table of type `F32`, `F16`, `Q4_0`, or `Q8_0`.

### `build_synthetic_gguf` · [L3584](https://github.com/egoist/grace/blob/master/std/gguf.grace#L3584)

```grace
pub fn build_synthetic_gguf(
    vocab_size: i64, dim: i64, hidden_dim: i64, n_layers: i64,
    n_heads: i64, n_kv_heads: i64, max_seq: i64, qtype: i64, seed: i64
) -> Bytes
```

Synthesizes a valid, self-contained GGUF v3 **Qwen3.5** hybrid model binary in `qtype` (`GGML_TYPE_F32`, `Q8_0`, or `Q4_0`).
Emits genuine 3:1 Gated DeltaNet linear-attention layers + Gated Full-Attention layers (QK-RMSNorm, partial IMRoPE,
sigmoid output gating) matching `llama.cpp`'s `qwen35` specification bit-for-bit.

## Methods

### `GgufFile.parse` · [L1853](https://github.com/egoist/grace/blob/master/std/gguf.grace#L1853)

```grace
pub fn parse(data: Bytes) -> GgufFile of(data)
```

Parses a GGUF v2/v3 binary buffer without copying tensor weights.

### `GgufFile.is_valid` · [L2007](https://github.com/egoist/grace/blob/master/std/gguf.grace#L2007)

```grace
pub fn is_valid(self) -> bool
```

### `GgufFile.tensor_count` · [L2008](https://github.com/egoist/grace/blob/master/std/gguf.grace#L2008)

```grace
pub fn tensor_count(self) -> i64
```

### `GgufFile.get_i64` · [L2010](https://github.com/egoist/grace/blob/master/std/gguf.grace#L2010)

```grace
pub fn get_i64(self, key: str, default_val: i64) -> i64
```

### `GgufFile.get_f64` · [L2014](https://github.com/egoist/grace/blob/master/std/gguf.grace#L2014)

```grace
pub fn get_f64(self, key: str, default_val: f64) -> f64
```

### `GgufFile.get_str` · [L2019](https://github.com/egoist/grace/blob/master/std/gguf.grace#L2019)

```grace
pub fn get_str(self, key: str, default_val: str) -> str
```

### `GgufFile.get_str_array` · [L2024](https://github.com/egoist/grace/blob/master/std/gguf.grace#L2024)

```grace
pub fn get_str_array(self, key: str) -> StrVec
```

Reads a GGUF string array metadata key (e.g., `tokenizer.ggml.tokens`).

### `GgufFile.get_f32_array` · [L2044](https://github.com/egoist/grace/blob/master/std/gguf.grace#L2044)

```grace
pub fn get_f32_array(self, key: str) -> Vec[f32]
```

Reads a GGUF f32 array metadata key (e.g., `tokenizer.ggml.scores`).

### `GgufFile.get_i64_array` · [L2062](https://github.com/egoist/grace/blob/master/std/gguf.grace#L2062)

```grace
pub fn get_i64_array(self, key: str) -> Vec[i64]
```

Reads a GGUF integer/bool array metadata key (`BOOL`, `INT32`, or `UINT32`).

### `GgufFile.find_tensor` · [L2081](https://github.com/egoist/grace/blob/master/std/gguf.grace#L2081)

```grace
pub fn find_tensor(self, name: str) -> i64
```

Looks up tensor index by exact name, returning `-1` if absent.

### `GgufFile.tensor_offset` · [L2087](https://github.com/egoist/grace/blob/master/std/gguf.grace#L2087)

```grace
pub fn tensor_offset(self, tid: i64) -> i64
```

Returns absolute byte offset in `self.data` of tensor `tid`.

### `GgufFile.tensor_qtype` · [L2093](https://github.com/egoist/grace/blob/master/std/gguf.grace#L2093)

```grace
pub fn tensor_qtype(self, tid: i64) -> i64
```

Returns `qtype` (`GGML_TYPE_*`) of tensor `tid`.

### `GgufWriter.new` · [L2130](https://github.com/egoist/grace/blob/master/std/gguf.grace#L2130)

```grace
pub fn new() -> GgufWriter
```

### `GgufWriter.kv_str` · [L2144](https://github.com/egoist/grace/blob/master/std/gguf.grace#L2144)

```grace
pub fn kv_str(mut self, key: str, val: str)
```

### `GgufWriter.kv_u32` · [L2152](https://github.com/egoist/grace/blob/master/std/gguf.grace#L2152)

```grace
pub fn kv_u32(mut self, key: str, val: i64)
```

### `GgufWriter.kv_f32` · [L2160](https://github.com/egoist/grace/blob/master/std/gguf.grace#L2160)

```grace
pub fn kv_f32(mut self, key: str, val: f64)
```

### `GgufWriter.kv_str_array` · [L2168](https://github.com/egoist/grace/blob/master/std/gguf.grace#L2168)

```grace
pub fn kv_str_array(mut self, key: str, vals: StrVec)
```

### `GgufWriter.kv_f32_array` · [L2183](https://github.com/egoist/grace/blob/master/std/gguf.grace#L2183)

```grace
pub fn kv_f32_array(mut self, key: str, vals: Vec[f32])
```

### `GgufWriter.kv_i32_array` · [L2198](https://github.com/egoist/grace/blob/master/std/gguf.grace#L2198)

```grace
pub fn kv_i32_array(mut self, key: str, vals: Vec[i64])
```

### `GgufWriter.add_tensor` · [L2226](https://github.com/egoist/grace/blob/master/std/gguf.grace#L2226)

```grace
pub fn add_tensor(mut self, name: str, d0: i64, d1: i64, qtype: i64, vals: Vec[f32])
```

Adds a 1D (`d1 == 0`) or 2D (`[d1 rows, d0 cols]`) tensor quantized to `qtype` (`F32`, `Q8_0`, `Q4_0`).

### `GgufWriter.to_bytes` · [L2264](https://github.com/egoist/grace/blob/master/std/gguf.grace#L2264)

```grace
pub fn to_bytes(self) -> Bytes
```

Finalizes and returns the complete, 32-byte-aligned GGUF v3 binary `Bytes`.

### `BpeTokenizer.from_gguf` · [L2317](https://github.com/egoist/grace/blob/master/std/gguf.grace#L2317)

```grace
pub fn from_gguf(gguf: GgufFile) -> BpeTokenizer
```

### `BpeTokenizer.vocab_size` · [L2341](https://github.com/egoist/grace/blob/master/std/gguf.grace#L2341)

```grace
pub fn vocab_size(self) -> i64
```

### `BpeTokenizer.decode_token` · [L2344](https://github.com/egoist/grace/blob/master/std/gguf.grace#L2344)

```grace
pub fn decode_token(self, id: i64) -> str
```

Decodes a single token ID to display text (translating SentencePiece `▁` to ASCII space).

### `BpeTokenizer.decode` · [L2352](https://github.com/egoist/grace/blob/master/std/gguf.grace#L2352)

```grace
pub fn decode(self, tokens: Vec[i64]) -> str
```

Decodes a sequence of token IDs into a UTF-8 string.

### `BpeTokenizer.encode` · [L2363](https://github.com/egoist/grace/blob/master/std/gguf.grace#L2363)

```grace
pub fn encode(self, text: str, add_bos: bool) -> Vec[i64]
```

Encodes `text` into token IDs using SentencePiece greedy BPE score merges.

### `Qwen35Model.from_gguf` · [L2601](https://github.com/egoist/grace/blob/master/std/gguf.grace#L2601)

```grace
pub fn from_gguf(gguf: GgufFile) -> Qwen35Model of(gguf)
```

Hydrates a ready-to-run `Qwen35Model` from a parsed `GgufFile` (`general.architecture == "qwen35"`).
Supports both merged (`attn_qkv_gate`/`ssm_beta_alpha`) and separate GGUF weight conventions,
repacks quantized matrices into 4-row cache-line tiles, and transposes Conv1D kernels tap-major for SIMD.

### `Qwen35Model.is_valid` · [L3070](https://github.com/egoist/grace/blob/master/std/gguf.grace#L3070)

```grace
pub fn is_valid(self) -> bool
```

### `Qwen35Model.reset_kv` · [L3073](https://github.com/egoist/grace/blob/master/std/gguf.grace#L3073)

```grace
pub fn reset_kv(mut self)
```

Clears both the full-attention KV cache and the Gated DeltaNet recurrent states.

### `Qwen35Model.forward` · [L3391](https://github.com/egoist/grace/blob/master/std/gguf.grace#L3391)

```grace
pub fn forward(mut self, token: i64, pos: i64) -> ref Vec[f32] of(self)
```

Runs one autoregressive forward step for `token` at `pos`, updating `self.logits` (zero alloc).

### `Qwen35Model.embed_tokens` · [L3413](https://github.com/egoist/grace/blob/master/std/gguf.grace#L3413)

```grace
pub fn embed_tokens(mut self, tokens: Vec[i64]) -> Vec[f32]
```

Extracts a mean-pooled, L2-normalized dense semantic embedding vector for `tokens` (ready for `std.ann`!).

### `Qwen35Model.sample_greedy` · [L3450](https://github.com/egoist/grace/blob/master/std/gguf.grace#L3450)

```grace
pub fn sample_greedy(self) -> i64
```

Greedy argmax over `self.logits`.

### `Qwen35Model.sample_top_p` · [L3468](https://github.com/egoist/grace/blob/master/std/gguf.grace#L3468)

```grace
pub fn sample_top_p(self, temp: f64, top_p: f64, seed: i64) -> i64
```

Temperature + top-p nucleus sampling using deterministic SplitMix64 state `rng_state`.

