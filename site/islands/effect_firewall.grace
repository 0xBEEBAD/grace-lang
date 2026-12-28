// site/islands/effect_firewall.grace
// Bold Swiss-grid static algebraic effect capability firewall on #050505.

// State slots:
//   0 = cap_mask (bit0=fs.Read, bit1=fs.Write, bit2=net.Listen, bit3=time.Clock)

fn draw_line_row(y: i64, fn_name: str, req: str, ok: i64, pure: i64) -> i64 {
    let col = if pure == 1 { "#f5f3ee" } else if ok == 1 { "#00e599" } else { "#ff3b1f" }
    let line_col = if ok == 1 || pure == 1 { col } else { "#3d1612" }

    canvas.text(0, y + 36, 22, "#f5f3ee", fn_name)
    canvas.text(264, y + 18, 13, "#8c8982", req)
    canvas.line(264, y + 32, 740, y + 32, 2, line_col)
    canvas.rect(496, y + 26, 12, 12, col)

    if pure == 1 {
        canvas.text_right(1120, y + 36, 17, "#f5f3ee", "PURE · 0 CAPS")
    } else if ok == 1 {
        canvas.text_right(1120, y + 36, 17, "#00e599", "CLEARED")
    } else {
        canvas.text_right(1120, y + 36, 17, "#ff3b1f", "BLOCKED · UNHANDLED_EFFECT")
    }
    canvas.line(0, y + 62, 1120, y + 62, 1, "#1c1c1c")
    0
}

fn draw_board() -> i64 {
    let mask = wasm.state_get(0)

    let has_r = if (mask & 1) != 0 { 1 } else { 0 }
    let has_w = if (mask & 2) != 0 { 1 } else { 0 }
    let has_n = if (mask & 4) != 0 { 1 } else { 0 }
    let has_t = if (mask & 8) != 0 { 1 } else { 0 }

    dom.set_class("[data-cap='0']", "active", has_r == 1)
    dom.set_class("[data-cap='1']", "active", has_w == 1)
    dom.set_class("[data-cap='2']", "active", has_n == 1)
    dom.set_class("[data-cap='3']", "active", has_t == 1)

    let w: i64 = 1120
    let h: i64 = 284
    canvas.clear(w, h, "#050505")

    draw_line_row(6,   "sha256_bytes()",  "with {}",                     1, 1)
    draw_line_row(74,  "fs_read_text()",  "requires fs.Read",            has_r, 0)
    draw_line_row(142, "build_site()",    "requires fs.Read + fs.Write", if has_r == 1 && has_w == 1 { 1 } else { 0 }, 0)
    draw_line_row(210, "http_serve()",    "requires net.Listen",         has_n, 0)
    0
}

pub fn mount() -> i64 {
    wasm.state_set(0, 5)
    draw_board()
    0
}

pub fn toggle_cap(bit: i64) -> i64 {
    wasm.state_set(0, wasm.state_get(0) ^ (1 << bit))
    draw_board()
    0
}
