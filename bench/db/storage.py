"""Run with python3 bench/db/storage.py on a disk-backed checkout."""

import argparse
import json
import os
from pathlib import Path
import shutil
import statistics
import subprocess
import tempfile
import time

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
FIELDS = ("setup", "writes", "reads", "finish", "total", "process")


def output(*cmd, **kwargs):
    return subprocess.check_output(cmd, cwd=ROOT, text=True, **kwargs).strip()


def build(tmp):
    grace = tmp / "storage"
    compiler = tmp / "grace"
    # Match run.py: the bootstrap embeds a snapshot of std at build time.
    subprocess.run([os.getenv("GRACE_BIN", "build/grace"), "build", "compiler/main.grace",
                    "--dev", "-o", compiler], cwd=ROOT, check=True,
                   env=dict(os.environ, GRACE_CACHE_DIR=str(tmp / "cache")))
    subprocess.run([compiler, "build", HERE / "storage.grace",
                    "--release", "-o", grace], cwd=ROOT, check=True)
    crate = tmp / "rust"
    shutil.copytree(HERE / "rust", crate, ignore=shutil.ignore_patterns("target"))
    messages = output("cargo", "build", "--release", "--locked", "--bin", "storage",
                      "--manifest-path", crate / "Cargo.toml", "--message-format=json")
    rust, = [m["executable"] for m in map(json.loads, messages.splitlines())
             if m.get("executable") and m["target"]["name"] == "storage"]
    return {"Grace": [grace], "Rust": [rust], "Bun": ["bun", HERE / "storage.ts"]}


def sql(path, query):
    return output("sqlite3", "-batch", "-bail", "-init", os.devnull, path, query)


def measure(path, mode, cmd, resize=False):
    # The same 192 updated IDs and 20,480 reads on both fixtures. The
    # larger fixture exercises shrinking records in a multi-level tree.
    count = 65536 if resize else 2048
    base = 2147483648 if resize else 0
    result = sql(path, f"""
        PRAGMA page_size=4096;
        PRAGMA journal_mode={mode};
        PRAGMA synchronous=FULL;
        CREATE TABLE items(id INTEGER PRIMARY KEY, value INTEGER NOT NULL);
        WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<{count})
        INSERT INTO items SELECT i, {base}+i*3 FROM n;
    """)
    if result != mode:
        raise RuntimeError(f"cannot set {mode}: {result}")
    env = dict(os.environ, STORAGE_PATH=str(path), STORAGE_MODE=mode)
    start = time.perf_counter_ns()
    line = output(*cmd, env=env)
    elapsed = time.perf_counter_ns() - start
    setup, writes, reads, finish, checksum = map(int, line.split())
    # Each transaction owns 16 distinct keys. Later transactions never overwrite them.
    expected = {k: base + k * 3 for k in range(1, count + 1)}
    for i in range(192):
        expected[1 + i * 7919 % 2048] = 10000 + i
    wal = Path(str(path) + "-wal")
    if wal.exists() and wal.stat().st_size:
        raise RuntimeError(f"uncheckpointed WAL: {path}")
    rows = sql(path, "PRAGMA journal_mode; PRAGMA integrity_check; "
               "SELECT id,value FROM items ORDER BY id;").splitlines()
    if rows != [mode, "ok", *(f"{k}|{v}" for k, v in expected.items())]:
        raise RuntimeError(f"incorrect database: {path}")
    if checksum != 10 * sum(expected[i] for i in range(1, 2049)):
        raise RuntimeError(f"incorrect read checksum: {path}")
    phases = [setup, writes, reads, finish]
    return [n / 1e6 for n in [*phases, sum(phases), elapsed]]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--rounds", type=int, default=6)
    parser.add_argument("--resize", action="store_true",
                        help="shrink 48-bit integers to 16-bit values in a 65,536-row database")
    args = parser.parse_args()
    if args.rounds <= 0 or args.rounds % 3:
        parser.error("use a positive multiple of three rounds")
    with tempfile.TemporaryDirectory(dir=HERE) as directory:
        tmp = Path(directory)
        commands = build(tmp)
        names = list(commands)
        samples = {}
        print("round mode client", *FIELDS, "(ms)")
        for index in range(args.rounds):
            offset = index % 3
            for mode in (("delete", "wal") if index % 2 == 0 else ("wal", "delete")):
                for name in names[offset:] + names[:offset]:
                    path = tmp / f"{mode}-{index}-{name}.db"
                    sample = measure(path, mode, commands[name], args.resize)
                    samples.setdefault((mode, name), []).append(sample)
                    print(index + 1, mode, name, *(f"{v:.4f}" for v in sample), flush=True)
        for (mode, name), values in samples.items():
            print("median", mode, name, *(f"{statistics.median(v):.4f}" for v in zip(*values)))
            writes = [v[1] for v in values]
            print("write-range", mode, name, f"{min(writes):.4f}", f"{max(writes):.4f}")


if __name__ == "__main__":
    main()
