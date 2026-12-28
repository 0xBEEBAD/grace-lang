// site/islands/arena_sim.grace
// Frameless 60fps Scoped Arena vs Scattered Heap dot-matrix directly on #090909.

// State slots:
//   0 = arena_count (0..48), 1 = heap_ops, 2 = arena_ops
//   3 = auto_run, 4 = last_step_ms, 5 = rng, 6 = uv_mode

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
    let uv = wasm.state_get(6)
    let auto = wasm.state_get(3)

    dom.set_text("#sim-auto-btn", if auto == 1 { "pause" } else { "resume" })

    let w: i64 = 700
    let h: i64 = 186
    canvas.clear(w, h, if uv == 1 { "#080811" } else { "#090909" })

    let a_col = if uv == 1 { "#34d99b" } else { "#e6a84c" }

    // Left: Scoped Arena (no outer card box!)
    canvas.text(0, 14, 11, a_col, "scoped arena")
    canvas.text_right(316, 14, 11, "#6c6862", "135 ms · 9.8 MiB")
    canvas.line(0, 24, 316, 24, 1, "#202024")

    for i in 0..48 {
        let bx = (i % 12) * 26
        let by = 40 + (i / 12) * 28
        if i < ac {
            canvas.rect(bx, by, 18, 18, a_col)
        } else {
            canvas.rect(bx, by, 18, 18, "#161619")
        }
    }
    // Pointer bump cursor
    let cx = (if ac < 48 { ac % 12 } else { 11 }) * 26
    let cy = 40 + (if ac < 48 { ac / 12 } else { 3 }) * 28
    canvas.glow(cx + 2, cy + 9, 18, 55, "#34d99b")
    canvas.rect(cx, cy, 2, 18, "#ffffff")
    canvas.text(0, 174, 11, "#6c6862", "3-instr pointer bump · O(1) scope reset")

    // Right: Scattered Heap
    canvas.text(384, 14, 11, "#e04855", "scattered heap")
    canvas.text_right(700, 14, 11, "#6c6862", "533 ms · 17.8 MiB")
    canvas.line(384, 24, 700, 24, 1, "#202024")

    for i in 0..48 {
        let bx = 384 + (i % 12) * 26
        let by = 40 + (i / 12) * 28
        let st = mem.load(i)
        if st == 1 {
            canvas.rect(bx, by, 18, 18, "#c9303e")
        } else if st == 2 {
            canvas.stroke_rect(bx, by, 18, 18, 1, "#522127")
        } else {
            canvas.rect(bx, by, 18, 18, "#161619")
        }
    }
    canvas.text(384, 174, 11, "#6c6862", "per-node malloc/free · fragmentation")
    0
}

pub fn mount() -> i64 {
    wasm.state_set(0, 18)
    wasm.state_set(1, 54)
    wasm.state_set(2, 18)
    wasm.state_set(3, 1)
    wasm.state_set(4, 0)
    wasm.state_set(5, 918273)
    wasm.state_set(6, 0)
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
pub fn on_uv(on: i64) -> i64 { wasm.state_set(6, on); draw_sim(); 0 }
pub fn on_frame(now_ms: i64) -> i64 {
    if wasm.state_get(3) == 1 && now_ms - wasm.state_get(4) >= 480 {
        wasm.state_set(4, now_ms)
        alloc_burst()
        draw_sim()
    }
    0
}
