# Local database timings

Median milliseconds from six rotating rounds on Linux x64, AMD Ryzen 7
9700X, Btrfs. Grace 0.2.17 native release, rustc 1.100.1 with rusqlite 0.32.1
and tokio-postgres 0.7.19, Bun 1.5.0, PostgreSQL 17.12 and SQLite CLI 3.54.1.
Lower times mean faster completion. These measurements cover the specific
[workloads](README.md) on this machine. Small gaps can change between runs.

Run from the repository root with a bootstrapped Grace compiler.

```sh
python3 bench/db/run.py --rounds 6
python3 bench/db/storage.py --rounds 6
```

## In-memory SQLite and local PostgreSQL

Every timed client passed the independent checksum, ordered ID and JSON
checks applicable to its workload. PostgreSQL used loopback, temporary server
storage and no TLS. The insert and binary COPY tests independently checked
the final 50,000 rows against the fixture. Binary exports checked all row counts
and the same checksum as the wide result set. The Bun client ran only the
parameterized insert test for bulk loading.

| Workload | Grace | Rust | Bun |
| --- | ---: | ---: | ---: |
| SQLite Insert | 23.210 | 45.450 | 52.595 |
| SQLite Primary key | 3.350 | 30.250 | 37.540 |
| SQLite Secondary index | 10.680 | 57.645 | 61.165 |
| SQLite Aggregate | 52.620 | 332.990 | 356.775 |
| SQLite Ordered rows | 7.625 | 16.395 | 16.835 |
| SQLite JSON | 9.085 | 15.440 | 12.120 |
| SQLite Sparse insert | 15.560 | 22.630 | 25.580 |
| SQLite Sparse lookup | 2.550 | 29.255 | 37.080 |
| SQLite Composite insert | 24.390 | 40.745 | 46.815 |
| SQLite Composite lookup | 7.375 | 55.490 | 61.375 |
| PostgreSQL Serial | 158.265 | 175.805 | 188.850 |
| PostgreSQL Scalar pipeline | 50.135 | 68.905 | 77.230 |
| PostgreSQL Four-column pipeline | 49.880 | 65.930 | 73.485 |
| PostgreSQL Wide results | 30.280 | 33.905 | 33.480 |
| PostgreSQL JSON | 7.870 | 11.735 | 15.115 |
| PostgreSQL Batched INSERT | 53.185 | 53.395 | 59.835 |
| PostgreSQL Binary COPY import | 21.895 | 21.795 | — |
| PostgreSQL Binary COPY export | 6.550 | 6.530 | — |

## SQLite files

The [storage protocol](storage.md) uses FULL sync, 12 commits and 20,480
warm reads inside one transaction. Each sample passed the CLI integrity
check and exact row comparison. Total includes setup, writes, reads,
checkpoint and close. Each column is an independent median. Write times varied
substantially between rounds. The ranges below include every sample.

| Journal | Client | Setup | Writes | Reads | Finish | Total | Process | Write range |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| DELETE | Grace | 0.1467 | 85.4553 | 0.3001 | 0.0003 | 85.9194 | 86.2401 | 83.47–89.47 |
| DELETE | Rust | 0.2179 | 118.5178 | 3.1583 | 0.0176 | 121.8527 | 122.6437 | 114.13–123.04 |
| DELETE | Bun | 0.4774 | 117.9526 | 3.9998 | 0.0794 | 122.4861 | 126.5318 | 113.54–126.52 |
| WAL | Grace | 0.1552 | 32.7872 | 0.2904 | 2.7351 | 36.0069 | 36.3520 | 32.29–35.43 |
| WAL | Rust | 0.3125 | 32.8978 | 2.9865 | 2.9417 | 39.2948 | 40.0174 | 29.49–34.73 |
| WAL | Bun | 0.5756 | 34.1810 | 4.0008 | 2.9425 | 41.9439 | 45.9253 | 31.32–36.41 |

### Resized records

Run `python3 bench/db/storage.py --resize --rounds 6`. Each client updates
192 values on a 65,536-row fixture, reducing the stored integers from six
bytes to two. As in the smaller fixture, setup includes opening the file.
Grace loads the database into memory at open. The runner checks every
row with SQLite after each sample.

| Journal | Client | Setup | Writes | Reads | Finish | Total | Process | Write range |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| DELETE | Grace | 1.2068 | 91.0841 | 0.2993 | 0.0003 | 92.5992 | 93.1742 | 90.16–94.05 |
| DELETE | Rust | 0.2110 | 122.5809 | 3.2502 | 0.0160 | 126.2242 | 127.2056 | 117.64–125.70 |
| DELETE | Bun | 0.4821 | 121.6613 | 4.2438 | 0.0932 | 126.4973 | 130.6272 | 120.17–127.31 |
| WAL | Grace | 1.1850 | 35.8435 | 0.2899 | 2.7630 | 40.2525 | 40.8661 | 31.97–38.94 |
| WAL | Rust | 0.3302 | 34.9107 | 3.1759 | 2.8770 | 41.2961 | 42.2142 | 30.56–39.43 |
| WAL | Bun | 0.5564 | 36.3094 | 4.0252 | 3.1122 | 43.7911 | 47.7171 | 32.85–39.10 |
