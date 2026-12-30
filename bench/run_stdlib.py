#!/usr/bin/env python3
"""Head-to-Head Standard Library Benchmark Suite:
Grace std (self-hosted pure Grace) vs Rust (std + standard ecosystem crates) vs Blood std.

Measures BOTH Runtime Speed (ABBA interleaved median ms) AND True Peak Memory
(Linux vfork() + execvp() + wait4() ru_maxrss with ZERO parent RSS floor),
verifying bit-for-bit identical checksums across every single workload.
"""

import json
import os
import shutil
import statistics
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
GRACE = str(ROOT / "build/grace")
BLOOD = os.environ.get("BLOOD_BIN") or shutil.which("blood") or "blood"
RUST_DIR = ROOT / "bench/rust"
OUT_DIR = Path("/tmp/grace_std_bench")
OUT_DIR.mkdir(parents=True, exist_ok=True)
MEASURE_BIN = OUT_DIR / "measure"
CAPTURE_FILE = OUT_DIR / "child_stdout.txt"
JSON_PAYLOAD = OUT_DIR / "payload.json"
TEXT_4M_PAYLOAD = OUT_DIR / "payload_4m.txt"
TOML_PAYLOAD = OUT_DIR / "config.toml"


def run_build(cmd, cwd=None, env=None):
    p = subprocess.run(cmd, cwd=cwd, env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    if p.returncode != 0:
        raise RuntimeError(f"Command failed ({p.returncode}): {' '.join(cmd)}\nSTDOUT:\n{p.stdout}\nSTDERR:\n{p.stderr}")
    return p.stdout.strip()


def run_measured(cmd, cwd=None):
    p = subprocess.run(
        [str(MEASURE_BIN), str(CAPTURE_FILE), *cmd],
        cwd=cwd,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        check=True,
    )
    parts = p.stdout.strip().split()
    ms = float(parts[0])
    rss_kib = int(parts[1])
    rc = int(parts[2])
    out = CAPTURE_FILE.read_text(errors="replace").strip() if CAPTURE_FILE.exists() else ""
    if rc != 0:
        raise RuntimeError(f"Binary exited {rc}: {' '.join(cmd)}\nSTDOUT:\n{out}\nSTDERR:\n{p.stderr}")
    return ms, rss_kib, out


def bench_abba(candidates, warmups=1, runs=5):
    expected = {}
    times = {k: [] for k, _, _ in candidates}
    rss = {k: [] for k, _, _ in candidates}

    for _ in range(warmups):
        for k, cmd, cwd in candidates:
            _, _, out = run_measured(cmd, cwd=cwd)
            expected[k] = out

    for r in range(runs):
        order = candidates if (r % 2 == 0) else list(reversed(candidates))
        for k, cmd, cwd in order:
            ms, rss_kib, out = run_measured(cmd, cwd=cwd)
            assert out == expected[k], f"Non-deterministic output on {k}: {out!r} vs {expected[k]!r}"
            times[k].append(ms)
            rss[k].append(rss_kib)

    res = {}
    for k, _, _ in candidates:
        med_rss = int(statistics.median(rss[k]))
        res[k] = {
            "median_ms": round(statistics.median(times[k]), 3),
            "min_ms": round(min(times[k]), 3),
            "max_ms": round(max(times[k]), 3),
            "peak_rss_kib": med_rss,
            "peak_rss_mib": round(med_rss / 1024.0, 2),
            "output": expected[k],
        }
    return res


def ensure_payloads():
    if not (JSON_PAYLOAD.exists() and JSON_PAYLOAD.stat().st_size > 5_000_000):
        print("Generating 100,000-record (~7.8 MB) RFC 8259 JSON payload...")
        parts = ["["]
        for i in range(100_000):
            comma = "," if i > 0 else ""
            active = "true" if (i & 1) == 0 else "false"
            parts.append(
                f'{comma}{{"id":{i},"name":"user_{i:06d}","score":{(i * 37) % 10000},"active":{active},"tags":["a","b"]}}'
            )
        parts.append("]")
        JSON_PAYLOAD.write_text("".join(parts))
        print(f"Wrote {JSON_PAYLOAD} ({JSON_PAYLOAD.stat().st_size:,} bytes)")

    if not (TEXT_4M_PAYLOAD.exists() and TEXT_4M_PAYLOAD.stat().st_size == 4_194_304):
        print("Generating 4 MiB structured log payload for gzip benchmark...")
        chunks = []
        total = 0
        i = 0
        while total < 4_194_304:
            line = (
                f"2026-12-30T12:{(i // 60) % 60:02d}:{i % 60:02d}Z INFO worker={i % 16:02d} "
                f"req_id=req_{i:07d} status={200 if (i % 17) != 0 else 503} "
                f"latency_us={(i * 97 + 13) % 4096} path=/api/v1/items/{i % 250}\n"
            )
            chunks.append(line)
            total += len(line)
            i += 1
        data = "".join(chunks).encode("utf-8")[:4_194_304]
        TEXT_4M_PAYLOAD.write_bytes(data)
        print(f"Wrote {TEXT_4M_PAYLOAD} ({TEXT_4M_PAYLOAD.stat().st_size:,} bytes)")

    if not (TOML_PAYLOAD.exists() and TOML_PAYLOAD.stat().st_size > 1_500_000):
        print("Generating 10,000-service (~2.2 MB) TOML v1.0.0 config payload...")
        parts = []
        for i in range(10_000):
            enabled = "true" if (i & 1) == 0 else "false"
            parts.append(
                f"[service_{i:05d}]\n"
                f'name = "edge-worker-{i:05d}"\n'
                f'host = "10.{(i >> 8) & 255}.{i & 255}.1"\n'
                f"port = {8000 + (i % 1000)}\n"
                f"weight = {(i % 100) * 0.25:.2f}\n"
                f"enabled = {enabled}\n"
                f'tags = ["prod", "region-{i % 8}", "tier-{i % 3}"]\n\n'
            )
        TOML_PAYLOAD.write_text("".join(parts))
        print(f"Wrote {TOML_PAYLOAD} ({TOML_PAYLOAD.stat().st_size:,} bytes)")


def main():
    run_build(["clang", "-O2", str(ROOT / "bench/measure.c"), "-o", str(MEASURE_BIN)])
    ensure_payloads()

    g_ver = run_build([GRACE, "--version"])
    r_ver = run_build(["rustc", "--version"])
    b_ver = run_build([BLOOD, "--version"])
    cpu = open("/proc/cpuinfo").read().split("model name")[1].split(":")[1].splitlines()[0].strip()
    print(f"Grace : {g_ver}")
    print(f"Rust  : {r_ver}")
    print(f"Blood : {b_ver}")
    print(f"CPU   : {cpu}\n")

    blood_dir = ROOT / "bench/blood"
    run_build([BLOOD, "check", "."], cwd=blood_dir)

    print("Building all Rust stdlib release binaries (-C opt-level=3 -C target-cpu=x86-64-v3)...")
    rust_env = os.environ.copy()
    rust_env["RUSTFLAGS"] = "-C target-cpu=x86-64-v3"
    run_build(["cargo", "build", "--release", "--bins"], cwd=RUST_DIR, env=rust_env)
    rust_bin_dir = RUST_DIR / "target/release"

    # (name, label, has_blood, warmups, runs)
    workloads = [
        ("sort", "std.sort (2M i64, radix+pdqsort vs Rust/Blood sort_unstable)", True, 1, 5),
        ("mapint", "std.collections.HashMap (1M ins + 1M get + 500k del)", True, 1, 5),
        ("heap", "std.collections.BinaryHeap (1M push + 1M pop)", True, 1, 5),
        ("sha256", "std.crypto.sha256 (64 MiB digest)", True, 1, 5),
        ("sha512", "std.crypto.sha512 (64 MiB digest)", True, 1, 5),
        ("crc32c", "std.hash.crc32c (100 MB Castagnoli checksum)", True, 1, 5),
        ("crc32", "std.compress.crc32 (100 MB IEEE CRC-32)", True, 1, 5),
        ("aes_gcm", "std.crypto.aes_gcm (32 MiB AES-256-GCM seal + open)", True, 1, 5),
        ("hex", "std.enc.hex (32 MiB hex encode + decode)", True, 1, 5),
        ("base64", "std.enc.base64 (32 MiB encode + decode)", True, 1, 5),
        ("json", "std.json.parse (100k objects, 7.8 MB tape parse)", True, 1, 5),
        ("gzip", "std.compress.gzip (4 MiB compress + decompress)", True, 1, 5),
        ("toml", "std.toml.parse (10k service tables, 1.7 MB config)", False, 1, 5),
        ("churn", "Vec 4.0 GB Heap Churn (500 x 8 MB)", True, 1, 5),
    ]

    print("Building all Grace & Blood stdlib release binaries...")
    bins = {}
    for name, _, has_blood, _, _ in workloads:
        g_out = OUT_DIR / f"grace_{name}"
        run_build([GRACE, "build", str(ROOT / f"bench/std_grace/{name}.grace"), "--release", "-o", str(g_out)])
        bins[f"grace_{name}"] = g_out
        bins[f"rust_{name}"] = rust_bin_dir / f"std_{name}"
        if has_blood:
            b_out = OUT_DIR / f"blood_{name}"
            run_build([BLOOD, "build", f"blood_std.{name}.main", "--release", "-o", str(b_out)], cwd=blood_dir)
            bins[f"blood_{name}"] = b_out

    bins["rust_mapint_ahash"] = rust_bin_dir / "std_mapint_ahash"
    bw_churn = OUT_DIR / "blood_churn_wrap"
    run_build([BLOOD, "build", "blood_std.churn_wrap.main", "--release", "-o", str(bw_churn)], cwd=blood_dir)
    bins["blood_churn_wrap"] = bw_churn

    results = {
        "meta": {
            "grace": g_ver,
            "rust": r_ver,
            "blood": b_ver,
            "cpu": cpu,
            "json_payload_bytes": JSON_PAYLOAD.stat().st_size,
            "gzip_payload_bytes": TEXT_4M_PAYLOAD.stat().st_size,
            "toml_payload_bytes": TOML_PAYLOAD.stat().st_size,
            "rss_method": "Linux vfork() + execvp() + wait4().ru_maxrss",
            "methodology": "ABBA interleaved rounds, exact stdout checksums verified",
        },
        "workloads": {},
    }

    print(f"\n=== GRACE std vs RUST (std+crates) vs BLOOD std (ABBA Interleaved, Exact Checksums) ===")
    for name, label, has_blood, warmups, runs in workloads:
        cands = [
            ("grace", [str(bins[f"grace_{name}"])], None),
            ("rust", [str(bins[f"rust_{name}"])], None),
        ]
        if name == "mapint":
            cands.append(("rust_ahash", [str(bins["rust_mapint_ahash"])], None))
        if has_blood:
            cands.append(("blood", [str(bins[f"blood_{name}"])], None))
        if name == "churn":
            cands.append(("blood_wrap", [str(bins["blood_churn_wrap"])], None))

        res = bench_abba(cands, warmups=warmups, runs=runs)
        outs = {r["output"] for r in res.values()}
        assert len(outs) == 1, f"CHECKSUM MISMATCH on {name}: {res}"

        g = res["grace"]
        ru = res["rust"]
        r_ratio = ru["median_ms"] / g["median_ms"]
        r_mem_ratio = ru["peak_rss_kib"] / g["peak_rss_kib"]
        entry = {
            "label": label,
            "checksum": g["output"],
            "speedup_grace_over_rust": round(r_ratio, 2),
            "mem_ratio_rust_over_grace": round(r_mem_ratio, 2),
        }
        if has_blood:
            b = res["blood"]
            entry["speedup_grace_over_blood"] = round(b["median_ms"] / g["median_ms"], 2)
            entry["mem_ratio_blood_over_grace"] = round(b["peak_rss_kib"] / g["peak_rss_kib"], 2)
        entry.update(res)
        results["workloads"][name] = entry

        r_tag = f"vs Rust {r_ratio:.2f}x"
        b_tag = f" | vs Blood {entry['speedup_grace_over_blood']:.2f}x" if has_blood else ""
        print(f"\n  {label}  [{r_tag}{b_tag}]")
        print(f"    checksum : {g['output']}")
        print(f"    Grace    : {g['median_ms']:8.2f} ms (min {g['min_ms']:7.2f}) | Peak RSS: {g['peak_rss_mib']:6.2f} MiB ({g['peak_rss_kib']:>7,d} KiB)")
        print(f"    Rust     : {ru['median_ms']:8.2f} ms (min {ru['min_ms']:7.2f}) | Peak RSS: {ru['peak_rss_mib']:6.2f} MiB ({ru['peak_rss_kib']:>7,d} KiB)")
        if "rust_ahash" in res:
            ra = res["rust_ahash"]
            print(f"    Rust(ah) : {ra['median_ms']:8.2f} ms (min {ra['min_ms']:7.2f}) | Peak RSS: {ra['peak_rss_mib']:6.2f} MiB ({ra['peak_rss_kib']:>7,d} KiB)")
        if has_blood:
            b = res["blood"]
            print(f"    Blood    : {b['median_ms']:8.2f} ms (min {b['min_ms']:7.2f}) | Peak RSS: {b['peak_rss_mib']:6.2f} MiB ({b['peak_rss_kib']:>7,d} KiB)")
        if "blood_wrap" in res:
            bw = res["blood_wrap"]
            print(f"    Blood(w) : {bw['median_ms']:8.2f} ms (min {bw['min_ms']:7.2f}) | Peak RSS: {bw['peak_rss_mib']:6.2f} MiB ({bw['peak_rss_kib']:>7,d} KiB)")

    out_json = ROOT / "bench/results_stdlib.json"
    out_json.write_text(json.dumps(results, indent=2) + "\n")
    print(f"\nSaved full stdlib benchmark results to {out_json}")


if __name__ == "__main__":
    main()
