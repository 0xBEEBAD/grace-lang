// examples/effects_and_generators.grace — Custom one-shot `ctl` generators,
// structured early cancellation with LIFO `defer`, and `..` middleware handlers.

pub effect Yield[T] {
    ctl fn yield(value: T)
}

pub effect Log {
    sync fn info(msg: str)
}

pub fn range_evens(lo: u64, hi: u64) with Yield[u64] + Log {
    defer Log.info("cleanup")
    var n = lo
    while n <= hi {
        if n % 2 == 0 {
            Log.info("emitting $n")
            Yield.yield(n)
        }
        n += 1
    }
}

pub fn take_yields[T, effect e](
    limit: usize,
    body: fn() -> () with Yield[T] + e,
) -> Vec[T] with e {
    var out: Vec[T] = []
    if limit == 0 { return out }
    handle body() with Yield[T] {
        ctl yield(val) => {
            out.push(take val)
            if out.len() < limit {
                resume(())
            }
            // Dropping `resume` cleanly cancels `body` and triggers `defer Log.info("cleanup")`!
        }
    }
    out
}

pub handler Log.Prefixed(prefix: str) for Log with Log {
    sync fn info(msg: str) {
        Log.info("[$prefix] $msg")
    }
    ..
}

pub handler Log.Memory(mut lines: Vec[str]) for Log {
    sync fn info(msg: str) {
        lines.push(msg.to_owned())
    }
}

test "algebraic ctl generator cancels early and runs inner defer through middleware" {
    var logs: Vec[str] = []
    with Log.Memory(mut logs), Log.Prefixed("evens") {
        let first_three = take_yields(3) { range_evens(1, 100) }
        assert first_three == [2, 4, 6]
    }
    assert logs == [
        "[evens] emitting 2",
        "[evens] emitting 4",
        "[evens] emitting 6",
        "[evens] cleanup",
    ]
}
