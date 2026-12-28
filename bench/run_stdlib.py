#!/usr/bin/env python3
"""Head-to-Head Standard Library Benchmark Suite: Grace v0.1.0 std vs Blood v0.0.25 std.

Measures BOTH Runtime Speed (ABBA interleaved median ms) AND True Peak Memory
(Linux vfork() + execvp() + wait4() ru_maxrss with ZERO parent RSS floor),
verifying bit-for-bit identical checksums across every single workload.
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
OUT_DIR = Path("/tmp/grace_std_bench")
OUT_DIR.mkdir(parents=True, exist_ok=True)
MEASURE_BIN = OUT_DIR / "measure"
CAPTURE_FILE = OUT_DIR / "child_stdout.txt"
JSON_PAYLOAD = OUT_DIR / "payload.json"


def run_build(cmd, cwd=None):
    p = subprocess.run(cmd, cwd=cwd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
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


def ensure_json_payload():
    if JSON_PAYLOAD.exists() and JSON_PAYLOAD.stat().st_size > 5_000_000:
        return
    print("Generating 100,000-record (~8.7 MB) RFC 8259 JSON payload...")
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


def main():
    run_build(["clang", "-O2", str(ROOT / "bench/measure.c"), "-o", str(MEASURE_BIN)])
    ensure_json_payload()

    g_ver = run_build([GRACE, "--version"])
    b_ver = run_build([BLOOD, "--version"])
    cpu = open("/proc/cpuinfo").read().split("model name")[1].split(":")[1].splitlines()[0].strip()
    print(f"Grace : {g_ver}")
    print(f"Blood : {b_ver}")
    print(f"CPU   : {cpu}\n")

    blood_dir = ROOT / "bench/blood"
    run_build([BLOOD, "check", "."], cwd=blood_dir)

    workloads = [
        ("sort", "std.sort (2M i64, IPS4o+LSD radix vs sort_unstable)", 1, 5),
        ("mapint", "std.collections.HashMap (1M ins + 1M get + 500k del)", 1, 5),
        ("heap", "std.collections.BinaryHeap (1M push + 1M pop)", 1, 5),
        ("sha256", "std.crypto.sha256 (64 MiB digest)", 1, 5),
        ("crc32c", "std.hash.crc32c (100 MB checksum)", 1, 5),
        ("base64", "std.enc.base64 (32 MiB encode + decode)", 1, 5),
        ("json", "std.json.parse (100k objects, 7.8 MB tape parse)", 1, 5),
        ("churn", "Vec 4.0 GB Heap Churn (stack-unboxed Vec vs Blood)", 1, 5),
    ]

    print("Building all Grace & Blood stdlib release binaries...")
    bins = {}
    for name, _, _, _ in workloads:
        g_out = OUT_DIR / f"grace_{name}"
        run_build([GRACE, "build", str(ROOT / f"bench/std_grace/{name}.grace"), "--release", "-o", str(g_out)])
        bins[f"grace_{name}"] = g_out

        b_out = OUT_DIR / f"blood_{name}"
        run_build([BLOOD, "build", f"blood_std.{name}.main", "--release", "-o", str(b_out)], cwd=blood_dir)
        bins[f"blood_{name}"] = b_out

    # Also build Blood @overflow(wrap) for churn
    bw_churn = OUT_DIR / "blood_churn_wrap"
    run_build([BLOOD, "build", "blood_std.churn_wrap.main", "--release", "-o", str(bw_churn)], cwd=blood_dir)
    bins["blood_churn_wrap"] = bw_churn

    results = {
        "meta": {
            "grace": g_ver,
            "blood": b_ver,
            "cpu": cpu,
            "json_payload_bytes": JSON_PAYLOAD.stat().st_size,
            "rss_method": "Linux vfork() + execvp() + wait4().ru_maxrss",
            "methodology": "ABBA interleaved rounds, exact stdout checksums verified",
        },
        "workloads": {},
    }

    print("\n=== GRACE std v0.1.0 vs BLOOD std v0.0.25 (ABBA Interleaved, Exact Checksums) ===")
    for name, label, warmups, runs in workloads:
        cands = [
            ("grace", [str(bins[f"grace_{name}"])], None),
            ("blood", [str(bins[f"blood_{name}"])], None),
        ]
        if name == "churn":
            cands.append(("blood_wrap", [str(bins["blood_churn_wrap"])], None))

        res = bench_abba(cands, warmups=warmups, runs=runs)
        outs = {r["output"] for r in res.values()}
        assert len(outs) == 1, f"CHECKSUM MISMATCH on {name}: {res}"

        g = res["grace"]
        b = res["blood"]
        ratio = b["median_ms"] / g["median_ms"]
        mem_ratio = b["peak_rss_kib"] / g["peak_rss_kib"]
        results["workloads"][name] = {
            "label": label,
            "checksum": g["output"],
            "speedup_grace_over_blood": round(ratio, 2),
            "mem_ratio_blood_over_grace": round(mem_ratio, 2),
            **res,
        }
        verdict = f"Grace {ratio:.2f}x faster" if ratio >= 1.0 else f"Blood {1.0/ratio:.2f}x faster"
        print(f"\n  {label}  [{verdict}]")
        print(f"    checksum : {g['output']}")
        print(f"    Grace    : {g['median_ms']:8.2f} ms (min {g['min_ms']:7.2f}) | Peak RSS: {g['peak_rss_mib']:6.2f} MiB ({g['peak_rss_kib']:>7,d} KiB)")
        print(f"    Blood    : {b['median_ms']:8.2f} ms (min {b['min_ms']:7.2f}) | Peak RSS: {b['peak_rss_mib']:6.2f} MiB ({b['peak_rss_kib']:>7,d} KiB)")
        if "blood_wrap" in res:
            bw = res["blood_wrap"]
            print(f"    Blood(w) : {bw['median_ms']:8.2f} ms (min {bw['min_ms']:7.2f}) | Peak RSS: {bw['peak_rss_mib']:6.2f} MiB ({bw['peak_rss_kib']:>7,d} KiB)")

    out_json = ROOT / "bench/results_stdlib.json"
    out_json.write_text(json.dumps(results, indent=2) + "\n")
    print(f"\nSaved full stdlib benchmark results to {out_json}")


if __name__ == "__main__":
    main()
