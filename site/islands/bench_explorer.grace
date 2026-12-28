// site/islands/bench_explorer.grace
// Ultra-minimal Blood-style single-row hairline benchmark bars directly on #090909.
// One compact line per workload: name | thin glowing Grace bar vs full Blood baseline | gain | grace | blood.

// State slots:
//   0 = active tab (0 = speed, 1 = memory, 2 = core)
//   1 = animation progress (0..1000)
//   2 = uv_mode

fn ease_out(p: i64) -> i64 {
    if p >= 1000 { return 1000 }
    if p <= 0 { return 0 }
    let inv = 1000 - p
    1000 - (((inv * inv) / 1000 * inv) / 1000)
}

fn draw_row(
    y: i64,
    name: str,
    g_pct: i64,
    gain: str,
    g_val: str,
    b_val: str,
    win_kind: i64,
    eased: i64,
    uv: i64
) -> i64 {
    // Clean single-row layout matching blood-lang.org's famous sparse benchmark table:
    //   0..92   : workload name
    //   96..456 : thin 8px Grace bar over subtle Blood 100% baseline track (360px wide)
    //   468..524: speedup / ram gain (right-aligned)
    //   530..612: grace number (right-aligned)
    //   618..700: blood number (right-aligned, muted)
    let bar_x: i64 = 104
    let bar_w: i64 = 340

    canvas.text(0, y + 14, 13, "#e8e3d8", name)

    // Blood 100% baseline track (thin muted crimson/grey track) + end tick
    canvas.rect(bar_x, y + 7, bar_w, 6, "#1f1a1a")
    canvas.rect(bar_x + bar_w - 2, y + 5, 2, 10, "#5e252a")

    // Grace bar (thin glowing amber or UV emerald)
    let gw = (bar_w * g_pct * eased) / 1000000
    let gw_c = if gw < 4 { 4 } else { gw }
    let g_col = if uv == 1 || win_kind == 2 { "#34d99b" } else if win_kind == 0 { "#7a7670" } else { "#e6a84c" }
    canvas.rect(bar_x, y + 7, gw_c, 6, g_col)
    if gw_c >= 6 {
        canvas.glow(bar_x + gw_c, y + 10, 14, 40, g_col)
    }

    // Right-aligned tabular readouts
    let gain_col = if uv == 1 || win_kind == 2 { "#34d99b" } else if win_kind == 1 { "#e6a84c" } else { "#76726c" }
    canvas.text_right(518, y + 14, 13, gain_col, gain)
    canvas.text_right(610, y + 14, 12, "#e8e3d8", g_val)
    canvas.text_right(700, y + 14, 12, "#6c6862", b_val)

    // Hairline row rule
    canvas.line(0, y + 32, 700, y + 32, 1, "#161618")
    0
}

fn render(eased: i64) -> i64 {
    let tab = wasm.state_get(0)
    let uv = wasm.state_get(2)
    let w: i64 = 700
    let h: i64 = 368

    canvas.clear(w, h, if uv == 1 { "#080811" } else { "#090909" })

    // Minimal column headers (blood-lang.org style)
    let g_hdr = if uv == 1 { "#34d99b" } else { "#e6a84c" }
    canvas.text(0, 14, 11, "#6c6862", "workload")
    canvas.text(104, 14, 11, g_hdr, "grace")
    canvas.text_right(444, 14, 11, "#6c6862", "blood 0.0.25 (100%)")
    canvas.text_right(610, 14, 11, "#a6a198", "grace")
    canvas.text_right(700, 14, 11, "#6c6862", "blood")
    canvas.line(0, 24, 700, 24, 1, "#222226")

    if tab == 0 {
        draw_row(34,  "crc32c",  333, "3.0x", "12.6 ms", "37.8 ms", 1, eased, uv)
        draw_row(74,  "base64",  488, "2.0x", "9.4 ms",  "19.3 ms", 1, eased, uv)
        draw_row(114, "sort",    555, "1.8x", "11.7 ms", "21.0 ms", 1, eased, uv)
        draw_row(154, "hashmap", 605, "1.7x", "13.5 ms", "22.4 ms", 1, eased, uv)
        draw_row(194, "heap",    640, "1.6x", "44.1 ms", "68.9 ms", 1, eased, uv)
        draw_row(234, "sha256",  724, "1.4x", "27.7 ms", "38.3 ms", 1, eased, uv)
        draw_row(274, "json",    794, "1.3x", "5.6 ms",  "7.0 ms",  1, eased, uv)
        draw_row(314, "churn*",  812, "1.2x", "259 ms",  "319 ms",  1, eased, uv)
    } else if tab == 1 {
        draw_row(34,  "hashmap", 650, "-35%",  "20.2 MiB", "31.1 MiB", 2, eased, uv)
        draw_row(74,  "json",    948, "-5.2%", "20.7 MiB", "21.8 MiB", 2, eased, uv)
        draw_row(114, "heap",    951, "-4.9%", "9.0 MiB",  "9.5 MiB",  2, eased, uv)
        draw_row(154, "sort",    976, "-2.4%", "16.8 MiB", "17.2 MiB", 2, eased, uv)
        draw_row(194, "churn",   979, "-2.1%", "9.4 MiB",  "9.6 MiB",  2, eased, uv)
        draw_row(234, "sha256",  994, "-0.6%", "65.4 MiB", "65.8 MiB", 2, eased, uv)
        draw_row(274, "crc32c",  994, "-0.6%", "96.8 MiB", "97.3 MiB", 2, eased, uv)
        draw_row(314, "base64",  995, "-0.5%", "76.2 MiB", "76.6 MiB", 2, eased, uv)
    } else {
        draw_row(34,  "race",    14,   "503x", "1.5 ms",   "760 ms",   1, eased, uv)
        draw_row(74,  "trees",   253,  "4.0x", "134.8 ms", "532.7 ms", 1, eased, uv)
        draw_row(114, "vecsum",  357,  "2.8x", "39.8 ms",  "111.6 ms", 1, eased, uv)
        draw_row(154, "collatz", 581,  "1.7x", "89.0 ms",  "153.2 ms", 1, eased, uv)
        draw_row(194, "sieve",   905,  "1.1x", "117.8 ms", "130.2 ms", 1, eased, uv)
        draw_row(234, "qsort",   1000, "1.0x", "148.6 ms", "147.4 ms", 0, eased, uv)
        draw_row(274, "churn*",  1000, "1.0x", "259.1 ms", "257.7 ms", 0, eased, uv)
        canvas.text(0, 342, 11, "#6c6862", "* blood @overflow(wrap) ties churn at 258 ms. ryzen 7 9700x, abba median.")
    }
    0
}

fn sync_tabs(tab: i64) -> i64 {
    dom.set_class("[data-tab='0']", "active", tab == 0)
    dom.set_class("[data-tab='1']", "active", tab == 1)
    dom.set_class("[data-tab='2']", "active", tab == 2)
    0
}

pub fn mount() -> i64 {
    wasm.state_set(0, 0)
    wasm.state_set(1, 1000)
    wasm.state_set(2, 0)
    sync_tabs(0)
    render(1000)
    0
}

pub fn set_tab(tab: i64) -> i64 {
    wasm.state_set(0, tab)
    wasm.state_set(1, 0)
    sync_tabs(tab)
    render(200)
    0
}

pub fn on_uv(on: i64) -> i64 {
    wasm.state_set(2, on)
    render(ease_out(wasm.state_get(1)))
    0
}

pub fn on_frame(now_ms: i64) -> i64 {
    let _ = now_ms
    let p = wasm.state_get(1)
    if p < 1000 {
        let nxt = if p + 85 > 1000 { 1000 } else { p + 85 }
        wasm.state_set(1, nxt)
        render(ease_out(nxt))
    }
    0
}
