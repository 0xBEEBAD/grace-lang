// site/pages/home.grace — Official Grace Landing Page (Hero + 7 Interactive Architectural Bands)

use std.str
use std.ui.{Signal, Color, Style}
use std.web.{UiNode}
use theme.*
use syntax.*
use canvas.*
use components.*

fn cmd_for_tab(idx: i64) -> str {
    if idx == 0 { return "mise use -g github:egoist/grace && grace new app && cd app && grace run" }
    if idx == 1 { return "grace build src/main.grace --supercompile -o hello" }
    if idx == 2 { return "grace run site/app.grace --target web --port 3000" }
    "sh bootstrap/build.sh --verify"
}

fn library_code(tab: i64) -> str {
    if tab == 0 { return "use std.sqlite.{Sqlite}\n\nfn main() {\n    var db = Sqlite.open_memory()\n    defer { db.close() }\n    assert(db.is_valid(), db.last_error())\n\n    var query = db.prepare(sql\"SELECT ? + ? AS total\")\n    assert(query.is_valid(), query.last_error())\n    let _ = query.reset().arg_i64(20).arg_i64(22)\n    assert(query.step(), query.last_error())\n    println(query.col_i64(0))\n}" }
    if tab == 1 { return "use std.postgres.{PgConn}\nuse std.sys\n\nfn main() with env.Read + net.Connect + net.Dns + fs.Read {\n    let uri = sys.env(\"DATABASE_URL\")\n    assert(uri != \"\", \"Set DATABASE_URL first\")\n    var db = PgConn.connect(uri)\n    defer { db.close() }\n    assert(db.is_valid(), db.last_error())\n\n    var query = db.prepare(sql\"SELECT $$1::bigint + $$2::bigint\")\n    assert(query.is_valid(), query.last_error())\n    let total = query.reset().arg_i64(20).arg_i64(22).query_i64()\n    assert(query.ok(), query.last_error())\n    println(total)\n}" }
    "use std.thread\n\nfn main() {\n    let base = 20\n    var worker = thread.spawn(|| { base + 22 })\n    assert worker.is_valid()\n    println(worker.join())\n}"
}

fn tour_code(idx: i64) -> str {
    if idx == 0 {
        return "impl Reader {\n    // modular split borrow: only locks `pos`, keeping `src` readable\n    pub fn advance(self.{mut pos}, n: i64) {\n        self.pos += n\n    }\n}\n\npub fn run(depth: i64) -> i64 {\n    with Arena.new() {\n        check(make_tree(depth)) // release the arena on scope exit\n    }\n}"
    }
    if idx == 1 {
        return "comptime fn factorial(n: i64) -> i64 {\n    if n <= 1 { return 1 }\n    n * factorial(n - 1)\n}\n\n// The native build cache tracks changes to this file\npub const SCHEMA: str = include_str(\"package.grace\")\n\npub fn main() -> i64 {\n    let f5 = comptime factorial(5)\n    // Compile-time checked regex (`invalid_regex`) & SQL (`sql_injection`)\n    let slug = re\"^[a-z0-9]+(-[a-z0-9]+)*$$\"\n    let stmt = sql\"SELECT id FROM users WHERE role = $$1\"\n    assert f5 == 120 && slug.len() > 0 && stmt.len() > 0\n    0\n}"
    }
    if idx == 2 {
        return "use std.toml.{TomlDoc}\nuse std.yaml.{YamlDoc}\n\n// The precondition puts idx inside the bounds of v\nfn safe_at(v: Vec[i64], idx: i64) -> i64\n    requires idx >= 0 && idx < v.len()\n{\n    v[idx]\n}\n\npub fn main() -> i64 {\n    let cfg = TomlDoc.parse(\"[db]\\nport = 5432\\n\")\n    let yml = YamlDoc.parse(\"service:\\n  name: api\\n\")\n    assert cfg.get_path_i64(\"db.port\") == 5432 && yml.get_path(\"service.name\") == \"api\"\n    0\n}"
    }
    if idx == 3 {
        return "pub fn main() -> i64 {\n    let winner = with task.deterministic(42) {\n        task.race(\n            || { task.sleep(10.ms); 100 },\n            || { task.sleep(2.ms);  200 },\n        )\n    }\n    assert winner == 200  // 2 ms of virtual time\n    0\n}"
    }
    if idx == 4 {
        return "fn eval(pc: i64, acc: i64) -> i64 {\n    if pc <= 0 { return acc }\n    become eval(pc - 1, acc + (pc & 7))  // tail call\n}\n\npub fn main() -> i64 {\n    println(eval(5_000_000, 0))\n    0\n}"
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
    library_tab: Signal,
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
    let effect_mobile = vw < 720.0
    let canvas_mobile = vw < 680.0
    let metric_cols: i64 = if vw < 600.0 { 1 } else if vw < 1080.0 { 2 } else { 4 }
    let cmd_fs = clampf(15.0, vw * 0.0148, 20.5)

    let ct = cmd_tab.get()
    let cmd_hov = cmd_hover.get_bool()
    let is_copied = copied_sig.get_bool()
    let cur_cmd = cmd_for_tab(ct)

    let bt = bench_tab.get()
    let selected = library_tab.get()
    let di = dbm_i.get()
    let dn = dbm_n.get()
    let dd = dbm_d.get()
    let dp = dbm_preset.get()

    let bounds_ok = di >= 0 && di < dn
    let div_ok = dd != 0
    let all_ok = bounds_ok && div_ok
    let dbm_msg = if all_ok {
        "BOTH CONDITIONS HOLD · 0 <= i < n AND d != 0"
    } else if !bounds_ok {
        "INDEX OUT OF BOUNDS · i MUST BE IN [0..n)"
    } else {
        "DIVISION BY ZERO · d MUST BE NONZERO"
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

    let pure_code = "use std.str\nuse std.collections.{HashMap}\nuse std.crypto\n\nstruct Pair { a: i64, b: i64 }\n\nfn main() {\n    var m = HashMap.new()\n    m[1] = 40\n    let p = Pair { a: m[1], b: 2 }\n    let h = crypto.sha256_str(\"grace\").slice(0, 8)\n    println(str.from_i64(p.a + p.b) + \":\" + h)\n}"
    let impure_code = "use std.sys\n\npub fn main() -> i64 {\n    // Reads external argv — cannot be frozen at compile time\n    println(sys.argc())\n    0\n}"
    let ui_snippet = "use std.ui.{App, Signal, Style, Color}\n\nwin.render(|| {\n    let dark = theme.get_bool()\n    ui {\n        VStack(gap: 16, style: Style.new().p(24).bg(Color.hex(0x050505))) {\n            Text(style: Style.new().font_size(28).black().color(Color.hex(0xf5f3ee))) {\n                \"Grace documentation\"\n            }\n            WebView#docs(html: web.markdown_to_html(md), style: Style.new().flex(1))\n        }\n    }\n})"

    let copy_block_bg = if is_copied { c_ok() } else if cmd_hov { c_accent() } else { c_ink() }

    ui {
        ScrollView#page(style: Style.new().flex(1).w_full().bg(c_bg()).items("center")) {
            VStack(gap: 0, style: Style.new().w_full().max_w(1380).px_clamp(20.0, 4.0, 56.0)) {

                // ── HERO: Monumental Swiss Typography ─────────────────────
                VStack(gap: 0, style: Style.new().w_full().pt(48)) {
                    HStack(gap: 0, style: Style.new().items("end")) {
                        Text(style: Style.new().font_size_clamp(60.0, 20.5, 304.0).black().line_height(0.82).letter_spacing(-0.028).ml_em(-0.03).color(c_ink())) { "GRACE" }
                        Text(style: Style.new().font_size_clamp(60.0, 20.5, 304.0).black().line_height(0.82).color(c_accent())) { "." }
                    }

                    VStack(gap: 6, style: Style.new().w_full().mt(44).pt(36).border_t(1, c_line())) {
                        Text(style: Style.new().font_size_clamp(30.4, 3.8, 55.2).bold().line_height(1.12).letter_spacing(-0.025).color(c_ink())) {
                            "A systems language that proves its own code."
                        }
                        Text(style: Style.new().font_size_clamp(30.4, 3.8, 55.2).bold().line_height(1.12).letter_spacing(-0.025).color(c_ink3())) {
                            "A self-hosted compiler for x86-64, ARM64 and WebAssembly."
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
                                    Text(style: Style.new().mono().font_size_clamp(13.0, 1.48, 20.5).medium().color(c_ink()).flex(1).text_align("left")) { { cur_cmd } }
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
                        @metric_cell("33/33 RUST",  "Beats or ties Rust 1.100 -O3 on all 33 core & stdlib workloads (up to 14.8× stdlib, 6.1× Mandelbrot)", metric_val_fs, false, false)
                        @metric_cell("574 ms",      "Uncached -O3 self-host of 71k LoC (5.7–7.8× faster than clang/rustc · 1.5–7.7 ms cached)", metric_val_fs, metric_cols >= 2, metric_cols == 1)
                        @metric_cell("11.5× DB",    "Faster SQLite & up to 1.49× faster PostgreSQL vs Rust (14/14 DB wins)", metric_val_fs, metric_cols == 4, metric_cols <= 2)
                        @metric_cell("8.0 KiB",     "Self-hosted native x86-64 ELF (18/19 wins/ties vs Clang 23 -O3 · 31/33 vs Blood 0.0.26)", metric_val_fs, metric_cols >= 2, metric_cols <= 2)
                    }
                }

                // ── 01: BENCHMARKS — Measured. ────────────────────────────
                VStack(gap: 0, style: Style.new().w_full().pb_clamp(76.0, 8.8, 136.0).border_b(1, c_line())) {
                    @band_head(
                        vw, "01", "BENCHMARKS", "Measured",
                        "Grace self-hosted native x86-64 vs Rust 1.100.1 (-O3 x86-64-v3), Blood 0.0.26 (LLVM), Clang 23 -O3, and Rust databases across 34 runtime & stdlib workloads plus compiler build speed. Every number is an ABBA-interleaved median with exact verified checksums.",
                        "30 wins & 3 ties vs rust (0 losses) · 31/33 vs blood · 18/19 vs clang -o3 · 574 ms -o3 self-host",
                        false
                    )
                    HStack(gap: 24, style: Style.new().w_full().pb(24).mb(28).border_b(1, c_line()).justify("between").items("center").wrap()) {
                        HStack(gap: if mobile { 14 } else { 22 }, style: Style.new().wrap()) {
                            @underline_tab("bench-0", "VS RUST · STD",   bt == 0, 14.0, || { bench_tab.set(0) })
                            @underline_tab("bench-1", "VS RUST · CORE",  bt == 1, 14.0, || { bench_tab.set(1) })
                            @underline_tab("bench-2", "VS RUST · RSS",   bt == 2, 14.0, || { bench_tab.set(2) })
                            @underline_tab("bench-3", "VS BLOOD · CORE", bt == 3, 14.0, || { bench_tab.set(3) })
                            @underline_tab("bench-4", "VS BLOOD · STD",  bt == 4, 14.0, || { bench_tab.set(4) })
                            @underline_tab("bench-5", "VS RUST · DB",    bt == 5, 14.0, || { bench_tab.set(5) })
                            @underline_tab("bench-6", "BUILD SPEED",     bt == 6, 14.0, || { bench_tab.set(6) })
                        }
                        Text(style: Style.new().mono().font_size(13).color(c_ink3())) {
                            if bt == 6 {
                                "ryzen 7 9700x · 5-run median · cold & cached native builds"
                            } else if bt == 5 {
                                "ryzen 7 9700x · 6-round median · rusqlite & tokio-postgres"
                            } else if bt == 3 || bt == 4 {
                                "ryzen 7 9700x · abba median · blood 0.0.26 llvm"
                            } else {
                                "ryzen 7 9700x · abba median · rustc 1.100.1 -O3 x86-64-v3"
                            }
                        }
                    }

                    if bench_mobile {
                        HStack(gap: 10, style: Style.new().w_full().pb(10).border_b(1, Color.hex(0x2a2a2a)).justify("between").items("center")) {
                            Text(style: Style.new().mono().font_size(11.5).semibold().color(c_ink3())) { "WORKLOAD" }
                            Text(style: Style.new().mono().font_size(11.5).semibold().color(if bt == 2 { c_ok() } else { c_accent() })) {
                                if bt == 6 { "GAIN · GRACE · BASELINE" } else if bt == 3 || bt == 4 { "GAIN · GRACE · BLOOD" } else { "GAIN · GRACE · RUST" }
                            }
                        }
                    } else {
                        HStack(gap: 16, style: Style.new().w_full().pb(12).border_b(1, Color.hex(0x2a2a2a)).items("center")) {
                            Text(style: Style.new().w(164).shrink(0).mono().font_size(13).semibold().color(c_ink3())) { "WORKLOAD" }
                            HStack(style: Style.new().flex(1).justify("between").items("center")) {
                                Text(style: Style.new().mono().font_size(13).semibold().color(if bt == 2 { c_ok() } else { c_accent() })) { "GRACE 0.3" }
                                Text(style: Style.new().mono().font_size(13).semibold().color(c_ink3())) {
                                    if bt == 6 { "BASELINE (100%)" } else if bt == 3 || bt == 4 { "BLOOD 0.0.26 (100%)" } else { "RUST 1.100 (100%)" }
                                }
                            }
                            Text(style: Style.new().w(104).shrink(0).mono().font_size(13).semibold().color(c_ink3()).text_align("right")) { "RATIO" }
                            Text(style: Style.new().w(118).shrink(0).mono().font_size(13).semibold().color(c_ink()).text_align("right")) { "GRACE" }
                            Text(style: Style.new().w(118).shrink(0).mono().font_size(13).semibold().color(c_ink3()).text_align("right")) {
                                if bt == 6 { "BASELINE" } else if bt == 3 || bt == 4 { "BLOOD" } else { "RUST" }
                            }
                        }
                    }

                    VStack(gap: 0, style: Style.new().w_full()) {
                        if bt == 0 {
                            @bench_row("toml (10k)",  68.0,   "14.8×", "2.73 ms",  "40.4 ms",  1, bench_mobile)
                            @bench_row("hex (32M)",   96.0,   "10.4×", "10.4 ms",  "109 ms",   1, bench_mobile)
                            @bench_row("json (7.8M)", 102.0,  "9.8×",  "5.00 ms",  "48.9 ms",  1, bench_mobile)
                            @bench_row("gzip (4M)",   157.0,  "6.4×",  "6.38 ms",  "40.6 ms",  1, bench_mobile)
                            @bench_row("hashmap",     205.0,  "4.9×",  "12.6 ms",  "61.1 ms",  1, bench_mobile)
                            @bench_row("base64",      212.0,  "4.7×",  "8.14 ms",  "38.5 ms",  1, bench_mobile)
                            @bench_row("aes-gcm",     224.0,  "4.5×",  "13.4 ms",  "59.7 ms",  1, bench_mobile)
                            @bench_row("churn (4GB)", 284.0,  "3.5×",  "80.4 ms",  "283 ms",   1, bench_mobile)
                            @bench_row("sort (2M)",   380.0,  "2.6×",  "9.11 ms",  "24.0 ms",  1, bench_mobile)
                            @bench_row("crc32 (100M)",433.0,  "2.3×",  "9.44 ms",  "21.8 ms",  1, bench_mobile)
                            @bench_row("crc32c",      477.0,  "2.1×",  "11.4 ms",  "23.9 ms",  1, bench_mobile)
                            @bench_row("heap (1M)",   717.0,  "1.39×", "41.0 ms",  "57.1 ms",  1, bench_mobile)
                            @bench_row("sha256",      729.0,  "1.37×", "27.8 ms",  "38.1 ms",  1, bench_mobile)
                            @bench_row("sha512",      974.0,  "1.03×", "63.5 ms",  "65.1 ms",  1, bench_mobile)
                        } else if bt == 1 {
                            @bench_row("mandelbrot",  163.0,  "6.1×",  "97.3 ms",  "596 ms",   1, bench_mobile)
                            @bench_row("mt_mandel",   178.0,  "5.6×",  "13.7 ms",  "76.8 ms",  1, bench_mobile)
                            @bench_row("churn (4GB)", 289.0,  "3.5×",  "82.1 ms",  "284 ms",   1, bench_mobile)
                            @bench_row("tail_lcg",    484.0,  "2.1×",  "2.88 ms",  "5.95 ms",  1, bench_mobile)
                            @bench_row("mergesort",   572.0,  "1.75×", "71.9 ms",  "126 ms",   1, bench_mobile)
                            @bench_row("raytrace",    646.0,  "1.55×", "34.6 ms",  "53.5 ms",  1, bench_mobile)
                            @bench_row("spectral",    672.0,  "1.49×", "123 ms",   "183 ms",   1, bench_mobile)
                            @bench_row("nbody",       688.0,  "1.45×", "132 ms",   "192 ms",   1, bench_mobile)
                            @bench_row("dijkstra",    722.0,  "1.39×", "58.3 ms",  "80.8 ms",  1, bench_mobile)
                            @bench_row("fannkuch",    732.0,  "1.37×", "1136 ms",  "1551 ms",  1, bench_mobile)
                            @bench_row("vecsum",      813.0,  "1.23×", "26.7 ms",  "32.9 ms",  1, bench_mobile)
                            @bench_row("fft (1M)",    824.0,  "1.21×", "27.9 ms",  "33.9 ms",  1, bench_mobile)
                            @bench_row("trees (ar)",  923.0,  "1.08×", "94.2 ms",  "102 ms",   1, bench_mobile)
                            @bench_row("nqueens",     938.0,  "1.07×", "113 ms",   "120 ms",   1, bench_mobile)
                            @bench_row("vm_dispatch", 947.0,  "1.06×", "40.7 ms",  "43.0 ms",  1, bench_mobile)
                            @bench_row("matmul",      989.0,  "1.01×", "11.9 ms",  "12.0 ms",  1, bench_mobile)
                            @bench_row("qsort (2M)",  998.0,  "1.00×", "109 ms",   "109 ms",   0, bench_mobile)
                            @bench_row("sieve (50M)", 1000.0, "1.00×", "110 ms",   "110 ms",   0, bench_mobile)
                            @bench_row("collatz",     1000.0, "1.00×", "75.7 ms",  "75.5 ms",  0, bench_mobile)
                        } else if bt == 2 {
                            @bench_row("toml (10k)",  80.0,   "-92%",  "3.2 MiB",  "40.6 MiB", 2, bench_mobile)
                            @bench_row("json (7.8M)", 156.0,  "-84%",  "17.4 MiB", "111.8 MiB",2, bench_mobile)
                            @bench_row("hashmap",     509.0,  "-49%",  "18.5 MiB", "36.3 MiB", 2, bench_mobile)
                            @bench_row("mt_mandel",   583.0,  "-42%",  "1.4 MiB",  "2.4 MiB",  2, bench_mobile)
                            @bench_row("mandelbrot",  609.0,  "-39%",  "1.4 MiB",  "2.3 MiB",  2, bench_mobile)
                            @bench_row("vm_dispatch", 609.0,  "-39%",  "1.4 MiB",  "2.3 MiB",  2, bench_mobile)
                            @bench_row("collatz",     636.0,  "-36%",  "1.4 MiB",  "2.2 MiB",  2, bench_mobile)
                            @bench_row("aes-gcm",     652.0,  "-35%",  "64.0 MiB", "98.1 MiB", 2, bench_mobile)
                            @bench_row("base64",      686.0,  "-31%",  "74.7 MiB", "108.8 MiB",2, bench_mobile)
                            @bench_row("matmul",      720.0,  "-28%",  "5.9 MiB",  "8.2 MiB",  2, bench_mobile)
                            @bench_row("hex (32M)",   736.0,  "-26%",  "96.0 MiB", "130.4 MiB",2, bench_mobile)
                            @bench_row("churn (4GB)", 760.0,  "-24%",  "7.6 MiB",  "10.0 MiB", 2, bench_mobile)
                            @bench_row("heap (1M)",   785.0,  "-22%",  "7.6 MiB",  "9.7 MiB",  2, bench_mobile)
                            @bench_row("fft (1M)",    850.0,  "-15%",  "15.9 MiB", "18.7 MiB", 2, bench_mobile)
                        } else if bt == 3 {
                            @bench_row("race (1k)",   10.0,   "1505×", "0.25 ms",  "382 ms",   1, bench_mobile)
                            @bench_row("mandelbrot",  163.0,  "6.1×",  "97.3 ms",  "595 ms",   1, bench_mobile)
                            @bench_row("mt_mandel",   178.0,  "5.6×",  "13.7 ms",  "76.6 ms",  1, bench_mobile)
                            @bench_row("trees",       203.0,  "4.9×",  "94.2 ms",  "464 ms",   1, bench_mobile)
                            @bench_row("churn (4GB)", 257.0,  "3.9×",  "82.1 ms",  "319 ms",   1, bench_mobile)
                            @bench_row("vecsum",      287.0,  "3.5×",  "26.7 ms",  "93.0 ms",  1, bench_mobile)
                            @bench_row("mergesort",   568.0,  "1.76×", "71.9 ms",  "127 ms",   1, bench_mobile)
                            @bench_row("tail_lcg",    609.0,  "1.64×", "2.88 ms",  "4.73 ms",  1, bench_mobile)
                            @bench_row("raytrace",    612.0,  "1.63×", "34.6 ms",  "56.5 ms",  1, bench_mobile)
                            @bench_row("collatz",     630.0,  "1.59×", "75.7 ms",  "120 ms",   1, bench_mobile)
                            @bench_row("spectral",    662.0,  "1.51×", "123 ms",   "186 ms",   1, bench_mobile)
                            @bench_row("fft (1M)",    785.0,  "1.27×", "27.9 ms",  "35.5 ms",  1, bench_mobile)
                            @bench_row("nbody",       792.0,  "1.26×", "132 ms",   "167 ms",   1, bench_mobile)
                            @bench_row("fannkuch",    842.0,  "1.19×", "1136 ms",  "1350 ms",  1, bench_mobile)
                            @bench_row("sieve (50M)", 879.0,  "1.14×", "110 ms",   "125 ms",   1, bench_mobile)
                            @bench_row("nqueens",     907.0,  "1.10×", "113 ms",   "124 ms",   1, bench_mobile)
                            @bench_row("dijkstra",    927.0,  "1.08×", "58.3 ms",  "62.9 ms",  1, bench_mobile)
                            @bench_row("vm_dispatch", 944.0,  "1.06×", "40.7 ms",  "43.1 ms",  1, bench_mobile)
                            @bench_row("qsort (2M)",  964.0,  "1.04×", "109 ms",   "113 ms",   1, bench_mobile)
                        } else if bt == 4 {
                            @bench_row("churn (4GB)", 252.0,  "4.0×",  "80.4 ms",  "319 ms",   1, bench_mobile)
                            @bench_row("crc32c",      289.0,  "3.5×",  "11.4 ms",  "39.5 ms",  1, bench_mobile)
                            @bench_row("crc32 (100M)",393.0,  "2.5×",  "9.44 ms",  "24.1 ms",  1, bench_mobile)
                            @bench_row("base64",      428.0,  "2.3×",  "8.14 ms",  "19.0 ms",  1, bench_mobile)
                            @bench_row("hex (32M)",   447.0,  "2.2×",  "10.4 ms",  "23.4 ms",  1, bench_mobile)
                            @bench_row("sort (2M)",   464.0,  "2.2×",  "9.11 ms",  "19.6 ms",  1, bench_mobile)
                            @bench_row("gzip (4M)",   505.0,  "1.98×", "6.38 ms",  "12.6 ms",  1, bench_mobile)
                            @bench_row("hashmap",     534.0,  "1.87×", "12.6 ms",  "23.5 ms",  1, bench_mobile)
                            @bench_row("aes-gcm",     546.0,  "1.83×", "13.4 ms",  "24.6 ms",  1, bench_mobile)
                            @bench_row("heap (1M)",   629.0,  "1.59×", "41.0 ms",  "65.2 ms",  1, bench_mobile)
                            @bench_row("json (7.8M)", 675.0,  "1.48×", "5.00 ms",  "7.41 ms",  1, bench_mobile)
                            @bench_row("sha256",      745.0,  "1.34×", "27.8 ms",  "37.3 ms",  1, bench_mobile)
                            @bench_row("sha512",      1000.0, "0.99×", "63.5 ms",  "62.6 ms",  0, bench_mobile)
                        } else if bt == 5 {
                            @bench_row("sqlite sparse", 87.0,  "11.5×", "2.6 ms",   "29.3 ms",  1, bench_mobile)
                            @bench_row("sqlite pk",     111.0, "9.0×",  "3.4 ms",   "30.3 ms",  1, bench_mobile)
                            @bench_row("sqlite agg",    158.0, "6.3×",  "52.6 ms",  "333.0 ms", 1, bench_mobile)
                            @bench_row("sqlite idx",    185.0, "5.4×",  "10.7 ms",  "57.6 ms",  1, bench_mobile)
                            @bench_row("sqlite insert", 511.0, "2.0×",  "23.2 ms",  "45.5 ms",  1, bench_mobile)
                            @bench_row("pg json",       671.0, "1.49×", "7.9 ms",   "11.7 ms",  1, bench_mobile)
                            @bench_row("sqlite file",   705.0, "1.42×", "85.9 ms",  "121.9 ms", 1, bench_mobile)
                            @bench_row("pg pipeline",   728.0, "1.37×", "50.1 ms",  "68.9 ms",  1, bench_mobile)
                        } else {
                            @bench_row("web site warm",  33.0,  "30.4×", "88.8 ms",  "2700 ms",  1, bench_mobile)
                            @bench_row("sieve cached",   38.0,  "26.6×", "1.49 ms",  "39.6 ms",  1, bench_mobile)
                            @bench_row("self-host hit",  40.0,  "25.1×", "7.72 ms",  "194 ms",   1, bench_mobile)
                            @bench_row("dijkstra -O3",   128.0, "7.8×",  "8.76 ms",  "68.6 ms",  1, bench_mobile)
                            @bench_row("sieve -O3",      164.0, "6.1×",  "6.48 ms",  "39.6 ms",  1, bench_mobile)
                            @bench_row("raytrace -O3",   171.0, "5.9×",  "9.32 ms",  "54.6 ms",  1, bench_mobile)
                            @bench_row("web site cold",  194.0, "5.1×",  "200 ms",   "1030 ms",  1, bench_mobile)
                            @bench_row("self-host -O3",  195.0, "5.1×",  "574 ms",   "2940 ms",  1, bench_mobile)
                            @bench_row("self-host -O0",  263.0, "3.8×",  "292 ms",   "1110 ms",  1, bench_mobile)
                        }
                    }

                    HStack(gap: 16, style: Style.new().w_full().mt(24).justify("between").items("center").wrap()) {
                        Text(style: Style.new().mono().font_size(13).color(c_ink3())) {
                            if bt == 6 {
                                "71k loc compiler · sieve/dijkstra/raytrace vs rustc -O3 · self-host & web vs grace 0.3.2"
                            } else if bt == 5 {
                                "pure-grace sqlite & postgres vs rust 1.100 · exact checksums & integrity_check"
                            } else if bt == 3 || bt == 4 {
                                "self-hosted native --release · blood 0.0.26 llvm · python3 bench/run.py"
                            } else {
                                "self-hosted native --release · rustc 1.100.1 -O3 x86-64-v3 · python3 bench/run.py & run_stdlib.py"
                            }
                        }
                        HStack(gap: 24, style: Style.new().wrap()) {
                            @foot_link("rust std poster ↗",  "/bench-rust-stdlib.png", true,  true)
                            @foot_link("rust core poster ↗", "/bench-rust.png",        true,  true)
                            @foot_link("blood core poster ↗","/bench-blood.png",       true,  true)
                            @foot_link("blood std poster ↗", "/bench-stdlib.png",      true,  true)
                            @foot_link("db results ↗",       "https://github.com/egoist/grace/blob/master/bench/db/results.md", true, true)
                            @foot_link("vs ichor →",         "/vs-ichor",              false, false)
                            @foot_link("vs kampfer →",       "/vs-kampfer",            false, false)
                        }
                    }
                }

                // ── 02: STANDARD LIBRARY ───────────────────────────────
                VStack(gap: 0, style: Style.new().w_full().pb_clamp(76.0, 8.8, 136.0).border_b(1, c_line())) {
                    @band_head(
                        vw, "02", "STANDARD LIBRARY", "Built in",
                        "Run SQL in memory, connect to a PostgreSQL server or start a native worker. Each example computes the same sum.",
                        "save a sample as main.grace · run it with grace run main.grace",
                        false
                    )
                    HStack(gap: 24, style: Style.new().w_full().pb(24).mb(28).border_b(1, c_line()).justify("between").items("center").wrap()) {
                        HStack(gap: if mobile { 20 } else { 32 }, style: Style.new().wrap()) {
                            @underline_tab("library-0", "SQLITE", selected == 0, 14.0, || { library_tab.set(0) })
                            @underline_tab("library-1", "POSTGRESQL", selected == 1, 14.0, || { library_tab.set(1) })
                            @underline_tab("library-2", "THREADS", selected == 2, 14.0, || { library_tab.set(2) })
                        }
                        Text(style: Style.new().mono().font_size(13).color(c_ink3())) {
                            if selected == 1 { "set DATABASE_URL to a test database" } else { "runs locally" }
                        }
                    }
                    @grace_code_block(library_code(selected), if mobile { 12.5 } else { 17.0 }, 1.72, Style.new().w_full().px(if mobile { 16 } else { 34 }).py(if mobile { 18 } else { 28 }).bg(c_surface()).border_l(3, c_accent()))
                    HStack(gap: 16, style: Style.new().w_full().mt(24).justify("between").items("center").wrap()) {
                        Text(style: Style.new().mono().font_size(14).color(c_ok())) { "OUTPUT · 42" }
                        HStack(gap: 24, style: Style.new().wrap()) {
                            @foot_link("database guide →", "/docs/guide-databases", false, false)
                            @foot_link("threads →", "/std/thread", false, false)
                            @foot_link("all modules →", "/std", false, false)
                        }
                    }
                }

                // ── 03: STATIC VERIFICATION — Proved. ─────────────────────
                VStack(gap: 0, style: Style.new().w_full().pb_clamp(76.0, 8.8, 136.0).border_b(1, c_line())) {
                    @band_head(
                        vw, "03", "STATIC VERIFICATION", "Proved",
                        "Grace tracks relationships between integers to check array bounds and nonzero divisors before code generation.",
                        "adjust the index, buffer length and divisor to see which conditions hold",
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
                            "bounds and divisor demo · buf[i] / d"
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
                                if di < dn { "PROVED · UPPER BOUND" } else { "VIOLATED · OUT OF BOUNDS" }
                            }
                        }
                        VStack(gap: 10) {
                            Text(style: Style.new().mono().font_size_clamp(20.0, 2.2, 28.0).semibold().color(c_ink())) { "d != 0" }
                            Text(style: Style.new().mono().font_size(14.5).semibold().color(if div_ok { c_ok() } else { c_accent() })) {
                                if div_ok { "PROVED · NONZERO DIVISOR" } else { "VIOLATED · DIVIDE BY ZERO" }
                            }
                        }
                    }

                    Box(style: Style.new().w_full().mt(32).pt(20).border_t(1, c_line())) {
                        Text#dbm-caption(style: Style.new().mono().font_size(17).semibold().color(if all_ok { c_ok() } else { c_accent() })) {
                            { dbm_msg }
                        }
                    }
                }

                // ── 04: MEMORY MODEL — Zero trace. ────────────────────────
                VStack(gap: 0, style: Style.new().w_full().pb_clamp(76.0, 8.8, 136.0).border_b(1, c_line())) {
                    @band_head(
                        vw, "04", "MEMORY MODEL", "Zero trace",
                        "Use a scoped arena for temporary values that can all be released together.",
                        "allocate a few blocks, then exit the scope to reclaim them together",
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
                            "four blocks per allocation · 48 blocks per arena"
                        }
                    }

                    Canvas#arena-canvas(
                        style: Style.new().w_full().h(if canvas_mobile { 460 } else { 292 }).bg(c_bg()),
                        on_draw: |ctx| { draw_arena_sim(ctx, ac, astep, aclrd) }
                    )
                }

                // ── 05: ALGEBRAIC EFFECTS — Contained. ────────────────────
                VStack(gap: 0, style: Style.new().w_full().pb_clamp(76.0, 8.8, 136.0).border_b(1, c_line())) {
                    @band_head(
                        vw, "05", "ALGEBRAIC EFFECTS", "Contained",
                        "Declare the capabilities a function needs in its with clause. Grace checks calls against those declarations.",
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
                        style: Style.new().w_full().h(if effect_mobile { 296 } else { 284 }).bg(c_bg()),
                        on_draw: |ctx| { draw_effect_firewall(ctx, cm) }
                    )
                }

                // ── 06: SUPERCOMPILATION — 142 B. ─────────────────────────
                VStack(gap: 0, style: Style.new().w_full().pb_clamp(76.0, 8.8, 136.0).border_b(1, c_line())) {
                    @band_head(
                        vw, "06", "SUPERCOMPILATION", "142 B",
                        "On Linux x86-64, --supercompile can run a closed program at build time and emit an ELF that replays its output and exit code.",
                        "142 bytes before the payload for 1–127 bytes of output and exit status zero",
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
                                    Text(style: Style.new().mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ok()).shrink(0)) { "→ 154 B ELF" }
                                }
                                @grace_code_block(pure_code, if mobile { 12.0 } else { 13.5 }, 1.62, Style.new().w_full().grow(1).px(if mobile { 14 } else { 18 }).py(18))
                                VStack(gap: 4, style: Style.new().w_full().px(16).py(12).bg(c_pane_out()).border_t(1, c_line()).shrink(0)) {
                                    Text(style: Style.new().mono().font_size(12.5).color(c_ink2())) { "$$ grace build pure.grace --supercompile -o pure" }
                                    Text(style: Style.new().mono().font_size(12.5).color(c_ok())) { "Output · 42:e010fd1c" }
                                }
                            }

                            VStack(gap: 0, style: Style.new().bg(c_pane_bg()).border(1, c_line())) {
                                HStack(gap: 8, style: Style.new().w_full().px(16).py(12).border_b(1, c_line()).justify("between").items("center").wrap().shrink(0)) {
                                    Text(style: Style.new().mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3())) { "IMPURE · CLI ARGS, FS, NET, OR TIME" }
                                    Text(style: Style.new().mono().font_size(11.5).bold().letter_spacing(0.08).color(c_accent()).shrink(0)) { "→ NATIVE -O3" }
                                }
                                @grace_code_block(impure_code, if mobile { 12.0 } else { 13.5 }, 1.62, Style.new().w_full().grow(1).px(if mobile { 14 } else { 18 }).py(18))
                                VStack(gap: 4, style: Style.new().w_full().px(16).py(12).bg(c_pane_out()).border_t(1, c_line()).shrink(0)) {
                                    Text(style: Style.new().mono().font_size(12.5).color(c_ink2())) { "$$ grace build cli.grace --supercompile -o cli" }
                                    Text(style: Style.new().mono().font_size(12.5).color(c_accent())) { "Grace keeps the native program so it can read its arguments." }
                                }
                            }
                        }

                        HStack(gap: 16, style: Style.new().w_full().justify("between").items("center").wrap()) {
                            Text(style: Style.new().mono().font_size(13).color(c_ink3())) {
                                "Use --supercompile only with trusted code."
                            }
                            HStack(gap: 24, style: Style.new().wrap()) {
                                @foot_link("historical comparison →", "/vs-kampfer",       false, false)
                                @foot_link("supercompiler docs →",    "/docs/guide-build", false, false)
                            }
                        }
                    }
                }

                // ── 07: NATIVE & WEB UI — Everywhere. ─────────────────────
                VStack(gap: 0, style: Style.new().w_full().pb_clamp(76.0, 8.8, 136.0).border_b(1, c_line())) {
                    @band_head(
                        vw, "07", "NATIVE & WEB UI", "Everywhere",
                        "Build windows, reactive views and canvas drawings with std.ui on Linux, macOS and the web.",
                        "this site uses webassembly and a javascript host · windows desktop ui is deferred",
                        false
                    )
                    Grid(cols: if narrow { 1 } else { 3 }, gap: 20, style: Style.new().w_full().mb(24)) {
                        VStack(gap: 10, style: Style.new().p(26).bg(c_surface()).border(1, c_line())) {
                            HStack(style: Style.new().w_full().justify("between").items("center")) {
                                Text(style: Style.new().mono().font_size(12).bold().letter_spacing(0.08).color(c_accent())) { "LINUX DESKTOP" }
                                Text(style: Style.new().mono().font_size(12).color(c_ok())) { "GTK 4" }
                            }
                            Text(style: Style.new().font_size(21).extrabold().letter_spacing(-0.025).color(c_ink())) { "GDK 4 / GTK 4 + GSK" }
                            Text(style: Style.new().font_size(15).line_height(1.55).color(c_ink2())) {
                                "The Grace host loads GTK 4 dynamically, draws with Cairo and loads WebKitGTK for embedded web content."
                            }
                        }
                        VStack(gap: 10, style: Style.new().p(26).bg(c_surface()).border(1, c_line())) {
                            HStack(style: Style.new().w_full().justify("between").items("center")) {
                                Text(style: Style.new().mono().font_size(12).bold().letter_spacing(0.08).color(c_accent())) { "MACOS DESKTOP" }
                                Text(style: Style.new().mono().font_size(12).color(c_ok())) { "AppKit" }
                            }
                            Text(style: Style.new().font_size(21).extrabold().letter_spacing(-0.025).color(c_ink())) { "AppKit + WKWebView" }
                            Text(style: Style.new().font_size(15).line_height(1.55).color(c_ink2())) {
                                "The Grace host calls AppKit through the Objective-C runtime and uses WKWebView for embedded web content."
                            }
                        }
                        VStack(gap: 10, style: Style.new().p(26).bg(c_surface()).border(1, c_line()).border_t(2, c_ok())) {
                            HStack(style: Style.new().w_full().justify("between").items("center")) {
                                Text(style: Style.new().mono().font_size(12).bold().letter_spacing(0.08).color(c_ok())) { "WEB (--TARGET WEB)" }
                                Text(style: Style.new().mono().font_size(12).color(c_ok())) { "LIVE: $backend_name" }
                            }
                            Text(style: Style.new().font_size(21).extrabold().letter_spacing(-0.025).color(c_ink())) { "WebAssembly + DOM" }
                            Text(style: Style.new().font_size(15).line_height(1.55).color(c_ink2())) {
                                "The browser host connects WebAssembly to DOM events and Canvas 2D. Build a directory bundle or a single HTML file."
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

                // ── 08: SELF-HOSTED — Built in Grace. ─────────────────────
                VStack(gap: 0, style: Style.new().w_full().pb_clamp(76.0, 8.8, 136.0).border_b(1, c_line())) {
                    @band_head(
                        vw, "08", "SELF-HOSTED", "Built in Grace",
                        "Grace checks your source, lowers it to MIR and writes machine code directly. The compiler, runtime and standard library are written in Grace.",
                        "sh bootstrap/build.sh --verify compares successive compiler binaries byte for byte",
                        false
                    )
                    HStack(gap: 20, style: Style.new().w_full().pb(24).mb(28).border_b(1, c_line()).justify("between").items("center").wrap()) {
                        HStack(gap: 28, style: Style.new().wrap()) {
                            @underline_tab("tour-0", "ARENAS & BORROWS",     tt == 0, 13.5, || { tour_tab.set(0); tour_copied.set_bool(false) })
                            @underline_tab("tour-1", "COMPTIME & TAGGED",    tt == 1, 13.5, || { tour_tab.set(1); tour_copied.set_bool(false) })
                            @underline_tab("tour-2", "REQUIRES & TOML/YAML", tt == 2, 13.5, || { tour_tab.set(2); tour_copied.set_bool(false) })
                            @underline_tab("tour-3", "DETERMINISTIC RACE",   tt == 3, 13.5, || { tour_tab.set(3); tour_copied.set_bool(false) })
                            @underline_tab("tour-4", "TAIL CALLS",             tt == 4, 13.5, || { tour_tab.set(4); tour_copied.set_bool(false) })
                            @underline_tab("tour-5", "NATIVE & WEB UI",      tt == 5, 13.5, || { tour_tab.set(5); tour_copied.set_bool(false) })
                        }
                        Button#tour-copy(
                            style: Style.new().px(14).py(7).radius(0).mono().font_size(12).bold().letter_spacing(0.08).bg(Color.transparent()).color(if tc_done { c_ok() } else { c_ink3() }).border(1, if tc_done { c_ok() } else { c_line2() }).shrink(0).cursor_pointer().hover(Style.new().color(c_ink()).border_color(c_ink())),
                            on_click: || { copy_text(cur_tour, tour_copied) }
                        ) { if tc_done { "COPIED" } else { "COPY" } }
                    }

                    @grace_code_block(cur_tour, if mobile { 12.5 } else { 17.0 }, 1.78, Style.new().w_full().px(if mobile { 16 } else { 38 }).py(if mobile { 18 } else { 34 }).bg(c_surface()).border_l(3, c_accent()))

                    HStack(gap: 16, style: Style.new().w_full().mt(24).justify("between").items("center").wrap()) {
                        Text(style: Style.new().mono().font_size(13).color(c_ink3())) { "core guides" }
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
                        Text(style: Style.new().font_size_clamp(38.0, 8.2, 120.0).black().line_height(0.90).letter_spacing(-0.04).color(c_ink())) { "Start writing Grace" }
                        Text(style: Style.new().font_size_clamp(38.0, 8.2, 120.0).black().line_height(0.90).ml_em(0.01).color(c_accent())) { "." }
                    }
                    VStack(gap: 0, style: Style.new().w_full().border_t(1, c_line())) {
                        @cta_row("cta-docs",     0, "Documentation & Tour",     "Overview, Language Tour, Core Features (Comptime, Borrows, DBM, Effects, Tail Calls) & Guides", "→", "/docs",                           false, false, cta_label_fs, narrow, cta_hover)
                        @cta_row("cta-comptime", 1, "Comptime & Core Features", "comptime, include_str, re\"...\"/sql\"...\", split borrows, requires/DBM, algebraic effects, become & FFI", "→", "/docs/comptime",          false, false, cta_label_fs, narrow, cta_hover)
                        @cta_row("cta-ui",       2, "Native & Web UI (std.ui)", "Desktop windows on Linux and macOS, plus browser interfaces with WebAssembly",         "→", "/docs/guide-native-ui",           false, false, cta_label_fs, narrow, cta_hover)
                        @cta_row("cta-stdlib",   3, "Standard Library",         "Browse API documentation generated from the standard library sources", "→", "/std", false, false, cta_label_fs, narrow, cta_hover)
                        @cta_row("cta-db",       4, "SQLite & PostgreSQL",      "Prepared statements, transactions, file compatibility, TLS, COPY and pooling", "→", "/docs/guide-databases", false, false, cta_label_fs, narrow, cta_hover)
                        @cta_row("cta-build",    5, "Builds & cross-compilation", "Build the compiler, inspect MIR, use the cache and test another architecture", "→", "/docs/guide-build", false, false, cta_label_fs, narrow, cta_hover)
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
