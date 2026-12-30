#!/usr/bin/env python3
"""Head-to-head Benchmark Suite: Grace (self-hosted native) vs Ichor (self-hosted native).

Both compilers are 100% self-hosted zero-LLVM native x86-64 compilers.
Measures:
  1. Standard Library Track (8 identical workloads, 7-round ABBA interleaved):
     base64, sha256, crc32c, sort, mapint, heap, json, churn
  2. Core Language Codegen Track (9 workloads matching Ichor's bench/codegen suite, 5-round ABBA):
     collatz, sieve_50m, quicksort_2m, vec_sum, tail_lcg, nbody, spectral_norm, mandelbrot, sum_proved
     (Includes Ichor --no-alg-opt on vec_sum & tail_lcg for transparent scalar-loop comparison.)
  3. Zero-LLVM Compiler Build Speed Track (cold uncached single-file builds + full self-host).

Uses `bench/measure.c` (`vfork() + execvp() + wait4().ru_maxrss`) for exact per-process
Peak RSS with zero parent floor, and verifies exact checksums on every run.
"""

import json
import math
import os
import platform
import shutil
import statistics
import subprocess
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
GRACE = os.environ.get("GRACE_BIN", str(ROOT / "build/grace"))
ICHOR_ROOT = Path(os.environ.get("ICHOR_ROOT", "/tmp/ichor"))
ICHOR = os.environ.get("ICHOR_BIN", str(ICHOR_ROOT / "build/ichor"))

OUT_DIR = Path("/tmp/grace_vs_ichor_bench")
OUT_DIR.mkdir(parents=True, exist_ok=True)
MEASURE_BIN = OUT_DIR / "measure"
CAPTURE_FILE = OUT_DIR / "child_stdout.txt"
PAYLOAD_DIR = Path("/tmp/grace_std_bench")
PAYLOAD_DIR.mkdir(parents=True, exist_ok=True)
JSON_PAYLOAD = PAYLOAD_DIR / "payload.json"

# Grace parity ports for the 3 Ichor codegen workloads whose sizes/definitions
# differ from bench/grace/*.grace (so every workload has 100% identical inputs & checksums).
GRACE_PARITY_SOURCES = {
    "spectral_norm": """use std.math

fn eval_a(i: i64, j: i64) -> f64 {
    let ij = i + j
    let denom = (ij * (ij + 1)) / 2 + i + 1
    1.0 / (denom as f64)
}

fn mult_av(v: Vec[f64], mut out: Vec[f64]) {
    for i in 0..out.len() {
        var sum: f64 = 0.0
        for j in 0..v.len() {
            sum += eval_a(i, j) * v[j]
        }
        out[i] = sum
    }
}

fn mult_atv(v: Vec[f64], mut out: Vec[f64]) {
    for i in 0..out.len() {
        var sum: f64 = 0.0
        for j in 0..v.len() {
            sum += eval_a(j, i) * v[j]
        }
        out[i] = sum
    }
}

fn mult_atav(v: Vec[f64], mut tmp: Vec[f64], mut out: Vec[f64]) {
    mult_av(v, mut tmp)
    mult_atv(tmp, mut out)
}

pub fn main() -> i64 {
    let n: i64 = 2000
    var u = Vec[f64].with_capacity(n)
    var v = Vec[f64].with_capacity(n)
    var tmp = Vec[f64].with_capacity(n)
    for _ in 0..n {
        u.push(1.0)
        v.push(0.0)
        tmp.push(0.0)
    }
    for _ in 0..10 {
        mult_atav(u, mut tmp, mut v)
        mult_atav(v, mut tmp, mut u)
    }
    var vbv: f64 = 0.0
    var vv: f64 = 0.0
    for i in 0..u.len() {
        vbv += u[i] * v[i]
        vv += v[i] * v[i]
    }
    let ans = math.sqrt(vbv / vv)
    println((ans * 1000000000.0) as i64)
    0
}
""",
    "mandelbrot": """pub fn main() -> i64 {
    let size: i64 = 2000
    let max_iter: i64 = 200
    let inv = 2.0 / (size as f64)
    var total_iters: i64 = 0
    for y in 0..size {
        let ci = ((y as f64) * inv) - 1.0
        for x in 0..size {
            let cr = ((x as f64) * inv) - 1.5
            var zr: f64 = 0.0
            var zi: f64 = 0.0
            var it: i64 = 0
            while it < max_iter {
                let zr2 = zr * zr
                let zi2 = zi * zi
                if zr2 + zi2 > 4.0 { break }
                let t = zr * zi
                zi = (t + t) + ci
                zr = zr2 - zi2 + cr
                it += 1
            }
            total_iters += it
        }
    }
    println(total_iters)
    0
}
""",
    "sum_proved": """pub fn main() -> i64 {
    let n: i64 = 100_000_000
    var a: Vec[i64] = Vec.with_capacity(n)
    for i in 0..n {
        a.push((i * 13 + 7) & 255)
    }
    var sum: i64 = 0
    for i in 0..a.len() {
        sum += a[i]
    }
    println(sum)
    0
}
""",
}


def run_cmd(cmd, cwd=None, env=None):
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


def bench_abba(candidates, warmups=1, runs=7):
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
    for k, cmd, _ in candidates:
        med_rss = int(statistics.median(rss[k]))
        bin_bytes = os.path.getsize(cmd[0]) if os.path.exists(cmd[0]) else 0
        res[k] = {
            "median_ms": round(statistics.median(times[k]), 3),
            "min_ms": round(min(times[k]), 3),
            "max_ms": round(max(times[k]), 3),
            "peak_rss_kib": med_rss,
            "peak_rss_mib": round(med_rss / 1024.0, 2),
            "binary_bytes": bin_bytes,
            "output": expected[k],
        }
    return res


def ensure_json_payload():
    # Match bench/run_stdlib.py payload format exactly (100,000 objects, 7,827,791 bytes).
    if not (JSON_PAYLOAD.exists() and JSON_PAYLOAD.stat().st_size == 7_827_791):
        print("Generating 100,000-record (7,827,791 B) RFC 8259 JSON payload...")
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


def geomean(vals):
    return math.exp(sum(math.log(v) for v in vals) / len(vals))


def time_build(cmd, cwd=None, env=None):
    t0 = time.perf_counter_ns()
    run_cmd(cmd, cwd=cwd, env=env)
    return (time.perf_counter_ns() - t0) / 1e6


def bench_build_speed(tmp_dir):
    """Compare cold uncached single-file & full self-host compile times."""
    single_cases = [
        ("sieve_50m", str(ROOT / "bench/grace/sieve_50m.grace"), "bench/codegen/sieve_50m.ichor"),
        ("quicksort_2m", str(ROOT / "bench/grace/quicksort_2m.grace"), "bench/codegen/quicksort.ichor"),
        ("nbody", str(ROOT / "bench/grace/nbody.grace"), "bench/codegen/nbody.ichor"),
        ("sha256", str(ROOT / "bench/std_grace/sha256.grace"), "bench/std_ichor/sha256.ichor"),
        ("json", str(ROOT / "bench/std_grace/json.grace"), "bench/std_ichor/json.ichor"),
    ]

    build_results = {"single_file": {}, "self_host": {}}
    base_env = {k: v for k, v in os.environ.items() if not k.startswith("GRACE_")}

    for name, gsrc, isrc in single_cases:
        g_cold, g_warm, i_cold = [], [], []
        warm_cache = tmp_dir / f"warm_cache_{name}"
        warm_cache.mkdir(parents=True, exist_ok=True)
        warm_env = {**base_env, "GRACE_CACHE_DIR": str(warm_cache)}
        g_out = str(tmp_dir / f"bld_g_{name}")
        i_out = str(tmp_dir / f"bld_i_{name}")

        # Populate warm cache once
        run_cmd([GRACE, "build", gsrc, "--release", "-o", g_out], cwd=ROOT, env=warm_env)
        # Warmup OS page cache for ichor
        run_cmd([ICHOR, "build", "--release", isrc, "-o", i_out], cwd=ICHOR_ROOT)

        for r in range(5):
            cold_cache = tmp_dir / f"cold_cache_{name}_{r}"
            cold_cache.mkdir(parents=True, exist_ok=True)
            cold_env = {**base_env, "GRACE_CACHE_DIR": str(cold_cache)}
            if r % 2 == 0:
                g_cold.append(time_build([GRACE, "build", gsrc, "--release", "-o", g_out], cwd=ROOT, env=cold_env))
                i_cold.append(time_build([ICHOR, "build", "--release", isrc, "-o", i_out], cwd=ICHOR_ROOT))
            else:
                i_cold.append(time_build([ICHOR, "build", "--release", isrc, "-o", i_out], cwd=ICHOR_ROOT))
                g_cold.append(time_build([GRACE, "build", gsrc, "--release", "-o", g_out], cwd=ROOT, env=cold_env))
            g_warm.append(time_build([GRACE, "build", gsrc, "--release", "-o", g_out], cwd=ROOT, env=warm_env))

        gc_med = round(statistics.median(g_cold), 2)
        gw_med = round(statistics.median(g_warm), 2)
        ic_med = round(statistics.median(i_cold), 2)
        build_results["single_file"][name] = {
            "grace_cold_ms": gc_med,
            "grace_warm_ms": gw_med,
            "ichor_cold_ms": ic_med,
            "speedup_cold_grace_over_ichor": round(ic_med / gc_med, 2),
        }

    # Full compiler self-host (3 interleaved rounds, fresh cache for Grace)
    g_loc = sum(len(p.read_text().splitlines()) for p in (ROOT / "compiler").glob("*.grace"))
    i_loc = sum(len(p.read_text().splitlines()) for p in (ICHOR_ROOT / "compiler").glob("*.ichor")) + len(
        (ICHOR_ROOT / "runtime/runtime.ichor").read_text().splitlines()
    )
    g_sh_cold, i_sh_cold = [], []
    g_sh_out = str(tmp_dir / "grace_selfhost")
    i_sh_out = str(tmp_dir / "ichor_selfhost")
    for r in range(3):
        sh_cache = tmp_dir / f"sh_cache_{r}"
        sh_cache.mkdir(parents=True, exist_ok=True)
        sh_env = {**base_env, "GRACE_CACHE_DIR": str(sh_cache)}
        if r % 2 == 0:
            g_sh_cold.append(time_build([GRACE, "build", "compiler/main.grace", "--release", "-o", g_sh_out], cwd=ROOT, env=sh_env))
            i_sh_cold.append(time_build([ICHOR, "build", "compiler/ichorc.ichor", "-o", i_sh_out], cwd=ICHOR_ROOT))
        else:
            i_sh_cold.append(time_build([ICHOR, "build", "compiler/ichorc.ichor", "-o", i_sh_out], cwd=ICHOR_ROOT))
            g_sh_cold.append(time_build([GRACE, "build", "compiler/main.grace", "--release", "-o", g_sh_out], cwd=ROOT, env=sh_env))

    g_sh_med = round(statistics.median(g_sh_cold), 1)
    i_sh_med = round(statistics.median(i_sh_cold), 1)
    build_results["self_host"] = {
        "grace_compiler_loc": g_loc,
        "ichor_compiler_runtime_loc": i_loc,
        "grace_cold_ms": g_sh_med,
        "ichor_cold_ms": i_sh_med,
        "grace_kloc_per_sec": round((g_loc / 1000.0) / (g_sh_med / 1000.0), 1),
        "ichor_kloc_per_sec": round((i_loc / 1000.0) / (i_sh_med / 1000.0), 1),
    }
    return build_results


def main():
    if not os.path.exists(GRACE):
        raise SystemExit(f"Grace binary not found at {GRACE}")
    if not os.path.exists(ICHOR):
        raise SystemExit(f"Ichor binary not found at {ICHOR} (clone & bootstrap https://github.com/yetone/ichor)")

    run_cmd(["clang", "-O2", str(ROOT / "bench/measure.c"), "-o", str(MEASURE_BIN)])
    ensure_json_payload()

    g_ver = run_cmd([GRACE, "--version"])
    i_ver = run_cmd([ICHOR, "--version"])
    i_git_tag = run_cmd(["git", "describe", "--tags", "--always"], cwd=ICHOR_ROOT)
    i_git_sha = run_cmd(["git", "rev-parse", "--short", "HEAD"], cwd=ICHOR_ROOT)
    cpu = "x86_64"
    try:
        for line in open("/proc/cpuinfo"):
            if line.startswith("model name"):
                cpu = line.split(":", 1)[1].strip()
                break
    except OSError:
        pass

    print(f"Grace : {g_ver}")
    print(f"Ichor : {i_ver} [git {i_git_tag} @ {i_git_sha}]")
    print(f"CPU   : {cpu}")
    print(f"OS    : {platform.system()} {platform.release()}\n")

    tmp_dir = Path(tempfile.mkdtemp(prefix="grace_vs_ichor_run_"))
    try:
        for name, src in GRACE_PARITY_SOURCES.items():
            (tmp_dir / f"{name}.grace").write_text(src)

        stdlib_workloads = [
            ("base64", "Base64 encode+decode (32 MiB)", "bench/std_grace/base64.grace", "bench/std_ichor/base64.ichor", "33595392"),
            ("sha256", "SHA-256 digest (64 MiB)", "bench/std_grace/sha256.grace", "bench/std_ichor/sha256.ichor", "c46af5afefd58e2679edfeb6c3823706b8796e6494d8c9c76d3d8dfdde43fc11"),
            ("crc32c", "CRC-32C Castagnoli (100 MB)", "bench/std_grace/crc32c.grace", "bench/std_ichor/crc32c.ichor", "2380675165"),
            ("sort", "std.sort ascending (2M i64)", "bench/std_grace/sort.grace", "bench/std_ichor/sort.ichor", "529663518"),
            ("mapint", "HashMap (2.5M ops)", "bench/std_grace/mapint.grace", "bench/std_ichor/mapint.ichor", "1500006000000"),
            ("heap", "BinaryHeap (1M push + 1M pop)", "bench/std_grace/heap.grace", "bench/std_ichor/heap.ichor", "1701327552"),
            ("json", "JSON RFC 8259 parse (100k recs, 7.8 MB)", "bench/std_grace/json.grace", "bench/std_ichor/json.ichor", "100000"),
            ("churn", "Vec RAII heap churn (500 x 8 MB = 4 GB)", "bench/std_grace/churn.grace", "bench/std_ichor/churn.ichor", "248999187750"),
        ]

        # (id, label, grace_src, ichor_src, grace_chk, ichor_chk, has_no_alg_opt)
        codegen_workloads = [
            ("collatz", "Collatz steps (1..=1M)", str(ROOT / "bench/grace/collatz.grace"), "bench/codegen/collatz.ichor", "131434424", "131434424", False),
            ("sieve_50m", "Sieve of Eratosthenes (50M bytes)", str(ROOT / "bench/grace/sieve_50m.grace"), "bench/codegen/sieve_50m.ichor", "72619546875435", "72619546875435", False),
            ("quicksort_2m", "In-Place Hoare Quicksort (2M i64)", str(ROOT / "bench/grace/quicksort_2m.grace"), "bench/codegen/quicksort.ichor", "529663518", "529663518", False),
            ("vec_sum", "Vec Sum Bandwidth (500 x 1M reads)", str(ROOT / "bench/grace/vec_sum.grace"), "bench/codegen/vec_sum.ichor", "248998078500", "248998078500", True),
            ("tail_lcg", "Tail-Call LCG (50M become steps)", str(ROOT / "bench/grace/tail_lcg.grace"), "bench/codegen/tailcall.ichor", "1042931114", "1042931114", True),
            ("nbody", "N-Body 5-body Solar Sim (5M f64 steps)", str(ROOT / "bench/grace/nbody.grace"), "bench/codegen/nbody.ichor", "-338158298", "-33815829", False),
            ("spectral_norm", "Spectral Norm (N=2000, 10 iters, f64)", str(tmp_dir / "spectral_norm.grace"), "bench/codegen/spectral_norm.ichor", "1274224152", "1274224152", False),
            ("mandelbrot", "Mandelbrot Set (2000x2000, 200 iters, f64)", str(tmp_dir / "mandelbrot.grace"), "bench/codegen/mandelbrot.ichor", "329048732", "329048732", False),
            ("sum_proved", "Proved Vec Fill + Sum (100M i64)", str(tmp_dir / "sum_proved.grace"), "bench/codegen/sum_proved.ichor", "12750000000", "12750000000", False),
        ]

        results = {
            "meta": {
                "grace": g_ver,
                "ichor": i_ver,
                "ichor_git_tag": i_git_tag,
                "ichor_git_sha": i_git_sha,
                "ichor_repo": "https://github.com/yetone/ichor",
                "cpu": cpu,
                "os": f"{platform.system()} {platform.release()}",
                "json_payload_bytes": JSON_PAYLOAD.stat().st_size,
                "rss_method": "Linux vfork() + execvp() + wait4().ru_maxrss (exact per-process Peak RSS, zero parent floor)",
                "methodology": "ABBA interleaved rounds (7 stdlib / 5 codegen), exact checksums verified on every run",
            },
            "stdlib": {},
            "codegen": {},
            "build_speed": {},
            "summary": {},
        }

        print("=== TRACK 1: STANDARD LIBRARY (8 IDENTICAL WORKLOADS, 7-ROUND ABBA) ===")
        std_ratios = []
        std_wins = 0
        std_rss_wins = 0
        for wid, label, gsrc, isrc, chk in stdlib_workloads:
            g_bin = tmp_dir / f"std_g_{wid}"
            i_bin = tmp_dir / f"std_i_{wid}"
            run_cmd([GRACE, "build", str(ROOT / gsrc), "--release", "-o", str(g_bin)], cwd=ROOT)
            run_cmd([ICHOR, "build", "--release", isrc, "-o", str(i_bin)], cwd=ICHOR_ROOT)

            res = bench_abba([("grace", [str(g_bin)], None), ("ichor", [str(i_bin)], None)], warmups=1, runs=7)
            assert res["grace"]["output"] == chk, f"Grace {wid} checksum mismatch: {res['grace']['output']}"
            assert res["ichor"]["output"] == chk, f"Ichor {wid} checksum mismatch: {res['ichor']['output']}"

            ratio = res["ichor"]["median_ms"] / res["grace"]["median_ms"]
            mem_ratio = res["ichor"]["peak_rss_kib"] / res["grace"]["peak_rss_kib"]
            std_ratios.append(ratio)
            if ratio >= 1.0:
                std_wins += 1
            if res["grace"]["peak_rss_kib"] <= res["ichor"]["peak_rss_kib"]:
                std_rss_wins += 1

            results["stdlib"][wid] = {
                "label": label,
                "checksum": chk,
                "speedup_grace_over_ichor": round(ratio, 2),
                "mem_ratio_ichor_over_grace": round(mem_ratio, 2),
                **res,
            }
            print(
                f"  {wid:10s} | Grace {res['grace']['median_ms']:8.2f} ms ({res['grace']['peak_rss_mib']:5.1f} MiB) "
                f"| Ichor {res['ichor']['median_ms']:8.2f} ms ({res['ichor']['peak_rss_mib']:5.1f} MiB) | {ratio:6.2f}x"
            )

        std_geo = round(geomean(std_ratios), 2)
        print(f"  STDLIB GEOMEAN: Grace {std_geo:.2f}x vs Ichor ({std_wins}/{len(stdlib_workloads)} speed wins, {std_rss_wins}/{len(stdlib_workloads)} <= RSS)\n")

        print("=== TRACK 2: CORE CODEGEN (9 WORKLOADS, 5-ROUND ABBA) ===")
        cg_ratios_def = []
        cg_ratios_strict = []
        cg_wins_def = 0
        cg_wins_strict = 0
        for wid, label, gsrc, isrc, g_chk, i_chk, has_noalg in codegen_workloads:
            g_bin = tmp_dir / f"cg_g_{wid}"
            i_bin = tmp_dir / f"cg_i_{wid}"
            run_cmd([GRACE, "build", gsrc, "--release", "-o", str(g_bin)], cwd=ROOT)
            run_cmd([ICHOR, "build", "--release", isrc, "-o", str(i_bin)], cwd=ICHOR_ROOT)

            cands = [("grace", [str(g_bin)], None), ("ichor", [str(i_bin)], None)]
            if has_noalg:
                i_na_bin = tmp_dir / f"cg_ina_{wid}"
                run_cmd([ICHOR, "build", "--release", "--no-alg-opt", isrc, "-o", str(i_na_bin)], cwd=ICHOR_ROOT)
                cands.append(("ichor_no_alg_opt", [str(i_na_bin)], None))

            res = bench_abba(cands, warmups=1, runs=5)
            assert res["grace"]["output"] == g_chk, f"Grace {wid} checksum mismatch: {res['grace']['output']} vs {g_chk}"
            assert res["ichor"]["output"] == i_chk, f"Ichor {wid} checksum mismatch: {res['ichor']['output']} vs {i_chk}"
            if has_noalg:
                assert res["ichor_no_alg_opt"]["output"] == i_chk

            ratio_def = res["ichor"]["median_ms"] / res["grace"]["median_ms"]
            strict_ichor_ms = res["ichor_no_alg_opt"]["median_ms"] if has_noalg else res["ichor"]["median_ms"]
            ratio_strict = strict_ichor_ms / res["grace"]["median_ms"]
            mem_ratio = res["ichor"]["peak_rss_kib"] / res["grace"]["peak_rss_kib"]

            cg_ratios_def.append(ratio_def)
            cg_ratios_strict.append(ratio_strict)
            if ratio_def >= 1.0:
                cg_wins_def += 1
            if ratio_strict >= 1.0:
                cg_wins_strict += 1

            entry = {
                "label": label,
                "checksum": g_chk if g_chk == i_chk else f"Grace {g_chk} (1e9) / Ichor {i_chk} (1e8)",
                "speedup_grace_over_ichor": round(ratio_def, 2),
                "speedup_grace_over_ichor_strict": round(ratio_strict, 2),
                "mem_ratio_ichor_over_grace": round(mem_ratio, 2),
                **res,
            }
            results["codegen"][wid] = entry

            extra_s = f" (no-alg-opt: {res['ichor_no_alg_opt']['median_ms']:.2f} ms -> {ratio_strict:.2f}x)" if has_noalg else ""
            print(
                f"  {wid:14s} | Grace {res['grace']['median_ms']:8.2f} ms ({res['grace']['peak_rss_mib']:5.1f} MiB) "
                f"| Ichor {res['ichor']['median_ms']:8.2f} ms ({res['ichor']['peak_rss_mib']:5.1f} MiB) | {ratio_def:5.2f}x{extra_s}"
            )

        cg_geo_def = round(geomean(cg_ratios_def), 2)
        cg_geo_strict = round(geomean(cg_ratios_strict), 2)
        all_geo_def = round(geomean(std_ratios + cg_ratios_def), 2)
        all_geo_strict = round(geomean(std_ratios + cg_ratios_strict), 2)
        print(f"  CODEGEN GEOMEAN: Grace {cg_geo_def:.2f}x default ({cg_wins_def}/9) | {cg_geo_strict:.2f}x strict scalar ({cg_wins_strict}/9)\n")

        print("=== TRACK 3: ZERO-LLVM COMPILER BUILD SPEED (COLD UNCACHED) ===")
        bs = bench_build_speed(tmp_dir)
        results["build_speed"] = bs
        for name, row in bs["single_file"].items():
            print(
                f"  {name:14s} | Grace cold {row['grace_cold_ms']:6.2f} ms (warm {row['grace_warm_ms']:5.2f} ms) "
                f"| Ichor cold {row['ichor_cold_ms']:6.2f} ms | {row['speedup_cold_grace_over_ichor']:.2f}x"
            )
        sh = bs["self_host"]
        print(
            f"  {'self-host':14s} | Grace {sh['grace_cold_ms']:6.1f} ms ({sh['grace_compiler_loc']:,} LoC, {sh['grace_kloc_per_sec']} kLoC/s) "
            f"| Ichor {sh['ichor_cold_ms']:6.1f} ms ({sh['ichor_compiler_runtime_loc']:,} LoC, {sh['ichor_kloc_per_sec']} kLoC/s)"
        )

        results["summary"] = {
            "stdlib_wins": std_wins,
            "stdlib_total": len(stdlib_workloads),
            "stdlib_rss_le_wins": std_rss_wins,
            "stdlib_geomean_grace_over_ichor": std_geo,
            "codegen_wins_default": cg_wins_def,
            "codegen_wins_strict": cg_wins_strict,
            "codegen_total": len(codegen_workloads),
            "codegen_geomean_default": cg_geo_def,
            "codegen_geomean_strict": cg_geo_strict,
            "overall_wins_default": std_wins + cg_wins_def,
            "overall_wins_strict": std_wins + cg_wins_strict,
            "overall_total": len(stdlib_workloads) + len(codegen_workloads),
            "overall_geomean_default": all_geo_def,
            "overall_geomean_strict": all_geo_strict,
        }

        out_json = ROOT / "bench/results_ichor.json"
        out_json.write_text(json.dumps(results, indent=2) + "\n")
        print(f"\nSaved full Grace vs Ichor benchmark results to {out_json}")
    finally:
        shutil.rmtree(tmp_dir, ignore_errors=True)


if __name__ == "__main__":
    main()
