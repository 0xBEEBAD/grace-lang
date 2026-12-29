// site/canvas.grace — Live HiDPI 2D Canvas Painters (Brand Icon, Arena Simulator & Effect Firewall)

use std.ui.{Color, UiCanvas}
use theme.*

pub fn draw_grace_icon(ctx: UiCanvas) {
    let w = ctx.width()
    let h = ctx.height()
    let sz = if w < h { w } else { h }
    let s = sz / 64.0
    let ox = (w - sz) * 0.5
    let oy = (h - sz) * 0.5

    // Great soaring upper wing
    ctx.begin_path()
    ctx.move_to(ox + 16.5 * s, oy + 9.0 * s)
    ctx.line_to(ox + 39.0 * s, oy + 27.0 * s)
    ctx.line_to(ox + 24.5 * s, oy + 36.0 * s)
    ctx.close_path()
    ctx.fill_path(c_ink())

    // Craned neck & downward-angled origami beak
    ctx.begin_path()
    ctx.move_to(ox + 40.5 * s, oy + 27.0 * s)
    ctx.line_to(ox + 48.0 * s, oy + 13.5 * s)
    ctx.line_to(ox + 57.5 * s, oy + 17.5 * s)
    ctx.line_to(ox + 49.0 * s, oy + 19.8 * s)
    ctx.line_to(ox + 44.2 * s, oy + 31.2 * s)
    ctx.close_path()
    ctx.fill_path(c_ink())

    // Vermilion folded origami chest & forward wing
    ctx.begin_path()
    ctx.move_to(ox + 26.0 * s, oy + 37.8 * s)
    ctx.line_to(ox + 43.2 * s, oy + 29.8 * s)
    ctx.line_to(ox + 49.5 * s, oy + 49.5 * s)
    ctx.line_to(ox + 31.8 * s, oy + 46.0 * s)
    ctx.close_path()
    ctx.fill_path(c_accent())

    // Lifted swept origami tail sail
    ctx.begin_path()
    ctx.move_to(ox + 6.5 * s, oy + 35.5 * s)
    ctx.line_to(ox + 23.8 * s, oy + 37.5 * s)
    ctx.line_to(ox + 29.8 * s, oy + 46.8 * s)
    ctx.close_path()
    ctx.fill_path(Color.hex(0xb8b4aa))
}

pub fn draw_arena_sim(ctx: UiCanvas, ac: i64, step: i64, cleared: bool) {
    let w = ctx.width()
    let h = ctx.height()
    ctx.clear(c_bg())

    if w < 680.0 {
        // Stacked mobile layout: Scoped Arena on top, Scattered Heap below
        let cell_slot = w / 12.0
        let cell_sz = clampf(10.0, cell_slot - 6.0, 28.0)
        let row_step = cell_sz + 8.0
        let sec2_y = 50.0 + 4.0 * row_step + 40.0

        ctx.fill_text_mono(0.0, 4.0, "SCOPED ARENA", 13.5, c_ink())
        ctx.fill_text_mono_right(w, 5.0, "135 ms · 9.8 MiB", 12.0, c_ok())
        ctx.line(0.0, 26.0, w, 26.0, 1.0, Color.hex(0x2a2a2a))

        var i: i64 = 0
        while i < 48 {
            let bx = ((i % 12) as f64) * cell_slot
            let by = 38.0 + ((i / 12) as f64) * row_step
            if i < ac { ctx.fill_rect(bx, by, cell_sz, cell_sz, c_ink()) }
            else { ctx.fill_rect(bx, by, cell_sz, cell_sz, Color.hex(0x151515)) }
            i += 1
        }
        let cidx = if ac < 48 { ac } else { 47 }
        ctx.fill_rect(((cidx % 12) as f64) * cell_slot, 38.0 + ((cidx / 12) as f64) * row_step, 3.0, cell_sz, c_accent())
        ctx.fill_text_mono(0.0, 38.0 + 4.0 * row_step + 6.0, "3-INSTR BUMP · O(1) SCOPE RESET", 11.5, c_ink3())

        ctx.fill_text_mono(0.0, sec2_y, "SCATTERED HEAP", 13.5, c_accent())
        ctx.fill_text_mono_right(w, sec2_y + 1.0, "533 ms · 17.8 MiB", 12.0, c_ink3())
        ctx.line(0.0, sec2_y + 22.0, w, sec2_y + 22.0, 1.0, Color.hex(0x2a2a2a))

        i = 0
        while i < 48 {
            let bx = ((i % 12) as f64) * cell_slot
            let by = sec2_y + 34.0 + ((i / 12) as f64) * row_step
            let h1 = ((i * 2654435761 + step * 40503 + 17) / 16) % 48
            let h2 = ((i * 1597334677 + step * 110351 + 91) / 32) % 48
            var st: i64 = 0
            if !cleared && h1 < (ac * 3) / 4 { st = 1 }
            else if h2 < (if cleared { 22 } else { 16 + (step % 8) }) { st = 2 }
            if st == 1 { ctx.fill_rect(bx, by, cell_sz, cell_sz, c_accent()) }
            else if st == 2 { ctx.stroke_rect(bx + 1.0, by + 1.0, cell_sz - 2.0, cell_sz - 2.0, 2.0, Color.hex(0x592018)) }
            else { ctx.fill_rect(bx, by, cell_sz, cell_sz, Color.hex(0x151515)) }
            i += 1
        }
        ctx.fill_text_mono(0.0, sec2_y + 34.0 + 4.0 * row_step + 6.0, "PER-NODE MALLOC/FREE · FRAGMENTATION", 11.5, c_ink3())
        return
    }

    let gap = clampf(32.0, w * 0.075, 84.0)
    let col_w = (w - gap) * 0.5
    let right_x = col_w + gap
    let cell_slot = col_w / 12.0
    let cell_sz = clampf(12.0, cell_slot - 10.0, 38.0)
    let row_step = cell_sz + 12.0

    // Left: Scoped Arena
    ctx.fill_text_mono(0.0, 4.0, "SCOPED ARENA", 18.0, c_ink())
    ctx.fill_text_mono_right(col_w, 6.0, "135 ms · 9.8 MiB", 16.0, c_ok())
    ctx.line(0.0, 34.0, col_w, 34.0, 1.0, Color.hex(0x2a2a2a))

    var i: i64 = 0
    while i < 48 {
        let bx = ((i % 12) as f64) * cell_slot
        let by = 54.0 + ((i / 12) as f64) * row_step
        if i < ac {
            ctx.fill_rect(bx, by, cell_sz, cell_sz, c_ink())
        } else {
            ctx.fill_rect(bx, by, cell_sz, cell_sz, Color.hex(0x151515))
        }
        i += 1
    }
    let cidx = if ac < 48 { ac } else { 47 }
    let cx = ((cidx % 12) as f64) * cell_slot
    let cy = 54.0 + ((cidx / 12) as f64) * row_step
    ctx.fill_rect(cx, cy, 4.0, cell_sz, c_accent())
    ctx.fill_text_mono(0.0, h - 22.0, "3-INSTR POINTER BUMP · O(1) SCOPE RESET", 14.0, c_ink3())

    // Right: Scattered Heap
    ctx.fill_text_mono(right_x, 4.0, "SCATTERED HEAP", 18.0, c_accent())
    ctx.fill_text_mono_right(w, 6.0, "533 ms · 17.8 MiB", 16.0, c_ink3())
    ctx.line(right_x, 34.0, w, 34.0, 1.0, Color.hex(0x2a2a2a))

    i = 0
    while i < 48 {
        let bx = right_x + ((i % 12) as f64) * cell_slot
        let by = 54.0 + ((i / 12) as f64) * row_step
        let h1 = ((i * 2654435761 + step * 40503 + 17) / 16) % 48
        let h2 = ((i * 1597334677 + step * 110351 + 91) / 32) % 48
        var st: i64 = 0
        if !cleared && h1 < (ac * 3) / 4 {
            st = 1
        } else if h2 < (if cleared { 22 } else { 16 + (step % 8) }) {
            st = 2
        }
        if st == 1 {
            ctx.fill_rect(bx, by, cell_sz, cell_sz, c_accent())
        } else if st == 2 {
            ctx.stroke_rect(bx + 1.0, by + 1.0, cell_sz - 2.0, cell_sz - 2.0, 2.0, Color.hex(0x592018))
        } else {
            ctx.fill_rect(bx, by, cell_sz, cell_sz, Color.hex(0x151515))
        }
        i += 1
    }
    ctx.fill_text_mono(right_x, h - 22.0, "PER-NODE MALLOC/FREE · FRAGMENTATION", 14.0, c_ink3())
}

fn draw_effect_row(ctx: UiCanvas, w: f64, y: f64, fn_name: str, req: str, ok: bool, pure: bool) {
    let col = if pure { c_ink() } else if ok { c_ok() } else { c_accent() }
    let line_col = if ok || pure { col } else { Color.hex(0x3d1612) }

    if w < 720.0 {
        ctx.fill_text_mono(0.0, y + 6.0, fn_name, 14.5, c_ink())
        if pure {
            ctx.fill_text_mono_right(w, y + 7.0, "PURE · 0 CAPS", 12.0, c_ink())
        } else if ok {
            ctx.fill_text_mono_right(w, y + 7.0, "CLEARED", 12.0, c_ok())
        } else {
            ctx.fill_text_mono_right(w, y + 7.0, "BLOCKED", 12.0, c_accent())
        }
        ctx.fill_text_mono(0.0, y + 30.0, req, 11.5, c_ink3())
        let lx1 = clampf(196.0, w * 0.62, w - 54.0)
        let lx2 = w - 6.0
        if lx2 > lx1 + 16.0 {
            let mx = (lx1 + lx2) * 0.5
            ctx.line(lx1, y + 37.0, lx2, y + 37.0, 2.0, line_col)
            ctx.fill_rect(mx - 4.0, y + 33.0, 8.0, 8.0, col)
        }
        ctx.line(0.0, y + 60.0, w, y + 60.0, 1.0, Color.hex(0x1c1c1c))
        return
    }

    let line_x1 = clampf(210.0, w * 0.235, 300.0)
    let line_x2 = clampf(line_x1 + 120.0, w * 0.66, w - 320.0)
    let mid_x = (line_x1 + line_x2) * 0.5

    ctx.fill_text_mono(0.0, y + 18.0, fn_name, 21.0, c_ink())
    ctx.fill_text_mono(line_x1, y + 6.0, req, 13.0, c_ink3())
    ctx.line(line_x1, y + 32.0, line_x2, y + 32.0, 2.0, line_col)
    ctx.fill_rect(mid_x - 6.0, y + 26.0, 12.0, 12.0, col)

    if pure {
        ctx.fill_text_mono_right(w, y + 20.0, "PURE · 0 CAPS", 17.0, c_ink())
    } else if ok {
        ctx.fill_text_mono_right(w, y + 20.0, "CLEARED", 17.0, c_ok())
    } else {
        ctx.fill_text_mono_right(w, y + 20.0, "BLOCKED · UNHANDLED_EFFECT", 17.0, c_accent())
    }
    ctx.line(0.0, y + 62.0, w, y + 62.0, 1.0, Color.hex(0x1c1c1c))
}

pub fn draw_effect_firewall(ctx: UiCanvas, mask: i64) {
    let w = ctx.width()
    ctx.clear(c_bg())
    let has_r = (mask & 1) != 0
    let has_w = (mask & 2) != 0
    let has_n = (mask & 4) != 0
    let has_t = (mask & 8) != 0
    let _ = has_t
    draw_effect_row(ctx, w, 6.0,   "sha256_bytes()", "with {}",                      true,           true)
    draw_effect_row(ctx, w, 74.0,  "fs_read_text()", "requires fs.Read",             has_r,          false)
    draw_effect_row(ctx, w, 142.0, "build_site()",   "requires fs.Read + fs.Write",  has_r && has_w, false)
    draw_effect_row(ctx, w, 210.0, "http_serve()",   "requires net.Listen",          has_n,          false)
}
