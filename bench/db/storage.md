# Durable SQLite file benchmark

Run `python3 bench/db/storage.py` from the repository root. Provide a working
`build/grace` (or set `GRACE_BIN`), Cargo, Bun and the sqlite3 CLI. Use a
disk-backed checkout. Temporary builds and databases live under `bench/db`
because system temporary directories can be RAM-backed. Grace and the existing
locked Rust crate build in release mode. Bun runs the TypeScript directly.

The default six rounds rotate the first client and alternate which journal
mode runs first. Use `--rounds 12` for a longer run. Each sample starts a new
process with a fresh SQLite CLI fixture of 2,048 integer pairs on 4 KiB pages.
There is one connection and no contention. The fixture warms the filesystem
cache. Each client sets and checks synchronous=FULL and verifies the journal mode.

- Setup includes opening the database, checking settings and preparing statements.
- Writes include 12 BEGIN/COMMIT transactions with 16 prepared primary-key updates
  each. Every update must affect one row.
- Reads include one transaction with 20,480 prepared primary-key lookups,
  ten permutations of the table. Each client sums the values.
- Finish includes closing the database and, in WAL mode, an explicit checkpoint
  before close. Grace retires the WAL and SQLite uses TRUNCATE.
- Total covers all four phases. Process also includes startup, output and
  teardown. Fixture creation, builds and independent checks are outside both.

After **every sample**, the runner rejects a nonempty leftover WAL and uses
sqlite3 to check journal mode, integrity and every ordered row against a Python
reference. Each transaction writes unique keys, so all 12 batches remain
observable at verification. The read checksum must match independently.
These checks establish final interoperability. They do not test power loss,
intermediate commit visibility or concurrent access.

## Resized records

Run `python3 bench/db/storage.py --resize` to repeat the workload on 65,536
rows. Each initial value is `2147483648 + id * 3`. Updating the same 192
distinct rows now shrinks the integer payload from six to two bytes.
Lookups still cover the first 2,048 IDs. The runner verifies every row,
including the remaining 63,488 outside the lookup range. Setup includes
opening the larger database and loading the initial snapshot in Grace.

## Interpreting results

Grace can append multiple verified transactions before checkpointing. The
finish column includes any remaining checkpoint work. Compare total time
alongside each phase because the engines schedule syncs differently. A warm
snapshot can make lookups much faster while durable writes still dominate
overall time. Compare repeated runs on the same disk and filesystem.
