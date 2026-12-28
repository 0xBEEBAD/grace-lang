// site/islands/dbm_lab.grace
// Bold Swiss-grid DBM Static Bounds & Division-by-Zero Verifier Canvas on #050505.

// State slots:
//   0 = index i (-2..15)
//   1 = buffer length n (1..14)
//   2 = divisor d (-2..8)
//   3 = active step (0..4)

fn draw_dbm() -> i64 {
    let idx = wasm.state_get(0)
    let len = wasm.state_get(1)
    let div = wasm.state_get(2)
    let step = wasm.state_get(3)

    let bounds_ok = if idx >= 0 && idx < len { 1 } else { 0 }
    let div_ok = if div != 0 { 1 } else { 0 }
    let all_ok = if bounds_ok == 1 && div_ok == 1 { 1 } else { 0 }

    dom.set_i64("#dbm-i-val", idx)
    dom.set_i64("#dbm-n-val", len)
    dom.set_i64("#dbm-d-val", div)
    dom.set_class("[data-step='0']", "active", step == 0)
    dom.set_class("[data-step='1']", "active", step == 1)
    dom.set_class("[data-step='2']", "active", step == 2)
    dom.set_class("[data-step='3']", "active", step == 3)
    dom.set_class("[data-step='4']", "active", step == 4)

    if all_ok == 1 {
        dom.set_text("#dbm-caption", "PROVED STATICALLY — 0 <= i < n AND d != 0 · LLVM EMITS UNCHECKED GETELEMENTPTR INBOUNDS")
        dom.set_class("#dbm-caption", "bad", 0)
    } else if bounds_ok == 0 {
        dom.set_text("#dbm-caption", "REJECTED BEFORE CODEGEN — DBM COUNTEREXAMPLE PLACES i OUTSIDE [0..n)")
        dom.set_class("#dbm-caption", "bad", 1)
    } else {
        dom.set_text("#dbm-caption", "REJECTED BEFORE CODEGEN — DBM CANNOT PROVE DIVISOR d != 0")
        dom.set_class("#dbm-caption", "bad", 1)
    }

    let w: i64 = 1120
    let h: i64 = 256
    canvas.clear(w, h, "#050505")

    let ok_col = "#00e599"
    let bad_col = "#ff3b1f"

    // 14 crisp geometric slice cells across the full 1120px grid
    for k in 0..14 {
        let cx = k * 80
        let cy: i64 = 12
        let in_buf = if k < len { 1 } else { 0 }
        let is_cur = if k == idx { 1 } else { 0 }

        if is_cur == 1 && in_buf == 1 {
            canvas.rect(cx, cy, 72, 72, "#f5f3ee")
            canvas.rect(cx, cy, 72, 6, if all_ok == 1 { ok_col } else { bad_col })
            canvas.text(cx + 29, cy + 47, 24, "#050505", "i")
        } else if is_cur == 1 && in_buf == 0 {
            canvas.rect(cx, cy, 72, 72, bad_col)
            canvas.text(cx + 16, cy + 45, 20, "#050505", "OOB")
        } else if in_buf == 1 {
            canvas.stroke_rect(cx, cy, 72, 72, 2, "#3a3a3a")
            let tx = if k < 10 { cx + 30 } else { cx + 23 }
            canvas.text_i64(tx, cy + 44, 19, "#d4d1c9", k)
        } else {
            canvas.stroke_rect(cx, cy, 72, 72, 1, "#1c1c1c")
            let tx = if k < 10 { cx + 30 } else { cx + 23 }
            canvas.text_i64(tx, cy + 44, 19, "#484744", k)
        }
    }

    // Horizontal hairline + 3 oversized mathematical proof constraints
    canvas.line(0, 120, 1120, 120, 1, "#222222")

    let c1 = if idx >= 0 { 1 } else { 0 }
    let c2 = if idx < len { 1 } else { 0 }

    canvas.text(0,   174, 28, "#f5f3ee", "0 - i <= 0")
    canvas.text(0,   212, 15, if c1 == 1 { ok_col } else { bad_col }, if c1 == 1 { "PROVED · LOWER BOUND" } else { "VIOLATED · NEGATIVE INDEX" })

    canvas.text(400, 174, 28, "#f5f3ee", "i - n <= -1")
    canvas.text(400, 212, 15, if c2 == 1 { ok_col } else { bad_col }, if c2 == 1 { "PROVED · CHECK ELIDED" } else { "VIOLATED · OUT OF BOUNDS" })

    canvas.text(800, 174, 28, "#f5f3ee", "d != 0")
    canvas.text(800, 212, 15, if div_ok == 1 { ok_col } else { bad_col }, if div_ok == 1 { "PROVED · SDIV SAFE" } else { "VIOLATED · DIVIDE BY ZERO" })
    0
}

pub fn mount() -> i64 {
    wasm.state_set(0, 5)
    wasm.state_set(1, 11)
    wasm.state_set(2, 4)
    wasm.state_set(3, 0)
    draw_dbm()
    0
}

pub fn set_i(v: i64) -> i64 { wasm.state_set(0, v); wasm.state_set(3, 99); draw_dbm(); 0 }
pub fn set_n(v: i64) -> i64 { wasm.state_set(1, v); wasm.state_set(3, 99); draw_dbm(); 0 }
pub fn set_d(v: i64) -> i64 { wasm.state_set(2, v); wasm.state_set(3, 99); draw_dbm(); 0 }

pub fn preset(id: i64) -> i64 {
    wasm.state_set(3, id)
    if id == 0 { wasm.state_set(0, 5); wasm.state_set(1, 11); wasm.state_set(2, 4) }
    else if id == 1 { wasm.state_set(0, 10); wasm.state_set(1, 11); wasm.state_set(2, 4) }
    else if id == 2 { wasm.state_set(0, 11); wasm.state_set(1, 11); wasm.state_set(2, 4) }
    else if id == 3 { wasm.state_set(0, 3); wasm.state_set(1, 11); wasm.state_set(2, 0) }
    else { wasm.state_set(0, -1); wasm.state_set(1, 10); wasm.state_set(2, 2) }
    draw_dbm()
    0
}
