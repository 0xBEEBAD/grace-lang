// AArch64 register allocation for the Linux and Darwin native selectors.
use compiler.mir.*

/// Locations are indexed by module-wide MIR vreg ID. A negative register
/// denotes a spill or a rematerializable definition. Offsets are relative to
/// the 16-byte aligned local frame area, excluding saves and outgoing args.
pub struct Arm64Alloc {
    pub reg: Vec[i64],
    pub offset: Vec[i64],
    pub frame_size: i64,
    pub saved_mask: i64,
}

impl Arm64Alloc {
    pub fn __drop(mut self) {
        let _reg = mir_take_vec(take self.reg)
        let _offset = mir_take_vec(take self.offset)
    }
}

/// Reuse the module-sized location tables for every function in the module.
pub fn arm64_regalloc_new(m: MirMod) -> Arm64Alloc {
    let n = m.vreg_ty.len()
    var ra = Arm64Alloc {
        reg: Vec[i64].zeroed(n),
        offset: Vec[i64].zeroed(n),
        frame_size: 0,
        saved_mask: 0,
    }
    var i = 0
    while i < n {
        ra.reg[i] = -1
        i += 1
    }
    ra
}

fn align_up(size: i64, alignment: i64) -> i64 {
    let rem = size % alignment
    if rem == 0 { return size }
    size + alignment - rem
}

fn place_alloca(mut ra: Arm64Alloc, m: MirMod, iid: i64) {
    let size = if m.in_imm[iid] > 0 { m.in_imm[iid] } else { 8 }
    let alignment = if m.in_sub[iid] > 0 { m.in_sub[iid] } else { 8 }
    // SP guarantees 16-byte alignment. For larger power-of-two alignments,
    // leave room for the selector to round the object's address upwards.
    let base_align = if alignment > 16 { 16 } else { alignment }
    let start = align_up(ra.frame_size, base_align)
    ra.offset[m.in_dst[iid]] = start
    ra.frame_size = start + size + (alignment - base_align)
}

fn spill_size(ty: i64) -> i64 {
    if ty == MT_V256 { return 32 }
    if ty == MT_V128 { return 16 }
    8
}

// Intervals are numbered in definition order. SSA dominance and reverse
// postorder mean this is also scan order, including for loop-carried values.
// During liveness construction ra.reg[v] maps a vreg to its interval index.
struct LiveRanges {
    vreg: Vec[i64],
    first: Vec[i64],
    last: Vec[i64],
    cost: Vec[i64],
    crosses_call: Vec[i64],
    phi_hint: Vec[i64],
    // For each interval, link the blocks in which it is used before any
    // local definition. Only these uses seed backward propagation.
    head: Vec[i64],
    use_block: Vec[i64],
    use_next: Vec[i64],
    block_end: Vec[i64],
    last_call: Vec[i64],
}

impl LiveRanges {
    pub fn __drop(mut self) {
        let _vreg = mir_take_vec(take self.vreg)
        let _first = mir_take_vec(take self.first)
        let _last = mir_take_vec(take self.last)
        let _cost = mir_take_vec(take self.cost)
        let _cross = mir_take_vec(take self.crosses_call)
        let _hint = mir_take_vec(take self.phi_hint)
        let _head = mir_take_vec(take self.head)
        let _block = mir_take_vec(take self.use_block)
        let _next = mir_take_vec(take self.use_next)
        let _end = mir_take_vec(take self.block_end)
        let _call = mir_take_vec(take self.last_call)
    }
}

fn new_ranges(n: i64, blocks: i64) -> LiveRanges {
    LiveRanges {
        vreg: Vec[i64].with_capacity(n),
        first: Vec[i64].with_capacity(n),
        last: Vec[i64].with_capacity(n),
        cost: Vec[i64].with_capacity(n),
        crosses_call: Vec[i64].with_capacity(n),
        phi_hint: Vec[i64].with_capacity(n),
        head: Vec[i64].with_capacity(n),
        use_block: Vec[i64].new(),
        use_next: Vec[i64].new(),
        block_end: Vec[i64].zeroed(blocks),
        last_call: Vec[i64].zeroed(blocks),
    }
}

fn add_interval(mut iv: LiveRanges, mut ra: Arm64Alloc, v: i64, pos: i64) {
    ra.reg[v] = iv.vreg.len()
    iv.vreg.push(v)
    iv.first.push(pos)
    iv.last.push(pos)
    iv.cost.push(1)
    iv.crosses_call.push(0)
    iv.phi_hint.push(-1)
    iv.head.push(-1)
}

fn clobbers_registers(op: i64) -> bool {
    op == MOP_CALL || op == MOP_CALL_IND || op == MOP_CALL_EXT || op == MOP_FIBER_SWAP
}

fn number_defs(m: MirMod, cfg: MirCfg, mut ra: Arm64Alloc, mut iv: LiveRanges) {
    // All parameter copies happen in the prologue before instruction selection.
    let base = m.fn_param_vregs_start[cfg.fid]
    var i = 0
    while i < m.fn_nparams[cfg.fid] {
        let v = m.fn_param_vregs[base + i]
        if v >= 0 { add_interval(mut iv, mut ra, v, 0) }
        i += 1
    }

    var pos = 0
    var r = 0
    while r < cfg.n_rpo {
        pos += 1 // all PHI destinations have the same entry position
        var iid = m.bb_first[cfg.rpo[r]]
        while iid >= 0 {
            let op = m.in_op[iid]
            if op != MOP_PHI { pos += 1 }
            if clobbers_registers(op) { iv.last_call[r] = pos }
            let v = m.in_dst[iid]
            if v >= 0 && op != MOP_ARG {
                if op == MOP_ALLOCA {
                    ra.reg[v] = -1
                    place_alloca(mut ra, m, iid)
                } else if op >= MOP_CONST_I64 && op <= MOP_CONST_FN {
                    ra.reg[v] = -1
                } else {
                    add_interval(mut iv, mut ra, v, pos)
                }
            }
            iid = m.in_next[iid]
        }
        iv.block_end[r] = pos
        r += 1
    }
}

fn live_to(mut iv: LiveRanges, idx: i64, pos: i64, preceding_call: i64) {
    if pos > iv.last[idx] { iv.last[idx] = pos }
    if preceding_call > iv.first[idx] { iv.crosses_call[idx] = 1 }
}

fn defined_before_block(iv: LiveRanges, idx: i64, r: i64) -> bool {
    let before = if r == 0 { 0 } else { iv.block_end[r - 1] }
    iv.first[idx] <= before
}

fn note_use(mut iv: LiveRanges, ra: Arm64Alloc, v: i64, r: i64,
            pos: i64, preceding_call: i64, weight: i64) {
    if v < 0 { return }
    let idx = ra.reg[v]
    if idx < 0 { return } // rematerialized
    live_to(mut iv, idx, pos, preceding_call)
    iv.cost[idx] += weight
    if !defined_before_block(iv, idx, r) { return }
    let prev = iv.head[idx]
    if prev >= 0 && iv.use_block[prev] == r { return }
    iv.head[idx] = iv.use_block.len()
    iv.use_block.push(r)
    iv.use_next.push(prev)
}

fn collect_uses(m: MirMod, cfg: MirCfg, ra: Arm64Alloc, mut iv: LiveRanges) {
    var r = 0
    while r < cfg.n_rpo {
        let depth = cfg.loop_depth[r]
        let weight = 1 << (3 * (if depth > 5 { 5 } else { depth }))
        var pos = if r == 0 { 1 } else { iv.block_end[r - 1] + 1 }
        var call = 0
        var iid = m.bb_first[cfg.rpo[r]]
        while iid >= 0 {
            let op = m.in_op[iid]
            let start = m.in_aux_start[iid]
            let stop = start + m.in_aux_len[iid]
            var k = start
            if op == MOP_PHI {
                // Sources belong to predecessor exits, not the PHI block.
                // The selector resolves each edge as a single parallel copy.
                let dst = ra.reg[m.in_dst[iid]]
                while k < stop {
                    let pred = cfg.bb_to_rpo.get_or(m.aux_a[k], -1)
                    if pred >= 0 {
                        let v = m.aux_b[k]
                        let end = iv.block_end[pred]
                        let prev_call = iv.last_call[pred]
                        note_use(mut iv, ra, v, pred, end, prev_call, weight)
                        if iv.phi_hint[dst] < 0 { iv.phi_hint[dst] = ra.reg[v] }
                    }
                    k += 1
                }
            } else {
                pos += 1
                let mask = mir_op_vreg_mask(op)
                if (mask & 1) != 0 { note_use(mut iv, ra, m.in_a[iid], r, pos, call, weight) }
                if (mask & 2) != 0 { note_use(mut iv, ra, m.in_b[iid], r, pos, call, weight) }
                if (mask & 4) != 0 { note_use(mut iv, ra, m.in_c[iid], r, pos, call, weight) }
                if (mask & 8) != 0 {
                    while k < stop {
                        note_use(mut iv, ra, m.aux_a[k], r, pos, call, weight)
                        k += 1
                    }
                }
                // An argument dying here and the newly defined return value
                // both occupy this position. Neither is live through the call.
                if clobbers_registers(op) { call = pos }
            }
            iid = m.in_next[iid]
        }
        r += 1
    }
}

// Follow live-in values to their definitions over predecessor edges. The
// worklist handles arbitrary backedges without a dense blocks × vregs table.
// Only calls on live paths constrain allocation, even when a disjoint block
// happens to lie inside an interval's linear extent.
fn propagate(cfg: MirCfg, mut iv: LiveRanges) {
    var seen = Vec[i64].zeroed(cfg.n_rpo)
    var work = Vec[i64].with_capacity(cfg.n_rpo)
    var idx = 0
    while idx < iv.vreg.len() {
        let stamp = idx + 1
        var link = iv.head[idx]
        while link >= 0 {
            let block = iv.use_block[link]
            if seen[block] != stamp {
                seen[block] = stamp
                work.push(block)
            }
            link = iv.use_next[link]
        }
        while work.len() > 0 {
            let r = work.pop()
            var j = cfg.pred_start[r]
            let limit = j + cfg.pred_len[r]
            while j < limit {
                let pred = cfg.preds[j]
                let pos = iv.block_end[pred]
                let call = iv.last_call[pred]
                live_to(mut iv, idx, pos, call)
                if seen[pred] != stamp && defined_before_block(iv, idx, pred) {
                    seen[pred] = stamp
                    work.push(pred)
                }
                j += 1
            }
        }
        // Prefer keeping frequently used values with short ranges in registers.
        if iv.cost[idx] > 1 {
            iv.cost[idx] = 1 + (iv.cost[idx] * 1024) / (iv.last[idx] - iv.first[idx] + 1)
        }
        idx += 1
    }
}

// Ownership slots 0..31 describe X registers and 32..63 describe V registers.
// X0..8, X16..18 and X28..31 are reserved for the ABI, selector and Darwin TLS.
// V0..7 are scratch, and the selector uses V8..15 for spill operands. AAPCS64
// preserves only the low 64 bits of V8..15, so no allocated vector crosses a call.
fn occupant(owner: Vec[i64], iv: LiveRanges, slot: i64, pos: i64) -> i64 {
    let idx = owner[slot] - 1
    if idx >= 0 && iv.last[idx] >= pos { return idx }
    -1
}

fn evict(mut owner: Vec[i64], mut ra: Arm64Alloc, m: MirMod, iv: LiveRanges,
         bank: i64, idx: i64) {
    if idx < 0 { return }
    let v = iv.vreg[idx]
    let reg = ra.reg[v]
    owner[bank + reg] = 0
    if m.vreg_ty[v] == MT_V256 { owner[bank + reg + 1] = 0 }
    ra.reg[v] = -1
}

fn linear_scan(m: MirMod, iv: LiveRanges, mut ra: Arm64Alloc) {
    var owner = Vec[i64].zeroed(64)
    var i = 0
    while i < iv.vreg.len() {
        let v = iv.vreg[i]
        let ty = m.vreg_ty[v]
        let fp = mir_ty_is_float(ty) || mir_ty_is_vec(ty)
        let across = iv.crosses_call[i] != 0
        ra.reg[v] = -1
        if !fp || !across {
            let bank = if fp { 32 } else { 0 }
            let lo = if fp { 16 } else if across { 19 } else { 9 }
            let hi = if fp { 31 } else { 27 }
            let step = if ty == MT_V256 { 2 } else { 1 }
            let pos = iv.first[i]
            var best = -1
            var cost = iv.cost[i]
            let hint = iv.phi_hint[i]
            if hint >= 0 && hint < i && m.vreg_ty[iv.vreg[hint]] == ty {
                let reg = ra.reg[iv.vreg[hint]]
                if reg >= lo && reg <= hi && reg % step == 0 &&
                   occupant(owner, iv, bank + reg, pos) < 0 &&
                   (step == 1 || occupant(owner, iv, bank + reg + 1, pos) < 0) {
                    best = reg
                    cost = 0
                }
            }

            // Prefer caller-saved registers. For a pair, price both occupants
            // together and count an existing wide interval only once.
            var reg = lo
            while reg <= hi && cost > 0 {
                let a = occupant(owner, iv, bank + reg, pos)
                var price = if a >= 0 { iv.cost[a] } else { 0 }
                if step == 2 {
                    let b = occupant(owner, iv, bank + reg + 1, pos)
                    if b >= 0 && b != a { price += iv.cost[b] }
                }
                if price < cost {
                    best = reg
                    cost = price
                }
                reg += step
                if !fp && reg == 16 { reg = 19 }
            }
            if best >= 0 {
                let slot = bank + best
                let a = occupant(owner, iv, slot, pos)
                evict(mut owner, mut ra, m, iv, bank, a)
                if step == 2 {
                    let b = occupant(owner, iv, slot + 1, pos)
                    evict(mut owner, mut ra, m, iv, bank, b)
                    owner[slot + 1] = i + 1
                }
                owner[slot] = i + 1
                ra.reg[v] = best
            }
        }
        i += 1
    }
}

// Intervals are closed at both ends, so release a slot only when the next
// definition is strictly later than its last use. Each spill moves once from
// its expiration bucket to a free list indexed by slot width in words.
fn place_spills(m: MirMod, iv: LiveRanges, mut ra: Arm64Alloc) {
    let end = iv.block_end[iv.block_end.len() - 1]
    var expires = Vec[i64].zeroed(end + 1)
    var next = Vec[i64].zeroed(iv.vreg.len())
    var free = Vec[i64].zeroed(5)
    var pos = 0
    var i = 0
    while i < iv.vreg.len() {
        let v = iv.vreg[i]
        if ra.reg[v] < 0 {
            while pos < iv.first[i] {
                var j = expires[pos] - 1
                while j >= 0 {
                    let old = next[j]
                    let cls = spill_size(m.vreg_ty[iv.vreg[j]]) >> 3
                    next[j] = free[cls]
                    free[cls] = j + 1
                    j = old - 1
                }
                pos += 1
            }
            let size = spill_size(m.vreg_ty[v])
            let cls = size >> 3
            let reuse = free[cls] - 1
            if reuse >= 0 {
                ra.offset[v] = ra.offset[iv.vreg[reuse]]
                free[cls] = next[reuse]
            } else {
                let alignment = if size > 16 { 16 } else { size }
                ra.offset[v] = align_up(ra.frame_size, alignment)
                ra.frame_size = ra.offset[v] + size
            }
            next[i] = expires[iv.last[i]]
            expires[iv.last[i]] = i + 1
        }
        i += 1
    }
}

fn finish_frame(m: MirMod, iv: LiveRanges, mut ra: Arm64Alloc) {
    // Determine saves after evictions so unused callee-saved registers never
    // contribute to the frame.
    var has_spills = false
    var i = 0
    while i < iv.vreg.len() {
        let v = iv.vreg[i]
        let reg = ra.reg[v]
        let ty = m.vreg_ty[v]
        if reg < 0 {
            has_spills = true
        } else if reg >= 19 && !mir_ty_is_float(ty) && !mir_ty_is_vec(ty) {
            ra.saved_mask = ra.saved_mask | (1 << reg)
        }
        i += 1
    }
    if has_spills { place_spills(m, iv, mut ra) }
    ra.frame_size = align_up(ra.frame_size, 16)
}

pub fn arm64_regalloc_into(m: MirMod, cfg: MirCfg, mut ra: Arm64Alloc) {
    ra.frame_size = 0
    ra.saved_mask = 0
    if cfg.n_rpo == 0 { return }
    var iv = new_ranges(m.fn_vreg_count[cfg.fid], cfg.n_rpo)
    number_defs(m, cfg, mut ra, mut iv)
    collect_uses(m, cfg, ra, mut iv)
    propagate(cfg, mut iv)
    linear_scan(m, iv, mut ra)
    finish_frame(m, iv, mut ra)
}
