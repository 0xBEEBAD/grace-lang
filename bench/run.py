#!/usr/bin/env python3
"""Head-to-head Runtime Speed & True Peak Memory (RSS) Benchmark Suite:
Grace v0.1.0 vs Blood v0.0.25 vs C (clang 23 -O3 -march=x86-64-v3).

Uses a minimal C `vfork() + execvp() + wait4()` harness (`bench/measure.c`) so
`ru_maxrss` reports exact per-process Peak RSS down to ~1.2 MiB with ZERO
parent-process RSS floor, and runs interleaved rounds across all candidates.
"""

import json
import os
import statistics
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
GRACE = str(ROOT / "target/release/grace")
BLOOD = os.environ.get(
    "BLOOD_BIN",
    "/home/egoist/.t3/userdata/providers/antigravity/ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32/antigravity-acp/brain/5b2ac84d-49d3-4ac8-bda3-7d564021fa70/scratch/blood-bin/blood",
)
OUT_DIR = Path("/tmp/grace_vs_blood_bench")
OUT_DIR.mkdir(parents=True, exist_ok=True)
MEASURE_BIN = OUT_DIR / "measure"
CAPTURE_FILE = OUT_DIR / "child_stdout.txt"


def run_build(cmd, cwd=None):
    p = subprocess.run(cmd, cwd=cwd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    if p.returncode != 0:
        raise RuntimeError(f"Build failed ({p.returncode}): {' '.join(cmd)}\n{p.stdout}\n{p.stderr}")
    return p.stdout.strip()


def run_measured(cmd, cwd=None):
    """Execute `cmd` via vfork() C helper; returns (elapsed_ms, peak_rss_kib, stdout)."""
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
        raise RuntimeError(f"Command exited {rc}: {' '.join(cmd)}\nSTDOUT:\n{out}\nSTDERR:\n{p.stderr}")
    return ms, rss_kib, out


def bench_interleaved(candidates, warmups=1, runs=5, check_same_stdout=True):
    """candidates: list of (key, cmd, cwd). Runs warmups then interleaved timed rounds."""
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
            if check_same_stdout and k in expected:
                assert out == expected[k], f"Non-deterministic output on {k}: {out!r} vs {expected[k]!r}"
            expected[k] = out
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


def main():
    # Build minimal vfork() measurement helper
    run_build(["clang", "-O2", str(ROOT / "bench/measure.c"), "-o", str(MEASURE_BIN)])

    results = {
        "meta": {},
        "workloads": {},
        "binary_trees": {},
        "deterministic_sim": {},
    }

    g_ver = run_build([GRACE, "--version"])
    b_ver = run_build([BLOOD, "--version"])
    c_ver = run_build(["clang", "--version"]).splitlines()[0]
    cpu = open("/proc/cpuinfo").read().split("model name")[1].split(":")[1].splitlines()[0].strip()
    results["meta"] = {
        "grace": g_ver,
        "blood": b_ver,
        "clang": c_ver,
        "cpu": cpu,
        "rss_method": "Linux vfork() + execvp() + wait4().ru_maxrss (exact per-process Peak RSS, zero parent floor)",
        "methodology": "Interleaved ABBA rounds across all candidates; identical stdout checksums verified",
    }
    print(f"Grace : {g_ver}")
    print(f"Blood : {b_ver}")
    print(f"Clang : {c_ver}")
    print(f"CPU   : {cpu}\n")

    blood_dir = ROOT / "bench/blood"
    run_build([BLOOD, "check", "."], cwd=blood_dir)

    print("Building all native release binaries (-O3 -march=x86-64-v3)...")
    bins = {}

    std_workloads = [
        ("sieve_50m", "Sieve of Eratosthenes (50M bytes)", 1, 5),
        ("vec_churn", "Heap Churn & RAII Drop (500 x 8MB = 4GB)", 1, 5),
        ("quicksort_2m", "In-Place Quicksort (2M i64 = 16MB)", 1, 5),
        ("vec_sum", "Vec Sum Bandwidth (500M reads, 8MB)", 2, 7),
        ("collatz", "Collatz Compute (1..=1M, baseline RSS)", 2, 7),
        ("tail_lcg", "Tail-Call LCG State Machine (50M steps)", 2, 7),
    ]

    for name, _, _, _ in std_workloads:
        g_out = OUT_DIR / f"grace_{name}"
        run_build([GRACE, "build", str(ROOT / f"bench/grace/{name}.grace"), "--release", "-o", str(g_out)])
        bins[f"grace_{name}"] = g_out

        gc_out = OUT_DIR / f"grace_checked_{name}"
        run_build([GRACE, "build", str(ROOT / f"bench/grace/{name}.grace"), "--release", "--checked-arith", "-o", str(gc_out)])
        bins[f"grace_checked_{name}"] = gc_out

        b_out = OUT_DIR / f"blood_{name}"
        run_build([BLOOD, "build", f"blood_bench.{name}.main", "--release", "-o", str(b_out)], cwd=blood_dir)
        bins[f"blood_{name}"] = b_out

        bw_out = OUT_DIR / f"blood_wrap_{name}"
        run_build([BLOOD, "build", f"blood_bench.{name}_wrap.main", "--release", "-o", str(bw_out)], cwd=blood_dir)
        bins[f"blood_wrap_{name}"] = bw_out

        c_out = OUT_DIR / f"c_{name}"
        run_build(["clang", "-O3", "-march=x86-64-v3", str(ROOT / f"bench/c/{name}.c"), "-o", str(c_out)])
        bins[f"c_{name}"] = c_out

    bt_specs = [
        ("grace_arena", "Grace (enum + with arena)", [GRACE, "build", str(ROOT / "bench/grace/binary_trees.grace"), "--release", "-o", str(OUT_DIR / "grace_bt")], None),
        ("grace_arena_checked", "Grace (arena + checked)", [GRACE, "build", str(ROOT / "bench/grace/binary_trees.grace"), "--release", "--checked-arith", "-o", str(OUT_DIR / "grace_bt_checked")], None),
        ("blood_enum_default", "Blood (enum heap, default)", [BLOOD, "build", "blood_bench.binary_trees.main", "--release", "-o", str(OUT_DIR / "blood_bt")], blood_dir),
        ("blood_enum_wrap", "Blood (enum heap, wrap)", [BLOOD, "build", "blood_bench.binary_trees_wrap.main", "--release", "-o", str(OUT_DIR / "blood_bt_wrap")], blood_dir),
        ("blood_pool_wrap", "Blood (Vec pool, wrap)", [BLOOD, "build", "blood_bench.binary_trees_pool.main", "--release", "-o", str(OUT_DIR / "blood_bt_pool")], blood_dir),
        ("c_arena", "C (clang -O3 bump arena)", ["clang", "-O3", "-march=x86-64-v3", str(ROOT / "bench/c/binary_trees_arena.c"), "-o", str(OUT_DIR / "c_bt_arena")], None),
        ("c_malloc", "C (clang -O3 malloc/free)", ["clang", "-O3", "-march=x86-64-v3", str(ROOT / "bench/c/binary_trees_malloc.c"), "-o", str(OUT_DIR / "c_bt_malloc")], None),
    ]
    for key, _, cmd, cwd in bt_specs:
        run_build(cmd, cwd=cwd)
        bins[f"bt_{key}"] = Path(cmd[-1])

    g_det_out = OUT_DIR / "grace_det_race_1000"
    run_build([GRACE, "build", str(ROOT / "bench/grace/det_race_1000.grace"), "--release", "-o", str(g_det_out)])
    bins["grace_det_race_1000"] = g_det_out

    print("\n=== RUNTIME SPEED & TRUE PEAK RSS (ABBA interleaved, exact checksums) ===")
    for name, label, warmups, runs in std_workloads:
        cands = [
            ("grace", [str(bins[f"grace_{name}"])], None),
            ("grace_checked", [str(bins[f"grace_checked_{name}"])], None),
            ("blood_default", [str(bins[f"blood_{name}"])], None),
            ("blood_wrap", [str(bins[f"blood_wrap_{name}"])], None),
            ("c_o3", [str(bins[f"c_{name}"])], None),
        ]
        res = bench_interleaved(cands, warmups=warmups, runs=runs)
        outs = {r["output"] for r in res.values()}
        assert len(outs) == 1, f"Checksum mismatch on {name}: {res}"
        checksum = res["grace"]["output"]
        results["workloads"][name] = {"label": label, "checksum": checksum, **res}

        print(f"\n  {label}  [checksum={checksum}]")
        for key, tag in [
            ("grace", "Grace (-O3)          "),
            ("grace_checked", "Grace (-O3 checked)  "),
            ("blood_default", "Blood (default chk)  "),
            ("blood_wrap", "Blood (@overflow)    "),
            ("c_o3", "C (clang -O3)        "),
        ]:
            r = res[key]
            print(
                f"    {tag}: {r['median_ms']:8.2f} ms (min {r['min_ms']:7.2f}) | Peak RSS: {r['peak_rss_mib']:6.2f} MiB ({r['peak_rss_kib']:>7,d} KiB)"
            )

    print("\n=== BINARY TREES (depth=18, 10.6M nodes allocated & freed) ===")
    bt_cands = [(k, [str(bins[f"bt_{k}"])], None) for k, _, _, _ in bt_specs]
    bt_res = bench_interleaved(bt_cands, warmups=1, runs=5)
    bt_outs = {r["output"] for r in bt_res.values()}
    assert len(bt_outs) == 1, f"BinaryTrees checksum mismatch: {bt_res}"
    bt_checksum = bt_res["grace_arena"]["output"]
    results["binary_trees"]["checksum"] = bt_checksum
    for k, label, _, _ in bt_specs:
        r = bt_res[k]
        results["binary_trees"][k] = {"label": label, **r}
        print(
            f"    {label:28s}: {r['median_ms']:8.2f} ms (min {r['min_ms']:7.2f}) | Peak RSS: {r['peak_rss_mib']:6.2f} MiB ({r['peak_rss_kib']:>7,d} KiB)"
        )

    print("\n=== DETERMINISTIC CONCURRENCY (1,000 virtual-time races) ===")
    det_cands = [
        ("grace_native", [str(bins["grace_det_race_1000"])], None),
        ("grace_vm_test", [GRACE, "test", str(ROOT / "bench/grace/det_race_1000.grace")], None),
        ("blood_vm_test", [BLOOD, "test", "--engine", "vm", "-k", "1000 deterministic", "main.blood"], blood_dir),
    ]
    det_res = bench_interleaved(det_cands, warmups=1, runs=5, check_same_stdout=False)
    results["deterministic_sim"] = det_res
    for k, label in [
        ("grace_native", "Grace native ELF"),
        ("grace_vm_test", "Grace VM test"),
        ("blood_vm_test", "Blood VM test"),
    ]:
        r = det_res[k]
        print(
            f"    {label:20s}: {r['median_ms']:8.2f} ms (min {r['min_ms']:7.2f}) | Peak RSS: {r['peak_rss_mib']:6.2f} MiB ({r['peak_rss_kib']:>7,d} KiB)"
        )

    out_json = ROOT / "bench/results_runtime.json"
    out_json.write_text(json.dumps(results, indent=2) + "\n")
    print(f"\nSaved runtime speed + memory results to {out_json}")


if __name__ == "__main__":
    main()
