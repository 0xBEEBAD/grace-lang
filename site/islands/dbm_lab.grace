// site/islands/dbm_lab.grace
// Minimal frameless Corridor Airlock & DBM Bounds Proof Canvas directly on #090909.

// State slots:
//   0 = index i (-2..15)
//   1 = buffer length n (1..14)
//   2 = divisor d (-2..8)
//   3 = active step (0..4)
//   4 = uv_mode

fn draw_dbm() -> i64 {
    let idx = wasm.state_get(0)
    let len = wasm.state_get(1)
    let div = wasm.state_get(2)
    let step = wasm.state_get(3)
    let uv = wasm.state_get(4)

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
        dom.set_text("#dbm-caption", "proved statically: 0 <= i < n and d != 0. llvm emits unchecked getelementptr inbounds.")
        dom.set_class("#dbm-caption", "bad", 0)
    } else if bounds_ok == 0 {
        dom.set_text("#dbm-caption", "rejected before codegen: dbm counterexample places i outside [0..n).")
        dom.set_class("#dbm-caption", "bad", 1)
    } else {
        dom.set_text("#dbm-caption", "rejected before codegen: dbm cannot prove divisor d != 0.")
        dom.set_class("#dbm-caption", "bad", 1)
    }

    let w: i64 = 700
    let h: i64 = 166
    canvas.clear(w, h, if uv == 1 { "#080811" } else { "#090909" })

    let ok_col = if uv == 1 { "#34d99b" } else { "#e6a84c" }
    let bad_col = "#e03846"

    // Minimal row of 14 slice slots directly on the black void
    for k in 0..14 {
        let cx = k * 50
        let cy: i64 = 14
        let in_buf = if k < len { 1 } else { 0 }
        let is_cur = if k == idx { 1 } else { 0 }

        if is_cur == 1 && in_buf == 1 {
            canvas.glow(cx + 21, cy + 21, 36, 44, ok_col)
            canvas.rect(cx, cy, 42, 42, ok_col)
            canvas.text(cx + 16, cy + 26, 13, "#090909", "i")
        } else if is_cur == 1 && in_buf == 0 {
            canvas.glow(cx + 21, cy + 21, 40, 56, bad_col)
            canvas.rect(cx, cy, 42, 42, bad_col)
            canvas.text(cx + 9, cy + 26, 11, "#f4efe6", "oob")
        } else if in_buf == 1 {
            canvas.stroke_rect(cx, cy, 42, 42, 1, "#2f2d2a")
            canvas.text_i64(cx + 15, cy + 26, 11, "#9a958c", k)
        } else {
            canvas.stroke_rect(cx, cy, 42, 42, 1, "#171719")
            canvas.text_i64(cx + 15, cy + 26, 11, "#393836", k)
        }
    }

    // Three ultra-clean inline DBM proof inequalities below (zero heavy boxes!)
    canvas.line(0, 82, 700, 82, 1, "#1c1c20")

    let c1 = if idx >= 0 { 1 } else { 0 }
    let c2 = if idx < len { 1 } else { 0 }

    canvas.text(0,   112, 13, "#e8e3d8", "0 - i <= 0")
    canvas.text(0,   134, 11, if c1 == 1 { "#34d99b" } else { bad_col }, if c1 == 1 { "proved" } else { "violated" })

    canvas.text(240, 112, 13, "#e8e3d8", "i - n <= -1")
    canvas.text(240, 134, 11, if c2 == 1 { "#34d99b" } else { bad_col }, if c2 == 1 { "proved · check elided" } else { "violated · oob" })

    canvas.text(500, 112, 13, "#e8e3d8", "d != 0")
    canvas.text(500, 134, 11, if div_ok == 1 { "#34d99b" } else { bad_col }, if div_ok == 1 { "proved · sdiv safe" } else { "violated · div0" })
    0
}

pub fn mount() -> i64 {
    wasm.state_set(0, 5)
    wasm.state_set(1, 11)
    wasm.state_set(2, 4)
    wasm.state_set(3, 0)
    wasm.state_set(4, 0)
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

pub fn on_uv(on: i64) -> i64 { wasm.state_set(4, on); draw_dbm(); 0 }
