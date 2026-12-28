# 4. Algebraic Effects & Capabilities

In Grace, functions are **pure by default**. Any function that reads files, writes disk, listens on a TCP socket, or reads the wall clock must declare those capabilities in its `with` row.

## Zero Ambient Authority

If a function performs I/O without declaring the required capability, compilation fails immediately with `error[unhandled_effect]`:

```grace
use std.fs

// Explicit capability row: callers can see this reads disk, and NEVER writes it!
fn load_config(path: str) -> str with fs.Read {
    fs.read_text(path)
}

// Combining multiple capabilities uses `+`
fn copy_backup(src: str, dst: str) -> bool with fs.Read + fs.Write {
    let data = fs.read_text(src)
    fs.write_text(dst, data)
}

// `main` and `test "..."` blocks have top-level host capabilities
fn main() -> i64 {
    let _ = load_config("package.grace")
    0
}
```

> Why this matters: A third-party parser or template helper with no `with` clause is statically guaranteed to be unable to exfiltrate files or open sockets.

### Common Standard Library Capabilities

| Effect | Granted Operations |
|---|---|
| `fs.Read` | `fs.read_text`, `fs.read_bytes`, `fs.read_lines`, `fs.exists`, `fs.list_dir`, `fs.walk_dir` |
| `fs.Write` | `fs.write_text`, `fs.write_bytes`, `fs.append_text`, `fs.mkdir_all`, `fs.remove`, `fs.rename` |
| `net.Listen` | `HttpServer.listen`, `HttpServer.listen_host`, `HttpServer.start_bg`, `http.serve_dir` |
| `net.Http` | `http.get`, `http.post`, `http.post_json`, `http.request` |
| `Clock` | `Clock.now()` |
| `IO` / `All` | Broad capability row when orchestrating multiple side effects |

## Declaring Custom Effects

Define domain-specific effects with `effect` and require them on functions using `with`:

```grace
pub effect Metrics {
    fn record(name: str, val: i64)
}

pub effect AuditLog {
    fn write_entry(msg: str)
}
```

## Deterministic Concurrency (`task.deterministic`)

One of the highest-leverage uses of algebraic effects is **deterministic simulation testing**. Swap real wall clocks and OS scheduling for a seeded virtual-time scheduler using `with task.deterministic(seed) { ... }`:

```grace
fn query_fastest() -> i64 {
    with task.deterministic(42) {
        task.race(
            || {
                task.sleep(25.ms)
                1 // slow replica
            },
            || {
                task.sleep(4.ms)
                2 // fast replica
            },
        )
    }
}

fn main() -> i64 {
    // Runs in virtual time (~0.001ms wall clock), 100% reproducible!
    assert query_fastest() == 2
    0
}
```

Instead of sleeping 25 real milliseconds or fighting flaky CI timing bugs, 1,000 simulated concurrent races complete natively in ~1.5 ms with bit-for-bit identical outcomes on every machine.

## Auditing Capabilities with `grace audit`

Run `grace audit <file>` to print an inventory of all declared effects, capability-using functions, and any `extern` FFI boundaries in a project:

```bash
grace audit examples/web_api_server.grace
```
