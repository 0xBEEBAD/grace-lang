// site/islands/bench_explorer.grace
// Bold Swiss-grid benchmark bars on #050505 with large high-contrast typography.

// State slots:
//   0 = active tab (0 = speed, 1 = memory, 2 = core)
//   1 = animation progress (0..1000)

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
    eased: i64
) -> i64 {
    let bar_x: i64 = 172
    let bar_w: i64 = 568

    canvas.text(0, y + 26, 20, "#f5f3ee", name)

    // Blood 100% baseline track + crisp end marker
    canvas.rect(bar_x, y + 12, bar_w, 14, "#171717")
    canvas.rect(bar_x + bar_w - 2, y + 8, 2, 22, "#4a4a4a")

    // Grace solid architectural bar
    let gw = (bar_w * g_pct * eased) / 1000000
    let gw_c = if gw < 8 { 8 } else { gw }
    let g_col = if win_kind == 2 { "#00e599" } else if win_kind == 0 { "#6e6c66" } else { "#ff3b1f" }
    canvas.rect(bar_x, y + 12, gw_c, 14, g_col)

    // Bold right-aligned tabular readouts
    let gain_col = if win_kind == 2 { "#00e599" } else if win_kind == 1 { "#ff3b1f" } else { "#8c8982" }
    canvas.text_right(868,  y + 27, 21, gain_col, gain)
    canvas.text_right(994,  y + 26, 17, "#f5f3ee", g_val)
    canvas.text_right(1120, y + 26, 17, "#8c8982", b_val)

    canvas.line(0, y + 48, 1120, y + 48, 1, "#1c1c1c")
    0
}

fn render(eased: i64) -> i64 {
    let tab = wasm.state_get(0)
    let w: i64 = 1120
    let h: i64 = 536

    canvas.clear(w, h, "#050505")

    // Column headers
    let hdr_col = if tab == 1 { "#00e599" } else { "#ff3b1f" }
    canvas.text(0, 20, 13, "#8c8982", "WORKLOAD")
    canvas.text(172, 20, 13, hdr_col, "GRACE")
    canvas.text_right(740,  20, 13, "#8c8982", "BLOOD 0.0.25 (100%)")
    canvas.text_right(868,  20, 13, "#8c8982", "GAIN")
    canvas.text_right(994,  20, 13, "#f5f3ee", "GRACE")
    canvas.text_right(1120, 20, 13, "#8c8982", "BLOOD")
    canvas.line(0, 34, 1120, 34, 1, "#2a2a2a")

    if tab == 0 {
        draw_row(52,  "crc32c",  333, "3.0x", "12.6 ms", "37.8 ms", 1, eased)
        draw_row(112, "base64",  488, "2.0x", "9.4 ms",  "19.3 ms", 1, eased)
        draw_row(172, "sort",    555, "1.8x", "11.7 ms", "21.0 ms", 1, eased)
        draw_row(232, "hashmap", 605, "1.7x", "13.5 ms", "22.4 ms", 1, eased)
        draw_row(292, "heap",    640, "1.6x", "44.1 ms", "68.9 ms", 1, eased)
        draw_row(352, "sha256",  724, "1.4x", "27.7 ms", "38.3 ms", 1, eased)
        draw_row(412, "json",    794, "1.3x", "5.6 ms",  "7.0 ms",  1, eased)
        draw_row(472, "churn*",  812, "1.2x", "259 ms",  "319 ms",  1, eased)
    } else if tab == 1 {
        draw_row(52,  "hashmap", 650, "-35%",  "20.2 MiB", "31.1 MiB", 2, eased)
        draw_row(112, "json",    948, "-5.2%", "20.7 MiB", "21.8 MiB", 2, eased)
        draw_row(172, "heap",    951, "-4.9%", "9.0 MiB",  "9.5 MiB",  2, eased)
        draw_row(232, "sort",    976, "-2.4%", "16.8 MiB", "17.2 MiB", 2, eased)
        draw_row(292, "churn",   979, "-2.1%", "9.4 MiB",  "9.6 MiB",  2, eased)
        draw_row(352, "sha256",  994, "-0.6%", "65.4 MiB", "65.8 MiB", 2, eased)
        draw_row(412, "crc32c",  994, "-0.6%", "96.8 MiB", "97.3 MiB", 2, eased)
        draw_row(472, "base64",  995, "-0.5%", "76.2 MiB", "76.6 MiB", 2, eased)
    } else {
        draw_row(52,  "race",    14,   "503x", "1.5 ms",   "760 ms",   1, eased)
        draw_row(112, "trees",   253,  "4.0x", "134.8 ms", "532.7 ms", 1, eased)
        draw_row(172, "vecsum",  357,  "2.8x", "39.8 ms",  "111.6 ms", 1, eased)
        draw_row(232, "collatz", 581,  "1.7x", "89.0 ms",  "153.2 ms", 1, eased)
        draw_row(292, "sieve",   905,  "1.1x", "117.8 ms", "130.2 ms", 1, eased)
        draw_row(352, "qsort",   1000, "1.0x", "148.6 ms", "147.4 ms", 0, eased)
        draw_row(412, "churn*",  1000, "1.0x", "259.1 ms", "257.7 ms", 0, eased)
        canvas.text(0, 504, 14, "#8c8982", "* blood @overflow(wrap) ties churn at 258 ms. ryzen 7 9700x, abba median.")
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
