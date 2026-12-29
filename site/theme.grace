// site/theme.grace — Monumental Swiss Minimalist Palette & Responsive Scale Tokens

use std.ui.{Color}

// ── Core Palette ───────────────────────────────────────────────────────────

pub fn c_bg()         -> Color { Color.hex(0x050505) }
pub fn c_surface()    -> Color { Color.hex(0x0d0d0d) }
pub fn c_pane_bg()    -> Color { Color.hex(0x070707) }
pub fn c_pane_out()   -> Color { Color.hex(0x0c0c0c) }
pub fn c_tbl_head()   -> Color { Color.hex(0x090909) }
pub fn c_tbl_tot()    -> Color { Color.hex(0x101010) }
pub fn c_seg_bg()     -> Color { Color.hex(0x0a0a0a) }
pub fn c_subtle()     -> Color { Color.hex(0x141414) }
pub fn c_track()      -> Color { Color.hex(0x171717) }
pub fn c_ink()        -> Color { Color.hex(0xf5f3ee) }
pub fn c_ink2()       -> Color { Color.hex(0xd4d1c9) }
pub fn c_ink3()       -> Color { Color.hex(0x8c8982) }
pub fn c_metric_lbl() -> Color { Color.hex(0xa8a59e) }
pub fn c_line()       -> Color { Color.hex(0x222222) }
pub fn c_line2()      -> Color { Color.hex(0x3a3a3a) }
pub fn c_accent()     -> Color { Color.hex(0xff3b1f) }
pub fn c_ok()         -> Color { Color.hex(0x00e599) }
pub fn c_muted_bar()  -> Color { Color.hex(0x6e6c66) }

// ── Syntax Highlighting Palette ────────────────────────────────────────────

pub fn c_tok_kw()  -> Color { Color.hex(0xff3b1f) }
pub fn c_tok_ty()  -> Color { Color.hex(0x00e599) }
pub fn c_tok_fn()  -> Color { Color.hex(0xffffff) }
pub fn c_tok_str() -> Color { Color.hex(0xe2d9a8) }
pub fn c_tok_num() -> Color { Color.hex(0x9ec4ff) }
pub fn c_tok_cm()  -> Color { Color.hex(0x74716b) }

// ── Responsive Scale Helpers (CSS clamp() equivalents) ─────────────────────

pub fn clampf(lo: f64, val: f64, hi: f64) -> f64 {
    if val < lo { return lo }
    if val > hi { return hi }
    val
}

pub fn calc_wrap_px(vw: f64) -> f64    { clampf(20.0, vw * 0.04, 56.0) }
pub fn calc_hero_word(vw: f64) -> f64  { clampf(76.0, vw * 0.205, 304.0) }
pub fn calc_hero_stmt(vw: f64) -> f64  { clampf(30.4, vw * 0.038, 55.2) }
pub fn calc_band_title(vw: f64) -> f64 { clampf(49.6, vw * 0.076, 115.2) }
pub fn calc_band_lead(vw: f64) -> f64  { clampf(20.8, vw * 0.0205, 27.5) }
pub fn calc_metric_val(vw: f64) -> f64 { clampf(34.0, vw * 0.033, 48.0) }
pub fn calc_band_py(vw: f64) -> f64    { clampf(76.0, vw * 0.088, 136.0) }
pub fn calc_cta_title(vw: f64) -> f64  { clampf(48.0, vw * 0.082, 120.0) }
pub fn calc_cta_label(vw: f64) -> f64  { clampf(25.6, vw * 0.032, 44.0) }
pub fn calc_kf_hero(vw: f64) -> f64    { clampf(48.0, vw * 0.068, 102.4) }
