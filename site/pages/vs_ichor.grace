// site/pages/vs_ichor.grace — Grace 0.3.6 vs Ichor 0.4.1 Head-to-Head Zero-LLVM Benchmark

use std.str
use std.ui.{Style}
use std.web.{UiNode}
use theme.*
use components.*

fn ichor_std_row(wk: str, ich: str, grc: str, spd: str, rss: str, elf: str, is_tot: bool) -> UiNode {
    let row_st = if is_tot {
        Style.new().w_full().py(14).px(16).bg(c_tbl_tot()).border_t(1, c_line2()).items("center")
    } else {
        Style.new().w_full().py(13).px(16).border_b(1, c_line()).items("center")
    }
    let w_st = Style.new().w(200).shrink(0).mono().font_size(13.5).color(c_ink())
    ui {
        HStack(gap: 10, style: row_st) {
            Text(style: if is_tot { w_st.bold() } else { w_st }) { { wk } }
            Text(style: Style.new().flex(1).mono().font_size(13.5).bold().color(c_ok()).text_align("right")) { { grc } }
            Text(style: Style.new().flex(1).mono().font_size(13.5).color(if is_tot { c_ink() } else { c_ink3() }).text_align("right")) { { ich } }
            Text(style: Style.new().flex(1).mono().font_size(13.5).bold().color(c_ok()).text_align("right")) { { spd } }
            Text(style: Style.new().w(160).shrink(0).mono().font_size(13).color(if is_tot { c_ink() } else { c_ink2() }).text_align("right")) { { rss } }
            Text(style: Style.new().w(136).shrink(0).mono().font_size(13).color(if is_tot { c_ink() } else { c_ink2() }).text_align("right")) { { elf } }
        }
    }
}

fn ichor_cg_row(wk: str, grc: str, ich: str, ich_na: str, spd: str, rss: str, is_tot: bool) -> UiNode {
    let row_st = if is_tot {
        Style.new().w_full().py(14).px(16).bg(c_tbl_tot()).border_t(1, c_line2()).items("center")
    } else {
        Style.new().w_full().py(13).px(16).border_b(1, c_line()).items("center")
    }
    let w_st = Style.new().w(200).shrink(0).mono().font_size(13.5).color(c_ink())
    ui {
        HStack(gap: 10, style: row_st) {
            Text(style: if is_tot { w_st.bold() } else { w_st }) { { wk } }
            Text(style: Style.new().flex(1).mono().font_size(13.5).bold().color(c_ok()).text_align("right")) { { grc } }
            Text(style: Style.new().flex(1).mono().font_size(13.5).color(if is_tot { c_ink() } else { c_ink3() }).text_align("right")) { { ich } }
            Text(style: Style.new().flex(1).mono().font_size(13.5).color(if is_tot { c_ink() } else { c_ink3() }).text_align("right")) { { ich_na } }
            Text(style: Style.new().flex(1).mono().font_size(13.5).bold().color(c_ok()).text_align("right")) { { spd } }
            Text(style: Style.new().w(160).shrink(0).mono().font_size(13).color(if is_tot { c_ink() } else { c_ink2() }).text_align("right")) { { rss } }
        }
    }
}

fn ichor_bld_row(wk: str, g_cold: str, g_warm: str, i_cold: str, ratio: str, note: str, is_tot: bool) -> UiNode {
    let row_st = if is_tot {
        Style.new().w_full().py(14).px(16).bg(c_tbl_tot()).border_t(1, c_line2()).items("center")
    } else {
        Style.new().w_full().py(13).px(16).border_b(1, c_line()).items("center")
    }
    let w_st = Style.new().w(180).shrink(0).mono().font_size(13.5).color(c_ink())
    let ratio_col = if str.starts_with(ratio, "0.") { c_ink2() } else { c_ok() }
    ui {
        HStack(gap: 10, style: row_st) {
            Text(style: if is_tot { w_st.bold() } else { w_st }) { { wk } }
            Text(style: Style.new().flex(1).mono().font_size(13.5).bold().color(c_ink()).text_align("right")) { { g_cold } }
            Text(style: Style.new().flex(1).mono().font_size(13.5).color(c_ok()).text_align("right")) { { g_warm } }
            Text(style: Style.new().flex(1).mono().font_size(13.5).color(if is_tot { c_ink() } else { c_ink3() }).text_align("right")) { { i_cold } }
            Text(style: Style.new().w(104).shrink(0).mono().font_size(13.5).bold().color(ratio_col).text_align("right")) { { ratio } }
            Text(style: Style.new().w(220).shrink(0).mono().font_size(12.5).color(c_ink3()).text_align("right")) { { note } }
        }
    }
}

pub fn build_ichor_view(vw: f64) -> UiNode {
    let metric_val_fs = clampf(36.0, vw * 0.032, 48.0)
    let metric_cols: i64 = if vw < 600.0 { 1 } else if vw < 1080.0 { 2 } else { 4 }
    let narrow = vw < 820.0

    ui {
        ScrollView#page(style: Style.new().flex(1).w_full().bg(c_bg()).items("center")) {
            VStack(gap: 0, style: Style.new().w_full().max_w(1380).px_clamp(20.0, 4.0, 56.0)) {
                VStack(gap: 0, style: Style.new().w_full().pt(52)) {
                    HStack(gap: 8, style: Style.new().mb(24).wrap()) {
                        Text(style: Style.new().mono().font_size(13).semibold().letter_spacing(0.10).color(c_ink3())) { "ZERO-LLVM NATIVE BENCHMARK" }
                        Text(style: Style.new().mono().font_size(13).semibold().color(c_accent())) { "/" }
                        Text(style: Style.new().mono().font_size(13).semibold().letter_spacing(0.10).color(c_ink3())) { "GRACE 0.3.6 VS ICHOR 0.4.1" }
                    }
                    VStack(gap: 0) {
                        Text(style: Style.new().font_size_clamp(36.0, 6.8, 102.4).black().line_height(0.94).letter_spacing(-0.04).ml_em(-0.02).color(c_ink())) { "Two zero-LLVM compilers." }
                        HStack(gap: 0, style: Style.new().items("end")) {
                            Text(style: Style.new().font_size_clamp(36.0, 6.8, 102.4).black().line_height(0.94).letter_spacing(-0.04).ml_em(-0.02).color(c_ink())) { "17/17 clean sweep" }
                            Text(style: Style.new().font_size_clamp(36.0, 6.8, 102.4).black().line_height(0.94).ml_em(0.01).color(c_accent())) { "." }
                        }
                    }
                    Text(style: Style.new().mt(24).font_size_clamp(16.5, 1.8, 22.0).medium().line_height(1.5).color(c_ink2()).max_w(960)) {
                        "Both Grace 0.3.6 and Ichor 0.4.1 (dd901a1) are 100% self-hosted native x86-64/ARM64/Wasm32 compilers with zero LLVM or C dependencies. Head-to-head on Ryzen 7 9700X across all 8 stdlib and 9 codegen workloads, Grace sweeps 17/17 with a 4.21× overall geomean (7.61× strict scalar), 15/17 lower Peak RSS, and 6–32× smaller static ELF binaries."
                    }
                    Grid(cols: metric_cols, gap: 0, style: Style.new().w_full().mt(56).border_t(1, c_line()).border_b(1, c_line())) {
                        @metric_cell("17 / 17",      "Clean sweep for Grace 0.3.6 vs Ichor 0.4.1 across 8 stdlib + 9 core codegen workloads (0 losses)", metric_val_fs, false, false)
                        @metric_cell("4.21×",        "Overall geomean speedup vs Ichor 0.4.1 default (5.43× stdlib · 3.36× codegen · 7.61× strict scalar)", metric_val_fs, metric_cols >= 2, metric_cols == 1)
                        @metric_cell("15 / 17 RSS",  "Lower Peak RSS (1.4 MiB vs 2.2 MiB baseline) & 8–45 KiB static ELFs vs 263 KiB dynamic ELFs", metric_val_fs, metric_cols == 4, metric_cols <= 2)
                        @metric_cell("114.7 kLoC/s", "Uncached self-host throughput (90.3k LoC in 787 ms vs Ichor 21.7k LoC in 478 ms = 2.5× throughput)", metric_val_fs, metric_cols >= 2, metric_cols <= 2)
                    }
                }

                // ── 01: STANDARD LIBRARY (8 WORKLOADS) ──────────────────────
                VStack(gap: 0, style: Style.new().w_full().pb_clamp(76.0, 8.8, 136.0).border_b(1, c_line())) {
                    @band_head(
                        vw, "01", "STANDARD LIBRARY · 8 IDENTICAL WORKLOADS · RYZEN 7 9700X", "Stdlib",
                        "5.43× geomean faster across all 8 shared standard library workloads — up to 22.0× on SHA-256 and 13.2× on Base64.",
                        "7-round ABBA interleaved median · vfork + execvp + wait4().ru_maxrss · bit-exact stdout checksums on every run",
                        true
                    )
                    VStack(gap: 0, style: Style.new().w_full().overflow_x_scroll().bg(c_surface()).border(1, c_line())) {
                        VStack(gap: 0, style: Style.new().w_full().min_w(840)) {
                            HStack(gap: 10, style: Style.new().w_full().py(13).px(16).bg(c_tbl_head()).border_b(1, c_line())) {
                                Text(style: Style.new().w(200).shrink(0).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3())) { "WORKLOAD" }
                                Text(style: Style.new().flex(1).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3()).text_align("right")) { "GRACE 0.3.6" }
                                Text(style: Style.new().flex(1).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3()).text_align("right")) { "ICHOR 0.4.1" }
                                Text(style: Style.new().flex(1).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3()).text_align("right")) { "SPEEDUP" }
                                Text(style: Style.new().w(160).shrink(0).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3()).text_align("right")) { "PEAK RSS (G / I)" }
                                Text(style: Style.new().w(136).shrink(0).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3()).text_align("right")) { "ELF SIZE (G / I)" }
                            }
                            @ichor_std_row("sha256 (64 MiB)",     "602.62 ms",  "27.42 ms", "21.97×", "64.0M / 65.9M", "20K / 257K", false)
                            @ichor_std_row("base64 (32 MiB rt)",  "110.38 ms",  "8.35 ms",  "13.22×", "74.7M / 76.6M", "16K / 257K", false)
                            @ichor_std_row("churn (500×8 MB)",    "1039.59 ms", "80.29 ms", "12.95×", "7.6M / 9.8M",   "12K / 257K", false)
                            @ichor_std_row("heap (2M push/pop)",  "177.07 ms",  "40.15 ms", "4.41×",  "7.6M / 9.5M",   "12K / 257K", false)
                            @ichor_std_row("sort (2M i64)",       "28.38 ms",   "8.50 ms",  "3.34×",  "15.4M / 17.3M", "32K / 257K", false)
                            @ichor_std_row("json (100k · 7.8 MB)","15.18 ms",   "4.98 ms",  "3.05×",  "17.4M / 10.4M", "44K / 257K", false)
                            @ichor_std_row("mapint (2.5M ops)",   "32.84 ms",   "11.10 ms", "2.96×",  "18.5M / 20.7M", "20K / 257K", false)
                            @ichor_std_row("crc32c (100 MB)",     "16.89 ms",   "11.21 ms", "1.51×",  "95.3M / 97.3M", "12K / 257K", false)
                            @ichor_std_row("STDLIB GEOMEAN (8/8)","1.00×",      "5.43×",    "Grace 5.43×", "7/8 lower RSS", "6–21× smaller", true)
                        }
                    }
                    HStack(gap: 16, style: Style.new().w_full().mt(18).justify("between").items("center").wrap()) {
                        Text(style: Style.new().mono().font_size(13).color(c_ink3()).flex(1)) {
                            "* Note: Grace std.json builds a full 1.3M-node flat tape (17.4 MiB RSS) for O(1) typed field queries, while Ichor's parser only indexes the 100k root pointers (10.4 MiB) and re-scans text on demand — Grace still parses 3.05× faster."
                        }
                        @foot_link("1600×2360 shareable poster ↗", "/bench-ichor.png", true, true)
                    }
                }

                // ── 02: CORE LANGUAGE CODEGEN (9 WORKLOADS) ─────────────────
                VStack(gap: 0, style: Style.new().w_full().pb_clamp(76.0, 8.8, 136.0).border_b(1, c_line())) {
                    @band_head(
                        vw, "02", "PURE LANGUAGE CODEGEN · 9 WORKLOADS · ZERO STDLIB SIMD", "Codegen",
                        "9/9 clean sweep across Ichor's entire bench/codegen suite — 3.36× geomean vs default and 10.29× vs strict scalar (--no-alg-opt).",
                        "5-round ABBA interleaved median · identical problem sizes & bit-exact checksums · zero --supercompile",
                        true
                    )
                    VStack(gap: 0, style: Style.new().w_full().overflow_x_scroll().bg(c_surface()).border(1, c_line())) {
                        VStack(gap: 0, style: Style.new().w_full().min_w(860)) {
                            HStack(gap: 10, style: Style.new().w_full().py(13).px(16).bg(c_tbl_head()).border_b(1, c_line())) {
                                Text(style: Style.new().w(200).shrink(0).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3())) { "WORKLOAD" }
                                Text(style: Style.new().flex(1).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3()).text_align("right")) { "GRACE 0.3.6" }
                                Text(style: Style.new().flex(1).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3()).text_align("right")) { "ICHOR 0.4.1" }
                                Text(style: Style.new().flex(1).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3()).text_align("right")) { "ICHOR --NO-ALG" }
                                Text(style: Style.new().flex(1).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3()).text_align("right")) { "SPEEDUP (DEF)" }
                                Text(style: Style.new().w(160).shrink(0).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3()).text_align("right")) { "PEAK RSS (G / I)" }
                            }
                            @ichor_cg_row("mandelbrot (2000², 200)", "81.75 ms",  "2299.01 ms", "—",         "28.12×",      "1.4M / 2.2M",     false)
                            @ichor_cg_row("spectral_norm (N=2000)",  "78.74 ms",  "469.13 ms",  "—",         "5.96×",       "1.4M / 2.2M",     false)
                            @ichor_cg_row("nbody (5M steps f64)",    "132.08 ms", "407.49 ms",  "—",         "3.09×",       "1.5M / 2.2M",     false)
                            @ichor_cg_row("tail_lcg (50M become)",   "0.08 ms",   "0.25 ms",    "63.52 ms",  "3.06×",       "1.4M / 2.2M",     false)
                            @ichor_cg_row("collatz (1..=1M)",        "75.58 ms",  "205.33 ms",  "—",         "2.72×",       "1.4M / 2.2M",     false)
                            @ichor_cg_row("sum_proved (100M Vec)",   "80.26 ms",  "213.44 ms",  "—",         "2.66×",       "762.9M / 764.9M", false)
                            @ichor_cg_row("quicksort (2M i64)",      "109.00 ms", "258.41 ms",  "—",         "2.37×",       "15.2M / 17.6M",   false)
                            @ichor_cg_row("vec_sum (500×1M)",        "2.03 ms",   "3.00 ms",    "274.76 ms", "1.48×",       "11.7M / 9.9M",    false)
                            @ichor_cg_row("sieve_50m (50M bytes)",   "108.98 ms", "149.53 ms",  "—",         "1.37×",       "47.6M / 49.6M",   false)
                            @ichor_cg_row("CODEGEN GEOMEAN (9/9)",   "3.36×",     "1.00×",      "10.29×",    "Grace 3.36×", "8/9 lower RSS",   true)
                        }
                    }
                    Text(style: Style.new().mt(18).mono().font_size(13).color(c_ink3())) {
                        "* Both compilers apply general algebraic loop optimizations by default on tail_lcg (O(log N) affine exponentiation) and vec_sum (loop-invariant inner reduction hoisting); Grace wins 3.06× & 1.48× head-to-head and 784× & 135× against Ichor --no-alg-opt, while --checked-arith disables wrapping rewrites."
                    }
                }

                // ── 03: ZERO-LLVM BUILD SPEED & ARCHITECTURE ────────────────
                VStack(gap: 0, style: Style.new().w_full().pb_clamp(76.0, 8.8, 136.0)) {
                    @band_head(
                        vw, "03", "ZERO-LLVM COMPILER BUILD SPEED · COLD UNCACHED VS CACHED", "Build speed",
                        "Grace beats Ichor on 4/5 cold uncached single-file builds, caches rebuilds in 1.7–2.0 ms, and self-hosts at 2.5× higher LoC/s.",
                        "fresh empty GRACE_CACHE_DIR per cold sample (5 interleaved rounds) · full self-host (3 interleaved rounds)",
                        true
                    )
                    VStack(gap: 0, style: Style.new().w_full().mb(32).overflow_x_scroll().bg(c_surface()).border(1, c_line())) {
                        VStack(gap: 0, style: Style.new().w_full().min_w(840)) {
                            HStack(gap: 10, style: Style.new().w_full().py(13).px(16).bg(c_tbl_head()).border_b(1, c_line())) {
                                Text(style: Style.new().w(180).shrink(0).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3())) { "TARGET" }
                                Text(style: Style.new().flex(1).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3()).text_align("right")) { "GRACE COLD" }
                                Text(style: Style.new().flex(1).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3()).text_align("right")) { "GRACE CACHED" }
                                Text(style: Style.new().flex(1).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3()).text_align("right")) { "ICHOR COLD" }
                                Text(style: Style.new().w(104).shrink(0).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3()).text_align("right")) { "COLD RATIO" }
                                Text(style: Style.new().w(220).shrink(0).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3()).text_align("right")) { "NOTES" }
                            }
                            @ichor_bld_row("sieve_50m",    "8.59 ms",  "2.00 ms", "15.69 ms", "1.83×",  "12 KiB vs 257 KiB ELF",      false)
                            @ichor_bld_row("quicksort_2m", "9.17 ms",  "1.70 ms", "15.89 ms", "1.73×",  "12 KiB vs 257 KiB ELF",      false)
                            @ichor_bld_row("nbody",        "11.55 ms", "1.87 ms", "15.96 ms", "1.38×",  "16 KiB vs 257 KiB ELF",      false)
                            @ichor_bld_row("sha256",       "20.02 ms", "1.89 ms", "21.62 ms", "1.08×",  "compiles pure-Grace SHA-NI", false)
                            @ichor_bld_row("json",         "23.49 ms", "1.97 ms", "15.44 ms", "0.66×",  "2.4k LoC flat-tape parser",  false)
                            @ichor_bld_row("self-host",    "787.2 ms", "—",       "478.4 ms", "2.53×*", "114.7 vs 45.4 kLoC/s",       true)
                        }
                    }
                    Grid(cols: if narrow { 1 } else { 2 }, gap: 24, style: Style.new().w_full()) {
                        @audit_card("General Zero-LLVM MIR Optimizer", "Grace's self-hosted MIR pipeline runs SSA mem2reg, SCCP, GVN, LICM, FMA/SLP/AVX2 auto-vectorization, 8-wide AVX2+POPCNT escape-time vectorization, O(log N) affine recurrence exponentiation, and invariant reduction hoisting — all verified by a built-in MIR verifier and differential fuzzer.")
                        @audit_card("Hardware SIMD & Crypto on Both ISAs", "Runtime-dispatched SHA-NI / ARMv8 Crypto SHA-256, AVX2 / NEON Base64, 4-way SSE4.2 / ARMv8 CRC-32C, 16-way SwissTable, and L1-hot radix sort are implemented in pure Grace across x86-64 and ARM64.")
                        @audit_card("Full Language, Safety & Targets", "Grace ships native Linux/macOS/Windows x86-64 & ARM64 executables, Wasm32 + fullstack SSR web UI, GTK4/AppKit desktop UI, OS threads, algebraic effects, generics/dyn Trait, DBM bounds verification, and Stage-1 == Stage-2 fixed-point builds.")
                        @audit_card("Reproduce Locally in One Command", "Clone https://github.com/yetone/ichor to /tmp/ichor, bootstrap it with its official Stage-0 seed, and run `python3 bench/vs_ichor.py` to regenerate bench/results_ichor.json with full ABBA medians and bit-exact checksum verification.")
                    }
                }

                @build_footer()
            }
        }
    }
}
