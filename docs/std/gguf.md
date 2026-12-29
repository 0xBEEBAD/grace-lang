# `gguf`

```grace
use gguf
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

## Types & Structs

### `GgufHeader`

```grace
pub struct GgufHeader {
    pub magic: u32,
    pub version: u32,
    pub tensor_count: u64,
    pub kv_count: u64,
}
```

Exact 24-byte `@packed` GGUF binary file header (`sizeof(GgufHeader) == 24`).

### `BlockQ4_0`

```grace
pub struct BlockQ4_0 {
    pub d: u16,
    pub q0: u64,
    pub q1: u64,
}
```

Exact 18-byte `@packed` Q4_0 quantization block (`sizeof(BlockQ4_0) == 18`, `alignof == 1`).
Matches llama.cpp `block_q4_0`: 2B IEEE-754 `f16` scale `d` + 16B packed 4-bit nibbles (32 weights).

### `BlockQ8_0`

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

### `GgufTensorInfo`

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

### `GgufFile`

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

### `GgufWriter`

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

### `BpeTokenizer`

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

### `Qwen35Model`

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
    logits: Vec[f32],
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

### `GGUF_MAGIC`

```grace
pub const GGUF_MAGIC: i64       = 0x46554747
```

GGUF magic header (`"GGUF"` in little-endian: 0x46554747).

### `GGUF_VERSION`

```grace
pub const GGUF_VERSION: i64     = 3
```

### `GGML_TYPE_F32`

```grace
pub const GGML_TYPE_F32: i64    = 0
```

GGML tensor quantization types (matching llama.cpp `ggml_type`).

### `GGML_TYPE_F16`

```grace
pub const GGML_TYPE_F16: i64    = 1
```

### `GGML_TYPE_Q4_0`

```grace
pub const GGML_TYPE_Q4_0: i64   = 2
```

### `GGML_TYPE_Q8_0`

```grace
pub const GGML_TYPE_Q8_0: i64   = 8
```

### `QK4_0`

```grace
pub const QK4_0: i64            = 32
```

### `Q4_0_BLOCK_BYTES`

```grace
pub const Q4_0_BLOCK_BYTES: i64 = 18
```

### `QK8_0`

```grace
pub const QK8_0: i64            = 32
```

### `Q8_0_BLOCK_BYTES`

```grace
pub const Q8_0_BLOCK_BYTES: i64 = 34
```

### `GGUF_TYPE_UINT8`

```grace
pub const GGUF_TYPE_UINT8: i64   = 0
```

GGUF metadata value type tags (`gguf_metadata_value_type`).

### `GGUF_TYPE_INT8`

```grace
pub const GGUF_TYPE_INT8: i64    = 1
```

### `GGUF_TYPE_UINT16`

```grace
pub const GGUF_TYPE_UINT16: i64  = 2
```

### `GGUF_TYPE_INT16`

```grace
pub const GGUF_TYPE_INT16: i64   = 3
```

### `GGUF_TYPE_UINT32`

```grace
pub const GGUF_TYPE_UINT32: i64  = 4
```

### `GGUF_TYPE_INT32`

```grace
pub const GGUF_TYPE_INT32: i64   = 5
```

### `GGUF_TYPE_FLOAT32`

```grace
pub const GGUF_TYPE_FLOAT32: i64 = 6
```

### `GGUF_TYPE_BOOL`

```grace
pub const GGUF_TYPE_BOOL: i64    = 7
```

### `GGUF_TYPE_STRING`

```grace
pub const GGUF_TYPE_STRING: i64  = 8
```

### `GGUF_TYPE_ARRAY`

```grace
pub const GGUF_TYPE_ARRAY: i64   = 9
```

### `GGUF_TYPE_UINT64`

```grace
pub const GGUF_TYPE_UINT64: i64  = 10
```

### `GGUF_TYPE_INT64`

```grace
pub const GGUF_TYPE_INT64: i64   = 11
```

### `GGUF_TYPE_FLOAT64`

```grace
pub const GGUF_TYPE_FLOAT64: i64 = 12
```

## Functions

### `row_bytes`

```grace
pub fn row_bytes(qtype: i64, n: i64) -> i64
```

Returns the exact byte size of one row of `n` elements quantized with `qtype`.

### `quantize_row_q8_0`

```grace
pub fn quantize_row_q8_0(src: Vec[f32], src_off: i64, n: i64, mut dst: Bytes, dst_off: i64)
```

Quantizes `n` floats (multiple of 32) from `src[src_off..]` into `Q8_0` blocks in `dst[dst_off..]`.
100% SIMD `f32x8` absmax + bit-exact round-half-away-from-zero + `u8x32.pack_i32x8` (zero scalar `libm` calls).

### `dequantize_row_q8_0`

```grace
pub fn dequantize_row_q8_0(src: Bytes, src_off: i64, n: i64, mut dst: Vec[f32], dst_off: i64)
```

Dequantizes `n` floats (multiple of 32) from `Q8_0` blocks using `i32x8.load_i8` + `to_f32x8`.

### `quantize_row_q4_0`

```grace
pub fn quantize_row_q4_0(src: Vec[f32], src_off: i64, n: i64, mut dst: Bytes, dst_off: i64)
```

Quantizes `n` floats (multiple of 32) into llama.cpp-exact `Q4_0` 18-byte blocks.
Low nibbles store elements `0..15`, high nibbles store elements `16..31`, biased by `+8`.

### `dequantize_row_q4_0`

```grace
pub fn dequantize_row_q4_0(src: Bytes, src_off: i64, n: i64, mut dst: Vec[f32], dst_off: i64)
```

Dequantizes `n` floats (multiple of 32) from `Q4_0` 18-byte blocks into `dst[dst_off..]`.

### `vec_dot_q4_0_q8_0`

```grace
pub fn vec_dot_q4_0_q8_0(w: Bytes, w_off: i64, x: Bytes, x_off: i64, n: i64) -> f64
```

4x-block-unrolled SIMD `Q4_0 × Q8_0` dot product (`u8x16` nibble unpack + `u8x32.dot_i8` -> AVX2 `vpmaddwd` / NEON `sdot`).
100% DBM-elided inner loop — processes 128 weights per iteration with hardware `vcvtph2ps` + `vfmadd213pd`!

### `vec_dot_q8_0_q8_0`

```grace
pub fn vec_dot_q8_0_q8_0(w: Bytes, w_off: i64, x: Bytes, x_off: i64, n: i64) -> f64
```

4x-block-unrolled SIMD `Q8_0 × Q8_0` dot product (`u8x32.dot_i8` -> AVX2 `vpmaddwd` / NEON `sdot`, 128 MACs/iter).

### `vec_dot_q8_0_f32`

```grace
pub fn vec_dot_q8_0_f32(w: Bytes, w_off: i64, x: Vec[f32], x_off: i64, n: i64) -> f64
```

SIMD `Q8_0 × F32` dot product (`i32x8.load_i8` -> `to_f32x8` -> `f32x8.fma`).

### `vec_dot_q4_0_f32`

```grace
pub fn vec_dot_q4_0_f32(w: Bytes, w_off: i64, x: Vec[f32], x_off: i64, n: i64) -> f64
```

Direct `Q4_0 × F32` dot product (useful when `x` is not pre-quantized to Q8_0).

### `vec_dot_f32_bytes`

```grace
pub fn vec_dot_f32_bytes(w: Bytes, w_off: i64, x: Vec[f32], x_off: i64, n: i64) -> f64
```

Zero-copy `F32(Bytes) × F32(Vec)` 4x-unrolled `f32x8` FMA dot product.

### `vec_dot_f16_f32`

```grace
pub fn vec_dot_f16_f32(w: Bytes, w_off: i64, x: Vec[f32], x_off: i64, n: i64) -> f64
```

Zero-copy `F16(Bytes) × F32(Vec)` dot product.

### `matvec_q4_0`

```grace
pub fn matvec_q4_0(mut out: Vec[f32], w: Bytes, w_base: i64, x_q8: Bytes, rows: i64, cols: i64)
```

4-row register-blocked, zero-hsum, zero-spill `Q4_0 × Q8_0` GEMV over raw GGUF `Bytes` (100% DBM-elided).

### `matvec_q8_0`

```grace
pub fn matvec_q8_0(mut out: Vec[f32], w: Bytes, w_base: i64, x_q8: Bytes, rows: i64, cols: i64)
```

4-row register-blocked, zero-hsum, zero-spill `Q8_0 × Q8_0` GEMV over raw GGUF `Bytes` (100% DBM-elided).

### `matvec_f32`

```grace
pub fn matvec_f32(mut out: Vec[f32], w: Bytes, w_base: i64, x: Vec[f32], rows: i64, cols: i64)
```

2-row register-blocked `F32 × F32` SIMD matrix-vector multiply directly over zero-copy GGUF bytes.

### `matvec_dispatch`

```grace
pub fn matvec_dispatch(mut out: Vec[f32], w: Bytes, w_base: i64, qtype: i64, x: Vec[f32], x_q8: Bytes, rows: i64, cols: i64)
```

Dispatched quantized matrix-vector multiply supporting `Q4_0`, `Q8_0`, `F32`, and `F16`.

### `rmsnorm`

```grace
pub fn rmsnorm(mut out: Vec[f32], x: Vec[f32], w: Bytes, w_off: i64, w_qtype: i64, n: i64, eps: f64)
```

`f32x16` SIMD RMSNorm: `out[i] = (x[i] / sqrt(mean(x^2) + eps)) * weight[i]`.

### `softmax_inplace`

```grace
pub fn softmax_inplace(mut x: Vec[f32], off: i64, n: i64)
```

Numerically stable in-place softmax over `x[off .. off + n]`.

### `rmsnorm_heads`

```grace
pub fn rmsnorm_heads(mut v: Vec[f32], n_heads: i64, head_dim: i64, w: Bytes, w_off: i64, w_qtype: i64, eps: f64)
```

Per-head `f32x16` SIMD RMSNorm for Qwen3 QK-Norm (`attn_q_norm` / `attn_k_norm`), in-place over `n_heads * head_dim`.

### `rope_apply_partial`

```grace
pub fn rope_apply_partial(mut v: Vec[f32], n_heads: i64, head_dim: i64, rope_dim: i64, pos: i64, rope_cos: Vec[f32], rope_sin: Vec[f32])
```

Applies SIMD `f32x16` partial NeoX/IMRoPE split-half Rotary Positional Embedding (Qwen3.5 `LLAMA_ROPE_TYPE_IMROPE`).
Rotates only the first `rope_dim` elements (`0..rope_dim`) of each `head_dim`-wide head, leaving `rope_dim..head_dim` untouched.

### `rope_apply`

```grace
pub fn rope_apply(mut v: Vec[f32], n_heads: i64, head_dim: i64, pos: i64, rope_cos: Vec[f32], rope_sin: Vec[f32])
```

Applies full-head SIMD `f32x16` NeoX split-half RoPE (`rope_dim == head_dim`).

### `swiglu_inplace`

```grace
pub fn swiglu_inplace(mut hb: Vec[f32], hb2: Vec[f32], n: i64)
```

SIMD `f32x16` SwiGLU activation `hb[i] = silu(hb[i]) * hb2[i]` with Cody-Waite minimax `exp(-x)` (0 libm calls).

### `load_tensor_row`

```grace
pub fn load_tensor_row(data: Bytes, base: i64, qtype: i64, row: i64, cols: i64, mut dst: Vec[f32], dst_off: i64)
```

Extracts a dequantized row (`token_id`) from an embedding table of type `F32`, `F16`, `Q4_0`, or `Q8_0`.

### `build_synthetic_gguf`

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

### `GgufFile.parse`

```grace
pub fn parse(data: Bytes) -> GgufFile
```

Parses a GGUF v2/v3 binary buffer without copying tensor weights.

### `GgufFile.is_valid`

```grace
pub fn is_valid(self) -> bool
```

### `GgufFile.tensor_count`

```grace
pub fn tensor_count(self) -> i64
```

### `GgufFile.get_i64`

```grace
pub fn get_i64(self, key: str, default_val: i64) -> i64
```

### `GgufFile.get_f64`

```grace
pub fn get_f64(self, key: str, default_val: f64) -> f64
```

### `GgufFile.get_str`

```grace
pub fn get_str(self, key: str, default_val: str) -> str
```

### `GgufFile.get_str_array`

```grace
pub fn get_str_array(self, key: str) -> StrVec
```

Reads a GGUF string array metadata key (e.g., `tokenizer.ggml.tokens`).

### `GgufFile.get_f32_array`

```grace
pub fn get_f32_array(self, key: str) -> Vec[f32]
```

Reads a GGUF f32 array metadata key (e.g., `tokenizer.ggml.scores`).

### `GgufFile.get_i64_array`

```grace
pub fn get_i64_array(self, key: str) -> Vec[i64]
```

Reads a GGUF integer/bool array metadata key (`BOOL`, `INT32`, or `UINT32`).

### `GgufFile.find_tensor`

```grace
pub fn find_tensor(self, name: str) -> i64
```

Looks up tensor index by exact name, returning `-1` if absent.

### `GgufFile.tensor_offset`

```grace
pub fn tensor_offset(self, tid: i64) -> i64
```

Returns absolute byte offset in `self.data` of tensor `tid`.

### `GgufFile.tensor_qtype`

```grace
pub fn tensor_qtype(self, tid: i64) -> i64
```

Returns `qtype` (`GGML_TYPE_*`) of tensor `tid`.

### `GgufWriter.new`

```grace
pub fn new() -> GgufWriter
```

### `GgufWriter.kv_str`

```grace
pub fn kv_str(mut self, key: str, val: str)
```

### `GgufWriter.kv_u32`

```grace
pub fn kv_u32(mut self, key: str, val: i64)
```

### `GgufWriter.kv_f32`

```grace
pub fn kv_f32(mut self, key: str, val: f64)
```

### `GgufWriter.kv_str_array`

```grace
pub fn kv_str_array(mut self, key: str, vals: StrVec)
```

### `GgufWriter.kv_f32_array`

```grace
pub fn kv_f32_array(mut self, key: str, vals: Vec[f32])
```

### `GgufWriter.kv_i32_array`

```grace
pub fn kv_i32_array(mut self, key: str, vals: Vec[i64])
```

### `GgufWriter.add_tensor`

```grace
pub fn add_tensor(mut self, name: str, d0: i64, d1: i64, qtype: i64, vals: Vec[f32])
```

Adds a 1D (`d1 == 0`) or 2D (`[d1 rows, d0 cols]`) tensor quantized to `qtype` (`F32`, `Q8_0`, `Q4_0`).

### `GgufWriter.to_bytes`

```grace
pub fn to_bytes(self) -> Bytes
```

Finalizes and returns the complete, 32-byte-aligned GGUF v3 binary `Bytes`.

### `BpeTokenizer.from_gguf`

```grace
pub fn from_gguf(gguf: GgufFile) -> BpeTokenizer
```

### `BpeTokenizer.vocab_size`

```grace
pub fn vocab_size(self) -> i64
```

### `BpeTokenizer.decode_token`

```grace
pub fn decode_token(self, id: i64) -> str
```

Decodes a single token ID to display text (translating SentencePiece `▁` to ASCII space).

### `BpeTokenizer.decode`

```grace
pub fn decode(self, tokens: Vec[i64]) -> str
```

Decodes a sequence of token IDs into a UTF-8 string.

### `BpeTokenizer.encode`

```grace
pub fn encode(self, text: str, add_bos: bool) -> Vec[i64]
```

Encodes `text` into token IDs using SentencePiece greedy BPE score merges.

### `Qwen35Model.from_gguf`

```grace
pub fn from_gguf(gguf: GgufFile) -> Qwen35Model
```

Hydrates a ready-to-run `Qwen35Model` from a parsed `GgufFile` (`general.architecture == "qwen35"`).
Supports both merged (`attn_qkv_gate`/`ssm_beta_alpha`) and separate GGUF weight conventions,
repacks quantized matrices into 4-row cache-line tiles, and transposes Conv1D kernels tap-major for SIMD.

### `Qwen35Model.is_valid`

```grace
pub fn is_valid(self) -> bool
```

### `Qwen35Model.reset_kv`

```grace
pub fn reset_kv(mut self)
```

Clears both the full-attention KV cache and the Gated DeltaNet recurrent states.

### `Qwen35Model.forward`

```grace
pub fn forward(mut self, token: i64, pos: i64) -> Vec[f32]
```

Runs one autoregressive forward step for `token` at `pos`, updating `self.logits` (zero alloc).

### `Qwen35Model.embed_tokens`

```grace
pub fn embed_tokens(mut self, tokens: Vec[i64]) -> Vec[f32]
```

Extracts a mean-pooled, L2-normalized dense semantic embedding vector for `tokens` (ready for `std.ann`!).

### `Qwen35Model.sample_greedy`

```grace
pub fn sample_greedy(self) -> i64
```

Greedy argmax over `self.logits`.

### `Qwen35Model.sample_top_p`

```grace
pub fn sample_top_p(self, temp: f64, top_p: f64, seed: i64) -> i64
```

Temperature + top-p nucleus sampling using deterministic SplitMix64 state `rng_state`.

