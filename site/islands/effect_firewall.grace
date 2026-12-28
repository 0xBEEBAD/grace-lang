// site/islands/effect_firewall.grace
// Frameless minimal static capability lines directly on #090909 (no heavy boxes).

// State slots:
//   0 = cap_mask (bit0=fs.Read, bit1=fs.Write, bit2=net.Listen, bit3=time.Clock)
//   1 = uv_mode

fn draw_line_row(y: i64, fn_name: str, req: str, ok: i64, pure: i64, uv: i64) -> i64 {
    let ok_col = if uv == 1 { "#34d99b" } else { "#e6a84c" }
    let col = if pure == 1 { ok_col } else if ok == 1 { "#34d99b" } else { "#e03846" }

    canvas.text(0, y + 14, 13, "#e8e3d8", fn_name)
    canvas.line(184, y + 10, 488, y + 10, 1, if ok == 1 || pure == 1 { col } else { "#4a1c22" })
    canvas.circle(336, y + 10, 4, col)
    if ok == 0 && pure == 0 {
        canvas.glow(336, y + 10, 18, 50, "#e03846")
    }
    canvas.text(204, y + 4, 10, "#6c6862", req)

    if pure == 1 {
        canvas.text_right(700, y + 14, 12, ok_col, "pure · 0 caps")
    } else if ok == 1 {
        canvas.text_right(700, y + 14, 12, "#34d99b", "cleared")
    } else {
        canvas.text_right(700, y + 14, 12, "#e04855", "blocked · unhandled_effect")
    }
    canvas.line(0, y + 32, 700, y + 32, 1, "#161618")
    0
}

fn draw_board() -> i64 {
    let mask = wasm.state_get(0)
    let uv = wasm.state_get(1)

    let has_r = if (mask & 1) != 0 { 1 } else { 0 }
    let has_w = if (mask & 2) != 0 { 1 } else { 0 }
    let has_n = if (mask & 4) != 0 { 1 } else { 0 }
    let has_t = if (mask & 8) != 0 { 1 } else { 0 }

    dom.set_class("[data-cap='0']", "active", has_r == 1)
    dom.set_class("[data-cap='1']", "active", has_w == 1)
    dom.set_class("[data-cap='2']", "active", has_n == 1)
    dom.set_class("[data-cap='3']", "active", has_t == 1)

    let w: i64 = 700
    let h: i64 = 172
    canvas.clear(w, h, if uv == 1 { "#080811" } else { "#090909" })

    draw_line_row(6,   "sha256_bytes()",  "with {}",                  1, 1, uv)
    draw_line_row(46,  "fs_read_text()",  "requires fs.Read",         has_r, 0, uv)
    draw_line_row(86,  "build_site()",    "requires fs.Read+Write",   if has_r == 1 && has_w == 1 { 1 } else { 0 }, 0, uv)
    draw_line_row(126, "http_serve()",    "requires net.Listen",      has_n, 0, uv)
    0
}

pub fn mount() -> i64 {
    wasm.state_set(0, 5)
    wasm.state_set(1, 0)
    draw_board()
    0
}

pub fn toggle_cap(bit: i64) -> i64 {
    wasm.state_set(0, wasm.state_get(0) ^ (1 << bit))
    draw_board()
    0
}

pub fn on_uv(on: i64) -> i64 { wasm.state_set(1, on); draw_board(); 0 }
