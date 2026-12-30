# Database benchmarks

[Six-round local results](results.md) cover in-memory SQLite, durable SQLite and PostgreSQL.

Run from the repository root with a Grace bootstrap that supports direct native
builds. The default bootstrap is `./build/grace`. Set `GRACE_BIN` to use another
executable. The runner rebuilds the compiler with `--dev` in a temporary directory
with a fresh Grace cache so the compiler embeds the current standard library.

```sh
python3 bench/db/run.py --rounds 6
GRACE_BIN=grace python3 bench/db/run.py --backend native --tests-only
python3 bench/db/run.py --sqlite-only --grace-only
```

| Option | Effect |
| --- | --- |
| `--rounds N` | Run N fresh client processes per implementation and database. The default is one. Choose a multiple of three to balance starting positions. |
| `--backend native` | Pass the native backend explicitly to the compiler rebuild, tests and Grace benchmarks. Omit it to use compiler defaults. |
| `--tests-only` | Run the Grace integration tests and stop before building or timing benchmark programs. |
| `--grace-only` | Time only Grace. Skip the Rust and Bun dependencies. |
| `--test-tls` | Use the OpenSSL CLI to create a temporary test certificate and verify Grace TLS on the disposable PostgreSQL server. Run without this flag to test rejection of plaintext fallback. Timed queries still use plain loopback. |
| `--sqlite-only` | Skip the container, live PostgreSQL test and PostgreSQL timings. The loopback protocol tests still run. |
| `--engine docker` or `--engine podman` | Choose the container engine. The default is Podman if installed, otherwise Docker. |

The second command uses a `grace` executable on `PATH`. All modes require
Python 3, the bootstrap and the `sqlite3` CLI. The full
comparison also needs Bun, Rust with Cargo and a C toolchain for the SQLite
bundled by `rusqlite`. Cargo builds both Rust binaries with `--release --locked`
even in SQLite-only mode. Live PostgreSQL needs a working container engine.
The first run may download Rust dependencies and `postgres:17-alpine`.

## Isolation and tests

The runner clears any inherited `GRACE_DB_TEST_URL`. For PostgreSQL it starts a
disposable server with a temporary in-memory data directory, a random password
and an ephemeral port on `127.0.0.1`. If IPv6 loopback and container port
forwarding are available, a second ephemeral port on `::1` exercises IPv6
connections, including host selection and failover. Timed clients use
IPv4 with `sslmode=disable`.
The runner removes its container and temporary build directory on exit.

Before timing anything, the runner executes [db_tests.grace](../../tests/db_tests.grace)
and requires the SQLite CLI interoperability check to pass. With the container
enabled it also requires the live test, which uses a temporary table and exercises
COPY, binary queries, JSON, pipelines, cursors and error recovery.
Every `tests/postgres_*_tests.grace` suite runs against the same disposable
server, including tests for pool ownership, parameter binding and data types.
With `--tests-only`, the runner also executes every `tests/sqlite_*_tests.grace`
suite. Run `python3 tests/sqlite_concurrency.py --kill-during-write` separately
on Linux to check lock contention and recovery from an interrupted write.

For SQLite file-backed timings, run `python3 bench/db/storage.py`. The
[storage benchmark](storage.md) measures durable writes, reads and checkpoints
separately and verifies every final row with the SQLite CLI. Pass `--resize`
to exercise shrinking records on the larger file fixture.
Running `grace test tests/db_tests.grace` directly skips CLI interoperability
if `sqlite3` is missing and uses a live server only if you set
`GRACE_DB_TEST_URL`. The separate
`grace test tests/sqlite_integrity_tests.grace` suite covers malformed files,
rollback and unsupported schemas.

## Reading the output

Each client prints **elapsed milliseconds for the entire workload** in each
`*_ms` field. Lower is faster. The runner prints the timing line only after its
checks pass. Each database starts with Grace, Rust and Bun in that order. Each round
rotates the starting client and rechecks results before reporting timings. Grace uses `--release`, Rust uses its release profile and Bun runs
TypeScript directly. Startup, creating the schema, checking the exported data
and printing results are outside the timers. The timed loops include binding,
query execution, reading results, accumulating checksums and, for JSON, encoding
and counting bytes.

With multiple rounds, the runner reports the median for each timing field.
All clients share the same server fixture across rounds. Server and OS caches,
scheduling, JIT warmup and machine load can change results. The runner does
not measure memory use or individual query latency distributions.
Record the host, compiler and client versions and repeat the run before drawing
performance conclusions.

### SQLite

Each client creates its own in-memory table with an integer primary key and a
department index. Grace uses the SQL engine in `std.sqlite`, Rust uses
`rusqlite` with bundled SQLite and Bun uses `bun:sqlite`. Their query planners,
SQL coverage and result representations differ. This workload measures a shared
subset of SQL in memory. It excludes file rewrites, durable commits, crash
recovery and competing writers. See the [database guide](../../docs/guide-databases.md)
for Grace's file and SQL limits.

| Field | Timed work |
| --- | --- |
| `insert_ms` | Insert 100,000 rows with a prepared statement in one transaction, including begin and commit. The 500 names are built in advance. |
| `pk_ms` | Look up 100,000 primary keys in a fixed permutation. |
| `idx_ms` | Look up 2,000 departments with 200 matches each. Sum the returned IDs. |
| `agg_ms` | Run 200 sums of `dept` over active rows. |
| `ord_ms` | For each of 500 departments, collect the first 20 IDs by `score DESC, id ASC`. The ID breaks ties among 100 top scorers. |
| `json_ms` | Export all five columns of the first 10,000 rows in ID order ten times. |
| `sparse_insert_ms` | Insert 100,000 rows in a second table using alternating negative and positive primary keys spaced by 7,919. |
| `sparse_lookup_ms` | Probe all 100,000 sparse keys in a fixed permutation. A position-weighted checksum checks the returned values. |

The composite-key tests use a third table with `PRIMARY KEY(a,b)`.
`pair_insert_ms` inserts 100,000 rows in one transaction, with 100 distinct
first components and 1,000 second components. `pair_lookup_ms` looks up all
100,000 pairs in a fixed permutation and checks a position-weighted sum.

The SQLite statements are prepared before timing. There is no separate warmup
pass. Grace uses `step()` for point, index and aggregate reads and `all()` for
the ordered results. Rust iterates rows and Bun reads arrays.

### PostgreSQL

All clients share the same [50,000-row fixture](fixture.sql), loaded and
analyzed before timing. Each uses a single connection. Grace uses
`std.postgres`, Rust uses `tokio-postgres` on a single-thread runtime and Bun
uses `SQL` with `max: 1`. The serial, scalar batch, full read and export queries
each run once before their timers start. The four-column batch reuses the
serial query.

| Field | Timed work |
| --- | --- |
| `serial_ms` | Run 10,000 consecutive four-column point queries. |
| `pipe1_ms` | Send the same 10,000 lookups in groups of 100. The server computes one integer per key. |
| `pipe4_ms` | Repeat with four columns and compute the checksum in the client. |
| `wide_ms` | Read all five columns of all 50,000 rows five times. The checksum uses ID, department and active status. |
| `json_ms` | Export all five columns of the first 10,000 rows in ID order five times. |
| `insert_ms` | Generate values and execute 100 parameterized INSERTs of 500 rows each into a session-local table, with 2,500 parameters per statement. |
| `copy_ms` | Grace and Rust only. After truncating the same indexed table, open a binary COPY stream, generate and write all 50,000 rows, then wait for the server count. Both clients verify every field against the fixture after timing. Bun has no entry in this comparison. |
| `copy_out_ms` | Grace and Rust only. Export the 50,000 inserted rows as a binary COPY stream, consume every record with typed readers, and verify row count plus the ID, department and active checksum. |

Grace queues bound statements in `PgPipeline`, Rust uses `try_join_all` and Bun
uses `Promise.all`. Matching batch sizes do not guarantee identical wire formats,
round trips or decoding work. The insert SQL is generated before timing. Grace
and Rust prepare it explicitly, while Bun calls `sql.unsafe` with bound values.
Each client checks all 50,000 inserted rows by joining on all five columns after
timing. The comparison omits
TLS, connection setup, pooling, remote network latency and durable storage.

## Correctness checks

The Python runner computes five reference checksums independently. The columns
below match the order of the numbers after `chk=` on each timing line.

| Database | Point | Index or scalar batch | Sum or four-column batch | Ordered IDs or full reads | Total JSON bytes |
| --- | ---: | ---: | ---: | ---: | ---: |
| SQLite | 5025066667 | 20000200000 | 3326633400 | 102495000 | 7398250 |
| PostgreSQL | 252416668 | 252416668 | 252416668 | 6312666670 | 3865790 |

The runner also checks all 10,000 SQLite IDs in order and compares the final
timed JSON export from each program byte for byte with its reference. For
earlier exports it checks the cumulative length only. All clients compute
scores as `(id % 1000) * 0.1` in binary64. The fixture casts the multiplier before
multiplication. Integral scores omit the trailing `.0`. SQLite exports active
flags as integers and PostgreSQL exports booleans. Grace calls statement
`to_json()`, Rust builds typed rows for `serde_json` and Bun calls
`JSON.stringify` on row objects.
