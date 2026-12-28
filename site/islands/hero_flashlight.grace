// site/islands/hero_flashlight.grace
// Minimalist Grace Ashcroft atmospheric flashlight field (Wasm32, zero text clutter).
// Pure #090909 void + subtle volumetric tungsten beam (or 365nm UV in UV mode) + slow dust motes.

// State slots:
//   0 = target_x, 1 = target_y, 2 = cur_x, 3 = cur_y
//   4 = has_pointer, 5 = uv_mode, 6 = pulse, 7 = tick

fn dist2(x1: i64, y1: i64, x2: i64, y2: i64) -> i64 {
    let dx = x1 - x2
    let dy = y1 - y2
    dx * dx + dy * dy
}

fn draw_scene() -> i64 {
    let w: i64 = 1280
    let h: i64 = 680
    let lx = wasm.state_get(2)
    let ly = wasm.state_get(3)
    let uv = wasm.state_get(5)
    let pulse = wasm.state_get(6)
    let tick = wasm.state_get(7)

    // Seamless void matching page background (#090909 / #080811 in UV)
    canvas.clear(w, h, if uv == 1 { "#080811" } else { "#090909" })

    // Subtle volumetric light cone — atmospheric, never busy
    let outer_r = 380 + pulse * 2
    let mid_r = 190 + pulse
    if uv == 1 {
        canvas.glow(lx, ly, outer_r + 60, 28, "#5c45d6")
        canvas.glow(lx, ly, mid_r + 20, 30, "#2fd199")
    } else {
        canvas.glow(lx, ly, outer_r, 20, "#d4943a")
        canvas.glow(lx, ly, mid_r, 24, "#f5cc82")
    }

    // Sparse, quiet architectural tick marks revealed ONLY inside the beam
    let mark_col = if uv == 1 { "#2fd199" } else { "#6b5738" }
    for gx in 1..12 {
        for gy in 1..6 {
            let mx = gx * 110
            let my = gy * 110
            if dist2(mx, my, lx, ly) < 78000 {
                canvas.line(mx - 4, my, mx + 4, my, 1, mark_col)
                canvas.line(mx, my - 4, mx, my + 4, 1, mark_col)
            }
        }
    }

    // Slow drifting dust motes catching light inside the cone
    for i in 0..22 {
        let px = ((i * 211 + (tick / 2) * (1 + (i & 1))) % 1220) + 30
        let py = ((i * 139 + (tick / 3) * (1 + (i % 3))) % 620) + 30
        let d2 = dist2(px, py, lx, ly)
        if d2 < 85000 {
            let col = if uv == 1 {
                if d2 < 26000 { "#8efad4" } else { "#4d4685" }
            } else {
                if d2 < 26000 { "#f7dba5" } else { "#6b5a40" }
            }
            canvas.circle(px, py, 1 + (i & 1), col)
        }
    }

    // In UV mode only: whisper-quiet hidden Ashcroft inscription in far right void
    if uv == 1 {
        canvas.text_right(w - 36, h - 32, 11, "#2fd199", "case 09 · wrenwood · 0 <= i < n · proved")
    }
    0
}

pub fn mount() -> i64 {
    wasm.state_set(0, 920)
    wasm.state_set(1, 250)
    wasm.state_set(2, 920)
    wasm.state_set(3, 250)
    wasm.state_set(4, 0)
    wasm.state_set(5, 0)
    wasm.state_set(6, 0)
    wasm.state_set(7, 0)
    draw_scene()
    0
}

pub fn on_pointer(x: i64, y: i64) -> i64 {
    wasm.state_set(0, x)
    wasm.state_set(1, y)
    wasm.state_set(4, 1)
    0
}

pub fn on_down(x: i64, y: i64) -> i64 {
    wasm.state_set(0, x)
    wasm.state_set(1, y)
    wasm.state_set(4, 1)
    wasm.state_set(6, 70)
    draw_scene()
    0
}

pub fn on_uv(on: i64) -> i64 {
    wasm.state_set(5, on)
    draw_scene()
    0
}

pub fn on_frame(now_ms: i64) -> i64 {
    let tick = wasm.state_get(7) + 1
    wasm.state_set(7, tick)

    if wasm.state_get(4) == 0 {
        let p1 = (now_ms / 24) % 520
        let sx = if p1 < 260 { 760 + p1 } else { 1020 - (p1 - 260) }
        let p2 = (now_ms / 32) % 320
        let sy = if p2 < 160 { 160 + p2 } else { 320 - (p2 - 160) }
        wasm.state_set(0, sx)
        wasm.state_set(1, sy)
    }

    let cx = wasm.state_get(2)
    let cy = wasm.state_get(3)
    wasm.state_set(2, cx + (wasm.state_get(0) - cx) / 8)
    wasm.state_set(3, cy + (wasm.state_get(1) - cy) / 8)

    let p = wasm.state_get(6)
    if p > 0 { wasm.state_set(6, if p > 4 { p - 4 } else { 0 }) }
    draw_scene()
    0
}
