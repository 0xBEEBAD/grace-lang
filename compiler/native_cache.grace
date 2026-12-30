// Whole-program caches. Check results require a full parse, and executables
// also require a full check. Both use the exact inputs parsed this run.
use std.crypto
use std.crypto_pure.{Sha256}
use std.enc
use std.fs
use std.io
use std.str
use std.sys
use std.thread.{ThreadPool}
use compiler.ast.*
use compiler.gmeta.{gmeta_cache_root_ro}

// Compiler processes can build several programs (e.g. grace test). Compute
// the identity once, including embedded std and runtime implementation bytes.
static mut compiler_digest: str = ""

// Hash independent, fixed-size leaves over the same read-only image. The root
// covers its byte length and the ordered leaf digests, so scheduling, CPU count
// or an unavailable worker cannot affect the key.
const IMAGE_CHUNK: i64 = 524288

fn hash_chunk(image: Bytes, mut leaves: Bytes, i: i64) {
    let off = i * IMAGE_CHUNK
    let remain = image.len() - off
    var leaf = Sha256.new()
    leaf.update_slice(image, off, if remain < IMAGE_CHUNK { remain } else { IMAGE_CHUNK })
    let digest = leaf.finalize()
    leaves.copy_from(8 + i * 32, digest, 0, 32)
}

fn image_digest(image: Bytes) -> str {
    let count = (image.len() + IMAGE_CHUNK - 1) / IMAGE_CHUNK
    var leaves = Bytes.zeroed(8 + count * 32)
    leaves.write_u64_le(0, image.len())
    // Initialize the hash tables before publishing any jobs.
    var root = Sha256.new()
    var workers = sys.cpu_count() - 1
    if workers > 6 { workers = 6 }
    if workers >= count { workers = count - 1 }
    if workers > 0 {
        let pool = ThreadPool.new(workers)
        for i in 1..count {
            let index = i
            if !pool.submit(|| { hash_chunk(image, mut leaves, index) }) {
                hash_chunk(image, mut leaves, index)
            }
        }
        hash_chunk(image, mut leaves, 0)
        pool.wait()
    } else {
        for i in 0..count { hash_chunk(image, mut leaves, i) }
    }
    root.update(leaves)
    root.finalize_hex()
}

fn launcher_path() -> str {
    let arg = sys.arg(0)
    if arg.contains("/") || arg.contains("\\") { return arg }
    sys.find_in_path(arg)
}

fn compiler_identity() -> str with fs.Read {
    if str.len(compiler_digest) > 0 { return compiler_digest }
    // /proc identifies the running image even after an atomic self-update.
    let linux = sys.os() == "linux"
    let exe = if linux { "/proc/self/exe" } else { launcher_path() }
    if str.len(exe) == 0 { return "" }
    let size = fs.file_size(exe)
    if size <= 0 { return "" }
    let image = fs.read_bytes(exe)
    // Under qemu-user, open("/proc/self/exe") reads the guest image but
    // stat on that path may describe the host emulator. Keep hashing the
    // running image and require a complete read in either case.
    if image.len() == 0 || (image.len() != size && (!linux || image.len() != fs.file_size(launcher_path()))) {
        return ""
    }
    compiler_digest = image_digest(image)
    compiler_digest
}

fn key_field(mut key: Bytes, value: str) {
    key.push_u64_le(str.len(value))
    key.push_str(value)
}

fn program_cache_path(
    path: str, level: i64, checked: bool, tests: bool, target: i64, triple: str, check_only: bool,
) -> str with fs.Read {
    if sys.has_env("GRACE_NO_CACHE") || path == "<repl>" || g_mod_count == 0 { return "" }
    // Neither a successful check nor an executable should come from a shared temp directory.
    let root = gmeta_cache_root_ro()
    if root == fs.path_join(sys.temp_dir(), "grace-cache") { return "" }
    let compiler = compiler_identity()
    if str.len(compiler) != 64 { return "" }

    var key = Bytes.with_capacity(256 + 144 * g_mod_count)
    key.push_str(if check_only { "grace-check-v1" } else { "grace-native-v1" })
    key_field(mut key, compiler)
    key_field(mut key, path)
    key_field(mut key, fs.abs_path(path))
    key_field(mut key, triple)
    key.push_u64_le(target)
    key.push_u64_le(level)
    key.push(if checked { 1 } else { 0 })
    key.push(if tests { 1 } else { 0 })
    key.push_u64_le(g_mod_count)
    // The parser records modules in deterministic discovery order, including
    // implicit runtime modules. Reopening a source or include here would race
    // edits made between parsing and code generation.
    var i = 0
    while i < g_mod_count {
        let source = g_mod_src_hash.get(i)
        if g_mod_from_gmeta[i] != 0 || str.len(source) != 64 { return "" }
        key_field(mut key, g_mod_key.get(i))
        key_field(mut key, g_mod_fpath.get(i))
        key_field(mut key, source)
        key_field(mut key, g_mod_deps_str.get(i))
        key_field(mut key, g_mod_incs_str.get(i))
        i += 1
    }
    let digest = crypto.sha256_bytes(key)
    if check_only { return fs.path_join(fs.path_join(root, "check"), digest + ".gcheck") }
    fs.path_join(fs.path_join(root, "native"), digest + ".gexe")
}

pub fn native_cache_path(
    path: str, level: i64, checked: bool, tests: bool, target: i64, triple: str,
) -> str with fs.Read {
    program_cache_path(path, level, checked, tests, target, triple, false)
}

pub fn check_cache_path(path: str, target: i64) -> str with fs.Read {
    if g_mod_count == 0 || g_diag_sev.len() != 0 { return "" }
    program_cache_path(path, 0, false, false, target, "", true)
}

// Bind the checksum to the key so that a misplaced entry is also a miss.
// A single atomic rename publishes both payload and checksum.
fn cache_checksum(cache: str, body: Bytes) -> Bytes {
    var digest = crypto.sha256_raw(body)
    digest.push_str(fs.path_stem(cache))
    crypto.sha256_raw(digest)
}

fn publish(path: str, body: Bytes, executable: bool) -> bool with fs.Write {
    let dir = fs.path_parent(path)
    if str.len(dir) > 0 && !fs.mkdir_all(dir) { return false }
    let tmp = fs.path_join(dir, ".grace-" + enc.hex_encode_bytes(crypto.random_bytes(16)))
    if fs.write_bytes(tmp, body) && (!executable || fs.chmod_exec(tmp)) && fs.rename(tmp, path) {
        return true
    }
    let _ = fs.remove(tmp)
    false
}

fn read_entry(cache: str) -> Bytes with fs.Read {
    if str.len(cache) == 0 || !fs.is_file(cache) { return Bytes.new() }
    var entry = fs.read_bytes(cache)
    let size = entry.len() - 32
    if size <= 0 { return Bytes.new() }
    var expected = Bytes.zeroed(32)
    expected.copy_from(0, entry, size, 32)
    entry.truncate(size)
    if !expected.eq(cache_checksum(cache, entry)) { return Bytes.new() }
    entry
}

fn store_entry(cache: str, mut body: Bytes) with fs.Write {
    let checksum = cache_checksum(cache, body)
    body.push_bytes(checksum)
    // A read-only or full cache must not fail an otherwise successful command.
    let _ = publish(cache, body, false)
}

pub fn native_cache_restore_ex(cache: str, out: str, executable: bool) -> bool with fs.Read + fs.Write {
    let entry = read_entry(cache)
    if entry.len() == 0 { return false }
    // Never hard-link a writable output to the cache or to another build.
    if !publish(out, entry, executable) { return false }
    if sys.has_env("GRACE_CACHE_TRACE") { io.eprintln("native cache hit " + cache) }
    true
}

pub fn native_cache_restore(cache: str, out: str) -> bool with fs.Read + fs.Write {
    native_cache_restore_ex(cache, out, true)
}

pub fn native_cache_store(cache: str, tmp: str) with fs.Read + fs.Write {
    if str.len(cache) == 0 { return }
    var body = fs.read_bytes(tmp)
    if body.len() == 0 || body.len() != fs.file_size(tmp) { return }
    store_entry(cache, mut body)
}

// A check hit can only answer the CLI's success summary. It never supplies
// symbols, AST nodes or proofs to code generation or other compiler clients.
pub struct CheckStats {
    checked: i64,
    bounds: i64,
    div0: i64,
    preconds: i64,
    refines: i64,
}

const CHECK_BYTES: i64 = 5 * 8

pub fn check_cache_restore(cache: str, mut stats: CheckStats) -> bool with fs.Read {
    if str.len(cache) == 0 || g_diag_sev.len() != 0 || fs.file_size(cache) != CHECK_BYTES + 32 { return false }
    let entry = read_entry(cache)
    if entry.len() != CHECK_BYTES { return false }
    stats.checked = entry.read_u64_le(0)
    stats.bounds = entry.read_u64_le(8)
    stats.div0 = entry.read_u64_le(16)
    stats.preconds = entry.read_u64_le(24)
    stats.refines = entry.read_u64_le(32)
    if sys.has_env("GRACE_CACHE_TRACE") { io.eprintln("check cache hit " + cache) }
    true
}

pub fn check_cache_store(cache: str, stats: CheckStats) with fs.Write {
    // Warnings also require a fresh check on every invocation.
    if str.len(cache) == 0 || g_diag_sev.len() != 0 { return }
    var body = Bytes.with_capacity(CHECK_BYTES + 32)
    body.push_u64_le(stats.checked)
    body.push_u64_le(stats.bounds)
    body.push_u64_le(stats.div0)
    body.push_u64_le(stats.preconds)
    body.push_u64_le(stats.refines)
    store_entry(cache, mut body)
}
