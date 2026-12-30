#!/usr/bin/env python3
"""Compare cold Grace builds, including process startup, runtime and linking.

    python3 bench/compiler/cold_build.py --baseline build/grace-stdlib --current build/grace

For a dual-backend baseline use --baseline build/cross --baseline-backend llvm.
Run only trusted compilers and sources. Every output is executed before its
sample is accepted. All builds use fresh caches, including the C runtime.
OS page caches and other processes on the machine are left alone.
"""

import argparse
import hashlib
import io
import os
import platform
import shutil
import statistics
import subprocess
import sys
import tarfile
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
# Last shared source snapshot before the native compiler began using std.thread.
COMPILER_REF = "c5e856da33d5cc00727bf8e6010cc65457fa07d8"
WORKLOADS = ("hello", "toml", "compiler")
HELLO = b'fn main() { println("hello, Grace") }\n'
TOML_OUTPUT = b"pure-grace SIMD TOML ok: 17 nodes x 16 B, checksum=16165\n"


def arguments():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    for side in ("baseline", "current"):
        parser.add_argument(f"--{side}", required=True, type=Path, metavar="BINARY")
        parser.add_argument(f"--{side}-backend", choices=("llvm", "native"),
                            help="Override this compiler's default backend")
    parser.add_argument("--rounds", type=int, default=6, help="Samples per compiler and workload (default 6)")
    parser.add_argument("--mode", choices=("release", "dev"), default="release")
    parser.add_argument("--workloads", choices=WORKLOADS, nargs="+", default=WORKLOADS)
    parser.add_argument("--compiler-ref", default=COMPILER_REF,
                        help="Git revision for the compiler workload only (default %(default)s)")
    args = parser.parse_args()
    if args.rounds < 1:
        parser.error("--rounds must be positive")
    if len(set(args.workloads)) != len(args.workloads):
        parser.error("select each workload at most once")
    return args


def archive_compiler(dest, ref):
    commit = subprocess.check_output(
        ["git", "rev-parse", "--verify", "--end-of-options", f"{ref}^{{commit}}"], cwd=ROOT, text=True
    ).strip()
    archive = subprocess.check_output(
        ["git", "archive", commit, "--", "compiler", "std", "runtime", "package.grace"], cwd=ROOT
    )
    with tarfile.open(fileobj=io.BytesIO(archive)) as files:
        files.extractall(dest, filter="data")
    print(f"compiler sources from git archive {commit}")


def environment(directory):
    # Keep the normal cache population cost, even on a miss.
    env = {k: v for k, v in os.environ.items() if not k.startswith("GRACE_")}
    for key in ("HOME", "TMPDIR", "GRACE_CACHE_DIR", "XDG_CACHE_HOME"):
        path = directory / key
        path.mkdir()
        env[key] = str(path)
    env.update(CCACHE_DISABLE="1", LC_ALL="C", NO_COLOR="1")
    return env


def run(cmd, cwd, env, expected_status=0):
    start = time.perf_counter_ns()
    result = subprocess.run(cmd, cwd=cwd, env=env, capture_output=True, timeout=180)
    elapsed_ms = (time.perf_counter_ns() - start) / 1e6
    if result.returncode != expected_status:
        raise RuntimeError(f"{cmd} exited with {result.returncode}\n"
                           f"{result.stdout.decode(errors='replace')}{result.stderr.decode(errors='replace')}")
    return result, elapsed_ms


def verify(workload, program, directory, toml, mode):
    directory.mkdir()
    env = environment(directory)
    if workload == "compiler":
        # Force each generated compiler to diagnose bad code and produce a
        # working program. Neither its runtime nor its objects can be reused.
        (directory / "bad.grace").write_bytes(b"fn main() { println(missing_symbol) }\n")
        bad, _ = run([program, "check", "bad.grace"], directory, env, expected_status=1)
        if b"undefined_name" not in bad.stderr or b"missing_symbol" not in bad.stderr:
            raise RuntimeError(f"unexpected compiler diagnostic: {bad.stderr!r}")
        (directory / "toml.grace").write_bytes(toml)
        run([program, "build", "toml.grace", mode, "-o", "parser"], directory, env)
        program = directory / "parser"

    expected = b"hello, Grace\n" if workload == "hello" else TOML_OUTPUT
    result, _ = run([program], directory, env)
    if result.stdout != expected or result.stderr:
        raise RuntimeError(f"expected {expected!r}, got {result.stdout!r}, stderr {result.stderr!r}")


def sample(root, compiler, backend, workload, mode, toml):
    with tempfile.TemporaryDirectory(dir=root) as temp:
        work = Path(temp)
        if workload == "compiler":
            shutil.copytree(root / "source", work, dirs_exist_ok=True)
            entry = "compiler/main.grace"
        else:
            entry = f"{workload}.grace"
            (work / entry).write_bytes(HELLO if workload == "hello" else toml)
        program = work / "program"
        cmd = [compiler, "build", entry, mode, *backend, "-o", program]
        _, elapsed_ms = run(cmd, work, environment(work))
        verify(workload, program, work / "verify", toml, mode)
        return elapsed_ms


def benchmark(args, root):
    mode = f"--{args.mode}"
    print(f"{platform.platform()} | {mode} | {args.rounds} rounds | fresh Grace caches, OS cache retained")
    candidates = {}
    for side in ("baseline", "current"):
        path = getattr(args, side).resolve(strict=True)
        backend = getattr(args, f"{side}_backend")
        # Snapshot once so a concurrent rebuild cannot change the comparison.
        binary = root / side
        shutil.copy2(path, binary)
        candidates[side] = (binary, ["--backend", backend] if backend else [])
        digest = hashlib.sha256(binary.read_bytes()).hexdigest()
        print(f"{side}: {path} backend={backend or 'default'} sha256={digest}")

    workloads = args.workloads
    toml = None
    if "toml" in workloads or "compiler" in workloads:
        toml = (ROOT / "examples/simd_toml_parser.grace").read_bytes()
        print(f"SIMD TOML source sha256={hashlib.sha256(toml).hexdigest()}")
    if "compiler" in workloads:
        archive_compiler(root / "source", args.compiler_ref)

    times = {name: {side: [] for side in candidates} for name in workloads}
    for index in range(args.rounds):
        shift = index % len(workloads)
        for name in workloads[shift:] + workloads[:shift]:
            for side in (reversed(candidates) if index % 2 else candidates):
                print(f"{index + 1}/{args.rounds} {name:8} {side:8}", end=" ", flush=True)
                ms = sample(root, *candidates[side], name, mode, toml)
                times[name][side].append(ms)
                print(f"{ms:9.3f} ms verified", flush=True)

    print("\nCold build wall time in ms, median [min, max] and ratio of medians")
    print(f"{'workload':<10} {'baseline':>32} {'current':>32} {'speedup':>9}")
    for name, samples in times.items():
        print(f"{name:<10}", end="")
        for values in samples.values():
            print(f" {statistics.median(values):9.3f} [{min(values):9.3f}, {max(values):9.3f}]", end="")
        ratio = statistics.median(samples["baseline"]) / statistics.median(samples["current"])
        print(f" {ratio:8.2f}x")


if __name__ == "__main__":
    try:
        with tempfile.TemporaryDirectory(prefix="grace-cold-") as directory:
            benchmark(arguments(), Path(directory).resolve())
    except (OSError, RuntimeError, subprocess.SubprocessError, tarfile.TarError) as error:
        sys.exit(f"benchmark failed: {error}")
