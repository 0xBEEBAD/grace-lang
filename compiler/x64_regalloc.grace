// compiler/x64_regalloc.grace — Wimmer/Mössenböck SSA Linear-Scan Register
// Allocator, System V AMD64 ABI Frame Layout, and Parallel-Copy Resolver.
//
// Register Architecture:
//   - GPRs (13 allocatable + 2 reserved + RSP):
//       Caller-saved allocatable (8): RAX(0), RCX(1), RDX(2), RSI(6), RDI(7),
//                                     R8(8), R9(9), R10(10)
//       Callee-saved allocatable (5): RBX(3), R12(12), R13(13), R14(14), R15(15)
//       Darwin reserves R15 for the current Grace thread record.
//       Reserved:                     R11(11) = scratch GPR, RBP(5) = frame ptr,
//                                     RSP(4) = stack ptr
//   - XMM / YMM (13 allocatable + 3 scratch):
//       Allocatable (13):             XMM0..XMM12 (0..12)
//       Scratch (3):                  XMM13 (ternary operations), XMM14(14) = mem-to-mem temp,
//                                     XMM15(15) = cycle-breaker / op temp
//
// Key properties:
//   - Exact backward bitset dataflow liveness over `MirCfg` with true SSA
//     `MOP_PHI` edge semantics (`phi_use_out` at predecessor exit, simultaneous
//     PHI definitions at successor entry).
//   - Intervals strictly crossing `MOP_CALL*` / `MOP_FIBER_SWAP` are restricted
//     to callee-saved GPRs (or spilled if > 5 live; XMM/YMM spilled since SysV
//     has zero callee-saved vector regs). Intervals crossing `MOP_SYSCALL` are
//     restricted to callee-saved GPRs while XMM/YMM stay live in registers.
//   - ABI parameter, return, call-arg, `MOP_COPY`, `MOP_PHI`, and 2-address ALU
//     coalescing hints minimize register moves.
//   - Leaf functions with 0 spills, 0 allocas, 0 callee-saved GPRs, and no
//     frame-scratch requirement automatically set `omit_fp = true` (zero
//     prologue/epilogue overhead!).

use compiler.mir.*
use compiler.x64_enc.*

// ===========================================================================
// 1. Register Class & Parallel-Copy Constants
// ===========================================================================

pub const SCRATCH_GPR:  i64 = R11
pub const SCRATCH_XMM0: i64 = XMM14
pub const SCRATCH_XMM1: i64 = XMM15
pub const SCRATCH_XMM2: i64 = XMM13

// Parallel-copy operand location kinds
pub const PC_GPR:            i64 = 0   // physical GPR (0..15)
pub const PC_MEM_RBP_GPR:    i64 = 1   // 64-bit mem [rbp + disp]
pub const PC_XMM64:          i64 = 2   // XMM scalar f64/f32 (0..15)
pub const PC_MEM_RBP_XMM64:  i64 = 3   // 64-bit mem [rbp + disp] for XMM
pub const PC_XMM128:         i64 = 4   // 128-bit XMM reg (0..15)
pub const PC_MEM_RBP_XMM128: i64 = 5   // 128-bit mem [rbp + disp]
pub const PC_YMM256:         i64 = 6   // 256-bit YMM reg (0..15)
pub const PC_MEM_RBP_YMM256: i64 = 7   // 256-bit mem [rbp + disp]
pub const PC_MEM_RSP_GPR:    i64 = 8   // 64-bit mem [rsp + disp]
pub const PC_MEM_RSP_XMM64:  i64 = 9   // 64-bit mem [rsp + disp] for XMM
pub const PC_MEM_RSP_XMM128: i64 = 10  // 128-bit mem [rsp + disp]
pub const PC_MEM_RSP_YMM256: i64 = 11  // 256-bit mem [rsp + disp]
pub const PC_IMM64:          i64 = 12  // 64-bit integer immediate (source only)

// Callee-saved GPR mask bits (RBX, R12, R13, R14, R15)
pub const CALLEE_SAVED_MASK: i64 = (1 << RBX) | (1 << R12) | (1 << R13) | (1 << R14) | (1 << R15)

/// Returns the `idx`-th System V AMD64 integer/pointer argument register (`0..5`).
pub fn x64_sysv_int_reg(idx: i64) -> i64 {
    if idx == 0 { return RDI }
    if idx == 1 { return RSI }
    if idx == 2 { return RDX }
    if idx == 3 { return RCX }
    if idx == 4 { return R8 }
    if idx == 5 { return R9 }
    -1
}

/// Returns the `idx`-th System V AMD64 float/SIMD argument register (`0..7`).
pub fn x64_sysv_flt_reg(idx: i64) -> i64 {
    if idx >= 0 && idx < 8 { return idx }
    -1
}

/// Returns `true` if `reg` is one of the 5 allocatable callee-saved GPRs.
pub fn x64_is_callee_saved_gpr(reg: i64) -> bool {
    reg == RBX || reg == R12 || reg == R13 || reg == R14 || reg == R15
}

/// Returns `true` if MIR type `ty` lives in the XMM/YMM register file.
pub fn x64_ty_is_xmm(ty: i64) -> bool {
    ty == MT_F64 || ty == MT_F32 || ty == MT_V128 || ty == MT_V256
}

/// Returns the stack spill slot byte width for MIR type `ty` (8, 16, or 32).
pub fn x64_ty_spill_size(ty: i64) -> i64 {
    if ty == MT_V256 { return 32 }
    if ty == MT_V128 { return 16 }
    8
}

/// Returns the `idx`-th callee-saved GPR in canonical prologue/epilogue order (`0..4`).
pub fn x64_callee_saved_at(idx: i64) -> i64 {
    if idx == 0 { return RBX }
    if idx == 1 { return R12 }
    if idx == 2 { return R13 }
    if idx == 3 { return R14 }
    if idx == 4 { return R15 }
    -1
}

/// Returns the `idx`-th GPR in non-call-crossing allocation preference order (`0..12`):
/// caller-saved first (minimizing callee-saved saves in leaf/short-lived code),
/// followed by callee-saved as fallback.
fn gpr_pref_non_call(idx: i64) -> i64 {
    if idx == 0 { return RAX }
    if idx == 1 { return RCX }
    if idx == 2 { return RDX }
    if idx == 3 { return RSI }
    if idx == 4 { return RDI }
    if idx == 5 { return R8 }
    if idx == 6 { return R9 }
    if idx == 7 { return R10 }
    if idx == 8 { return RBX }
    if idx == 9 { return R12 }
    if idx == 10 { return R13 }
    if idx == 11 { return R14 }
    if idx == 12 { return R15 }
    -1
}

fn align_up(v: i64, align: i64) -> i64 {
    if align <= 1 { return v }
    let rem = v % align
    if rem == 0 { return v }
    v + (align - rem)
}

fn loop_spill_weight(depth: i64) -> i64 {
    if depth <= 0 { return 1 }
    if depth == 1 { return 10 }
    if depth == 2 { return 100 }
    if depth == 3 { return 1000 }
    if depth == 4 { return 10000 }
    if depth == 5 { return 100000 }
    1000000
}

fn x64_const_inst(m: MirMod, v: i64) -> i64 {
    if v < 0 { return -1 }
    let di = m.vreg_def[v]
    if di < 0 || m.in_op[di] != MOP_CONST_I64 || m.in_dead[di] != 0 { return -1 }
    di
}

fn x64_signed_imm32(m: MirMod, v: i64) -> bool {
    let di = x64_const_inst(m, v)
    if di < 0 { return false }
    let imm = m.in_imm[di]
    imm >= -2147483648 && imm <= 2147483647
}

/// Return the operand bit that can be encoded directly in the instruction.
/// Allocation and selection must agree, including when both sides are constants.
pub fn x64_imm_operand(m: MirMod, op: i64, va: i64, vb: i64) -> i64 {
    if (op >= MOP_SHL && op <= MOP_ASHR) || op == MOP_ROTL || op == MOP_ROTR {
        return if x64_const_inst(m, vb) >= 0 { 2 } else { 0 }
    }
    if (op >= MOP_ADD && op <= MOP_MUL) || (op >= MOP_AND && op <= MOP_XOR) ||
       op == MOP_ICMP || op == MOP_BR_ICMP {
        if x64_signed_imm32(m, vb) { return 2 }
        if op != MOP_SUB && x64_signed_imm32(m, va) { return 1 }
    }
    0
}

fn x64_operand_mask(m: MirMod, iid: i64) -> i64 {
    let op = m.in_op[iid]
    let mask = mir_op_vreg_mask(op)
    if mask != 3 { return mask }
    mask ^ x64_imm_operand(m, op, m.in_a[iid], m.in_b[iid])
}

// ===========================================================================
// 2. `RegAllocResult` Structure
// ===========================================================================

pub struct RegAllocResult {
    pub fid: i64,
    pub vreg_loc: Vec[i64],        // >= 0: phys reg 0..15; < 0: spill slot (-slot - 1)
    pub vreg_spill_off: Vec[i64],  // negative RBP offset for spilled vregs (0 if in reg)
    pub alloca_off: Vec[i64],      // negative RBP offset for every MOP_ALLOCA inst_id
    pub used_callee_mask: i64,     // bitmask of actually-used callee-saved GPRs
    pub frame_size: i64,           // 16-byte aligned frame allocation below RBP
    pub omit_fp: bool,             // true for frameless leaf functions
    pub is_float_reg: Vec[i64],    // 0 = GPR, 1 = XMM/YMM (indexed by vreg_id)
    pub uses_ymm: bool,            // true if any vreg/op uses 256-bit YMM
    pub has_calls: bool,           // true if function has CALL*/FIBER_SWAP
    pub scratch_off: i64,          // negative RBP offset of 32-byte internal scratch slot
    pub num_spills: i64,           // number of spilled vregs
    pub rpo: Vec[i64],             // RPO block ordering
    // Scratch arrays reused for all functions. IDs are module-wide, so allocating
    // these once per function made module code generation quadratic.
    pub vreg_to_lv: Vec[i64],
    pub inst_pos: Vec[i64],
}

impl RegAllocResult {
    pub fn __drop(mut self) {
        let _vreg_loc = mir_take_vec(take self.vreg_loc)
        let _vreg_spill_off = mir_take_vec(take self.vreg_spill_off)
        let _alloca_off = mir_take_vec(take self.alloca_off)
        let _is_float_reg = mir_take_vec(take self.is_float_reg)
        let _rpo = mir_take_vec(take self.rpo)
        let _vreg_to_lv = mir_take_vec(take self.vreg_to_lv)
        let _inst_pos = mir_take_vec(take self.inst_pos)
    }
}

// ===========================================================================
// 3. Bitset Helpers for Exact Backward Dataflow Liveness
// ===========================================================================

fn bs_set(mut bits: Vec[i64], row: i64, words: i64, lv: i64) {
    let wi = row * words + (lv >> 6)
    let mask = 1 << (lv & 63)
    bits[wi] = bits[wi] | mask
}

fn bs_get(bits: Vec[i64], row: i64, words: i64, lv: i64) -> bool {
    let wi = row * words + (lv >> 6)
    ((bits[wi] >> (lv & 63)) & 1) != 0
}

// Deterministic O(N log N) bottom-up merge sort on interval local-vreg indices
// ordered by `(iv_start[lv], iv_end[lv], lv)` ascending.
fn sort_intervals(mut order: Vec[i64], iv_start: Vec[i64], iv_end: Vec[i64]) {
    let n = order.len()
    if n <= 1 { return }
    var tmp = Vec[i64].zeroed(n)
    var width: i64 = 1
    while width < n {
        var left: i64 = 0
        while left < n {
            var mid = left + width
            if mid > n { mid = n }
            var right = left + width * 2
            if right > n { right = n }
            var i = left
            var j = mid
            var k = left
            while i < mid && j < right {
                let a = order[i]
                let b = order[j]
                let a_before_b =
                    iv_start[a] < iv_start[b] ||
                    (iv_start[a] == iv_start[b] && iv_end[a] < iv_end[b]) ||
                    (iv_start[a] == iv_start[b] && iv_end[a] == iv_end[b] && a <= b)
                if a_before_b {
                    tmp[k] = a
                    i += 1
                } else {
                    tmp[k] = b
                    j += 1
                }
                k += 1
            }
            while i < mid {
                tmp[k] = order[i]
                i += 1
                k += 1
            }
            while j < right {
                tmp[k] = order[j]
                j += 1
                k += 1
            }
            left += width * 2
        }
        var ci: i64 = 0
        while ci < n {
            order[ci] = tmp[ci]
            ci += 1
        }
        width = width * 2
    }
}

fn extend_iv(mut iv_start: Vec[i64], mut iv_end: Vec[i64], lv: i64, lo: i64, hi: i64) {
    if lo < iv_start[lv] { iv_start[lv] = lo }
    if hi > iv_end[lv] { iv_end[lv] = hi }
}

// Checks whether a sorted list of call/syscall positions contains any position `p`
// strictly crossed by interval `[st, en]` (`st <= p && en > p`).
fn interval_crosses_any(positions: Vec[i64], st: i64, en: i64) -> bool {
    let n = positions.len()
    if n == 0 || st > en { return false }
    // Binary search for first position >= st
    var lo: i64 = 0
    var hi: i64 = n
    while lo < hi {
        let mid = lo + ((hi - lo) >> 1)
        if positions[mid] < st {
            lo = mid + 1
        } else {
            hi = mid
        }
    }
    if lo < n && positions[lo] < en {
        return true
    }
    false
}

// Registers a vreg in the function's compact local vreg table (`0..n_lv-1`).
fn intern_lv(
    v: i64,
    m: MirMod,
    mut vreg_to_lv: Vec[i64],
    mut lv_to_vreg: Vec[i64],
    mut lv_is_flt: Vec[i64],
    mut lv_ty: Vec[i64],
) -> i64 {
    if v < 0 || v >= vreg_to_lv.len() { return -1 }
    let existing = vreg_to_lv[v]
    if existing >= 0 { return existing }
    let lv = lv_to_vreg.len()
    vreg_to_lv[v] = lv
    lv_to_vreg.push(v)
    let ty = m.vreg_ty[v]
    lv_ty.push(ty)
    lv_is_flt.push(if x64_ty_is_xmm(ty) { 1 } else { 0 })
    lv
}

// Returns `true` if `reg` is permitted for GPR interval `lv`.
fn gpr_reg_allowed(reg: i64, must_callee: bool) -> bool {
    if reg < 0 || reg > 15 { return false }
    if reg == RSP || reg == RBP || reg == SCRATCH_GPR { return false }
    if must_callee { return x64_is_callee_saved_gpr(reg) }
    true
}

// Returns `true` if `reg` is permitted for XMM/YMM interval `lv`.
fn xmm_reg_allowed(reg: i64, must_spill: bool) -> bool {
    if must_spill { return false }
    reg >= 0 && reg < SCRATCH_XMM2
}

// Spill priority score: higher means MORE costly to spill (keep in register).
// Combines loop-weighted use count with inverse length so tight hot intervals
// win registers over long cold intervals.
fn spill_score(weight: i64, st: i64, en: i64) -> i64 {
    var len = en - st
    if len < 1 { len = 1 }
    // Multiply weight by 256 before dividing by length so granularity is preserved
    (weight * 256) / len
}

// Runs Wimmer/Mössenböck linear scan for one register class (`is_flt_cls`: 0=GPR, 1=XMM/YMM).
fn run_linear_scan_class(
    is_flt_cls: i64,
    reserve_r15: bool,
    order: Vec[i64],
    iv_start: Vec[i64],
    iv_end: Vec[i64],
    iv_weight: Vec[i64],
    iv_cross_call: Vec[i64],
    iv_cross_sys: Vec[i64],
    iv_hint: Vec[i64],
    iv_partner: Vec[i64],
    mut lv_reg: Vec[i64],
) {
    let n = order.len()
    if n == 0 { return }

    var active = Vec[i64].with_capacity(16)
    var reg_owner = Vec[i64].zeroed(16)
    var r: i64 = 0
    while r < 16 {
        reg_owner[r] = -1
        r += 1
    }
    // A permanent owner outside the active set blocks both hints and the
    // normal preference lists. It can never expire or be evicted for a spill.
    if reserve_r15 { reg_owner[R15] = n }

    var oi: i64 = 0
    while oi < n {
        let cur = order[oi]
        let cur_st = iv_start[cur]
        let cur_en = iv_end[cur]

        // 1. Expire active intervals that ended strictly before `cur_st`
        var ai: i64 = 0
        while ai < active.len() {
            let act = active[ai]
            if iv_end[act] < cur_st {
                let freed = lv_reg[act]
                if freed >= 0 && freed < 16 && reg_owner[freed] == act {
                    reg_owner[freed] = -1
                }
                let last = active.len() - 1
                active[ai] = active[last]
                let _ = active.pop()
            } else {
                ai += 1
            }
        }

        // 2. Check class-specific call/syscall constraints
        let must_callee_gpr = is_flt_cls == 0 && (iv_cross_call[cur] != 0 || iv_cross_sys[cur] != 0)
        let must_spill_xmm = is_flt_cls != 0 && iv_cross_call[cur] != 0

        if must_spill_xmm {
            lv_reg[cur] = -1
            oi += 1
            continue
        }

        // 3. Try preferred ABI / coalescing hint register first
        var chosen: i64 = -1
        var pref = iv_hint[cur]
        if pref < 0 {
            let partner = iv_partner[cur]
            if partner >= 0 && lv_reg[partner] >= 0 {
                pref = lv_reg[partner]
            }
        }
        if pref >= 0 {
            let ok = if is_flt_cls == 0 {
                gpr_reg_allowed(pref, must_callee_gpr)
            } else {
                xmm_reg_allowed(pref, false)
            }
            if ok && reg_owner[pref] < 0 {
                chosen = pref
            }
        }

        // 4. Otherwise pick the highest-priority free register in the allowed pool
        if chosen < 0 {
            if is_flt_cls == 0 {
                if must_callee_gpr {
                    var ci: i64 = 0
                    while ci < 5 {
                        let cand = x64_callee_saved_at(ci)
                        if reg_owner[cand] < 0 {
                            chosen = cand
                            break
                        }
                        ci += 1
                    }
                } else {
                    var pi: i64 = 0
                    while pi < 13 {
                        let cand = gpr_pref_non_call(pi)
                        if reg_owner[cand] < 0 {
                            chosen = cand
                            break
                        }
                        pi += 1
                    }
                }
            } else {
                var xi: i64 = 0
                while xi < SCRATCH_XMM2 {
                    if reg_owner[xi] < 0 {
                        chosen = xi
                        break
                    }
                    xi += 1
                }
            }
        }

        // 5. Assign if free register found
        if chosen >= 0 {
            lv_reg[cur] = chosen
            reg_owner[chosen] = cur
            active.push(cur)
            oi += 1
            continue
        }

        // 6. No free register -> evict lowest-spill-cost / furthest-end active interval
        //    in our allowed pool if it is cheaper to spill than `cur`.
        let cur_score = spill_score(iv_weight[cur], cur_st, cur_en)
        var best_ai: i64 = -1
        var best_score: i64 = cur_score
        var best_end: i64 = cur_en

        ai = 0
        while ai < active.len() {
            let act = active[ai]
            let act_reg = lv_reg[act]
            let in_pool = if is_flt_cls == 0 {
                gpr_reg_allowed(act_reg, must_callee_gpr)
            } else {
                xmm_reg_allowed(act_reg, false)
            }
            if in_pool {
                let s = spill_score(iv_weight[act], iv_start[act], iv_end[act])
                let e = iv_end[act]
                // Evict if strictly lower spill score, or equal score with strictly further end
                if best_ai < 0 {
                    if s < cur_score || (s == cur_score && e > cur_en) {
                        best_ai = ai
                        best_score = s
                        best_end = e
                    }
                } else {
                    if s < best_score || (s == best_score && e > best_end) {
                        best_ai = ai
                        best_score = s
                        best_end = e
                    }
                }
            }
            ai += 1
        }

        if best_ai >= 0 {
            let victim = active[best_ai]
            let stolen = lv_reg[victim]
            lv_reg[victim] = -1
            lv_reg[cur] = stolen
            reg_owner[stolen] = cur
            active[best_ai] = cur
        } else {
            lv_reg[cur] = -1
        }

        oi += 1
    }
}

// ===========================================================================
// 4. Main Register Allocator Entrypoint (`x64_regalloc_fn`)
// ===========================================================================

/// Runs exact SSA liveness analysis, Wimmer/Mössenböck linear-scan register
/// allocation, and 16-byte-aligned stack frame layout for function `fid` of `m`.
pub fn x64_regalloc_fn(m: MirMod, fid: i64) -> RegAllocResult {
    let cfg = mir_analyze_cfg(m, fid, CFG_LOOPS)
    var res = x64_regalloc_new(m)
    x64_regalloc_into(m, cfg, mut res)
    res
}

/// Allocate a single register assignment table for a whole, immutable module.
pub fn x64_regalloc_new(m: MirMod) -> RegAllocResult {
    let total_vregs = m.vreg_ty.len()
    let total_insts = m.in_op.len()
    var res = RegAllocResult {
        fid: -1,
        vreg_loc: Vec[i64].zeroed(total_vregs),
        vreg_spill_off: Vec[i64].zeroed(total_vregs),
        alloca_off: Vec[i64].zeroed(total_insts),
        used_callee_mask: 0,
        frame_size: 0,
        omit_fp: true,
        is_float_reg: Vec[i64].zeroed(total_vregs),
        uses_ymm: false,
        has_calls: false,
        scratch_off: 0,
        num_spills: 0,
        rpo: Vec[i64].new(),
        vreg_to_lv: Vec[i64].zeroed(total_vregs),
        inst_pos: Vec[i64].zeroed(total_insts),
    }
    var vi: i64 = 0
    while vi < total_vregs {
        res.vreg_loc[vi] = -1
        res.vreg_to_lv[vi] = -1
        if x64_ty_is_xmm(m.vreg_ty[vi]) { res.is_float_reg[vi] = 1 }
        vi += 1
    }
    res
}

/// The result's frame layout and RPO refer to the current function. Its
/// location/offset tables are populated only at IDs belonging to that function.
pub fn x64_regalloc_into(m: MirMod, cfg: MirCfg, mut res: RegAllocResult) {
    x64_regalloc_target_into(m, cfg, false, mut res)
}

pub fn x64_regalloc_target_into(m: MirMod, cfg: MirCfg, darwin: bool, mut res: RegAllocResult) {
    let fid = cfg.fid
    res.fid = fid
    res.omit_fp = true
    res.used_callee_mask = 0
    res.frame_size = 0
    res.scratch_off = 0
    res.num_spills = 0
    res.uses_ymm = false
    res.has_calls = false
    res.rpo.clear()
    let n_rpo = cfg.n_rpo
    if n_rpo == 0 { return }
    var ri: i64 = 0
    while ri < n_rpo {
        res.rpo.push(cfg.rpo[ri])
        ri += 1
    }

    // 1. Discover local vregs in `fid`, detect calls/allocas/YMM/scratch needs,
    //    and number live instructions in RPO block order (`0, 2, 4, ...`).
    var lv_to_vreg = Vec[i64].with_capacity(64)
    var lv_is_flt = Vec[i64].with_capacity(64)
    var lv_ty = Vec[i64].with_capacity(64)

    var bb_start = Vec[i64].zeroed(n_rpo)
    var bb_end = Vec[i64].zeroed(n_rpo)

    var alloca_iids = Vec[i64].with_capacity(16)
    var call_positions = Vec[i64].with_capacity(16)
    var syscall_positions = Vec[i64].with_capacity(8)

    var needs_frame_scratch = false
    var has_any_call = false
    var uses_ymm = false
    var pos: i64 = 0

    // Intern declared parameter vregs first so they exist even if unused
    let nparams = m.fn_nparams[fid]
    let pbase = m.fn_param_vregs_start[fid]
    var pi: i64 = 0
    while pi < nparams {
        let pv = m.fn_param_vregs[pbase + pi]
        if pv >= 0 {
            let _ = intern_lv(pv, m, mut res.vreg_to_lv, mut lv_to_vreg, mut lv_is_flt, mut lv_ty)
            if m.vreg_ty[pv] == MT_V256 { uses_ymm = true }
        }
        pi += 1
    }

    var r: i64 = 0
    while r < n_rpo {
        let bb = cfg.rpo[r]
        bb_start[r] = pos
        var saw_phi = false

        var iid = m.bb_first[bb]
        while iid >= 0 {
            let op = m.in_op[iid]
            let ty = m.in_ty[iid]
            let dst = m.in_dst[iid]

            if ty == MT_V256 { uses_ymm = true }
            if op >= MOP_VSPLAT && op <= MOP_VSHL {
                let sub = m.in_sub[iid]
                if sub == VSUB_U8X32 || sub == VSUB_I32X8 || sub == VSUB_I64X4 ||
                   sub == VSUB_F32X8 || sub == VSUB_F64X4
                {
                    uses_ymm = true
                }
            }

            if op == MOP_ALLOCA {
                alloca_iids.push(iid)
            }
            if (op == MOP_VEXTRACT && m.in_imm[iid] != 0) || op == MOP_VINSERT ||
               (op == MOP_VREDUCE && m.in_imm[iid] != 0) || (op == MOP_VDIV && m.in_sub[iid] < VSUB_F32X4) ||
               (op == MOP_VMUL && (m.in_sub[iid] == VSUB_I64X2 || m.in_sub[iid] == VSUB_I64X4))
            {
                needs_frame_scratch = true
            }

            if dst >= 0 {
                let _ = intern_lv(dst, m, mut res.vreg_to_lv, mut lv_to_vreg, mut lv_is_flt, mut lv_ty)
            }
            let mask = mir_op_vreg_mask(op)
            if (mask & 1) != 0 && m.in_a[iid] >= 0 {
                let _ = intern_lv(m.in_a[iid], m, mut res.vreg_to_lv, mut lv_to_vreg, mut lv_is_flt, mut lv_ty)
            }
            if (mask & 2) != 0 && m.in_b[iid] >= 0 {
                let _ = intern_lv(m.in_b[iid], m, mut res.vreg_to_lv, mut lv_to_vreg, mut lv_is_flt, mut lv_ty)
            }
            if (mask & 4) != 0 && m.in_c[iid] >= 0 {
                let _ = intern_lv(m.in_c[iid], m, mut res.vreg_to_lv, mut lv_to_vreg, mut lv_is_flt, mut lv_ty)
            }
            if (mask & 8) != 0 {
                let st = m.in_aux_start[iid]
                let ln = m.in_aux_len[iid]
                var k: i64 = 0
                if op == MOP_PHI {
                    while k < ln {
                        let iv = m.aux_b[st + k]
                        if iv >= 0 {
                            let _ = intern_lv(iv, m, mut res.vreg_to_lv, mut lv_to_vreg, mut lv_is_flt, mut lv_ty)
                        }
                        k += 1
                    }
                } else {
                    while k < ln {
                        let av = m.aux_a[st + k]
                        if av >= 0 {
                            let _ = intern_lv(av, m, mut res.vreg_to_lv, mut lv_to_vreg, mut lv_is_flt, mut lv_ty)
                        }
                        k += 1
                    }
                }
            }

            if op == MOP_PHI {
                if !saw_phi {
                    saw_phi = true
                    pos += 2
                }
                res.inst_pos[iid] = bb_start[r]
            } else {
                res.inst_pos[iid] = pos
                if op == MOP_CALL || op == MOP_CALL_IND || op == MOP_CALL_EXT || op == MOP_FIBER_SWAP {
                    call_positions.push(pos)
                    has_any_call = true
                } else if op == MOP_SYSCALL {
                    syscall_positions.push(pos)
                } else if op == MOP_TAILCALL || op == MOP_TAILCALL_IND {
                    // Check if tailcall overflows ABI arg regs (falls back to call + ret)
                    let st = m.in_aux_start[iid]
                    let ln = m.in_aux_len[iid]
                    var ic: i64 = 0
                    var fc: i64 = 0
                    var k: i64 = 0
                    while k < ln {
                        let av = m.aux_a[st + k]
                        if av >= 0 && x64_ty_is_xmm(m.vreg_ty[av]) { fc += 1 } else { ic += 1 }
                        k += 1
                    }
                    if ic > 6 || fc > 8 {
                        call_positions.push(pos)
                        has_any_call = true
                    }
                }
                pos += 2
            }
            iid = m.in_next[iid]
        }

        if pos == bb_start[r] {
            pos += 2
        }
        bb_end[r] = pos
        r += 1
    }

    res.uses_ymm = uses_ymm
    res.has_calls = has_any_call

    let n_lv = lv_to_vreg.len()
    if n_lv == 0 {
        // Empty/constant-only function: check allocas / calls / scratch
        if alloca_iids.len() == 0 && !has_any_call && !needs_frame_scratch {
            res.omit_fp = true
            res.frame_size = 0
            return
        }
    }

    // 2. Exact Backward Bitset Liveness Analysis
    let words = if n_lv == 0 { 1 } else { (n_lv + 63) / 64 }
    var use_set = Vec[i64].zeroed(n_rpo * words)
    var def_set = Vec[i64].zeroed(n_rpo * words)
    var phi_use_out = Vec[i64].zeroed(n_rpo * words)
    var live_in = Vec[i64].zeroed(n_rpo * words)
    var live_out = Vec[i64].zeroed(n_rpo * words)

    r = 0
    while r < n_rpo {
        let bb = cfg.rpo[r]
        var iid = m.bb_first[bb]
        while iid >= 0 {
            let op = m.in_op[iid]
            let dst = m.in_dst[iid]

            if op == MOP_PHI {
                if dst >= 0 {
                    let dlv = res.vreg_to_lv[dst]
                    if dlv >= 0 { bs_set(mut def_set, r, words, dlv) }
                }
                // Record PHI incoming values into each predecessor's `phi_use_out`
                let st = m.in_aux_start[iid]
                let ln = m.in_aux_len[iid]
                var k: i64 = 0
                while k < ln {
                    let pbb = m.aux_a[st + k]
                    let iv = m.aux_b[st + k]
                    if pbb >= 0 && iv >= 0 {
                        let pr = cfg.bb_to_rpo.get_or(pbb, -1)
                        let ilv = res.vreg_to_lv[iv]
                        if pr >= 0 && ilv >= 0 {
                            bs_set(mut phi_use_out, pr, words, ilv)
                        }
                    }
                    k += 1
                }
            } else {
                let mask = x64_operand_mask(m, iid)
                if (mask & 1) != 0 && m.in_a[iid] >= 0 {
                    let lv = res.vreg_to_lv[m.in_a[iid]]
                    if lv >= 0 && !bs_get(def_set, r, words, lv) {
                        bs_set(mut use_set, r, words, lv)
                    }
                }
                if (mask & 2) != 0 && m.in_b[iid] >= 0 {
                    let lv = res.vreg_to_lv[m.in_b[iid]]
                    if lv >= 0 && !bs_get(def_set, r, words, lv) {
                        bs_set(mut use_set, r, words, lv)
                    }
                }
                if (mask & 4) != 0 && m.in_c[iid] >= 0 {
                    let lv = res.vreg_to_lv[m.in_c[iid]]
                    if lv >= 0 && !bs_get(def_set, r, words, lv) {
                        bs_set(mut use_set, r, words, lv)
                    }
                }
                if (mask & 8) != 0 {
                    let st = m.in_aux_start[iid]
                    let ln = m.in_aux_len[iid]
                    var k: i64 = 0
                    while k < ln {
                        let av = m.aux_a[st + k]
                        if av >= 0 {
                            let lv = res.vreg_to_lv[av]
                            if lv >= 0 && !bs_get(def_set, r, words, lv) {
                                bs_set(mut use_set, r, words, lv)
                            }
                        }
                        k += 1
                    }
                }
                if dst >= 0 {
                    let dlv = res.vreg_to_lv[dst]
                    if dlv >= 0 { bs_set(mut def_set, r, words, dlv) }
                }
            }
            iid = m.in_next[iid]
        }
        r += 1
    }

    // Fixed-point backward liveness propagation (reverse RPO converges rapidly)
    var changed = true
    while changed {
        changed = false
        r = n_rpo - 1
        while r >= 0 {
            let base = r * words
            let ss = cfg.succ_start[r]
            let sl = cfg.succ_len[r]

            var w: i64 = 0
            while w < words {
                var new_out = phi_use_out[base + w]
                var si: i64 = 0
                while si < sl {
                    let sr = cfg.succs[ss + si]
                    new_out = new_out | live_in[sr * words + w]
                    si += 1
                }
                let new_in = use_set[base + w] | (new_out & (def_set[base + w] ^ -1))
                if new_out != live_out[base + w] || new_in != live_in[base + w] {
                    live_out[base + w] = new_out
                    live_in[base + w] = new_in
                    changed = true
                }
                w += 1
            }
            r -= 1
        }
    }

    // 3. Build Live Intervals, Spill Weights & ABI/Copy/PHI Coalescing Hints
    var iv_start = Vec[i64].zeroed(n_lv)
    var iv_end = Vec[i64].zeroed(n_lv)
    var iv_weight = Vec[i64].zeroed(n_lv)
    var iv_hint = Vec[i64].zeroed(n_lv)
    var iv_partner = Vec[i64].zeroed(n_lv)
    var iv_cross_call = Vec[i64].zeroed(n_lv)
    var iv_cross_sys = Vec[i64].zeroed(n_lv)

    var lv: i64 = 0
    while lv < n_lv {
        iv_start[lv] = 1000000000
        iv_end[lv] = -1
        iv_weight[lv] = 1
        iv_hint[lv] = -1
        iv_partner[lv] = -1
        lv += 1
    }

    // Incoming parameters are all simultaneously live at function entry (pos 0)
    // and carry System V ABI register hints.
    var p_int_idx: i64 = 0
    var p_flt_idx: i64 = 0
    pi = 0
    while pi < nparams {
        let pv = m.fn_param_vregs[pbase + pi]
        if pv >= 0 {
            let plv = res.vreg_to_lv[pv]
            if plv >= 0 {
                extend_iv(mut iv_start, mut iv_end, plv, 0, 1)
                iv_weight[plv] = iv_weight[plv] + 2
                if lv_is_flt[plv] != 0 {
                    if p_flt_idx < 8 {
                        iv_hint[plv] = x64_sysv_flt_reg(p_flt_idx)
                    }
                    p_flt_idx += 1
                } else {
                    if p_int_idx < 6 {
                        iv_hint[plv] = x64_sysv_int_reg(p_int_idx)
                    }
                    p_int_idx += 1
                }
            }
        } else {
            p_int_idx += 1
        }
        pi += 1
    }

    // Extend intervals from live_in / live_out per block and walk instructions
    r = 0
    while r < n_rpo {
        let bb = cfg.rpo[r]
        let bs = bb_start[r]
        let be = bb_end[r]
        let lw = loop_spill_weight(cfg.loop_depth[r])
        let row_base = r * words

        var w: i64 = 0
        while w < words {
            var in_bits = live_in[row_base + w]
            var out_bits = live_out[row_base + w]
            var both = in_bits | out_bits
            var bit: i64 = 0
            while both != 0 && bit < 64 {
                if ((both >> bit) & 1) != 0 {
                    let cur_lv = (w << 6) + bit
                    if cur_lv < n_lv {
                        let is_in = ((in_bits >> bit) & 1) != 0
                        let is_out = ((out_bits >> bit) & 1) != 0
                        if is_in && is_out {
                            extend_iv(mut iv_start, mut iv_end, cur_lv, bs, be - 1)
                        } else if is_in {
                            extend_iv(mut iv_start, mut iv_end, cur_lv, bs, bs)
                        } else if is_out {
                            // Defined inside `r` and live at exit of `r`
                            if be - 1 > iv_end[cur_lv] { iv_end[cur_lv] = be - 1 }
                        }
                    }
                    both = both & ((1 << bit) ^ -1)
                }
                bit += 1
            }
            w += 1
        }

        var iid = m.bb_first[bb]
        while iid >= 0 {
            let op = m.in_op[iid]
            let p = res.inst_pos[iid]
            let dst = m.in_dst[iid]

            if op == MOP_PHI {
                if dst >= 0 {
                    let dlv = res.vreg_to_lv[dst]
                    if dlv >= 0 {
                        extend_iv(mut iv_start, mut iv_end, dlv, bs, bs + 1)
                        iv_weight[dlv] = iv_weight[dlv] + lw
                        // Hint PHI destination to coalesce with an incoming value
                        let st = m.in_aux_start[iid]
                        let ln = m.in_aux_len[iid]
                        var k: i64 = 0
                        while k < ln {
                            let iv = m.aux_b[st + k]
                            if iv >= 0 {
                                let ilv = res.vreg_to_lv[iv]
                                if ilv >= 0 && ilv != dlv {
                                    iv_weight[ilv] = iv_weight[ilv] + lw
                                    if iv_partner[dlv] < 0 {
                                        iv_partner[dlv] = ilv
                                    }
                                    if iv_partner[ilv] < 0 {
                                        iv_partner[ilv] = dlv
                                    }
                                }
                            }
                            k += 1
                        }
                    }
                }
            } else if op == MOP_ARG {
                if dst >= 0 {
                    let dlv = res.vreg_to_lv[dst]
                    if dlv >= 0 {
                        extend_iv(mut iv_start, mut iv_end, dlv, 0, 1)
                    }
                }
            } else {
                let mask = x64_operand_mask(m, iid)
                if (mask & 1) != 0 && m.in_a[iid] >= 0 {
                    let alv = res.vreg_to_lv[m.in_a[iid]]
                    if alv >= 0 {
                        extend_iv(mut iv_start, mut iv_end, alv, p, p)
                        iv_weight[alv] = iv_weight[alv] + lw
                    }
                }
                if (mask & 2) != 0 && m.in_b[iid] >= 0 {
                    let blv = res.vreg_to_lv[m.in_b[iid]]
                    if blv >= 0 {
                        extend_iv(mut iv_start, mut iv_end, blv, p, p)
                        iv_weight[blv] = iv_weight[blv] + lw
                    }
                }
                if (mask & 4) != 0 && m.in_c[iid] >= 0 {
                    let clv = res.vreg_to_lv[m.in_c[iid]]
                    if clv >= 0 {
                        extend_iv(mut iv_start, mut iv_end, clv, p, p)
                        iv_weight[clv] = iv_weight[clv] + lw
                    }
                }
                if (mask & 8) != 0 {
                    let st = m.in_aux_start[iid]
                    let ln = m.in_aux_len[iid]
                    var c_int: i64 = 0
                    var c_flt: i64 = 0
                    var k: i64 = 0
                    while k < ln {
                        let av = m.aux_a[st + k]
                        if av >= 0 {
                            let alv = res.vreg_to_lv[av]
                            if alv >= 0 {
                                extend_iv(mut iv_start, mut iv_end, alv, p, p)
                                iv_weight[alv] = iv_weight[alv] + lw
                                // Call-arg ABI hints
                                if op == MOP_CALL || op == MOP_CALL_IND || op == MOP_CALL_EXT ||
                                   op == MOP_TAILCALL || op == MOP_TAILCALL_IND
                                {
                                    if lv_is_flt[alv] != 0 {
                                        if c_flt < 8 && iv_hint[alv] < 0 {
                                            iv_hint[alv] = x64_sysv_flt_reg(c_flt)
                                        }
                                        c_flt += 1
                                    } else {
                                        if c_int < 6 && iv_hint[alv] < 0 {
                                            iv_hint[alv] = x64_sysv_int_reg(c_int)
                                        }
                                        c_int += 1
                                    }
                                }
                            }
                        }
                        k += 1
                    }
                }

                if dst >= 0 {
                    let dlv = res.vreg_to_lv[dst]
                    if dlv >= 0 {
                        extend_iv(mut iv_start, mut iv_end, dlv, p + 1, p + 1)
                        iv_weight[dlv] = iv_weight[dlv] + lw

                        // Call / Syscall return register hints
                        if op == MOP_CALL || op == MOP_CALL_IND || op == MOP_CALL_EXT || op == MOP_SYSCALL {
                            if lv_is_flt[dlv] != 0 {
                                iv_hint[dlv] = XMM0
                            } else {
                                iv_hint[dlv] = RAX
                            }
                        } else if op == MOP_COPY && m.in_a[iid] >= 0 {
                            let slv = res.vreg_to_lv[m.in_a[iid]]
                            if slv >= 0 && lv_is_flt[slv] == lv_is_flt[dlv] {
                                iv_partner[dlv] = slv
                            }
                        } else if (op == MOP_ADD || op == MOP_SUB || op == MOP_MUL ||
                                   op == MOP_AND || op == MOP_OR || op == MOP_XOR ||
                                   op == MOP_FADD || op == MOP_FSUB || op == MOP_FMUL || op == MOP_FDIV) &&
                                  m.in_a[iid] >= 0
                        {
                            // 2-address x86_64 coalescing: prefer `dst == a`
                            let alv = res.vreg_to_lv[m.in_a[iid]]
                            if alv >= 0 && lv_is_flt[alv] == lv_is_flt[dlv] && iv_partner[dlv] < 0 {
                                iv_partner[dlv] = alv
                            }
                        }
                    }
                }

                // Return value hint
                if op == MOP_RET && m.in_a[iid] >= 0 {
                    let rlv = res.vreg_to_lv[m.in_a[iid]]
                    if rlv >= 0 && iv_hint[rlv] < 0 {
                        iv_hint[rlv] = if lv_is_flt[rlv] != 0 { XMM0 } else { RAX }
                    }
                }
            }
            iid = m.in_next[iid]
        }
        r += 1
    }

    // 4. Mark call-crossing and syscall-crossing intervals, and split by register class
    var gpr_order = Vec[i64].with_capacity(n_lv)
    var xmm_order = Vec[i64].with_capacity(n_lv)
    lv = 0
    while lv < n_lv {
        // An integer constant whose uses all folded into instruction immediates
        // has only its definition point left. It needs no register or spill.
        let di = m.vreg_def[lv_to_vreg[lv]]
        if di >= 0 && m.in_op[di] == MOP_CONST_I64 && iv_end[lv] == res.inst_pos[di] + 1 {
            iv_end[lv] = -1
        }
        if iv_end[lv] >= iv_start[lv] {
            if interval_crosses_any(call_positions, iv_start[lv], iv_end[lv]) {
                iv_cross_call[lv] = 1
            }
            if interval_crosses_any(syscall_positions, iv_start[lv], iv_end[lv]) {
                iv_cross_sys[lv] = 1
            }
            if lv_is_flt[lv] != 0 {
                xmm_order.push(lv)
            } else {
                gpr_order.push(lv)
            }
        }
        lv += 1
    }

    sort_intervals(mut gpr_order, iv_start, iv_end)
    sort_intervals(mut xmm_order, iv_start, iv_end)

    // 5. Run Linear-Scan Register Allocation per Register Class
    var lv_reg = Vec[i64].zeroed(n_lv)
    lv = 0
    while lv < n_lv {
        lv_reg[lv] = -1
        lv += 1
    }

    run_linear_scan_class(
        0, darwin, gpr_order, iv_start, iv_end, iv_weight,
        iv_cross_call, iv_cross_sys, iv_hint, iv_partner, mut lv_reg,
    )
    run_linear_scan_class(
        1, false, xmm_order, iv_start, iv_end, iv_weight,
        iv_cross_call, iv_cross_sys, iv_hint, iv_partner, mut lv_reg,
    )

    // 6. Compute Callee-Saved Mask & Spill Count
    var used_callee: i64 = 0
    var num_spills: i64 = 0
    lv = 0
    while lv < n_lv {
        if iv_end[lv] >= iv_start[lv] {
            let preg = lv_reg[lv]
            if preg >= 0 {
                if lv_is_flt[lv] == 0 && x64_is_callee_saved_gpr(preg) {
                    used_callee = used_callee | (1 << preg)
                }
            } else {
                num_spills += 1
            }
        }
        lv += 1
    }

    res.used_callee_mask = used_callee
    res.num_spills = num_spills

    // 7. Lay Out 16-Byte-Aligned Stack Frame (or Frameless Leaf!)
    let omit_fp =
        !has_any_call &&
        used_callee == 0 &&
        num_spills == 0 &&
        alloca_iids.len() == 0 &&
        !needs_frame_scratch

    res.omit_fp = omit_fp

    var cur_off: i64 = 0
    if !omit_fp {
        // 7a. Reserve 8-byte slots at [rbp - 8], [rbp - 16], ... for used callee-saved GPRs
        var ci: i64 = 0
        while ci < 5 {
            let creg = x64_callee_saved_at(ci)
            if ((used_callee >> creg) & 1) != 0 {
                cur_off += 8
            }
            ci += 1
        }

        // 7b. Reserve 64-byte internal scratch area (aligned to 16) for spill/SIMD temps
        if num_spills > 0 || needs_frame_scratch || uses_ymm {
            cur_off = align_up(cur_off, 16)
            cur_off += 64
            res.scratch_off = -cur_off
        }

        // 7c. Lay out all `MOP_ALLOCA` slots
        var ai: i64 = 0
        while ai < alloca_iids.len() {
            let aiid = alloca_iids[ai]
            var sz = m.in_imm[aiid]
            if sz <= 0 { sz = 8 }
            var al = m.in_sub[aiid]
            if al < 8 { al = 8 }
            // SysV only guarantees RBP is 16-byte aligned. For a more
            // strictly aligned slot, leave room to round the address down.
            let base_align = if al > 16 { 16 } else { al }
            cur_off = align_up(cur_off + sz, base_align)
            res.alloca_off[aiid] = -cur_off
            if al > 16 { cur_off += al - 16 }
            ai += 1
        }
    }

    // 7d. Populate `vreg_loc` & assign negative `RBP` offsets to spilled vregs
    var spill_slot: i64 = 0
    lv = 0
    while lv < n_lv {
        let vreg = lv_to_vreg[lv]
        res.vreg_to_lv[vreg] = -1
        if iv_end[lv] >= iv_start[lv] {
            let preg = lv_reg[lv]
            if preg >= 0 {
                res.vreg_loc[vreg] = preg
                res.vreg_spill_off[vreg] = 0
            } else {
                let ssz = x64_ty_spill_size(lv_ty[lv])
                cur_off = align_up(cur_off + ssz, ssz)
                res.vreg_loc[vreg] = -spill_slot - 1
                res.vreg_spill_off[vreg] = -cur_off
                spill_slot += 1
            }
        }
        lv += 1
    }

    if !omit_fp {
        // `frame_size` is ALWAYS 16-byte aligned; since `push rbp; mov rbp, rsp`
        // aligns `RSP` to 16 bytes, `sub rsp, frame_size` preserves 16-byte alignment!
        res.frame_size = align_up(cur_off, 16)
    } else {
        res.frame_size = 0
    }
}

// ===========================================================================
// 5. Parallel-Copy Resolver (`x64_emit_parallel_copies`)
// ===========================================================================

pub struct ParallelCopy {
    pub dst_kind: Vec[i64],
    pub dst_val: Vec[i64],
    pub src_kind: Vec[i64],
    pub src_val: Vec[i64],
}

impl ParallelCopy {
    pub fn __drop(mut self) {
        let _dst_kind = mir_take_vec(take self.dst_kind)
        let _dst_val = mir_take_vec(take self.dst_val)
        let _src_kind = mir_take_vec(take self.src_kind)
        let _src_val = mir_take_vec(take self.src_val)
    }
}

pub fn pc_new() -> ParallelCopy {
    ParallelCopy {
        dst_kind: Vec[i64].with_capacity(16),
        dst_val: Vec[i64].with_capacity(16),
        src_kind: Vec[i64].with_capacity(16),
        src_val: Vec[i64].with_capacity(16),
    }
}

pub fn pc_clear(mut pc: ParallelCopy) {
    pc.dst_kind.clear()
    pc.dst_val.clear()
    pc.src_kind.clear()
    pc.src_val.clear()
}

pub fn pc_len(pc: ParallelCopy) -> i64 {
    pc.dst_kind.len()
}

pub fn pc_add(mut pc: ParallelCopy, dk: i64, dv: i64, sk: i64, sv: i64) {
    pc.dst_kind.push(dk)
    pc.dst_val.push(dv)
    pc.src_kind.push(sk)
    pc.src_val.push(sv)
}

/// Returns the parallel-copy kind for vreg `v` given `ra` and `m`.
pub fn pc_vreg_kind(m: MirMod, ra: RegAllocResult, v: i64) -> i64 {
    let ty = m.vreg_ty[v]
    let loc = ra.vreg_loc[v]
    if loc >= 0 {
        if ty == MT_V256 { return PC_YMM256 }
        if ty == MT_V128 { return PC_XMM128 }
        if ty == MT_F64 || ty == MT_F32 { return PC_XMM64 }
        return PC_GPR
    }
    if ty == MT_V256 { return PC_MEM_RBP_YMM256 }
    if ty == MT_V128 { return PC_MEM_RBP_XMM128 }
    if ty == MT_F64 || ty == MT_F32 { return PC_MEM_RBP_XMM64 }
    PC_MEM_RBP_GPR
}

/// Returns the parallel-copy value (reg index or RBP offset) for vreg `v`.
pub fn pc_vreg_val(ra: RegAllocResult, v: i64) -> i64 {
    let loc = ra.vreg_loc[v]
    if loc >= 0 { return loc }
    ra.vreg_spill_off[v]
}

fn pc_is_xmm_reg(k: i64) -> bool {
    k == PC_XMM64 || k == PC_XMM128 || k == PC_YMM256
}

fn pc_is_rbp_mem(k: i64) -> bool {
    k == PC_MEM_RBP_GPR || k == PC_MEM_RBP_XMM64 || k == PC_MEM_RBP_XMM128 || k == PC_MEM_RBP_YMM256
}

fn pc_is_rsp_mem(k: i64) -> bool {
    k == PC_MEM_RSP_GPR || k == PC_MEM_RSP_XMM64 || k == PC_MEM_RSP_XMM128 || k == PC_MEM_RSP_YMM256
}

fn pc_is_gpr_class(k: i64) -> bool {
    k == PC_GPR || k == PC_MEM_RBP_GPR || k == PC_MEM_RSP_GPR || k == PC_IMM64
}

fn pc_same_loc(k1: i64, v1: i64, k2: i64, v2: i64) -> bool {
    if k1 == PC_IMM64 || k2 == PC_IMM64 { return false }
    if k1 == PC_GPR && k2 == PC_GPR { return v1 == v2 }
    if pc_is_xmm_reg(k1) && pc_is_xmm_reg(k2) { return v1 == v2 }
    if pc_is_rbp_mem(k1) && pc_is_rbp_mem(k2) { return v1 == v2 }
    if pc_is_rsp_mem(k1) && pc_is_rsp_mem(k2) { return v1 == v2 }
    false
}

// Emits a single atomic move `dk:dv <- sk:sv`.
// `r11_busy`: when true, `R11` holds a live cycle-breaker value, so 64-bit
// mem-to-mem GPR moves use `XMM14` (`movsd_xm`/`movsd_mx`) instead of `R11`!
// XMM/YMM mem-to-mem moves ALWAYS use `XMM14` (never `XMM15`, which is the
// XMM/YMM cycle-breaker register!).
fn emit_one_copy(mut a: X64Asm, dk: i64, dv: i64, sk: i64, sv: i64, r11_busy: bool) {
    if pc_same_loc(dk, dv, sk, sv) { return }

    // --- GPR destination ---
    if dk == PC_GPR {
        if sk == PC_GPR {
            mov_rr(mut a, dv, sv)
        } else if sk == PC_MEM_RBP_GPR {
            mov_rm(mut a, dv, RBP, sv)
        } else if sk == PC_MEM_RSP_GPR {
            mov_rm(mut a, dv, RSP, sv)
        } else if sk == PC_IMM64 {
            mov_ri64(mut a, dv, sv)
        }
        return
    }

    // --- GPR 64-bit memory destination ([rbp + dv] or [rsp + dv]) ---
    if dk == PC_MEM_RBP_GPR || dk == PC_MEM_RSP_GPR {
        let dbase = if dk == PC_MEM_RBP_GPR { RBP } else { RSP }
        if sk == PC_GPR {
            mov_mr(mut a, dbase, dv, sv)
        } else if sk == PC_MEM_RBP_GPR || sk == PC_MEM_RSP_GPR {
            let sbase = if sk == PC_MEM_RBP_GPR { RBP } else { RSP }
            if !r11_busy {
                mov_rm(mut a, SCRATCH_GPR, sbase, sv)
                mov_mr(mut a, dbase, dv, SCRATCH_GPR)
            } else {
                // Bitwise-exact 64-bit copy via XMM14 without touching R11!
                movsd_xm(mut a, SCRATCH_XMM0, sbase, sv)
                movsd_mx(mut a, dbase, dv, SCRATCH_XMM0)
            }
        } else if sk == PC_IMM64 {
            mov_ri64(mut a, SCRATCH_GPR, sv)
            mov_mr(mut a, dbase, dv, SCRATCH_GPR)
        }
        return
    }

    // --- XMM 64-bit scalar destination ---
    if dk == PC_XMM64 {
        if sk == PC_XMM64 || sk == PC_XMM128 || sk == PC_YMM256 {
            movsd_xx(mut a, dv, sv)
        } else if sk == PC_MEM_RBP_XMM64 || sk == PC_MEM_RBP_GPR {
            movsd_xm(mut a, dv, RBP, sv)
        } else if sk == PC_MEM_RSP_XMM64 || sk == PC_MEM_RSP_GPR {
            movsd_xm(mut a, dv, RSP, sv)
        }
        return
    }

    // --- XMM 64-bit memory destination ---
    if dk == PC_MEM_RBP_XMM64 || dk == PC_MEM_RSP_XMM64 {
        let dbase = if dk == PC_MEM_RBP_XMM64 { RBP } else { RSP }
        if pc_is_xmm_reg(sk) {
            movsd_mx(mut a, dbase, dv, sv)
        } else if pc_is_rbp_mem(sk) || pc_is_rsp_mem(sk) {
            let sbase = if pc_is_rbp_mem(sk) { RBP } else { RSP }
            movsd_xm(mut a, SCRATCH_XMM0, sbase, sv)
            movsd_mx(mut a, dbase, dv, SCRATCH_XMM0)
        }
        return
    }

    // --- XMM 128-bit vector destination ---
    if dk == PC_XMM128 {
        if pc_is_xmm_reg(sk) {
            vmovdqu_xx(mut a, dv, sv)
        } else if pc_is_rbp_mem(sk) {
            vmovdqu_xm(mut a, dv, RBP, sv)
        } else if pc_is_rsp_mem(sk) {
            vmovdqu_xm(mut a, dv, RSP, sv)
        }
        return
    }

    // --- XMM 128-bit memory destination ---
    if dk == PC_MEM_RBP_XMM128 || dk == PC_MEM_RSP_XMM128 {
        let dbase = if dk == PC_MEM_RBP_XMM128 { RBP } else { RSP }
        if pc_is_xmm_reg(sk) {
            vmovdqu_mx(mut a, dbase, dv, sv)
        } else if pc_is_rbp_mem(sk) || pc_is_rsp_mem(sk) {
            let sbase = if pc_is_rbp_mem(sk) { RBP } else { RSP }
            vmovdqu_xm(mut a, SCRATCH_XMM0, sbase, sv)
            vmovdqu_mx(mut a, dbase, dv, SCRATCH_XMM0)
        }
        return
    }

    // --- YMM 256-bit vector destination ---
    if dk == PC_YMM256 {
        if pc_is_xmm_reg(sk) {
            vmovdqu_yy(mut a, dv, sv)
        } else if pc_is_rbp_mem(sk) {
            vmovdqu_ym(mut a, dv, RBP, sv)
        } else if pc_is_rsp_mem(sk) {
            vmovdqu_ym(mut a, dv, RSP, sv)
        }
        return
    }

    // --- YMM 256-bit memory destination ---
    if dk == PC_MEM_RBP_YMM256 || dk == PC_MEM_RSP_YMM256 {
        let dbase = if dk == PC_MEM_RBP_YMM256 { RBP } else { RSP }
        if pc_is_xmm_reg(sk) {
            vmovdqu_my(mut a, dbase, dv, sv)
        } else if pc_is_rbp_mem(sk) || pc_is_rsp_mem(sk) {
            let sbase = if pc_is_rbp_mem(sk) { RBP } else { RSP }
            vmovdqu_ym(mut a, SCRATCH_XMM0, sbase, sv)
            vmovdqu_my(mut a, dbase, dv, SCRATCH_XMM0)
        }
    }
}

/// Emits an optimal, zero-clobbering sequence of x86_64 moves implementing all
/// parallel assignments in `pc` simultaneously.
///
/// Properly resolves:
///   - Acyclic move chains in topological order (zero extra scratch moves)
///   - Arbitrary register-to-register permutations (e.g. `(rdi, rsi) = (rsi, rdi)`)
///     using `R11` (GPR) and `XMM15` (XMM/YMM) as cycle-breakers
///   - Memory-to-reg, reg-to-mem, and mem-to-mem copies AND memory-to-memory
///     swap cycles without clobbering any cycle-breaker register!
pub fn x64_emit_parallel_copies(mut a: X64Asm, pc: ParallelCopy) {
    let n = pc.dst_kind.len()
    if n == 0 { return }

    var done = Vec[i64].zeroed(n)
    var remaining: i64 = 0
    var i: i64 = 0
    while i < n {
        if pc_same_loc(pc.dst_kind[i], pc.dst_val[i], pc.src_kind[i], pc.src_val[i]) {
            done[i] = 1
        } else {
            remaining += 1
        }
        i += 1
    }

    while remaining > 0 {
        // Step A: Find any pending copy whose destination is NOT read by any other pending copy
        var ready: i64 = -1
        i = 0
        while i < n {
            if done[i] == 0 {
                let dk = pc.dst_kind[i]
                let dv = pc.dst_val[i]
                var blocked = false
                var j: i64 = 0
                while j < n {
                    if done[j] == 0 && pc_same_loc(dk, dv, pc.src_kind[j], pc.src_val[j]) {
                        blocked = true
                        break
                    }
                    j += 1
                }
                if !blocked {
                    ready = i
                    break
                }
            }
            i += 1
        }

        if ready >= 0 {
            emit_one_copy(
                mut a,
                pc.dst_kind[ready], pc.dst_val[ready],
                pc.src_kind[ready], pc.src_val[ready],
                false,
            )
            done[ready] = 1
            remaining -= 1
            continue
        }

        // Step B: All remaining copies form pure disjoint cycles!
        // Pick the first remaining copy `c`, save `src[c]` into its class's
        // cycle-breaker scratch register (`R11` or `XMM15`), and drain the
        // entire cycle immediately before moving on.
        var c: i64 = 0
        while c < n && done[c] != 0 { c += 1 }
        if c >= n { break }

        let c_dk = pc.dst_kind[c]
        let c_dv = pc.dst_val[c]
        let c_sk = pc.src_kind[c]
        let c_sv = pc.src_val[c]

        var tmp_k: i64 = PC_GPR
        var tmp_v: i64 = SCRATCH_GPR
        var r11_busy = true
        if !pc_is_gpr_class(c_dk) {
            r11_busy = false
            tmp_v = SCRATCH_XMM1
            if c_dk == PC_YMM256 || c_dk == PC_MEM_RBP_YMM256 || c_dk == PC_MEM_RSP_YMM256 {
                tmp_k = PC_YMM256
            } else if c_dk == PC_XMM128 || c_dk == PC_MEM_RBP_XMM128 || c_dk == PC_MEM_RSP_XMM128 {
                tmp_k = PC_XMM128
            } else {
                tmp_k = PC_XMM64
            }
        }

        // Save `src[c]` into `tmp`
        emit_one_copy(mut a, tmp_k, tmp_v, c_sk, c_sv, false)

        // Walk around the cycle filling each freed `hole` until we reach `dst[c]`
        var hole_k = c_sk
        var hole_v = c_sv
        var steps: i64 = 0
        while !pc_same_loc(hole_k, hole_v, c_dk, c_dv) && steps < n {
            steps += 1
            var nxt: i64 = -1
            var k: i64 = 0
            while k < n {
                if done[k] == 0 && k != c && pc_same_loc(pc.dst_kind[k], pc.dst_val[k], hole_k, hole_v) {
                    nxt = k
                    break
                }
                k += 1
            }
            if nxt < 0 { break }
            emit_one_copy(
                mut a,
                pc.dst_kind[nxt], pc.dst_val[nxt],
                pc.src_kind[nxt], pc.src_val[nxt],
                r11_busy,
            )
            done[nxt] = 1
            remaining -= 1
            hole_k = pc.src_kind[nxt]
            hole_v = pc.src_val[nxt]
        }

        // Complete the cycle: write saved `tmp` into `dst[c]`
        emit_one_copy(mut a, c_dk, c_dv, tmp_k, tmp_v, false)
        done[c] = 1
        remaining -= 1
    }
}
