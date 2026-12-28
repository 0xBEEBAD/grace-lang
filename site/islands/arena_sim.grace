// site/islands/arena_sim.grace
// Bold side-by-side Scoped Arena vs Scattered Heap matrix on #050505.

// State slots:
//   0 = arena_count (0..48), 1 = heap_ops, 2 = arena_ops
//   3 = auto_run, 4 = last_step_ms, 5 = rng

fn next_rand() -> i64 {
    var st = wasm.state_get(5)
    st = (st * 1103515245 + 12345) & 2147483647
    wasm.state_set(5, st)
    st
}

fn alloc_burst() -> i64 {
    var ac = wasm.state_get(0)
    if ac + 4 > 48 {
        ac = 0
        wasm.state_set(2, wasm.state_get(2) + 1)
        for i in 0..48 {
            if mem.load(i) == 1 {
                mem.store(i, if (next_rand() & 3) == 0 { 2 } else { 0 })
                wasm.state_set(1, wasm.state_get(1) + 1)
            }
        }
    } else {
        ac = ac + 4
        wasm.state_set(2, wasm.state_get(2) + 4)
        for k in 0..4 {
            mem.store((next_rand() + k * 7) % 48, 1)
            wasm.state_set(1, wasm.state_get(1) + 3)
        }
    }
    wasm.state_set(0, ac)
    0
}

fn draw_sim() -> i64 {
    let ac = wasm.state_get(0)
    let auto = wasm.state_get(3)

    dom.set_text("#sim-auto-btn", if auto == 1 { "pause" } else { "resume" })

    let w: i64 = 1120
    let h: i64 = 292
    canvas.clear(w, h, "#050505")

    // Left: Scoped Arena (0..518)
    canvas.text(0, 22, 18, "#f5f3ee", "SCOPED ARENA")
    canvas.text_right(518, 22, 16, "#00e599", "135 ms · 9.8 MiB")
    canvas.line(0, 36, 518, 36, 1, "#2a2a2a")

    for i in 0..48 {
        let bx = (i % 12) * 44
        let by = 56 + (i / 12) * 46
        if i < ac {
            canvas.rect(bx, by, 34, 34, "#f5f3ee")
        } else {
            canvas.rect(bx, by, 34, 34, "#151515")
        }
    }
    // Crisp vermilion pointer-bump cursor
    let cx = (if ac < 48 { ac % 12 } else { 11 }) * 44
    let cy = 56 + (if ac < 48 { ac / 12 } else { 3 }) * 46
    canvas.rect(cx, cy, 4, 34, "#ff3b1f")
    canvas.text(0, 274, 14, "#8c8982", "3-INSTR POINTER BUMP · O(1) SCOPE RESET")

    // Right: Scattered Heap (602..1120)
    canvas.text(602, 22, 18, "#ff3b1f", "SCATTERED HEAP")
    canvas.text_right(1120, 22, 16, "#8c8982", "533 ms · 17.8 MiB")
    canvas.line(602, 36, 1120, 36, 1, "#2a2a2a")

    for i in 0..48 {
        let bx = 602 + (i % 12) * 44
        let by = 56 + (i / 12) * 46
        let st = mem.load(i)
        if st == 1 {
            canvas.rect(bx, by, 34, 34, "#ff3b1f")
        } else if st == 2 {
            canvas.stroke_rect(bx, by, 34, 34, 2, "#592018")
        } else {
            canvas.rect(bx, by, 34, 34, "#151515")
        }
    }
    canvas.text(602, 274, 14, "#8c8982", "PER-NODE MALLOC/FREE · FRAGMENTATION")
    0
}

pub fn mount() -> i64 {
    wasm.state_set(0, 18)
    wasm.state_set(1, 54)
    wasm.state_set(2, 18)
    wasm.state_set(3, 1)
    wasm.state_set(4, 0)
    wasm.state_set(5, 918273)
    for i in 0..48 { mem.store(i, 0) }
    for i in 0..18 { mem.store((next_rand() + i * 5) % 48, 1) }
    draw_sim()
    0
}

pub fn step_alloc(arg: i64) -> i64 { let _ = arg; alloc_burst(); draw_sim(); 0 }
pub fn reset_scope(arg: i64) -> i64 {
    let _ = arg
    wasm.state_set(0, 0)
    for i in 0..48 { if mem.load(i) == 1 { mem.store(i, 2) } }
    draw_sim()
    0
}
pub fn toggle_auto(arg: i64) -> i64 {
    let _ = arg
    wasm.state_set(3, if wasm.state_get(3) == 1 { 0 } else { 1 })
    draw_sim()
    0
}
pub fn on_frame(now_ms: i64) -> i64 {
    if wasm.state_get(3) == 1 && now_ms - wasm.state_get(4) >= 480 {
        wasm.state_set(4, now_ms)
        alloc_burst()
        draw_sim()
    }
    0
}
