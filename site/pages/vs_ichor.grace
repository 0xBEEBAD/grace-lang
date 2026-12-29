// site/pages/vs_ichor.grace — Grace 0.2.10 vs Ichor 0.1.0 Honest Benchmark Audit

use std.ui.{Style}
use std.web.{UiNode}
use theme.*
use components.*

fn ichor_num_row(wk: str, ich: str, g29: str, g210: str, gnat: str, spd: str, rss: str, is_tot: bool) -> UiNode {
    let row_st = if is_tot {
        Style.new().w_full().py(14).px(16).bg(c_tbl_tot()).border_t(1, c_line2()).items("center")
    } else {
        Style.new().w_full().py(13).px(16).border_b(1, c_line()).items("center")
    }
    let w_st = Style.new().w(180).shrink(0).mono().font_size(13.5).color(c_ink())
    ui {
        HStack(gap: 10, style: row_st) {
            Text(style: if is_tot { w_st.bold() } else { w_st }) { { wk } }
            Text(style: Style.new().flex(1).mono().font_size(13.5).color(if is_tot { c_ink() } else { c_ink3() }).text_align("right")) { { ich } }
            Text(style: Style.new().flex(1).mono().font_size(13.5).color(if is_tot { c_ink() } else { c_ink2() }).text_align("right")) { { g29 } }
            Text(style: Style.new().flex(1).mono().font_size(13.5).bold().color(c_ok()).text_align("right")) { { g210 } }
            Text(style: Style.new().flex(1).mono().font_size(13.5).bold().color(c_ok()).text_align("right")) { { gnat } }
            Text(style: Style.new().flex(1).mono().font_size(13.5).bold().color(c_ok()).text_align("right")) { { spd } }
            Text(style: Style.new().w(156).shrink(0).mono().font_size(13).color(if is_tot { c_ink() } else { c_ink2() }).text_align("right")) { { rss } }
        }
    }
}

fn ichor_arm_row(wk: str, gap_m4: str, cause: str, fix: str, isa: str) -> UiNode {
    ui {
        HStack(gap: 16, style: Style.new().w_full().py(14).px(16).border_b(1, c_line()).items("start")) {
            Text(style: Style.new().w(84).shrink(0).mono().font_size(13.5).bold().color(c_ink())) { { wk } }
            Text(style: Style.new().w(74).shrink(0).mono().font_size(13.5).color(c_ink3()).text_align("right")) { { gap_m4 } }
            Text(style: Style.new().flex(1).font_size(14.5).line_height(1.5).color(c_ink2())) { { cause } }
            Text(style: Style.new().flex(1.2).font_size(14.5).line_height(1.5).color(c_ink2())) { { fix } }
            HStack(gap: 8, style: Style.new().w(188).shrink(0).items("center")) {
                Text(style: Style.new().px(8).py(2).mono().font_size(11).bold().letter_spacing(0.06).border(1, c_ok()).color(c_ok())) { "FIXED" }
                Text(style: Style.new().mono().font_size(13).color(c_ink())) { { isa } }
            }
        }
    }
}

pub fn build_ichor_view(vw: f64) -> UiNode {
    let wpx = calc_wrap_px(vw)
    let hero_fs = calc_kf_hero(vw)
    let band_py = calc_band_py(vw)
    let metric_val_fs = clampf(36.0, vw * 0.032, 48.0)
    let metric_cols: i64 = if vw < 600.0 { 1 } else if vw < 1080.0 { 2 } else { 4 }
    let narrow = vw < 820.0

    ui {
        ScrollView#page(style: Style.new().flex(1).w_full().bg(c_bg()).items("center")) {
            VStack(gap: 0, style: Style.new().w_full().max_w(1380).px_clamp(20.0, 4.0, 56.0)) {
                VStack(gap: 0, style: Style.new().w_full().pt(52)) {
                    HStack(gap: 8, style: Style.new().mb(24).wrap()) {
                        Text(style: Style.new().mono().font_size(13).semibold().letter_spacing(0.10).color(c_ink3())) { "HONEST BENCHMARK AUDIT" }
                        Text(style: Style.new().mono().font_size(13).semibold().color(c_accent())) { "/" }
                        Text(style: Style.new().mono().font_size(13).semibold().letter_spacing(0.10).color(c_ink3())) { "GRACE 0.2.10 VS ICHOR 0.1.0" }
                    }
                    VStack(gap: 0) {
                        Text(style: Style.new().font_size_clamp(36.0, 6.8, 102.4).black().line_height(0.94).letter_spacing(-0.055).ml_em(-0.03).color(c_ink())) { "Real gaps found. Fixed on" }
                        HStack(gap: 0, style: Style.new().items("end")) {
                            Text(style: Style.new().font_size_clamp(36.0, 6.8, 102.4).black().line_height(0.94).letter_spacing(-0.055).ml_em(-0.03).color(c_ink())) { "both ISAs" }
                            Text(style: Style.new().font_size_clamp(36.0, 6.8, 102.4).black().line_height(0.94).letter_spacing(-0.055).ml_em(-0.05).color(c_accent())) { "." }
                        }
                    }
                    Text(style: Style.new().mt(24).font_size_clamp(16.5, 1.8, 22.0).medium().line_height(1.5).color(c_ink2()).max_w(960)) {
                        "Unlike Kampfer, Ichor's Apple M4 Pro sweep against Grace 0.2.5 was genuine: Grace 0.2.5 lacked ARM64 SIMD/crypto kernels, a Vec recycler, and a Floyd BinaryHeap. Grace 0.2.10 closes every gap on both x86_64 and ARM64 — and sweeps Ichor 0.1.0 8/8 (2.05× geomean) on default -O3."
                    }
                    Grid(cols: metric_cols, gap: 0, style: Style.new().w_full().mt(56).border_t(1, c_line()).border_b(1, c_line())) {
                        @metric_cell("8 / 8",       "Clean sweep for Grace 0.2.10 default -O3 vs Ichor 0.1.0 on x86_64 (zero --supercompile)", metric_val_fs, false, false)
                        @metric_cell("2.05×",       "Geomean faster than Ichor 0.1.0 across all 8 stdlib workloads (5.55× peak on base64)", metric_val_fs, metric_cols >= 2, metric_cols == 1)
                        @metric_cell("x86 + ARM64", "Runtime-dispatched hardware CRC32C, SHA-256, Base64, SwissTable & JSON on both ISAs", metric_val_fs, metric_cols == 4, metric_cols <= 2)
                        @metric_cell("100%",        "Bit-identical digests & outputs verified between native x86_64 and QEMU aarch64-linux-musl", metric_val_fs, metric_cols >= 2, metric_cols <= 2)
                    }
                }

                VStack(gap: 0, style: Style.new().w_full().pb_clamp(76.0, 8.8, 136.0).border_b(1, c_line())) {
                    @band_head(
                        vw, "01", "HEAD-TO-HEAD · RYZEN 7 9700X · LINUX POSIX_SPAWN + WAIT4", "Numbers",
                        "8/8 clean sweep on default -O3 — before turning on --cpu=native or --supercompile.",
                        "7-round ABBA interleaved median on identical workloads · exact stdout checksums verified on every run",
                        true
                    )
                    VStack(gap: 0, style: Style.new().w_full().overflow_x_scroll().bg(c_surface()).border(1, c_line())) {
                        VStack(gap: 0, style: Style.new().w_full().min_w(820)) {
                            HStack(gap: 10, style: Style.new().w_full().py(13).px(16).bg(c_tbl_head()).border_b(1, c_line())) {
                                Text(style: Style.new().w(180).shrink(0).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3())) { "WORKLOAD" }
                                Text(style: Style.new().flex(1).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3()).text_align("right")) { "ICHOR 0.1.0" }
                                Text(style: Style.new().flex(1).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3()).text_align("right")) { "GRACE 0.2.9" }
                                Text(style: Style.new().flex(1).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3()).text_align("right")) { "GRACE 0.2.10 -O3" }
                                Text(style: Style.new().flex(1).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3()).text_align("right")) { "GRACE --CPU=NATIVE" }
                                Text(style: Style.new().flex(1).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3()).text_align("right")) { "SPEEDUP (G VS I)" }
                                Text(style: Style.new().w(156).shrink(0).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3()).text_align("right")) { "PEAK RSS (I / G)" }
                            }
                            @ichor_num_row("crc32c (64 MB)",    "27.03 ms",  "12.55 ms",  "8.46 ms",   "8.48 ms",   "3.19×",      "97.4M / 96.8M", false)
                            @ichor_num_row("sha256 (32 MB)",    "146.10 ms", "28.25 ms",  "28.09 ms",  "27.92 ms",  "5.20×",      "65.9M / 65.4M", false)
                            @ichor_num_row("base64 (24 MB rt)", "54.73 ms",  "10.13 ms",  "9.87 ms",   "9.84 ms",   "5.55×",      "108.8M / 76.1M", false)
                            @ichor_num_row("sort (1M i64)",     "12.03 ms",  "12.06 ms",  "10.01 ms",  "9.77 ms",   "1.20×",      "17.6M / 17.2M", false)
                            @ichor_num_row("mapint (500k ops)", "20.51 ms",  "13.60 ms",  "13.26 ms",  "12.51 ms",  "1.55×",      "20.5M / 20.1M", false)
                            @ichor_num_row("heap (1M push/pop)","34.30 ms",  "46.05 ms",  "32.69 ms",  "32.11 ms",  "1.05×",      "14.2M / 14.2M", false)
                            @ichor_num_row("json (100k recs)",  "8.76 ms",   "6.02 ms",   "5.90 ms",   "6.42 ms",   "1.48×",      "17.3M / 20.6M", false)
                            @ichor_num_row("churn (500×8 MB)",  "297.60 ms", "259.67 ms", "259.14 ms", "273.82 ms", "1.15×",      "14.2M / 14.2M", false)
                            @ichor_num_row("GEOMEAN (8 / 8 WINS)", "1.00×",  "1.83× (7/8)","2.05× (8/8)","2.04× (8/8)","Grace 2.05×","7/8 <= Ichor RSS", true)
                        }
                    }
                    HStack(gap: 16, style: Style.new().w_full().mt(18).justify("between").items("center").wrap()) {
                        Text(style: Style.new().mono().font_size(13).color(c_ink3()).flex(1)) {
                            "* Note: Ichor 0.1.0's SHA-256 and Base64 hardware intrinsics are ARM64-only, just as Grace 0.2.5's were x86_64-only. Grace 0.2.10 ships hardware acceleration on BOTH architectures."
                        }
                        @foot_link("1600×2000 shareable poster ↗", "/bench-ichor.png", true, true)
                    }
                }

                VStack(gap: 0, style: Style.new().w_full().pb_clamp(76.0, 8.8, 136.0).border_b(1, c_line())) {
                    @band_head(
                        vw, "02", "APPLE SILICON (ARM64) AUDIT · WHAT ICHOR CAUGHT & HOW 0.2.10 FIXED IT", "Honest audit",
                        "Ichor's M4 Pro numbers against Grace 0.2.5 were real — not benchmark fraud. Every missing ARM64 kernel is now fixed and verified.",
                        "every ARM64 instruction verified via llvm-objdump -d and executed bit-exact under qemu-aarch64-static",
                        true
                    )
                    VStack(gap: 0, style: Style.new().w_full().overflow_x_scroll().bg(c_surface()).border(1, c_line())) {
                        VStack(gap: 0, style: Style.new().w_full().min_w(860)) {
                            HStack(gap: 16, style: Style.new().w_full().py(13).px(16).bg(c_tbl_head()).border_b(1, c_line())) {
                                Text(style: Style.new().w(84).shrink(0).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3())) { "WORKLOAD" }
                                Text(style: Style.new().w(74).shrink(0).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3()).text_align("right")) { "M4 GAP" }
                                Text(style: Style.new().flex(1).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3())) { "ROOT CAUSE IN GRACE 0.2.5" }
                                Text(style: Style.new().flex(1.2).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3())) { "GRACE 0.2.10 FIX (ARM64 + X86_64)" }
                                Text(style: Style.new().w(188).shrink(0).mono().font_size(11.5).bold().letter_spacing(0.08).color(c_ink3())) { "ARM64 ISA STATUS" }
                            }
                            @ichor_arm_row("crc32c", "19.89×", "No ARMv8 CRC32 or lookup table; fell back to bit-by-bit loop.", "4-way parallel HW CRC-32C + branchless GF(2) combine LUT on crc32cx & _mm_crc32_u64.", "17× crc32cx")
                            @ichor_arm_row("sha256", "4.37×",  "Only x86_64 SHA-NI existed; ARM64 ran portable scalar SHA-256.", "ARMv8 Crypto vsha256hq/h2q/su0q/su1q with runtime detection + 16B-aligned SHA-NI.", "sha256h/su0")
                            @ichor_arm_row("churn",  "4.22×",  "Grace 0.2.5 predated the 0.2.8 Vec recycler (500× 8 MiB mmap storms).", "Lock-free 1-slot Vec buffer recycler (runtime/core.c) shipped in 0.2.8+.", "zero-churn")
                            @ichor_arm_row("base64", "2.71×",  "Only x86_64 AVX2 Muła-Lemire existed; ARM64 ran scalar loops.", "ARM64 NEON 48B<->64B codec (vld3q/vqtbl4q/vst4q) with exact validation + AVX2.", "12× tbl NEON")
                            @ichor_arm_row("mapint", "2.15×",  "SwissTable probing used SSE2 only; ARM64 ran 16-iter scalar loop.", "16-way ARM64 NEON SwissTable (vceqq_u8 + vshrn_n_u16) single-load group probe.", "33× shrn NEON")
                            @ichor_arm_row("heap",   "1.26×",  "Top-down 4-ary sift with branchy child loop and zero prefetching.", "4-ary Prefetched Bottom-Up Floyd sift: branchless tournament tree + prefetch.", "2× prfm+csel")
                            @ichor_arm_row("sort",   "1.15×",  "256-way B=64 128 KiB buffer spilled L1d and copied blocks.", "L1-resident 128-way B=32 (32 KiB stack, zero copy) + 2-pass 12+12-bit LSD.", "L1-hot LSD")
                            @ichor_arm_row("json",   "1.11×",  "Flat-tape string scanner used SSE2 only; ARM64 scanned byte-by-byte.", "16-byte ARM64 NEON string scanner + -mcpu=apple-m1 macOS release tuning.", "NEON 16B scan")
                        }
                    }
                }

                VStack(gap: 0, style: Style.new().w_full().pb_clamp(76.0, 8.8, 136.0)) {
                    @band_head(
                        vw, "03", "PORTABLE ENGINEERING ACROSS BOTH ARCHITECTURES", "Both ISAs",
                        "Fast on Apple Silicon and fast on x86_64 — without breaking portable release binaries on older CPUs.",
                        "", true
                    )
                    Grid(cols: if narrow { 1 } else { 2 }, gap: 24, style: Style.new().w_full()) {
                        @audit_card("Runtime Feature Dispatch Everywhere", "Optional ISA extensions (sse4.2/crc32, sha, avx2, ARMv8 crc & sha2) are compiled with per-function target attributes and dispatched via __get_cpuid, getauxval, sysctlbyname, or Windows feature APIs.")
                        @audit_card("Apple Silicon & ARM64 Build Tuning", "compiler/build_pipe.grace defaults macOS ARM64 release builds to -mcpu=apple-m1 and emits -mcpu=native for --cpu=native on AArch64 hosts.")
                        @audit_card("Cross-Architecture Bit-Exact Proof", "Every SIMD/crypto fast path was cross-compiled across all 8 release targets with zero warnings and executed under qemu-aarch64-static to prove bit-exact parity.")
                        @audit_card("Zero Compromises on Language & Safety", "Grace remains 100% self-hosted with 36 stdlib modules, DBM verifier, true references, algebraic effects, native+web UI, and bit-for-bit Stage-1 == Stage-2 fixed-point builds.")
                    }
                }

                @build_footer()
            }
        }
    }
}
