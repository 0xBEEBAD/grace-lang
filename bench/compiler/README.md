# Cold Grace builds

From the repository root, use Python 3.12+ and the toolchain needed by the
LLVM compiler. Run only trusted binaries and sources. The temporary directory
must allow executables.

```sh
python3 bench/compiler/cold_build.py --baseline build/grace-stdlib --current build/grace
```

Both sides run `build <entry> --release -o <output>` by default. Use
`--mode dev` for both development builds. A compiler that supports multiple
backends can be selected with `--baseline build/cross --baseline-backend llvm`.
The script snapshots the input binaries and prints their SHA-256 digests.

The default six rounds rotate the workloads and alternate which compiler
runs first. Each sample starts with a new working directory, home, temporary
directory, and empty Grace and XDG caches. Cache writes stay enabled and
ccache is disabled. Wall time covers process startup through linking and
compiler exit. It includes rebuilding the LLVM baseline's embedded C runtime.
The host page cache is left intact. Compare medians on an idle machine and
check the reported ranges for interference from other jobs.

Each build must pass its checks outside the timer before the script reports
its time. Use `--workloads hello toml` to skip the compiler workload.

| Workload | Source | Verification |
| --- | --- | --- |
| `hello` | One-line program | Exact greeting |
| `toml` | `examples/simd_toml_parser.grace` | Parser self-test, node count, node size and checksum |
| `compiler` | Common Grace compiler snapshot | Reject an undefined identifier, then build and run the TOML self-test with a separate cache |

Only the compiler workload uses `git archive`. It defaults to `c5e856da`,
a revision both compilers can build. The older LLVM compiler lacks
`std.thread`, which the newer compiler source imports. Use `--compiler-ref`
to select another locally available revision both support. The compiler
timing covers a single build of that revision.
