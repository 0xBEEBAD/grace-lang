// site/pages/home.grace — Official Grace Landing Page (Hero + 7 Interactive Architectural Bands)

use std.str
use std.ui.{Signal, Color, Style}
use std.web.{UiNode}
use theme.*
use syntax.*
use canvas.*
use components.*

fn cmd_for_tab(idx: i64) -> str {
    if idx == 0 { return "mise use -g github:egoist/grace && grace new app && grace run" }
    if idx == 1 { return "grace build app.grace --supercompile -o app && ls -la app" }
    if idx == 2 { return "grace run site/app.grace --target web --port 3000" }
    "grace check --json && grace test tests/compiler_tests.grace"
}

fn tour_code(idx: i64) -> str {
    if idx == 0 {
        return "impl Reader {\n    // modular split borrow: only locks `pos`, keeping `src` readable\n    pub fn advance(self.{mut pos}, n: i64) {\n        self.pos += n\n    }\n}\n\npub fn run(depth: i64) -> i64 {\n    with Arena.new() {\n        check(make_tree(depth)) // 3-instr bump, O(1) reclaim\n    }\n}"
    }
    if idx == 1 {
        return "comptime fn factorial(n: i64) -> i64 {\n    if n <= 1 { return 1 }\n    n * factorial(n - 1)\n}\n\n// Embedded into .rodata at compile time (SHA-256 tracked in .gmeta)\npub const SCHEMA: str = include_str(\"package.grace\")\n\npub fn main() -> i64 {\n    let f5 = comptime factorial(5)\n    // Compile-time checked regex (`invalid_regex`) & SQL (`sql_injection`)\n    let slug = re\"^[a-z0-9]+(-[a-z0-9]+)*$$\"\n    let stmt = sql\"SELECT id FROM users WHERE role = $$1\"\n    assert f5 == 120 && slug.len() > 0 && stmt.len() > 0\n    0\n}"
    }
    if idx == 2 {
        return "use std.toml.{TomlDoc}\nuse std.yaml.{YamlDoc}\n\n// DBM proves `0 <= idx < v.len()` statically -> zero bounds check in LLVM IR\nfn safe_at(v: Vec[i64], idx: i64) -> i64\n    requires idx >= 0 && idx < v.len()\n{\n    v[idx]\n}\n\npub fn main() -> i64 {\n    let cfg = TomlDoc.parse(\"[db]\\nport = 5432\\n\")      // 1.55 GB/s zero-copy SIMD\n    let yml = YamlDoc.parse(\"service:\\n  name: api\\n\")  // 1.21 GB/s zero-copy SIMD\n    assert cfg.get_path_i64(\"db.port\") == 5432 && yml.get_path(\"service.name\") == \"api\"\n    0\n}"
    }
    if idx == 3 {
        return "pub fn main() -> i64 {\n    let winner = with task.deterministic(42) {\n        task.race(\n            || { task.sleep(10.ms); 100 },\n            || { task.sleep(2.ms);  200 },\n        )\n    }\n    assert winner == 200  // compiled native: 1.5 ms for 1,000 races\n    0\n}"
    }
    if idx == 4 {
        return "fn eval(pc: i64, acc: i64) -> i64 {\n    if pc <= 0 { return acc }\n    become eval(pc - 1, acc + (pc & 7))  // llvm musttail call fastcc\n}\n\npub fn main() -> i64 {\n    println(eval(5_000_000, 0))  // constant 1.8 MiB stack\n    0\n}"
    }
    "use std.ui.{App, Signal, Style, Color}\n\n// One Grace codebase -> Linux GTK 4, macOS AppKit & Web WASM/DOM\npub fn main() -> i64 {\n    let app = App.new(\"Counter\")\n    let win = app.window(\"Counter\", 640, 420)\n    let count = Signal.new(0)\n    win.render(|| {\n        let n = count.get()\n        ui {\n            VStack(gap: 16, style: Style.new().fill().center().bg(Color.hex(0x050505))) {\n                Text(style: Style.new().font_size(56).black().color(Color.hex(0xf5f3ee))) { \"$$n\" }\n                Button(style: Style.new().px(20).py(10).bg(Color.hex(0xf5f3ee)).color(Color.hex(0x050505)),\n                       on_click: || { let _ = count.add(1) }) { \"+1\" }\n            }\n        }\n    })\n    app.run()\n}"
}

pub fn build_home_view(
    vw: f64,
    backend_name: str,
    cmd_tab: Signal,
    cmd_hover: Signal,
    copied_sig: Signal,
    bench_tab: Signal,
    dbm_i: Signal,
    dbm_n: Signal,
    dbm_d: Signal,
    dbm_preset: Signal,
    arena_count: Signal,
    arena_step: Signal,
    arena_auto: Signal,
    arena_cleared: Signal,
    cap_mask: Signal,
    tour_tab: Signal,
    tour_copied: Signal,
    cta_hover: Signal,
    copy_text: fn(str, Signal)
) -> UiNode {
    let wpx = calc_wrap_px(vw)
    let hero_word_fs = calc_hero_word(vw)
    let hero_stmt_fs = calc_hero_stmt(vw)
    let metric_val_fs = calc_metric_val(vw)
    let cta_title_fs = calc_cta_title(vw)
    let cta_label_fs = calc_cta_label(vw)
    let band_py = calc_band_py(vw)
    let narrow = vw < 960.0
    let mobile = vw < 640.0
    let bench_mobile = vw < 720.0
    let canvas_mobile = vw < 680.0
    let metric_cols: i64 = if vw < 600.0 { 1 } else if vw < 1080.0 { 2 } else { 4 }
    let cmd_fs = clampf(15.0, vw * 0.0148, 20.5)

    let ct = cmd_tab.get()
    let cmd_hov = cmd_hover.get_bool()
    let is_copied = copied_sig.get_bool()
    let cur_cmd = cmd_for_tab(ct)

    let bt = bench_tab.get()
    let di = dbm_i.get()
    let dn = dbm_n.get()
    let dd = dbm_d.get()
    let dp = dbm_preset.get()

    let bounds_ok = di >= 0 && di < dn
    let div_ok = dd != 0
    let all_ok = bounds_ok && div_ok
    let dbm_msg = if all_ok {
        "PROVED STATICALLY — 0 <= i < n AND d != 0 · LLVM EMITS UNCHECKED GETELEMENTPTR INBOUNDS"
    } else if !bounds_ok {
        "REJECTED BEFORE CODEGEN — DBM COUNTEREXAMPLE PLACES i OUTSIDE [0..n)"
    } else {
        "REJECTED BEFORE CODEGEN — DBM CANNOT PROVE DIVISOR d != 0"
    }

    let ac = arena_count.get()
    let astep = arena_step.get()
    let aauto = arena_auto.get_bool()
    let aclrd = arena_cleared.get_bool()

    let cm = cap_mask.get()
    let has_r = (cm & 1) != 0
    let has_w = (cm & 2) != 0
    let has_n = (cm & 4) != 0
    let has_t = (cm & 8) != 0

    let tt = tour_tab.get()
    let tc_done = tour_copied.get_bool()
    let cur_tour = tour_code(tt)

    let pure_code = "use std.str\nuse std.collections.HashMap\nuse std.crypto\n\nstruct Pair { a: i64, b: i64 }\n\npub fn main() -> i64 {\n    var m = HashMap.new()\n    m[1] = 40\n    let p = Pair { a: m[1], b: 2 }\n    let h = crypto.sha256_str(\"grace\").slice(0, 8)\n    println(str.from_i64(p.a + p.b) + \":\" + h)\n    0\n}"
    let impure_code = "use std.sys\n\npub fn main() -> i64 {\n    // Reads external argv — cannot be frozen at compile time\n    println(sys.argc())\n    0\n}"
    let ui_snippet = "use std.ui.{App, Signal, Style, Color}\n\nwin.render(|| {\n    let dark = theme.get_bool()\n    ui {\n        VStack(gap: 16, style: Style.new().p(24).bg(Color.hex(0x050505))) {\n            Text(style: Style.new().font_size(28).black().color(Color.hex(0xf5f3ee))) {\n                \"One codebase. Zero JS VM.\"\n            }\n            WebView#docs(html: web.markdown_to_html(md), style: Style.new().flex(1))\n        }\n    }\n})"

    let copy_block_bg = if is_copied { c_ok() } else if cmd_hov { c_accent() } else { c_ink() }

    ui {
        ScrollView#page(style: Style.new().flex(1).w_full().bg(c_bg()).items("center")) {
            VStack(gap: 0, style: Style.new().w_full().max_w(1380).px_clamp(20.0, 4.0, 56.0)) {

                // ── HERO: Monumental Swiss Typography ─────────────────────
                VStack(gap: 0, style: Style.new().w_full().pt(48)) {
                    HStack(gap: 0, style: Style.new().items("end")) {
                        Text(style: Style.new().font_size_clamp(60.0, 20.5, 304.0).black().line_height(0.80).letter_spacing(-0.068).ml_em(-0.055).color(c_ink())) { "GRACE" }
                        Text(style: Style.new().font_size_clamp(60.0, 20.5, 304.0).black().line_height(0.80).letter_spacing(-0.068).ml_em(-0.05).color(c_accent())) { "." }
                    }

                    VStack(gap: 6, style: Style.new().w_full().mt(44).pt(36).border_t(1, c_line())) {
                        Text(style: Style.new().font_size_clamp(30.4, 3.8, 55.2).bold().line_height(1.12).letter_spacing(-0.04).color(c_ink())) {
                            "A systems language that proves its own code."
                        }
                        Text(style: Style.new().font_size_clamp(30.4, 3.8, 55.2).bold().line_height(1.12).letter_spacing(-0.04).color(c_ink3())) {
                            "Zero GC. Native LLVM, Native UI & Wasm32. 100% self-hosted."
                        }
                    }

                    // Oversized Stark Full-Width Install Strip
                    VStack(gap: 0, style: Style.new().w_full().mt(42)) {
                        HStack(gap: 28, style: Style.new().items("center").mb(16).wrap()) {
                            @underline_tab("cmd-0", "INSTALL",      ct == 0, 13.0, || { cmd_tab.set(0); copied_sig.set_bool(false) })
                            @underline_tab("cmd-1", "SUPERCOMPILE", ct == 1, 13.0, || { cmd_tab.set(1); copied_sig.set_bool(false) })
                            @underline_tab("cmd-2", "UI WEB",       ct == 2, 13.0, || { cmd_tab.set(2); copied_sig.set_bool(false) })
                            @underline_tab("cmd-3", "VERIFY",       ct == 3, 13.0, || { cmd_tab.set(3); copied_sig.set_bool(false) })
                        }
                        Button#cmd-copy-btn(
                            style: Style.new().w_full().p(0).radius(0).bg(c_surface()).border(1, if cmd_hov { c_ink() } else { c_line2() }).cursor_pointer(),
                            on_click: || { copy_text(cur_cmd, copied_sig) },
                            on_hover: |h| { cmd_hover.set_bool(h) }
                        ) {
                            HStack(gap: 0, style: Style.new().w_full().items("stretch")) {
                                HStack(gap: if mobile { 10 } else { 14 }, style: Style.new().flex(1).px(if mobile { 14 } else { 28 }).py(if mobile { 14 } else { 22 }).items("center")) {
                                    Text(style: Style.new().mono().font_size_clamp(13.0, 1.48, 20.5).bold().color(c_accent()).shrink(0)) { "$$" }
                                    Text(style: Style.new().mono().font_size_clamp(13.0, 1.48, 20.5).medium().color(c_ink()).flex(1)) { { cur_cmd } }
                                }
                                VStack(gap: 0, style: Style.new().px(if mobile { 16 } else { 38 }).bg(copy_block_bg).center().shrink(0)) {
                                    Text(style: Style.new().mono().font_size(if mobile { 11.5 } else { 13.0 }).bold().letter_spacing(0.10).color(c_bg())) {
                                        if is_copied { "COPIED" } else { "COPY" }
                                    }
                                }
                            }
                        }
                    }

                    // Monumental 4-Column Architectural Metric Strip
                    Grid(cols: metric_cols, gap: 0, style: Style.new().w_full().mt(64).border_t(1, c_line()).border_b(1, c_line())) {
                        @metric_cell("8/8",       "Speed & peak RSS wins across stdlib vs Blood 0.0.25", metric_val_fs, false, false)
                        @metric_cell("142 B+",    "Effect-verified --supercompile zero-libc x86-64 ELF (153 B avg)", metric_val_fs, metric_cols >= 2, metric_cols == 1)
                        @metric_cell("<0.05ms",   "Built-in DBM solver proves bounds & div-zero statically", metric_val_fs, metric_cols == 4, metric_cols <= 2)
                        @metric_cell("3 Targets", "One std.ui app -> Linux GTK 4, macOS AppKit & Web WASM", metric_val_fs, metric_cols >= 2, metric_cols <= 2)
                    }
                }

                // ── 01: PERFORMANCE — Faster. ─────────────────────────────
                VStack(gap: 0, style: Style.new().w_full().pb_clamp(76.0, 8.8, 136.0).border_b(1, c_line())) {
                    @band_head(
                        vw, "01", "PERFORMANCE", "Faster",
                        "8/8 speed wins and 8/8 lower peak RSS against Blood 0.0.25 across the standard library.",
                        "fastrange swisstable · ips4o+lsd radix sort · sha-ni · sse4.2 crc32c · avx2 base64 · flat-tape json",
                        false
                    )
                    HStack(gap: 24, style: Style.new().w_full().pb(24).mb(28).border_b(1, c_line()).justify("between").items("center").wrap()) {
                        HStack(gap: if mobile { 20 } else { 32 }, style: Style.new().wrap()) {
                            @underline_tab("bench-0", "SPEED",  bt == 0, 14.0, || { bench_tab.set(0) })
                            @underline_tab("bench-1", "MEMORY", bt == 1, 14.0, || { bench_tab.set(1) })
                            @underline_tab("bench-2", "CORE",   bt == 2, 14.0, || { bench_tab.set(2) })
                        }
                        Text(style: Style.new().mono().font_size(13).color(c_ink3())) {
                            "ryzen 7 9700x · abba median · exact checksums"
                        }
                    }

                    if bench_mobile {
                        HStack(gap: 10, style: Style.new().w_full().pb(10).border_b(1, Color.hex(0x2a2a2a)).justify("between").items("center")) {
                            Text(style: Style.new().mono().font_size(11.5).semibold().color(c_ink3())) { "WORKLOAD" }
                            Text(style: Style.new().mono().font_size(11.5).semibold().color(if bt == 1 { c_ok() } else { c_accent() })) { "GAIN · GRACE · BLOOD" }
                        }
                    } else {
                        HStack(gap: 16, style: Style.new().w_full().pb(12).border_b(1, Color.hex(0x2a2a2a)).items("center")) {
                            Text(style: Style.new().w(164).shrink(0).mono().font_size(13).semibold().color(c_ink3())) { "WORKLOAD" }
                            HStack(style: Style.new().flex(1).justify("between").items("center")) {
                                Text(style: Style.new().mono().font_size(13).semibold().color(if bt == 1 { c_ok() } else { c_accent() })) { "GRACE" }
                                Text(style: Style.new().mono().font_size(13).semibold().color(c_ink3())) { "BLOOD 0.0.25 (100%)" }
                            }
                            Text(style: Style.new().w(104).shrink(0).mono().font_size(13).semibold().color(c_ink3()).text_align("right")) { "GAIN" }
                            Text(style: Style.new().w(118).shrink(0).mono().font_size(13).semibold().color(c_ink()).text_align("right")) { "GRACE" }
                            Text(style: Style.new().w(118).shrink(0).mono().font_size(13).semibold().color(c_ink3()).text_align("right")) { "BLOOD" }
                        }
                    }

                    VStack(gap: 0, style: Style.new().w_full()) {
                        if bt == 0 {
                            @bench_row("crc32c",  333.0, "3.0x", "12.6 ms", "37.8 ms", 1, bench_mobile)
                            @bench_row("base64",  488.0, "2.0x", "9.4 ms",  "19.3 ms", 1, bench_mobile)
                            @bench_row("sort",    555.0, "1.8x", "11.7 ms", "21.0 ms", 1, bench_mobile)
                            @bench_row("hashmap", 605.0, "1.7x", "13.5 ms", "22.4 ms", 1, bench_mobile)
                            @bench_row("heap",    640.0, "1.6x", "44.1 ms", "68.9 ms", 1, bench_mobile)
                            @bench_row("sha256",  724.0, "1.4x", "27.7 ms", "38.3 ms", 1, bench_mobile)
                            @bench_row("json",    794.0, "1.3x", "5.6 ms",  "7.0 ms",  1, bench_mobile)
                            @bench_row("churn*",  812.0, "1.2x", "259 ms",  "319 ms",  1, bench_mobile)
                        } else if bt == 1 {
                            @bench_row("hashmap", 650.0, "-35%",  "20.2 MiB", "31.1 MiB", 2, bench_mobile)
                            @bench_row("json",    948.0, "-5.2%", "20.7 MiB", "21.8 MiB", 2, bench_mobile)
                            @bench_row("heap",    951.0, "-4.9%", "9.0 MiB",  "9.5 MiB",  2, bench_mobile)
                            @bench_row("sort",    976.0, "-2.4%", "16.8 MiB", "17.2 MiB", 2, bench_mobile)
                            @bench_row("churn",   979.0, "-2.1%", "9.4 MiB",  "9.6 MiB",  2, bench_mobile)
                            @bench_row("sha256",  994.0, "-0.6%", "65.4 MiB", "65.8 MiB", 2, bench_mobile)
                            @bench_row("crc32c",  994.0, "-0.6%", "96.8 MiB", "97.3 MiB", 2, bench_mobile)
                            @bench_row("base64",  995.0, "-0.5%", "76.2 MiB", "76.6 MiB", 2, bench_mobile)
                        } else {
                            @bench_row("race",    14.0,   "503x", "1.5 ms",   "760 ms",   1, bench_mobile)
                            @bench_row("trees",   253.0,  "4.0x", "134.8 ms", "532.7 ms", 1, bench_mobile)
                            @bench_row("vecsum",  357.0,  "2.8x", "39.8 ms",  "111.6 ms", 1, bench_mobile)
                            @bench_row("collatz", 581.0,  "1.7x", "89.0 ms",  "153.2 ms", 1, bench_mobile)
                            @bench_row("sieve",   905.0,  "1.1x", "117.8 ms", "130.2 ms", 1, bench_mobile)
                            @bench_row("qsort",   1000.0, "1.0x", "148.6 ms", "147.4 ms", 0, bench_mobile)
                            @bench_row("churn*",  1000.0, "1.0x", "259.1 ms", "257.7 ms", 0, bench_mobile)
                        }
                    }

                    HStack(gap: 16, style: Style.new().w_full().mt(24).justify("between").items("center").wrap()) {
                        Text(style: Style.new().mono().font_size(13).color(c_ink3())) {
                            "native --release · wait4() peak rss"
                        }
                        HStack(gap: 24, style: Style.new().wrap()) {
                            @foot_link("vs ichor (8/8 · 2.05×) →",        "/vs-ichor",         false, false)
                            @foot_link("vs kampfer audit (153 B · 6/6) →", "/vs-kampfer",       false, false)
                            @foot_link("full 1600×2000 poster ↗",          "/bench-stdlib.png", true,  true)
                        }
                    }
                }

                // ── 02: STATIC VERIFICATION — Proved. ─────────────────────
                VStack(gap: 0, style: Style.new().w_full().pb_clamp(76.0, 8.8, 136.0).border_b(1, c_line())) {
                    @band_head(
                        vw, "02", "STATIC VERIFICATION", "Proved",
                        "An octagon/DBM solver discharges slice bounds and division-by-zero before LLVM ever emits machine code.",
                        "when proved, llvm elides the check · when violated, compilation halts",
                        false
                    )
                    HStack(gap: 20, style: Style.new().w_full().pb(24).mb(28).border_b(1, c_line()).justify("between").items("center").wrap()) {
                        HStack(gap: 10, style: Style.new().wrap()) {
                            @step_btn("dbm-p0", "SAFE",       dp == 0, || { dbm_preset.set(0); dbm_i.set(5);  dbm_n.set(11); dbm_d.set(4) })
                            @step_btn("dbm-p1", "EDGE",       dp == 1, || { dbm_preset.set(1); dbm_i.set(10); dbm_n.set(11); dbm_d.set(4) })
                            @step_btn("dbm-p2", "OFF-BY-ONE", dp == 2, || { dbm_preset.set(2); dbm_i.set(11); dbm_n.set(11); dbm_d.set(4) })
                            @step_btn("dbm-p3", "DIV ZERO",   dp == 3, || { dbm_preset.set(3); dbm_i.set(3);  dbm_n.set(11); dbm_d.set(0) })
                            @step_btn("dbm-p4", "NEGATIVE",   dp == 4, || { dbm_preset.set(4); dbm_i.set(-1); dbm_n.set(10); dbm_d.set(2) })
                        }
                        Text(style: Style.new().mono().font_size(13).color(c_ink3())) {
                            "live wasm32 verifier · buf[i] / d"
                        }
                    }

                    HStack(gap: if mobile { 16 } else { 48 }, style: Style.new().w_full().mb(32).items("center").wrap()) {
                        HStack(gap: 12, style: Style.new().items("center")) {
                            Text(style: Style.new().mono().font_size(14).letter_spacing(0.06).color(c_ink3())) { "I" }
                            Text#dbm-i-val(style: Style.new().w(36).font_size(24).extrabold().letter_spacing(-0.03).color(c_ink()).text_align("right")) { "$di" }
                            Slider#dbm-sl-i(
                                style: Style.new().w(if mobile { 140 } else { 156 }).color(c_accent()),
                                min: -2, max: 15, value: di as f64,
                                on_slide: |v| {
                                    let iv = if v >= 0.0 { (v + 0.5) as i64 } else { (v - 0.5) as i64 }
                                    dbm_i.set(iv)
                                    dbm_preset.set(99)
                                }
                            )
                        }
                        HStack(gap: 12, style: Style.new().items("center")) {
                            Text(style: Style.new().mono().font_size(14).letter_spacing(0.06).color(c_ink3())) { "N" }
                            Text#dbm-n-val(style: Style.new().w(36).font_size(24).extrabold().letter_spacing(-0.03).color(c_ink()).text_align("right")) { "$dn" }
                            Slider#dbm-sl-n(
                                style: Style.new().w(if mobile { 140 } else { 156 }).color(c_accent()),
                                min: 1, max: 14, value: dn as f64,
                                on_slide: |v| {
                                    let iv = (v + 0.5) as i64
                                    dbm_n.set(if iv < 1 { 1 } else { iv })
                                    dbm_preset.set(99)
                                }
                            )
                        }
                        HStack(gap: 12, style: Style.new().items("center")) {
                            Text(style: Style.new().mono().font_size(14).letter_spacing(0.06).color(c_ink3())) { "D" }
                            Text#dbm-d-val(style: Style.new().w(36).font_size(24).extrabold().letter_spacing(-0.03).color(c_ink()).text_align("right")) { "$dd" }
                            Slider#dbm-sl-d(
                                style: Style.new().w(if mobile { 140 } else { 156 }).color(c_accent()),
                                min: -2, max: 8, value: dd as f64,
                                on_slide: |v| {
                                    let iv = if v >= 0.0 { (v + 0.5) as i64 } else { (v - 0.5) as i64 }
                                    dbm_d.set(iv)
                                    dbm_preset.set(99)
                                }
                            )
                        }
                    }

                    Grid(cols: if mobile { 7 } else { 14 }, gap: if mobile { 6 } else { 8 }, style: Style.new().w_full()) {
                        for k in 0..14 {
                            let in_buf = k < dn
                            let is_cur = k == di
                            let cell_h: f64 = if mobile { 52.0 } else { 74.0 }
                            if is_cur && in_buf {
                                VStack(gap: 0, style: Style.new().h(cell_h).bg(c_ink()).border_t(6, if all_ok { c_ok() } else { c_accent() }).center()) {
                                    Text(style: Style.new().mono().font_size(if mobile { 18 } else { 24 }).bold().color(c_bg())) { "i" }
                                }
                            } else if is_cur && !in_buf {
                                VStack(gap: 0, style: Style.new().h(cell_h).bg(c_accent()).center()) {
                                    Text(style: Style.new().mono().font_size(if mobile { 14 } else { 18 }).bold().color(c_bg())) { "OOB" }
                                }
                            } else if in_buf {
                                VStack(gap: 0, style: Style.new().h(cell_h).bg(c_bg()).border(2, c_line2()).center()) {
                                    Text(style: Style.new().mono().font_size(if mobile { 15 } else { 19 }).bold().color(c_ink2())) { "$k" }
                                }
                            } else {
                                VStack(gap: 0, style: Style.new().h(cell_h).bg(c_bg()).border(1, Color.hex(0x1c1c1c)).center()) {
                                    Text(style: Style.new().mono().font_size(if mobile { 15 } else { 19 }).bold().color(Color.hex(0x484744))) { "$k" }
                                }
                            }
                        }
                    }

                    Grid(cols: if mobile { 1 } else { 3 }, gap: if mobile { 18 } else { 28 }, style: Style.new().w_full().mt(34).pt(32).border_t(1, c_line())) {
                        VStack(gap: 10) {
                            Text(style: Style.new().mono().font_size_clamp(20.0, 2.2, 28.0).semibold().color(c_ink())) { "0 - i <= 0" }
                            Text(style: Style.new().mono().font_size(14.5).semibold().color(if di >= 0 { c_ok() } else { c_accent() })) {
                                if di >= 0 { "PROVED · LOWER BOUND" } else { "VIOLATED · NEGATIVE INDEX" }
                            }
                        }
                        VStack(gap: 10) {
                            Text(style: Style.new().mono().font_size_clamp(20.0, 2.2, 28.0).semibold().color(c_ink())) { "i - n <= -1" }
                            Text(style: Style.new().mono().font_size(14.5).semibold().color(if di < dn { c_ok() } else { c_accent() })) {
                                if di < dn { "PROVED · CHECK ELIDED" } else { "VIOLATED · OUT OF BOUNDS" }
                            }
                        }
                        VStack(gap: 10) {
                            Text(style: Style.new().mono().font_size_clamp(20.0, 2.2, 28.0).semibold().color(c_ink())) { "d != 0" }
                            Text(style: Style.new().mono().font_size(14.5).semibold().color(if div_ok { c_ok() } else { c_accent() })) {
                                if div_ok { "PROVED · SDIV SAFE" } else { "VIOLATED · DIVIDE BY ZERO" }
                            }
                        }
                    }

                    Box(style: Style.new().w_full().mt(32).pt(20).border_t(1, c_line())) {
                        Text#dbm-caption(style: Style.new().mono().font_size(17).semibold().color(if all_ok { c_ok() } else { c_accent() })) {
                            { dbm_msg }
                        }
                    }
                }

                // ── 03: MEMORY MODEL — Zero trace. ────────────────────────
                VStack(gap: 0, style: Style.new().w_full().pb_clamp(76.0, 8.8, 136.0).border_b(1, c_line())) {
                    @band_head(
                        vw, "03", "MEMORY MODEL", "Zero trace",
                        "Scoped arenas bump a pointer in three instructions and vanish in O(1) at scope exit.",
                        "lifetime-free provenance blocks escapes · non-lexical drops reclaim dead buffers at last use",
                        false
                    )
                    HStack(gap: 20, style: Style.new().w_full().pb(24).mb(28).border_b(1, c_line()).justify("between").items("center").wrap()) {
                        HStack(gap: 12, style: Style.new().wrap()) {
                            @action_btn("arena-alloc", "+ ALLOCATE", true, || {
                                let cur = arena_count.peek()
                                if cur + 4 > 48 {
                                    arena_count.set(0)
                                    arena_cleared.set_bool(true)
                                } else {
                                    arena_count.set(cur + 4)
                                    arena_cleared.set_bool(false)
                                }
                                let _ = arena_step.add(1)
                            })
                            @action_btn("arena-reset", "EXIT SCOPE", false, || {
                                arena_count.set(0)
                                arena_cleared.set_bool(true)
                                let _ = arena_step.add(1)
                            })
                            @action_btn("arena-auto", if aauto { "PAUSE" } else { "RESUME" }, false, || {
                                let _ = arena_auto.toggle()
                            })
                        }
                        Text(style: Style.new().mono().font_size(13).color(c_ink3())) {
                            "10.6M binary tree nodes · 4.0× faster than per-node heap"
                        }
                    }

                    Canvas#arena-canvas(
                        style: Style.new().w_full().h(if canvas_mobile { 460 } else { 292 }).bg(c_bg()),
                        on_draw: |ctx| { draw_arena_sim(ctx, ac, astep, aclrd) }
                    )
                }

                // ── 04: ALGEBRAIC EFFECTS — Contained. ────────────────────
                VStack(gap: 0, style: Style.new().w_full().pb_clamp(76.0, 8.8, 136.0).border_b(1, c_line())) {
                    @band_head(
                        vw, "04", "ALGEBRAIC EFFECTS", "Contained",
                        "Every filesystem, clock, and socket call lives in the function's with row. Zero ambient authority.",
                        "swap real clocks for task.deterministic(42) to replay concurrency races natively",
                        false
                    )
                    HStack(gap: 20, style: Style.new().w_full().pb(24).mb(28).border_b(1, c_line()).justify("between").items("center").wrap()) {
                        HStack(gap: 12, style: Style.new().wrap()) {
                            @cap_btn("cap-0", "fs.Read",    has_r, || { cap_mask.set(cap_mask.peek() ^ 1) })
                            @cap_btn("cap-1", "fs.Write",   has_w, || { cap_mask.set(cap_mask.peek() ^ 2) })
                            @cap_btn("cap-2", "net.Listen", has_n, || { cap_mask.set(cap_mask.peek() ^ 4) })
                            @cap_btn("cap-3", "time.Clock", has_t, || { cap_mask.set(cap_mask.peek() ^ 8) })
                        }
                        Text(style: Style.new().mono().font_size(13).color(c_ink3())) {
                            "toggle capabilities to inspect static firewall"
                        }
                    }

                    Canvas#effect-canvas(
                        style: Style.new().w_full().h(if bench_mobile { 296 } else { 284 }).bg(c_bg()),
                        on_draw: |ctx| { draw_effect_firewall(ctx, cm) }
                    )
                }

                // ── 05: SUPERCOMPILATION — 142 B. ─────────────────────────
                VStack(gap: 0, style: Style.new().w_full().pb_clamp(76.0, 8.8, 136.0).border_b(1, c_line())) {
                    @band_head(
                        vw, "05", "SUPERCOMPILATION", "142 B",
                        "When Grace's effect system proves a program is pure and closed, --supercompile emits a 142 B + payload zero-libc x86-64 ELF directly from pure Grace.",
                        "64 b elf64_ehdr + 56 b elf64_phdr + 22 b syscall stub · impure programs fall back to native llvm -o3",
                        false
                    )
                    VStack(gap: 22, style: Style.new().w_full().p(if mobile { 16 } else { 30 }).bg(c_surface()).border(1, c_line())) {
                        if mobile {
                            Grid(cols: 2, gap: 2, style: Style.new().w_full().bg(c_line()).border(1, c_line2())) {
                                VStack(gap: 4, style: Style.new().px(12).py(12).bg(c_seg_bg())) {
                                    Text(style: Style.new().mono().font_size(17).extrabold().letter_spacing(-0.02).color(c_ink())) { "64 B" }
                                    Text(style: Style.new().mono().font_size(11).color(c_ink3()).truncate()) { "Elf64_Ehdr" }
                                }
                                VStack(gap: 4, style: Style.new().px(12).py(12).bg(c_seg_bg())) {
                                    Text(style: Style.new().mono().font_size(17).extrabold().letter_spacing(-0.02).color(c_ink())) { "56 B" }
                                    Text(style: Style.new().mono().font_size(11).color(c_ink3()).truncate()) { "Elf64_Phdr RX" }
                                }
                                VStack(gap: 4, style: Style.new().px(12).py(12).bg(c_accent().alpha(0.14)).border_b(2, c_accent())) {
                                    Text(style: Style.new().mono().font_size(17).extrabold().letter_spacing(-0.02).color(c_accent())) { "22 B" }
                                    Text(style: Style.new().mono().font_size(11).color(c_ink3()).truncate()) { "_start syscall" }
                                }
                                VStack(gap: 4, style: Style.new().px(12).py(12).bg(c_ok().alpha(0.10)).border_b(2, c_ok())) {
                                    Text(style: Style.new().mono().font_size(17).extrabold().letter_spacing(-0.02).color(c_ok())) { "payload" }
                                    Text(style: Style.new().mono().font_size(11).color(c_ink3()).truncate()) { "stdout bytes" }
                                }
                            }
                        } else {
                            HStack(gap: 2, style: Style.new().w_full().bg(c_line()).border(1, c_line2())) {
                                VStack(gap: 4, style: Style.new().flex(58).px(14).py(16).bg(c_seg_bg())) {
                                    Text(style: Style.new().mono().font_size(20).extrabold().letter_spacing(-0.02).color(c_ink())) { "64 B" }
                                    Text(style: Style.new().mono().font_size(11.5).color(c_ink3()).truncate()) { "Elf64_Ehdr (0x00..0x3F)" }
                                }
                                VStack(gap: 4, style: Style.new().flex(50).px(14).py(16).bg(c_seg_bg())) {
                                    Text(style: Style.new().mono().font_size(20).extrabold().letter_spacing(-0.02).color(c_ink())) { "56 B" }
                                    Text(style: Style.new().mono().font_size(11.5).color(c_ink3()).truncate()) { "Elf64_Phdr PT_LOAD RX" }
                                }
                                VStack(gap: 4, style: Style.new().flex(25).px(14).py(16).bg(c_accent().alpha(0.14)).border_b(2, c_accent())) {
                                    Text(style: Style.new().mono().font_size(20).extrabold().letter_spacing(-0.02).color(c_accent())) { "22 B" }
                                    Text(style: Style.new().mono().font_size(11.5).color(c_ink3()).truncate()) { "_start: write + exit" }
                                }
                                VStack(gap: 4, style: Style.new().flex(25).px(14).py(16).bg(c_ok().alpha(0.10)).border_b(2, c_ok())) {
                                    Text(style: Style.new().mono().font_size(20).extrabold().letter_spacing(-0.02).color(c_ok())) { "payload" }
                                    Text(style: Style.new().mono().font_size(11.5).color(c_ink3()).truncate()) { "stdout bytes" }
                                }
                            }
                        }

                        Grid(cols: if narrow { 1 } else { 2 }, gap: 20, style: Style.new().w_full()) {
                            VStack(gap: 0, style: Style.new().bg(c_pane_bg()).border(1, c_line())) {
                                HStack(gap: 8, style: Style.new().w_full().px(16).py(12).border_b(1, c_line()).justify("between").items("center").wrap().shrink(0)) {
                                    Text(style: Style.new().mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3())) { "PURE CLOSED · STRUCTS + MAP + SHA-256" }
                                    Text(style: Style.new().mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ok()).shrink(0)) { "-> 155 B ELF" }
                                }
                                @grace_code_block(pure_code, if mobile { 12.0 } else { 13.5 }, 1.62, Style.new().w_full().grow(1).px(if mobile { 14 } else { 18 }).py(18))
                                VStack(gap: 4, style: Style.new().w_full().px(16).py(12).bg(c_pane_out()).border_t(1, c_line()).shrink(0)) {
                                    Text(style: Style.new().mono().font_size(12.5).color(c_ink2())) { "$$ grace build pure.grace --supercompile -o pure" }
                                    Text(style: Style.new().mono().font_size(12.5).color(c_ok())) { "supercompiled pure (155 B zero-libc x86-64 ELF, pure-effect verified) · 0.05 ms" }
                                }
                            }

                            VStack(gap: 0, style: Style.new().bg(c_pane_bg()).border(1, c_line())) {
                                HStack(gap: 8, style: Style.new().w_full().px(16).py(12).border_b(1, c_line()).justify("between").items("center").wrap().shrink(0)) {
                                    Text(style: Style.new().mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3())) { "IMPURE · CLI ARGS, FS, NET, OR TIME" }
                                    Text(style: Style.new().mono().font_size(11.5).bold().letter_spacing(0.08).color(c_accent()).shrink(0)) { "-> NATIVE LLVM -O3" }
                                }
                                @grace_code_block(impure_code, if mobile { 12.0 } else { 13.5 }, 1.62, Style.new().w_full().grow(1).px(if mobile { 14 } else { 18 }).py(18))
                                VStack(gap: 4, style: Style.new().w_full().px(16).py(12).bg(c_pane_out()).border_t(1, c_line()).shrink(0)) {
                                    Text(style: Style.new().mono().font_size(12.5).color(c_ink2())) { "$$ grace build cli.grace --supercompile -o cli" }
                                    Text(style: Style.new().mono().font_size(12.5).color(c_accent())) { "note: --supercompile skipped (calls impure stdlib `std.sys.argc`); building native LLVM binary" }
                                }
                            }
                        }

                        HStack(gap: 16, style: Style.new().w_full().justify("between").items("center").wrap()) {
                            Text(style: Style.new().mono().font_size(13).color(c_ink3())) {
                                "153 B avg ELF vs Kampfer 167 B · 6/6 mutation soundness vs 0/6 · 0 hardcoded cheats"
                            }
                            HStack(gap: 24, style: Style.new().wrap()) {
                                @foot_link("full vs kampfer audit →", "/vs-kampfer",       false, false)
                                @foot_link("supercompiler docs →",    "/docs/guide-build", false, false)
                            }
                        }
                    }
                }

                // ── 06: NATIVE & WEB UI — Everywhere. ─────────────────────
                VStack(gap: 0, style: Style.new().w_full().pb_clamp(76.0, 8.8, 136.0).border_b(1, c_line())) {
                    @band_head(
                        vw, "06", "NATIVE & WEB UI", "Everywhere",
                        "Write one declarative std.ui codebase with order-independent Style values, Signals, HiDPI Canvas, and WebView — ship native on Linux, macOS, and the Web.",
                        "this website is site/app.grace compiled to wasm + real dom · zero js vm · zero gc · zero electron",
                        false
                    )
                    Grid(cols: if narrow { 1 } else { 3 }, gap: 20, style: Style.new().w_full().mb(24)) {
                        VStack(gap: 10, style: Style.new().p(26).bg(c_surface()).border(1, c_line())) {
                            HStack(style: Style.new().w_full().justify("between").items("center")) {
                                Text(style: Style.new().mono().font_size(12).bold().letter_spacing(0.08).color(c_accent())) { "LINUX DESKTOP" }
                                Text(style: Style.new().mono().font_size(12).color(c_ok())) { "~180 KB" }
                            }
                            Text(style: Style.new().font_size(21).extrabold().letter_spacing(-0.025).color(c_ink())) { "GDK 4 / GTK 4 + GSK" }
                            Text(style: Style.new().font_size(15).line_height(1.55).color(c_ink2())) {
                                "Pure C dlopen with GPU-accelerated GSK scene graph, Pango/Cairo text & canvas, and lazy WebKitGTK 6.0 with zero-airspace native overlays."
                            }
                        }
                        VStack(gap: 10, style: Style.new().p(26).bg(c_surface()).border(1, c_line())) {
                            HStack(style: Style.new().w_full().justify("between").items("center")) {
                                Text(style: Style.new().mono().font_size(12).bold().letter_spacing(0.08).color(c_accent())) { "MACOS DESKTOP" }
                                Text(style: Style.new().mono().font_size(12).color(c_ok())) { "~174 KB" }
                            }
                            Text(style: Style.new().font_size(21).extrabold().letter_spacing(-0.025).color(c_ink())) { "AppKit + WKWebView" }
                            Text(style: Style.new().font_size(15).line_height(1.55).color(c_ink2())) {
                                "Direct ObjC runtime bridge linking ONLY libSystem.B.dylib. CoreGraphics Retina 2× rendering, QuartzCore CALayer, and native WKWebView IPC."
                            }
                        }
                        VStack(gap: 10, style: Style.new().p(26).bg(c_surface()).border(1, c_line()).border_t(2, c_ok())) {
                            HStack(style: Style.new().w_full().justify("between").items("center")) {
                                Text(style: Style.new().mono().font_size(12).bold().letter_spacing(0.08).color(c_ok())) { "WEB (--TARGET WEB)" }
                                Text(style: Style.new().mono().font_size(12).color(c_ok())) { "LIVE: $backend_name" }
                            }
                            Text(style: Style.new().font_size(21).extrabold().letter_spacing(-0.025).color(c_ink())) { "Wasm32 + Zero-Dep DOM" }
                            Text(style: Style.new().font_size(15).line_height(1.55).color(c_ink2())) {
                                "Compiles to a compact WASI reactor streaming binary DOM patches, HiDPI Canvas2D, and sandboxed iframe WebViews — or one single .html file."
                            }
                        }
                    }

                    @grace_code_block(ui_snippet, if mobile { 12.5 } else { 15.5 }, 1.72, Style.new().w_full().px(if mobile { 16 } else { 34 }).py(if mobile { 18 } else { 28 }).bg(c_surface()).border_l(3, c_accent()))

                    HStack(gap: 16, style: Style.new().w_full().mt(22).justify("between").items("center").wrap()) {
                        Text(style: Style.new().mono().font_size(13).color(c_ink3())) {
                            "grace run site/app.grace  ·  grace run site/app.grace --target web"
                        }
                        @foot_link("read std.ui guide →", "/docs/guide-native-ui", false, false)
                    }
                }

                // ── 07: SELF-HOSTED — Built in Grace. ─────────────────────
                VStack(gap: 0, style: Style.new().w_full().pb_clamp(76.0, 8.8, 136.0).border_b(1, c_line())) {
                    @band_head(
                        vw, "07", "SELF-HOSTED", "Built in Grace",
                        "A 100% self-hosted compiler with 36 stdlib modules, unified html & ui view DSL, and a direct pure-Grace LLVM & Wasm32 pipeline.",
                        "stage-1 == stage-2 bit-identical llvm ir & elf · zero rust · zero node · zero wasm-ld",
                        false
                    )
                    HStack(gap: 20, style: Style.new().w_full().pb(24).mb(28).border_b(1, c_line()).justify("between").items("center").wrap()) {
                        HStack(gap: 28, style: Style.new().wrap()) {
                            @underline_tab("tour-0", "ARENAS & BORROWS",     tt == 0, 13.5, || { tour_tab.set(0); tour_copied.set_bool(false) })
                            @underline_tab("tour-1", "COMPTIME & TAGGED",    tt == 1, 13.5, || { tour_tab.set(1); tour_copied.set_bool(false) })
                            @underline_tab("tour-2", "REQUIRES & TOML/YAML", tt == 2, 13.5, || { tour_tab.set(2); tour_copied.set_bool(false) })
                            @underline_tab("tour-3", "DETERMINISTIC RACE",   tt == 3, 13.5, || { tour_tab.set(3); tour_copied.set_bool(false) })
                            @underline_tab("tour-4", "MUSTTAIL",             tt == 4, 13.5, || { tour_tab.set(4); tour_copied.set_bool(false) })
                            @underline_tab("tour-5", "NATIVE & WEB UI",      tt == 5, 13.5, || { tour_tab.set(5); tour_copied.set_bool(false) })
                        }
                        Button#tour-copy(
                            style: Style.new().px(14).py(7).radius(0).mono().font_size(12).bold().letter_spacing(0.08).bg(Color.transparent()).color(if tc_done { c_ok() } else { c_ink3() }).border(1, if tc_done { c_ok() } else { c_line2() }).shrink(0).cursor_pointer().hover(Style.new().color(c_ink()).border_color(c_ink())),
                            on_click: || { copy_text(cur_tour, tour_copied) }
                        ) { if tc_done { "COPIED" } else { "COPY" } }
                    }

                    @grace_code_block(cur_tour, if mobile { 12.5 } else { 17.0 }, 1.78, Style.new().w_full().px(if mobile { 16 } else { 38 }).py(if mobile { 18 } else { 34 }).bg(c_surface()).border_l(3, c_accent()))

                    HStack(gap: 16, style: Style.new().w_full().mt(24).justify("between").items("center").wrap()) {
                        Text(style: Style.new().mono().font_size(13).color(c_ink3())) { "deep-dive core feature docs:" }
                        HStack(gap: 20, style: Style.new().wrap()) {
                            @foot_link("comptime →",            "/docs/comptime",        false, false)
                            @foot_link("borrows & arenas →",    "/docs/ownership",       false, false)
                            @foot_link("dbm & requires →",      "/docs/verification",    false, false)
                            @foot_link("effects →",             "/docs/effects",         false, false)
                            @foot_link("become / ffi / wasm →", "/docs/systems",         false, false)
                            @foot_link("native & web ui →",     "/docs/guide-native-ui", false, false)
                            @foot_link("toml / yaml / simd →",  "/docs/guide-data",      false, false)
                        }
                    }
                }

                // ── CLOSING MONUMENT CTA LIST ─────────────────────────────
                VStack(gap: 0, style: Style.new().w_full().pt_clamp(76.0, 8.8, 136.0).pb(84)) {
                    HStack(gap: 0, style: Style.new().items("end").mb(56)) {
                        Text(style: Style.new().font_size_clamp(38.0, 8.2, 120.0).black().line_height(0.90).letter_spacing(-0.055).color(c_ink())) { "Start writing Grace" }
                        Text(style: Style.new().font_size_clamp(38.0, 8.2, 120.0).black().line_height(0.90).letter_spacing(-0.055).ml_em(-0.05).color(c_accent())) { "." }
                    }
                    VStack(gap: 0, style: Style.new().w_full().border_t(1, c_line())) {
                        @cta_row("cta-docs",     0, "Documentation & Tour",     "Overview, Language Tour, Core Features (Comptime, Borrows, DBM, Effects, Tail Calls) & Guides", "→", "/docs",                           false, false, cta_label_fs, narrow, cta_hover)
                        @cta_row("cta-comptime", 1, "Comptime & Core Features", "comptime, include_str, re\"...\"/sql\"...\", split borrows, requires/DBM, algebraic effects, become & FFI", "→", "/docs/comptime",          false, false, cta_label_fs, narrow, cta_hover)
                        @cta_row("cta-ui",       2, "Native & Web UI (std.ui)", "One Grace codebase compiling to Linux GTK 4, macOS AppKit, and zero-dep Web WASM/DOM",         "→", "/docs/guide-native-ui",           false, false, cta_label_fs, narrow, cta_hover)
                        @cta_row("cta-stdlib",   3, "Standard Library (36)",    "API reference for all 36 modules (std.ui, std.tls, std.h2, std.ann, std.gguf, std.simd, std.toml & std.yaml) · `grace doc`", "→", "/std", false, false, cta_label_fs, narrow, cta_hover)
                        @cta_row("cta-ichor",    4, "Grace 0.2.10 vs Ichor",    "8/8 sweep on default -O3 (2.05× geomean) · full ARM64 + x86_64 SIMD/crypto parity · honest M4 audit", "→", "/vs-ichor",               false, false, cta_label_fs, narrow, cta_hover)
                        @cta_row("cta-kampfer",  5, "Grace 0.2.8 vs Kampfer",   "153 B effect-verified ELF (vs 167 B) · 6/6 soundness proofs vs 0/6 · real -O3 speedups",       "→", "/vs-kampfer",                     false, false, cta_label_fs, narrow, cta_hover)
                        @cta_row("cta-spec",     6, "Architecture & Design",    "Provenance, algebraic effects, DBM prover, comptime, Blood vs Rust vs Grace",                  "→", "/spec",                           false, false, cta_label_fs, narrow, cta_hover)
                        @cta_row("cta-grammar",  7, "Formal Spec & Grammar",    "Complete EBNF grammar, lexical rules, type/effect semantics & worked examples (GRACE.md)",     "→", "/spec/grammar",                   false, false, cta_label_fs, narrow, cta_hover)
                        @cta_row("cta-gh",       8, "GitHub Repository",        "100% self-hosted Grace compiler, runtime, tests, benchmarks & this website (site/app.grace)",  "↗", "https://github.com/egoist/grace", true,  true,  cta_label_fs, narrow, cta_hover)
                    }
                }

                @build_footer()
            }
        }
    }
}
