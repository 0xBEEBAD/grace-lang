// examples/concurrency_and_ui.grace — Native deterministic algebraic effects,
// attenuated capabilities, first-class storable closures, and reactive UI.

use std.fs
use std.net
use std.sync.{Channel, Shared, Mutex}
use std.task
use std.time.{Clock, Duration, ms}
use ui

// -----------------------------------------------------------------------------
// 1. Custom Algebraic Effect (`ctl` Generator) — Zero Special Language Syntax
// -----------------------------------------------------------------------------

pub effect Yield[T] {
    ctl fn yield(item: T)
}

pub fn fib_stream(limit: u64) with Yield[u64] {
    var a: u64 = 0
    var b: u64 = 1
    while a <= limit {
        Yield.yield(a)
        let next = a + b
        a = b
        b = next
    }
}

pub fn collect_yields[T, effect e](body: fn() -> () with Yield[T] + e) -> Vec[T] with e {
    var out: Vec[T] = []
    // Stateful handler directly captures `mut out` (impossible in Blood's `layer`!)
    handle body() with Yield[T] {
        ctl yield(item) => {
            out.push(take item)
            resume(())
        }
    }
    out
}

test "one-shot algebraic effect generator" {
    let nums = collect_yields() { fib_stream(21) }
    assert nums == [0, 1, 1, 2, 3, 5, 8, 13, 21]
}

// -----------------------------------------------------------------------------
// 2. Native Deterministic Concurrency (Identical in Native & Simulation!)
// -----------------------------------------------------------------------------

pub fn fetch_replica() -> str with task.Async + Clock {
    task.race(
        { task.sleep(40.ms); "primary" },
        { task.sleep(10.ms); "replica" },
    )
}

test "deterministic race runs at native compiled speed (no VM divergence)" {
    // Installs a native discrete-event handler for `Async` + `Clock` + `Random`.
    // Virtual time jumps straight to 10ms; primary is cancelled and its defers run!
    with task.deterministic(seed: 0) {
        let winner = fetch_replica()
        assert winner == "replica"
        assert Clock.now() == 10.ms
    }
}

// -----------------------------------------------------------------------------
// 3. Automatic RAII on Shared / Mutex / Channel (No manual `.release(move x)`!)
// -----------------------------------------------------------------------------

pub fn parallel_work(items: [u64]) -> u64 with task.Async {
    // Ordinary owned types: auto-close & auto-release via Drop!
    let (tx, rx) = Channel.bounded[u64](16)
    let total = Shared.new(Mutex.new(0u64))

    task.scope { s =>
        // Producer task takes cloned sender; when it exits, sender drops & closes channel
        let tx_bg = tx.clone()
        let prod = s.spawn {
            for x in items {
                if tx_bg.send(x * 2) is .Err(_) { break }
            }
        }
        drop(take tx) // close our local copy so rx sees EOF once producer finishes

        // Consumer pulls lazily; cancellation wakes `rx.recv()` uniformly
        while rx.recv() is .Some(val) {
            total.with_lock { mut sum => sum += val }
        }
        prod.join() // `Task` is `must`, so joining (or explicit `cancel`) is enforced!
    }

    total.with_lock { sum => sum }
}

// -----------------------------------------------------------------------------
// 4. Attenuated Object Capabilities (Fine-Grained Least Privilege)
// -----------------------------------------------------------------------------

pub fn sync_exports() with fs.Read + fs.Write + net.Http + task.Async throws net.HttpError | fs.IoError {
    // Restrict third-party plugin to ONLY one read-only directory and one HTTPS host!
    with fs.scoped_dir("/srv/public", mode: .ReadOnly),
         net.allow_hosts(["api.partner.example:443"])
    {
        let body = fs.read_text("manifest.json")?
        let _resp = net.post("https://api.partner.example/sync", body)?
    }
}

// -----------------------------------------------------------------------------
// 5. First-Class Storable Closures & `dyn Trait` (Clean Reactive UI)
// -----------------------------------------------------------------------------

pub struct Button {
    pub label: str
    pub on_click: own mut fn() -> ()      // first-class storable capturing closure!
}

pub fn checklist_app() -> ui.App {
    let items = ["Tests pass", "Changelog written", "Version updated", "Docs reviewed"]
    var done = [true, true, true, false]
    var published = false

    ui.app("Release checklist", width: 400, height: 350) { mut v =>
        let completed = done.iter().filter { ok => ok }.count()

        v.col(gap: 20, pad: 28) { mut v =>
            v.row(align: .Center) { mut v =>
                v.text("Release checklist", size: 20, weight: .Semibold)
                v.spacer()
                v.text("$completed of ${items.len()}", tone: .Muted)
            }
            v.progress_bar(value: f32.from(completed) / 4.0)

            v.card { mut v =>
                for (i, label) in items.iter().enumerate() {
                    if i > 0 { v.divider() }
                    // Direct capturing closure — no boilerplate `Msg` enum required!
                    v.switch(label, checked: done[i]) {
                        done[i] = !done[i]
                        published = false
                    }
                }
            }

            v.button(
                label: if published { "Published" } else { "Publish" },
                disabled: completed < 4 || published,
                on_click: { published = true },
            )
        }
    }
}
