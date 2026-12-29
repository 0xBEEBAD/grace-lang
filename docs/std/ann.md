# `ann`

```grace
use ann
```

Grace Pure-Grace SIMD Approximate Nearest Neighbor & Vector Search Engine (`std.ann`).

Zero C runtime, zero Python, zero GC — 100% pure Grace compiled directly to
AVX2+FMA (`vfmadd231ps`, `vpmaddwd`) and ARM64 NEON (`fmla`, `sdot`) with
DBM-elided bounds checks and `@packed` cache-line structs:
- **SIMD Distance Kernels**: 4x-unrolled `f32x8` FMA dot product, L2², cosine, L2 normalize,
  SQ8 symmetric int8 (`u8x32.dot_i8`), and 1-bit binary POPCNT Hamming.
- **`HnswIndex`**: Flat-arena Hierarchical Navigable Small World graph with Algorithm-4
  diversity pruning, hardware prefetching, zero-allocation epoch-stamped search, and `.gann` I/O.
- **`IvfPqIndex`**: Inverted File + Residual Product Quantization (`16x–64x` compression)
  with k-means++ training, CSR contiguous inverted lists, L1-hot ADC LUT scan, and `.gann` I/O.

## Types & Structs

### `SearchHit`

```grace
pub struct SearchHit {
    pub id: u32,
    pub dist: f32,
}
```

8-byte `@packed` nearest-neighbor hit (8 hits per 64-byte CPU cache line).

### `HnswNodeMeta`

```grace
pub struct HnswNodeMeta {
    pub level: u8,
    pub pad0: u8,
    pub pad1: u16,
    pub ext_id: u32,
    pub up_off: u32,
    pub reserved: u32,
}
```

16-byte `@packed` HNSW node metadata (4 nodes per 64-byte CPU cache line).

### `AnnFileHeader`

```grace
pub struct AnnFileHeader {
    pub magic: u32,
    pub version: u16,
    pub kind: u16,
    pub dim: u32,
    pub metric: u32,
    pub count: u32,
    pub param0: u32,
    pub param1: u32,
    pub reserved: u32,
}
```

32-byte `@packed` binary index header for `.gann` persistence.

### `HnswIndex`

```grace
pub struct HnswIndex {
    dim: i64,
    metric: i64,
    m: i64,
    m0: i64,
    ef_construction: i64,
    max_level: i64,
    entry_point: i64,
    count: i64,
    rng_state: i64,
    inv_ln_m: f64,
    vectors: Vec[f32],
    meta: Vec[HnswNodeMeta],
    l0_links: Vec[u32],
    up_links: Vec[u32],
    vis_tag: Vec[u16],
    cur_tag: i64,
    cand_heap: Vec[SearchHit],
    res_heap: Vec[SearchHit],
    cand_keys: Vec[u64],
    res_keys: Vec[u64],
    unvis_buf: Vec[u32],
    heur_cands: Vec[SearchHit],
    heur_sel: Vec[u32],
    q_norm: Vec[f32],
}
```

Embeddable, flat-arena Hierarchical Navigable Small World (HNSW) vector index.

Zero per-node heap allocation: all vectors, 16B `@packed` metadata, and adjacency lists
reside in flat contiguous `Vec[T]` arenas, with reusable epoch-stamped search scratch.

### `IvfPqIndex`

```grace
pub struct IvfPqIndex {
    dim: i64,
    n_lists: i64,
    pq_m: i64,
    ksub: i64,
    dsub: i64,
    count: i64,
    trained: i64,
    dirty: i64,
    coarse: Vec[f32],
    codebooks: Vec[f32],
    raw_codes: Bytes,
    raw_ids: Vec[u32],
    raw_list: Vec[u32],
    list_offsets: Vec[u32],
    csr_codes: Bytes,
    csr_ids: Vec[u32],
    lut: Vec[f32],
    tmp_res: Vec[f32],
    probes: Vec[SearchHit],
}
```

Embeddable IVF-PQ vector index delivering `16x–64x` memory compression via coarse
Voronoi partitioning, residual subspace k-means++ quantization, CSR-packed inverted lists,
and L1-resident Asymmetric Distance Computation (ADC) lookup tables.

## Constants

### `METRIC_L2`

```grace
pub const METRIC_L2: i64     = 0
```

Squared Euclidean distance (`sum((a_i - b_i)^2)`).

### `METRIC_COSINE`

```grace
pub const METRIC_COSINE: i64 = 1
```

Cosine distance (`1.0 - dot(a, b) / (||a|| * ||b||)`).

### `METRIC_DOT`

```grace
pub const METRIC_DOT: i64    = 2
```

Negative inner product (`-dot(a, b)`, so smaller = closer everywhere).

### `GANN_MAGIC`

```grace
pub const GANN_MAGIC: i64    = 0x4E4E4147
```

Magic header for `.gann` serialized indexes (`"GANN"` little-endian).

### `GANN_KIND_HNSW`

```grace
pub const GANN_KIND_HNSW: i64  = 1
```

### `GANN_KIND_IVFPQ`

```grace
pub const GANN_KIND_IVFPQ: i64 = 2
```

## Functions

### `dot_f32`

```grace
pub fn dot_f32(a: Vec[f32], a_off: i64, b: Vec[f32], b_off: i64, dim: i64) -> f64
```

2x-unrolled `2x f32x16` (64 floats/iter, 4 YMM on AVX2 / 2 ZMM on AVX-512) FMA inner product (100% DBM-elided).

### `l2_sq_f32`

```grace
pub fn l2_sq_f32(a: Vec[f32], a_off: i64, b: Vec[f32], b_off: i64, dim: i64) -> f64
```

2x-unrolled `2x f32x16` (64 floats/iter, 4 YMM on AVX2 / 2 ZMM on AVX-512) FMA squared L2 distance (100% DBM-elided).

### `cosine_dist_f32`

```grace
pub fn cosine_dist_f32(a: Vec[f32], a_off: i64, b: Vec[f32], b_off: i64, dim: i64) -> f64
```

Single-pass `f32x8` FMA cosine distance `1.0 - dot(a, b) / (||a|| * ||b||)`.

### `l2_norm_f32`

```grace
pub fn l2_norm_f32(v: Vec[f32], off: i64, dim: i64) -> f64
```

Computes the Euclidean L2 norm of `v[off .. off + dim]`.

### `l2_normalize_f32`

```grace
pub fn l2_normalize_f32(mut v: Vec[f32], off: i64, dim: i64) -> f64
```

L2-normalizes `v[off .. off + dim]` in place using `f32x8` SIMD; returns the original norm.

### `distance_f32`

```grace
pub fn distance_f32(a: Vec[f32], a_off: i64, b: Vec[f32], b_off: i64, dim: i64, metric: i64) -> f64
```

Computes distance under `metric` (`METRIC_L2`, `METRIC_COSINE`, or `METRIC_DOT`).

### `quantize_sq8`

```grace
pub fn quantize_sq8(src: Vec[f32], src_off: i64, dim: i64, mut dst: Bytes, dst_off: i64) -> f64
```

Symmetric SQ8 int8 quantization (`4x` RAM reduction): writes `dim` signed `i8` bytes into `dst` and returns `scale = amax / 127.0`.

### `dot_sq8`

```grace
pub fn dot_sq8(a: Bytes, a_off: i64, b: Bytes, b_off: i64, dim: i64) -> i64
```

Signed int8 dot product over `dim` bytes using `u8x32.dot_i8` (AVX2 `vpmaddwd` / NEON `sdot`).

### `binarize_f32`

```grace
pub fn binarize_f32(src: Vec[f32], src_off: i64, dim: i64, mut dst: Vec[u64], dst_off: i64)
```

Packs signs of `src[src_off .. src_off + dim]` into 1-bit binary codes (`32x` compression).

### `hamming_u64`

```grace
pub fn hamming_u64(a: Vec[u64], a_off: i64, b: Vec[u64], b_off: i64, words: i64) -> i64
```

Hardware POPCNT Hamming distance over `words` 64-bit binary vector words.

### `sort_hits_asc`

```grace
pub fn sort_hits_asc(mut h: Vec[SearchHit])
```

Sorts a `Vec[SearchHit]` in ascending distance order (closest first).

### `recall_at_k`

```grace
pub fn recall_at_k(approx: Vec[SearchHit], exact: Vec[SearchHit], k: i64) -> f64
```

Computes `Recall@k` of `approx` against exact ground-truth `exact` (`0.0..=1.0`).

## Methods

### `HnswIndex.new`

```grace
pub fn new(dim: i64, metric: i64, m0_param: i64, ef_construction: i64) -> HnswIndex
```

Creates a new HNSW index (`m`: connections per layer, e.g. 16; `ef_construction`: build beam width, e.g. 100).

### `HnswIndex.reserve`

```grace
pub fn reserve(mut self, cap: i64)
```

Pre-allocates arena capacity for `cap` vectors.

### `HnswIndex.len`

```grace
pub fn len(self) -> i64
```

Returns the number of indexed vectors.

### `HnswIndex.dim`

```grace
pub fn dim(self) -> i64
```

Returns vector dimensionality.

### `HnswIndex.max_level`

```grace
pub fn max_level(self) -> i64
```

Returns the highest HNSW graph layer currently populated.

### `HnswIndex.memory_bytes`

```grace
pub fn memory_bytes(self) -> i64
```

Returns approximate resident memory footprint in bytes.

### `HnswIndex.add`

```grace
pub fn add(mut self, ext_id: i64, vec: Vec[f32], off: i64) -> i64
```

Inserts vector `vec[off .. off + dim]` with external ID `ext_id`. Returns internal node index.

### `HnswIndex.search`

```grace
pub fn search(mut self, query: Vec[f32], q_off: i64, k: i64, ef_search: i64) -> Vec[SearchHit]
```

Searches for the `k` nearest neighbors of `query[q_off .. q_off + dim]` with beam width `ef_search`.
Uses zero-intermediate-allocation reusable scratch heaps and L1-hot u16 epoch-stamped visited tracking.

### `HnswIndex.search_exact`

```grace
pub fn search_exact(self, query: Vec[f32], q_off: i64, k: i64) -> Vec[SearchHit]
```

Exact SIMD brute-force linear scan over all indexed vectors (ground-truth Recall@k reference).

### `HnswIndex.to_bytes`

```grace
pub fn to_bytes(self) -> Bytes
```

Serializes the complete HNSW index into a compact `.gann` binary buffer.

### `HnswIndex.from_bytes`

```grace
pub fn from_bytes(buf: Bytes) -> HnswIndex
```

Loads an `HnswIndex` from a `.gann` binary buffer produced by `to_bytes()`.

### `IvfPqIndex.new`

```grace
pub fn new(dim: i64, n_lists0: i64, pq_m0: i64, ksub0: i64) -> IvfPqIndex
```

Creates an IVF-PQ index (`dim` must be divisible by `pq_m`; `ksub <= 256` fits in 1 byte/subspace).

### `IvfPqIndex.len`

```grace
pub fn len(self) -> i64
```

### `IvfPqIndex.dim`

```grace
pub fn dim(self) -> i64
```

### `IvfPqIndex.is_trained`

```grace
pub fn is_trained(self) -> bool
```

### `IvfPqIndex.compression_ratio`

```grace
pub fn compression_ratio(self) -> f64
```

Theoretical compression ratio vs raw FP32 (`(dim * 4) / pq_m`, e.g., 128-dim PQ16 = `32.0x`).

### `IvfPqIndex.memory_bytes`

```grace
pub fn memory_bytes(self) -> i64
```

Approximate resident memory bytes of compressed codes + codebooks.

### `IvfPqIndex.train`

```grace
pub fn train(mut self, train_vecs: Vec[f32], n_train: i64, iters0: i64)
```

Trains coarse Voronoi centroids and residual PQ subspace codebooks on `n_train` vectors.

### `IvfPqIndex.add`

```grace
pub fn add(mut self, ext_id: i64, vec: Vec[f32], off: i64) -> i64
```

Encodes and inserts `vec[off .. off + dim]` as a `pq_m`-byte compressed residual code.

### `IvfPqIndex.add_batch`

```grace
pub fn add_batch(mut self, vecs: Vec[f32], n_vecs: i64)
```

Batch-encodes `n_vecs` contiguous vectors with IDs `0..n_vecs`.

### `IvfPqIndex.compact`

```grace
pub fn compact(mut self)
```

Packs inverted lists into contiguous CSR memory layout for sequential L1-hot ADC scanning.

### `IvfPqIndex.search`

```grace
pub fn search(mut self, query: Vec[f32], q_off: i64, k: i64, nprobe0: i64) -> Vec[SearchHit]
```

Asymmetric Distance Computation (ADC) search over the top `nprobe` Voronoi cells.

### `IvfPqIndex.search_rerank`

```grace
pub fn search_rerank(
        mut self, query: Vec[f32], q_off: i64, k: i64, nprobe: i64, rerank_k: i64, raw_vecs: Vec[f32]
    ) -> Vec[SearchHit]
```

Two-stage IVF-PQ search + exact `f32x8` rerank on top `rerank_k` candidates using `raw_vecs`.

### `IvfPqIndex.to_bytes`

```grace
pub fn to_bytes(mut self) -> Bytes
```

Serializes the trained IVF-PQ index (centroids, codebooks, CSR codes & IDs) to `.gann` bytes.

### `IvfPqIndex.from_bytes`

```grace
pub fn from_bytes(buf: Bytes) -> IvfPqIndex
```

Loads an `IvfPqIndex` from a `.gann` binary buffer produced by `to_bytes()`.

