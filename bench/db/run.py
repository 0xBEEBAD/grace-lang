#!/usr/bin/env python3
"""Build the current database modules, run integration tests and verify timed workloads."""

import argparse
from contextlib import contextmanager, nullcontext
import json
import os
from pathlib import Path
import secrets
import shutil
import socket
import statistics
import subprocess
import tempfile
import time

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
IMAGE = "docker.io/library/postgres:17-alpine"


def run(*cmd, env, **kwargs):
    return subprocess.run(cmd, env=env, cwd=ROOT, text=True, check=True, **kwargs)


def ipv6_loopback():
    try:
        with socket.socket(socket.AF_INET6, socket.SOCK_STREAM) as sock:
            sock.bind(("::1", 0))
        return True
    except (OSError, AttributeError):
        return False


def ipv6_postgres_ready(port):
    # Some container engines publish ::1 but cannot forward it to a guest
    # on an IPv4-only bridge. Probe SSLRequest before testing the Grace client.
    try:
        with socket.create_connection(("::1", int(port)), timeout=2) as sock:
            sock.sendall(bytes.fromhex("0000000804d2162f"))
            return sock.recv(1) in (b"N", b"S")
    except OSError:
        return False


@contextmanager
def postgres(engine, env, seed, tls_dir=None):
    """Start a private cluster. Never use the host's connection defaults."""
    password = secrets.token_hex(16)
    args = [
        "--tmpfs", "/var/lib/postgresql/data", "-e", "POSTGRES_USER=grace",
        "-e", "POSTGRES_DB=gracedb", "-e", "POSTGRES_PASSWORD", IMAGE,
    ]

    def start(*ports):
        return run(engine, "run", "--rm", "-d", "-p", "127.0.0.1::5432", *ports, *args,
                   env={**env, "POSTGRES_PASSWORD": password}, stdout=subprocess.PIPE).stdout.strip()

    env.pop("GRACE_DB_TEST_IPV6_URL", None)
    if ipv6_loopback():
        try:
            cid = start("-p", "[::1]::5432")
        except subprocess.CalledProcessError as err:
            # The same IPv4 fixture remains usable without engine IPv6 support.
            failed_id = (err.stdout or "").strip()
            if len(failed_id) == 64 and all(c in "0123456789abcdef" for c in failed_id):
                subprocess.run([engine, "rm", "-f", failed_id], env=env, stdout=subprocess.DEVNULL)
            cid = start()
    else:
        cid = start()
    try:
        bindings = run(engine, "port", cid, "5432/tcp", env=env, stdout=subprocess.PIPE).stdout.splitlines()
        ports = {}
        for binding in bindings:
            addr, _, number = binding.rpartition(":")
            if addr not in ("127.0.0.1", "::1", "[::1]") or not number.isdecimal():
                raise RuntimeError(f"unexpected published address {binding!r}")
            ports[addr.strip("[]")] = number
        host = "127.0.0.1"
        port = ports[host]
        address = f"{host}:{port}"
        deadline = time.monotonic() + 60
        while subprocess.call(
            [engine, "exec", cid, "pg_isready", "-q", "-h", host, "-U", "grace", "-d", "gracedb"],
            env=env,
        ):
            if time.monotonic() > deadline:
                raise RuntimeError("PostgreSQL failed to start")
            time.sleep(0.25)
        sql = "SELECT version();\n"
        if seed:
            sql += (HERE / "fixture.sql").read_text()
        run(engine, "exec", "-i", cid, "psql", "-X", "-qAt", "-v", "ON_ERROR_STOP=1",
            "-U", "grace", "-d", "gracedb", env=env, input=sql)
        uri = f"postgres://grace:{password}@{address}/gracedb?sslmode=disable"
        if tls_dir is not None:
            env["GRACE_CA_FILE"] = str(enable_tls(engine, cid, tls_dir, env))
            env["GRACE_DB_TEST_TLS_URL"] = f"postgres://grace:{password}@localhost:{port}/gracedb?sslmode=verify-full"
        else:
            env["GRACE_DB_TEST_PLAIN_URL"] = uri
        if "::1" in ports and ipv6_postgres_ready(ports["::1"]):
            env["GRACE_DB_TEST_IPV6_URL"] = f"postgres://grace:{password}@[::1]:{ports['::1']}/gracedb?sslmode=disable"
        else:
            print("  skipped PostgreSQL IPv6 (loopback forwarding unavailable)", flush=True)
        yield uri
    finally:
        run(engine, "rm", "-f", cid, env=env, stdout=subprocess.DEVNULL)


def enable_tls(engine, cid, tmp, env):
    """Install an ephemeral localhost test certificate in the disposable cluster."""
    cert = tmp / "server.crt"
    key = tmp / "server.key"
    run("openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256",
        "-nodes", "-days", "1", "-subj", "/CN=localhost", "-addext", "subjectAltName=DNS:localhost",
        "-keyout", key, "-out", cert, env=env, stderr=subprocess.PIPE)
    for src in (cert, key):
        run(engine, "exec", "-i", "-u", "postgres", cid, "sh", "-c",
            f'umask 077; cat > "$PGDATA/{src.name}"', env=env, input=src.read_text())
    run(engine, "exec", "-i", cid, "psql", "-X", "-qAt", "-v", "ON_ERROR_STOP=1",
        "-U", "grace", "-d", "gracedb", env=env, input="ALTER SYSTEM SET ssl = on; SELECT pg_reload_conf();")
    deadline = time.monotonic() + 10
    while True:
        ssl = run(engine, "exec", cid, "psql", "-X", "-qAt", "-U", "grace", "-d", "gracedb",
                  "-c", "SHOW ssl", env=env, stdout=subprocess.PIPE).stdout.strip()
        if ssl == "on":
            return cert
        if time.monotonic() > deadline:
            raise RuntimeError("PostgreSQL did not enable TLS")
        time.sleep(0.1)


def reference(db):
    # Compute expected values independently of all three database clients.
    sqlite = db == "sqlite"
    n = 100_000 if sqlite else 50_000
    rows = range(1, n + 1)
    payload = []
    for i in range(1, 10_001):
        score = i % 1000 * 0.1
        active = i % 3 != 0
        payload.append(dict(id=i, dept=i % 500, name=f"user_name_{i % 500}",
                            score=int(score) if score.is_integer() else score,
                            active=int(active) if sqlite else active))
    encoded = json.dumps(payload, separators=(",", ":"))
    top = []

    def point(i):
        return i + i % 500 + int(i % 3 != 0)

    if sqlite:
        for dept in range(500):
            group = range(dept or 500, n + 1, 500)
            top.extend(sorted(group, key=lambda i: (-(i % 1000), i))[:20])
        checks = [sum(map(point, rows)), 4 * sum(rows),
                  200 * sum(i % 500 for i in rows if i % 3), sum(top), 10 * len(encoded),
                  sum((j + 1) * (j * 7919 % n + 1) for j in range(n)),
                  sum((j + 1) * (j * 7919 % n) for j in range(n))]
    else:
        serial = sum(point(i * 7919 % n + 1) for i in range(10_000))
        checks = [serial] * 3 + [5 * sum(map(point, rows)), 5 * len(encoded)]
    return checks, top, encoded


def verify(db, output, expected):
    checks, top, encoded = expected
    header, *data = output.splitlines()
    client, _, actual = header.partition(" | chk=")
    if db == "sqlite":
        ids, export = data
        if json.loads(ids) != top:
            raise ValueError(f"{client.split()[0]} returned different ordered Top-K IDs")
    else:
        export, = data
    if export != encoded:
        rows = json.loads(export)
        for i, (row, want) in enumerate(zip(rows, json.loads(encoded)), 1):
            if row != want:
                raise ValueError(f"{db} JSON row {i} got {row!r}, expected {want!r}")
        raise ValueError(f"{db} JSON encoding differs ({len(rows)} rows, {len(export)} bytes)")
    if list(map(int, actual.split(","))) != checks:
        raise ValueError(f"{header} expected {checks}")
    return header


def build(tmp, env, args, databases, backend):
    # The compiler embeds std sources. Use a fresh cache and executable so a
    # stale bootstrap cannot accidentally benchmark the previous implementation.
    grace = tmp / "grace"
    bootstrap = env.get("GRACE_BIN", "./build/grace")
    run(bootstrap, "build", "compiler/main.grace", *backend, "--dev", "-o", grace, env=env)
    commands = {db: [] for db in databases}
    if args.tests_only:
        return grace, commands
    if not args.grace_only:
        run("bun", "--version", env=env)
        run("cargo", "--version", env=env)
        rust = tmp / "rust"
        shutil.copytree(HERE / "rust", rust, ignore=shutil.ignore_patterns("target"))
        run("cargo", "build", "--release", "--locked", "--quiet", "--manifest-path",
            rust / "Cargo.toml", "--target-dir", rust / "target", env=env)
    for db in databases:
        binary = f"{db}_bench"
        run(grace, "build", HERE / f"{binary}.grace", *backend, "--release", "-o", tmp / binary, env=env)
        commands[db].append([tmp / binary])
        if not args.grace_only:
            commands[db].extend([[rust / "target/release" / binary], ["bun", HERE / f"{binary}.ts"]])
    return grace, commands


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--backend", choices=["native"],
                        help="explicitly select the native backend for the compiler, tests and benchmarks")
    parser.add_argument("--rounds", type=int, default=1,
                        help="run each client N times in rotating order and report median timings")
    parser.add_argument("--test-tls", action="store_true", help="also check verified TLS with an ephemeral local certificate")
    parser.add_argument("--tests-only", action="store_true", help="run integration tests without timing")
    parser.add_argument("--sqlite-only", action="store_true", help="skip live PostgreSQL and its benchmark")
    parser.add_argument("--grace-only", action="store_true", help="omit Rust and Bun comparisons")
    parser.add_argument("--engine", choices=["podman", "docker"],
                        default="podman" if shutil.which("podman") else "docker")
    args = parser.parse_args()
    if args.test_tls and (args.sqlite_only or not shutil.which("openssl")):
        parser.error("--test-tls requires PostgreSQL and openssl")
    if args.rounds < 1:
        parser.error("--rounds must be positive")
    if not shutil.which("sqlite3"):
        parser.error("sqlite3 CLI is required for the file interoperability test")
    if not args.sqlite_only and not shutil.which(args.engine):
        parser.error(f"{args.engine} is required for live PostgreSQL")
    databases = ["sqlite"] if args.sqlite_only else ["sqlite", "pg"]
    with tempfile.TemporaryDirectory(prefix="grace-db-") as work:
        tmp = Path(work)
        env = dict(os.environ, GRACE_CACHE_DIR=str(tmp / "cache"), TMPDIR=work)
        for key in ("GRACE_DB_TEST_URL", "GRACE_DB_TEST_TLS_URL", "GRACE_DB_TEST_PLAIN_URL", "GRACE_DB_TEST_IPV6_URL"):
            env.pop(key, None)
        backend = ["--backend", args.backend] if args.backend else []
        grace, commands = build(tmp, env, args, databases, backend)
        server = nullcontext() if args.sqlite_only else postgres(args.engine, env, not args.tests_only, tmp if args.test_tls else None)
        with server as uri:
            if uri:
                env["GRACE_DB_TEST_URL"] = uri
            tests = run(grace, "test", "tests/db_tests.grace", *backend,
                        env=env, timeout=120, stdout=subprocess.PIPE)
            print(tests.stdout, end="", flush=True)
            required = ["verified sqlite3 interoperability"]
            if uri:
                required.append("verified live PostgreSQL")
            for marker in required:
                if marker not in tests.stdout:
                    raise RuntimeError(f"missing integration test output: {marker}")
            if args.tests_only:
                for suite in sorted((ROOT / "tests").glob("sqlite_*_tests.grace")):
                    run(grace, "test", suite, *backend, env=env, timeout=120)
            if uri:
                for suite in sorted((ROOT / "tests").glob("postgres_*_tests.grace")):
                    run(grace, "test", suite, *backend, env=env, timeout=120)
            if args.tests_only:
                return
            for db in databases:
                expected = reference(db)
                clients = commands[db]
                samples = {}
                for iteration in range(args.rounds):
                    shift = iteration % len(clients)
                    for cmd in clients[shift:] + clients[:shift]:
                        result = run(*cmd, env=env, timeout=180, stdout=subprocess.PIPE)
                        header = verify(db, result.stdout, expected)
                        print(header, flush=True)
                        client, *fields = header.partition(" | chk=")[0].split()
                        times = samples.setdefault(client, {})
                        for field in fields:
                            name, value = field.split("=")
                            times.setdefault(name, []).append(float(value))
                if args.rounds > 1:
                    for client, times in samples.items():
                        medians = [f"{k}={statistics.median(v):.3f}" for k, v in times.items()]
                        print(f"median({args.rounds}) {client}", *medians, flush=True)


if __name__ == "__main__":
    main()
