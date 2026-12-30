// tests/native_mir_tests.grace — Comprehensive Tests for Grace's Flat-SoA SSA MIR
// (`compiler/mir.grace`): Module Construction, Interning, CFG/Dominators/Loops,
// Irreducible CFGs, Pruned SSA `mem2reg` Promotion & Escape Safety, Verifier, and Dumper.

use std.str
use std.math
use compiler.mir.*

fn count_op_in_fn(m: MirMod, fid: i64, op: i64) -> i64 {
    var cnt: i64 = 0
    var bb = m.fn_bb_first[fid]
    while bb >= 0 {
        if m.bb_dead[bb] == 0 {
            var iid = m.bb_first[bb]
            while iid >= 0 {
                if m.in_op[iid] == op { cnt += 1 }
                iid = m.in_next[iid]
            }
        }
        bb = m.bb_fn_next[bb]
    }
    cnt
}

fn cfg_df_contains(cfg: MirCfg, r: i64, target: i64) -> bool {
    let st = cfg.df_start[r]
    let ln = cfg.df_len[r]
    var k: i64 = 0
    while k < ln {
        if cfg.df_nodes[st + k] == target { return true }
        k += 1
    }
    false
}

test "module construction, string interning dedup, globals, externs, calls, and SIMD ops" {
    var m = mir_new()

    // String interning & deduplication (including empty string & NUL termination)
    let r0 = mir_intern_str(mut m, "hello\n")
    let r1 = mir_intern_str(mut m, "world")
    let r2 = mir_intern_str(mut m, "hello\n")
    let r_empty1 = mir_intern_str(mut m, "")
    let r_empty2 = mir_intern_str(mut m, "")
    assert r0 == 0
    assert r1 == 1
    assert r2 == r0
    assert r_empty1 == r_empty2
    assert m.ro_lens[r0] == 6
    assert m.rodata[m.ro_offs[r0] + m.ro_lens[r0]] == 0
    assert m.ro_lens[r_empty1] == 0
    assert m.rodata[m.ro_offs[r_empty1]] == 0

    // Raw bytes interning
    var raw = Bytes.with_capacity(4)
    raw.push(0xDE)
    raw.push(0xAD)
    raw.push(0xBE)
    raw.push(0xEF)
    let rb = mir_intern_bytes(mut m, raw)
    assert m.ro_lens[rb] == 4
    assert m.rodata[m.ro_offs[rb]] == 0xDE
    assert m.rodata[m.ro_offs[rb] + 3] == 0xEF

    // Globals & externs (deduplicated)
    let g0 = mir_add_global(mut m, "g_counter", 8, 42)
    let g0_dup = mir_add_global(mut m, "g_counter", 8, 99)
    let g1 = mir_add_global_ro(mut m, "g_banner", 6, r0)
    assert g0 == 0 && g0_dup == 0
    assert g1 == 1 && m.glob_ro_id[g1] == r0
    assert m.glob_init_i64[g0] == 42

    let e0 = mir_add_ext_sym(mut m, "puts")
    let e0_dup = mir_add_ext_sym(mut m, "puts")
    assert e0 == 0 && e0_dup == 0

    // Helper function `helper(x: i64) -> i64`
    let f_helper = mir_add_fn(mut m, "helper", 1, MT_I64, MF_INLINE | MF_LEAF)
    assert mir_find_fn(m, "helper") == f_helper
    let h_bb0 = mir_add_bb(mut m, f_helper)
    let h_arg0 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, h_bb0, MOP_ARG, MT_I64, 0, h_arg0, -1, -1, -1, 0)
    assert m.fn_param_vregs[m.fn_param_vregs_start[f_helper]] == h_arg0
    let h_one = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, h_bb0, MOP_CONST_I64, MT_I64, 0, h_one, -1, -1, -1, 1)
    let h_res = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, h_bb0, MOP_ADD, MT_I64, 0, h_res, h_arg0, h_one, -1, 0)
    let _ = mir_emit(mut m, h_bb0, MOP_RET, MT_VOID, 0, -1, h_res, -1, -1, 0)

    // Main function exercising calls, SIMD, atomics, hardware intrinsics, and linked-list splice
    let f_main = mir_add_fn(mut m, "main", 2, MT_I64, MF_HOT | MF_EXPORT)
    let m_bb0 = mir_add_bb(mut m, f_main)
    let p_ptr = mir_new_vreg(mut m, MT_PTR)
    let p_x = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, m_bb0, MOP_ARG, MT_PTR, 0, p_ptr, -1, -1, -1, 0)
    let _ = mir_emit(mut m, m_bb0, MOP_ARG, MT_I64, 0, p_x, -1, -1, -1, 1)

    let v_str = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, m_bb0, MOP_CONST_STR, MT_PTR, 0, v_str, -1, -1, -1, r0)

    var ext_args = Vec[i64].with_capacity(1)
    ext_args.push(v_str)
    let v_puts = mir_new_vreg(mut m, MT_I32)
    let _ = mir_emit_call(mut m, m_bb0, MOP_CALL_EXT, MT_I32, v_puts, -1, e0, ext_args)

    var call_args = Vec[i64].with_capacity(1)
    call_args.push(p_x)
    let v_h = mir_new_vreg(mut m, MT_I64)
    let call_iid = mir_emit_call(mut m, m_bb0, MOP_CALL, MT_I64, v_h, -1, f_helper, call_args)

    // Splice instruction before & after `call_iid` and remove a dummy instruction
    let v_f = mir_new_vreg(mut m, MT_F64)
    let _ = mir_emit_before(mut m, call_iid, MOP_CONST_F64, MT_F64, 0, v_f, -1, -1, -1, math.f64_to_bits(3.5))
    let v_tmp_dead = mir_new_vreg(mut m, MT_I64)
    let dead_iid = mir_emit_after(mut m, call_iid, MOP_CONST_I64, MT_I64, 0, v_tmp_dead, -1, -1, -1, 999)
    mir_remove_inst(mut m, dead_iid)
    assert m.in_dead[dead_iid] == 1
    assert m.vreg_def[v_tmp_dead] == -1

    // SIMD operations (`vsplat`, `vload`, `vfma`, `vstore`, `vreduce`)
    let v_splat = mir_new_vreg(mut m, MT_V256)
    let _ = mir_emit(mut m, m_bb0, MOP_VSPLAT, MT_V256, VSUB_F64X4, v_splat, v_f, -1, -1, 0)
    let v_ld = mir_new_vreg(mut m, MT_V256)
    let _ = mir_emit(mut m, m_bb0, MOP_VLOAD, MT_V256, VSUB_F64X4, v_ld, p_ptr, -1, -1, 0)
    let v_fma = mir_new_vreg(mut m, MT_V256)
    let _ = mir_emit(mut m, m_bb0, MOP_VFMA, MT_V256, VSUB_F64X4, v_fma, v_ld, v_splat, v_splat, 0)
    let _ = mir_emit(mut m, m_bb0, MOP_VSTORE, MT_VOID, VSUB_F64X4, -1, p_ptr, v_fma, -1, 32)
    let v_red = mir_new_vreg(mut m, MT_F64)
    let _ = mir_emit(mut m, m_bb0, MOP_VREDUCE, MT_F64, VSUB_F64X4, v_red, v_fma, -1, -1, 0)

    // Atomic CAS + CRC32 + Global reference
    let v_glob = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, m_bb0, MOP_CONST_GLOBAL, MT_PTR, 0, v_glob, -1, -1, -1, g0)
    let v_cas = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, m_bb0, MOP_ATOMIC_CAS, MT_I64, 0, v_cas, v_glob, p_x, v_h, 0)
    let v_crc = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, m_bb0, MOP_CRC32_U64, MT_I64, 0, v_crc, v_cas, v_h, -1, 0)
    let _ = mir_emit(mut m, m_bb0, MOP_RET, MT_VOID, 0, -1, v_crc, -1, -1, 0)

    // Verify invariants & deterministic textual dump
    let err = mir_verify(m)
    assert str.eq(err, "")

    let dump1 = mir_dump(m)
    let dump2 = mir_dump(m)
    assert str.eq(dump1, dump2)
    assert str.contains(dump1, "fn @main(nparams=2) -> i64 [hot, export]")
    assert str.contains(dump1, "vfma.f64x4")
    assert str.contains(dump1, "call_ext @puts")
    assert str.contains(dump1, "atomic_cas")
    assert str.contains(dump1, "crc32_u64")
    assert !str.contains(dump1, "999")

    // Check predicate & side-effect classification helpers
    assert mir_is_terminator(MOP_JMP)
    assert mir_is_terminator(MOP_BR_ICMP)
    assert mir_is_terminator(MOP_TAILCALL)
    assert !mir_is_terminator(MOP_CALL)
    assert mir_has_side_effects(MOP_STORE)
    assert mir_has_side_effects(MOP_CALL)
    assert mir_has_side_effects(MOP_SYSCALL)
    assert mir_has_side_effects(MOP_ATOMIC_LOAD)
    assert mir_has_side_effects(MOP_SDIV)
    assert !mir_has_side_effects(MOP_ADD)
    assert !mir_has_side_effects(MOP_VFMA)
    assert !mir_has_side_effects(MOP_LOAD)
    assert mir_cc_invert(CC_SLT) == CC_SGE
    assert mir_cc_swap(CC_SLT) == CC_SGT
}

test "CFG RPO, dominator tree, and dominance frontiers on diamond CFG" {
    var m = mir_new()
    let fid = mir_add_fn(mut m, "diamond", 1, MT_I64, 0)
    let b0 = mir_add_bb(mut m, fid)
    let b1 = mir_add_bb(mut m, fid)
    let b2 = mir_add_bb(mut m, fid)
    let b3 = mir_add_bb(mut m, fid)

    let arg = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b0, MOP_ARG, MT_I64, 0, arg, -1, -1, -1, 0)
    let z = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b0, MOP_CONST_I64, MT_I64, 0, z, -1, -1, -1, 0)
    let _ = mir_emit(mut m, b0, MOP_BR_ICMP, MT_VOID, CC_SGT, -1, arg, z, -1, mir_pack_bb_pair(b1, b2))

    let v1 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b1, MOP_CONST_I64, MT_I64, 0, v1, -1, -1, -1, 10)
    let _ = mir_emit(mut m, b1, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, b3)

    let v2 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b2, MOP_CONST_I64, MT_I64, 0, v2, -1, -1, -1, 20)
    let _ = mir_emit(mut m, b2, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, b3)

    var pbbs = Vec[i64].with_capacity(2)
    pbbs.push(b1); pbbs.push(b2)
    var pvals = Vec[i64].with_capacity(2)
    pvals.push(v1); pvals.push(v2)
    let phi_v = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit_phi(mut m, b3, MT_I64, phi_v, pbbs, pvals)
    let _ = mir_emit(mut m, b3, MOP_RET, MT_VOID, 0, -1, phi_v, -1, -1, 0)

    assert str.eq(mir_verify(m), "")

    let cfg = mir_build_cfg(m, fid)
    assert cfg.n_rpo == 4
    // Canonical RPO: entry -> true -> false -> merge
    assert cfg.rpo[0] == b0
    assert cfg.rpo[1] == b1
    assert cfg.rpo[2] == b2
    assert cfg.rpo[3] == b3

    let r0 = cfg.rpo_idx[b0]
    let r1 = cfg.rpo_idx[b1]
    let r2 = cfg.rpo_idx[b2]
    let r3 = cfg.rpo_idx[b3]

    // Dominators
    assert cfg.idom[r0] == r0
    assert cfg.idom[r1] == r0
    assert cfg.idom[r2] == r0
    assert cfg.idom[r3] == r0
    assert cfg.dom_len[r0] == 3
    assert mir_dominates(cfg, r0, r3)
    assert !mir_dominates(cfg, r1, r3)
    assert !mir_dominates(cfg, r2, r3)
    assert !mir_dominates(cfg, r1, r2)

    // Dominance frontiers
    assert cfg.df_len[r0] == 0
    assert cfg.df_len[r1] == 1 && cfg_df_contains(cfg, r1, r3)
    assert cfg.df_len[r2] == 1 && cfg_df_contains(cfg, r2, r3)
    assert cfg.df_len[r3] == 0

    // No loops
    assert cfg.loop_depth[r0] == 0 && cfg.loop_depth[r1] == 0
    assert cfg.loop_depth[r2] == 0 && cfg.loop_depth[r3] == 0
}

test "CFG dominator tree and natural loops on nested loops with multiple back-edges" {
    // Structure:
    //   pre -> outer_hdr
    //   outer_hdr -> (inner_hdr, exit)
    //   inner_hdr -> (inner_body, outer_latch)
    //   inner_body -> (inner_hdr [continue], inner_latch)
    //   inner_latch -> inner_hdr
    //   outer_latch -> outer_hdr
    var m = mir_new()
    let fid = mir_add_fn(mut m, "nested", 1, MT_I64, 0)
    let b_pre = mir_add_bb(mut m, fid)
    let b_ohdr = mir_add_bb(mut m, fid)
    let b_ihdr = mir_add_bb(mut m, fid)
    let b_ibody = mir_add_bb(mut m, fid)
    let b_ilatch = mir_add_bb(mut m, fid)
    let b_olatch = mir_add_bb(mut m, fid)
    let b_exit = mir_add_bb(mut m, fid)

    let cond = mir_new_vreg(mut m, MT_BOOL)
    let _ = mir_emit(mut m, b_pre, MOP_ARG, MT_BOOL, 0, cond, -1, -1, -1, 0)
    let zero = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b_pre, MOP_CONST_I64, MT_I64, 0, zero, -1, -1, -1, 0)
    let _ = mir_emit(mut m, b_pre, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, b_ohdr)

    let _ = mir_emit(mut m, b_ohdr, MOP_BR, MT_VOID, 0, -1, cond, b_ihdr, b_exit, 0)
    let _ = mir_emit(mut m, b_ihdr, MOP_BR, MT_VOID, 0, -1, cond, b_ibody, b_olatch, 0)
    let _ = mir_emit(mut m, b_ibody, MOP_BR, MT_VOID, 0, -1, cond, b_ihdr, b_ilatch, 0)
    let _ = mir_emit(mut m, b_ilatch, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, b_ihdr)
    let _ = mir_emit(mut m, b_olatch, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, b_ohdr)
    let _ = mir_emit(mut m, b_exit, MOP_RET, MT_VOID, 0, -1, zero, -1, -1, 0)

    assert str.eq(mir_verify(m), "")

    let cfg = mir_build_cfg(m, fid)
    mir_apply_loop_depths(mut m, cfg)
    assert cfg.n_rpo == 7

    let r_pre = cfg.rpo_idx[b_pre]
    let r_ohdr = cfg.rpo_idx[b_ohdr]
    let r_ihdr = cfg.rpo_idx[b_ihdr]
    let r_ibody = cfg.rpo_idx[b_ibody]
    let r_ilatch = cfg.rpo_idx[b_ilatch]
    let r_olatch = cfg.rpo_idx[b_olatch]
    let r_exit = cfg.rpo_idx[b_exit]

    // Dominator tree checks
    assert cfg.idom[r_ohdr] == r_pre
    assert cfg.idom[r_ihdr] == r_ohdr
    assert cfg.idom[r_ibody] == r_ihdr
    assert cfg.idom[r_ilatch] == r_ibody
    assert cfg.idom[r_olatch] == r_ihdr
    assert cfg.idom[r_exit] == r_ohdr
    assert mir_dominates_bb(cfg, b_ohdr, b_ilatch)
    assert !mir_dominates_bb(cfg, b_ibody, b_olatch)

    // Natural loop headers & exact depths (two back-edges to inner_hdr must NOT double-count!)
    assert cfg.is_loop_hdr[r_ohdr] == 1
    assert cfg.is_loop_hdr[r_ihdr] == 1
    assert cfg.is_loop_hdr[r_ibody] == 0
    assert cfg.is_loop_hdr[r_pre] == 0

    assert m.bb_loop_depth[b_pre] == 0
    assert m.bb_loop_depth[b_ohdr] == 1
    assert m.bb_loop_depth[b_ihdr] == 2
    assert m.bb_loop_depth[b_ibody] == 2
    assert m.bb_loop_depth[b_ilatch] == 2
    assert m.bb_loop_depth[b_olatch] == 1
    assert m.bb_loop_depth[b_exit] == 0

    // Innermost loop headers
    assert cfg.loop_hdr[r_pre] == -1
    assert cfg.loop_hdr[r_ohdr] == r_ohdr
    assert cfg.loop_hdr[r_olatch] == r_ohdr
    assert cfg.loop_hdr[r_ihdr] == r_ihdr
    assert cfg.loop_hdr[r_ibody] == r_ihdr
    assert cfg.loop_hdr[r_ilatch] == r_ihdr
    assert cfg.loop_hdr[r_exit] == -1
}

test "CFG Cooper-Harvey-Kennedy dominators & frontiers on irreducible two-entry cycle" {
    // Irreducible CFG:
    //   entry -> (A, B)
    //   A -> (B, exit)
    //   B -> (A, exit)
    var m = mir_new()
    let fid = mir_add_fn(mut m, "irred", 1, MT_I64, 0)
    let b_entry = mir_add_bb(mut m, fid)
    let b_a = mir_add_bb(mut m, fid)
    let b_b = mir_add_bb(mut m, fid)
    let b_exit = mir_add_bb(mut m, fid)

    let c = mir_new_vreg(mut m, MT_BOOL)
    let _ = mir_emit(mut m, b_entry, MOP_ARG, MT_BOOL, 0, c, -1, -1, -1, 0)
    let z = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b_entry, MOP_CONST_I64, MT_I64, 0, z, -1, -1, -1, 0)
    let _ = mir_emit(mut m, b_entry, MOP_BR, MT_VOID, 0, -1, c, b_a, b_b, 0)
    let _ = mir_emit(mut m, b_a, MOP_BR, MT_VOID, 0, -1, c, b_b, b_exit, 0)
    let _ = mir_emit(mut m, b_b, MOP_BR, MT_VOID, 0, -1, c, b_a, b_exit, 0)
    let _ = mir_emit(mut m, b_exit, MOP_RET, MT_VOID, 0, -1, z, -1, -1, 0)

    assert str.eq(mir_verify(m), "")

    let cfg = mir_build_cfg(m, fid)
    assert cfg.n_rpo == 4

    let re = cfg.rpo_idx[b_entry]
    let ra = cfg.rpo_idx[b_a]
    let rb = cfg.rpo_idx[b_b]
    let rx = cfg.rpo_idx[b_exit]

    // In the two-entry cycle, neither A nor B dominates the other; entry dominates all
    assert cfg.idom[ra] == re
    assert cfg.idom[rb] == re
    assert cfg.idom[rx] == re
    assert !mir_dominates(cfg, ra, rb)
    assert !mir_dominates(cfg, rb, ra)

    // DF(A) = {B, exit}, DF(B) = {A, exit}
    assert cfg_df_contains(cfg, ra, rb)
    assert cfg_df_contains(cfg, ra, rx)
    assert cfg_df_contains(cfg, rb, ra)
    assert cfg_df_contains(cfg, rb, rx)

    // No natural back-edges (neither A dominates B nor B dominates A)
    assert cfg.is_loop_hdr[ra] == 0
    assert cfg.is_loop_hdr[rb] == 0
}

test "mir_mem2reg promotes while-loop sum/i allocas into minimal PHI-based SSA" {
    // Lowers:
    //   fn sum_to(n: i64) -> i64 {
    //       var sum = 0
    //       var i = 0
    //       while i < n {
    //           sum += i
    //           i += 1
    //       }
    //       return sum
    //   }
    var m = mir_new()
    let fid = mir_add_fn(mut m, "sum_to", 1, MT_I64, MF_HOT)
    let b_entry = mir_add_bb(mut m, fid)
    let b_hdr = mir_add_bb(mut m, fid)
    let b_body = mir_add_bb(mut m, fid)
    let b_exit = mir_add_bb(mut m, fid)

    // entry:
    let v_n = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b_entry, MOP_ARG, MT_I64, 0, v_n, -1, -1, -1, 0)
    let a_sum = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, b_entry, MOP_ALLOCA, MT_PTR, 8, a_sum, -1, -1, -1, 8)
    let a_i = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, b_entry, MOP_ALLOCA, MT_PTR, 8, a_i, -1, -1, -1, 8)
    let c0 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b_entry, MOP_CONST_I64, MT_I64, 0, c0, -1, -1, -1, 0)
    let _ = mir_emit(mut m, b_entry, MOP_STORE, MT_VOID, MW_I64, -1, a_sum, c0, -1, 0)
    let _ = mir_emit(mut m, b_entry, MOP_STORE, MT_VOID, MW_I64, -1, a_i, c0, -1, 0)
    let _ = mir_emit(mut m, b_entry, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, b_hdr)

    // hdr:
    let i_cur = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b_hdr, MOP_LOAD, MT_I64, MW_I64, i_cur, a_i, -1, -1, 0)
    let cond = mir_new_vreg(mut m, MT_BOOL)
    let _ = mir_emit(mut m, b_hdr, MOP_ICMP, MT_BOOL, CC_SLT, cond, i_cur, v_n, -1, 0)
    let _ = mir_emit(mut m, b_hdr, MOP_BR, MT_VOID, 0, -1, cond, b_body, b_exit, 0)

    // body:
    let s_cur = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b_body, MOP_LOAD, MT_I64, MW_I64, s_cur, a_sum, -1, -1, 0)
    let i_val = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b_body, MOP_LOAD, MT_I64, MW_I64, i_val, a_i, -1, -1, 0)
    let s_next = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b_body, MOP_ADD, MT_I64, 0, s_next, s_cur, i_val, -1, 0)
    let _ = mir_emit(mut m, b_body, MOP_STORE, MT_VOID, MW_I64, -1, a_sum, s_next, -1, 0)
    let c1 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b_body, MOP_CONST_I64, MT_I64, 0, c1, -1, -1, -1, 1)
    let i_next = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b_body, MOP_ADD, MT_I64, 0, i_next, i_val, c1, -1, 0)
    let _ = mir_emit(mut m, b_body, MOP_STORE, MT_VOID, MW_I64, -1, a_i, i_next, -1, 0)
    let _ = mir_emit(mut m, b_body, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, b_hdr)

    // exit:
    let res = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b_exit, MOP_LOAD, MT_I64, MW_I64, res, a_sum, -1, -1, 0)
    let _ = mir_emit(mut m, b_exit, MOP_RET, MT_VOID, 0, -1, res, -1, -1, 0)

    // Valid before mem2reg
    assert str.eq(mir_verify(m), "")
    assert count_op_in_fn(m, fid, MOP_ALLOCA) == 2
    assert count_op_in_fn(m, fid, MOP_LOAD) == 4
    assert count_op_in_fn(m, fid, MOP_STORE) == 4

    // Promote to pure SSA!
    let promoted = mir_mem2reg(mut m, fid)
    assert promoted == 2

    // Valid SSA after mem2reg!
    let verr = mir_verify(m)
    assert str.eq(verr, "")

    // Zero allocas/loads/stores remain; exactly 2 PHIs in `hdr`, 0 PHIs in `exit`
    assert count_op_in_fn(m, fid, MOP_ALLOCA) == 0
    assert count_op_in_fn(m, fid, MOP_LOAD) == 0
    assert count_op_in_fn(m, fid, MOP_STORE) == 0
    assert count_op_in_fn(m, fid, MOP_PHI) == 2

    // Check `hdr` starts with the 2 PHIs (one for sum, one for i)
    let phi0 = m.bb_first[b_hdr]
    assert phi0 >= 0 && m.in_op[phi0] == MOP_PHI
    let phi1 = m.in_next[phi0]
    assert phi1 >= 0 && m.in_op[phi1] == MOP_PHI
    assert m.in_aux_len[phi0] == 2
    assert m.in_aux_len[phi1] == 2

    // `exit` has only `ret %sum_phi` (and %sum_phi is one of the two hdr PHIs!)
    let ret_iid = m.bb_first[b_exit]
    assert ret_iid == m.bb_last[b_exit]
    assert m.in_op[ret_iid] == MOP_RET
    let ret_v = m.in_a[ret_iid]
    assert ret_v == m.in_dst[phi0] || ret_v == m.in_dst[phi1]

    // Loop depths updated cleanly
    assert m.bb_loop_depth[b_entry] == 0
    assert m.bb_loop_depth[b_hdr] == 1
    assert m.bb_loop_depth[b_body] == 1
    assert m.bb_loop_depth[b_exit] == 0

    // Inspect deterministic dump
    let dump = mir_dump(m)
    assert str.contains(dump, "phi [")
    assert !str.contains(dump, "alloca")
    assert !str.contains(dump, "load.")
    assert !str.contains(dump, "store.")
}

test "mir_mem2reg leaves address-escaped, displaced, and type-punned allocas untouched" {
    var m = mir_new()

    // Callee taking a pointer argument
    let f_sink = mir_add_fn(mut m, "sink_ptr", 1, MT_VOID, 0)
    let sb0 = mir_add_bb(mut m, f_sink)
    let sarg = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, sb0, MOP_ARG, MT_PTR, 0, sarg, -1, -1, -1, 0)
    let _ = mir_emit(mut m, sb0, MOP_RET, MT_VOID, 0, -1, -1, -1, -1, 0)

    let fid = mir_add_fn(mut m, "escape_test", 1, MT_I64, 0)
    let b0 = mir_add_bb(mut m, fid)
    let ext_ptr = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, b0, MOP_ARG, MT_PTR, 0, ext_ptr, -1, -1, -1, 0)
    let c7 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b0, MOP_CONST_I64, MT_I64, 0, c7, -1, -1, -1, 7)

    // 1. Escapes via call argument
    let a_call = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, b0, MOP_ALLOCA, MT_PTR, 8, a_call, -1, -1, -1, 8)
    let _ = mir_emit(mut m, b0, MOP_STORE, MT_VOID, MW_I64, -1, a_call, c7, -1, 0)
    var cargs = Vec[i64].with_capacity(1)
    cargs.push(a_call)
    let _ = mir_emit_call(mut m, b0, MOP_CALL, MT_VOID, -1, -1, f_sink, cargs)
    let r1 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b0, MOP_LOAD, MT_I64, MW_I64, r1, a_call, -1, -1, 0)

    // 2. Escapes by having its address stored into memory
    let a_stored = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, b0, MOP_ALLOCA, MT_PTR, 8, a_stored, -1, -1, -1, 8)
    let _ = mir_emit(mut m, b0, MOP_STORE, MT_VOID, MW_I64, -1, a_stored, c7, -1, 0)
    let _ = mir_emit(mut m, b0, MOP_STORE, MT_VOID, MW_I64, -1, ext_ptr, a_stored, -1, 0)
    let r2 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b0, MOP_LOAD, MT_I64, MW_I64, r2, a_stored, -1, -1, 0)

    // 3. Accessed with non-zero displacement (struct field / array)
    let a_disp = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, b0, MOP_ALLOCA, MT_PTR, 8, a_disp, -1, -1, -1, 16)
    let _ = mir_emit(mut m, b0, MOP_STORE, MT_VOID, MW_I64, -1, a_disp, c7, -1, 8)
    let r3 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b0, MOP_LOAD, MT_I64, MW_I64, r3, a_disp, -1, -1, 8)

    // 4. Mixed memory widths (type punning: store i64, load u8)
    let a_pun = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, b0, MOP_ALLOCA, MT_PTR, 8, a_pun, -1, -1, -1, 8)
    let _ = mir_emit(mut m, b0, MOP_STORE, MT_VOID, MW_I64, -1, a_pun, c7, -1, 0)
    let r4 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b0, MOP_LOAD, MT_I64, MW_U8, r4, a_pun, -1, -1, 0)

    // 5. Escapes via LEA address computation
    let a_lea = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, b0, MOP_ALLOCA, MT_PTR, 8, a_lea, -1, -1, -1, 16)
    let p_lea = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, b0, MOP_LEA, MT_PTR, 0, p_lea, a_lea, -1, 1, 4)
    let _ = mir_emit(mut m, b0, MOP_STORE, MT_VOID, MW_I32, -1, p_lea, c7, -1, 0)

    // 6. Clean non-escaping scalar alloca in the same function -> MUST be promoted!
    let a_clean = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, b0, MOP_ALLOCA, MT_PTR, 8, a_clean, -1, -1, -1, 8)
    let _ = mir_emit(mut m, b0, MOP_STORE, MT_VOID, MW_I64, -1, a_clean, c7, -1, 0)
    let r_clean = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b0, MOP_LOAD, MT_I64, MW_I64, r_clean, a_clean, -1, -1, 0)

    let s1 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b0, MOP_ADD, MT_I64, 0, s1, r1, r2, -1, 0)
    let s2 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b0, MOP_ADD, MT_I64, 0, s2, r3, r4, -1, 0)
    let s3 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b0, MOP_ADD, MT_I64, 0, s3, s1, s2, -1, 0)
    let s4 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b0, MOP_ADD, MT_I64, 0, s4, s3, r_clean, -1, 0)
    let _ = mir_emit(mut m, b0, MOP_RET, MT_VOID, 0, -1, s4, -1, -1, 0)

    assert str.eq(mir_verify(m), "")
    assert count_op_in_fn(m, fid, MOP_ALLOCA) == 6

    let promoted = mir_mem2reg(mut m, fid)
    // ONLY `a_clean` may be promoted; all 5 escaped/displaced/punned allocas stay intact!
    assert promoted == 1
    assert count_op_in_fn(m, fid, MOP_ALLOCA) == 5
    assert str.eq(mir_verify(m), "")
    // `a_clean`'s load was replaced directly by `c7`
    assert m.in_b[m.vreg_def[s4]] == c7
}

test "mir_mem2reg promotes float, SIMD v256, pruned loop-local, uninit, and write-only allocas" {
    var m = mir_new()
    let fid = mir_add_fn(mut m, "mixed_ssa", 2, MT_F64, 0)
    let b_entry = mir_add_bb(mut m, fid)
    let b_hdr = mir_add_bb(mut m, fid)
    let b_body = mir_add_bb(mut m, fid)
    let b_exit = mir_add_bb(mut m, fid)

    let cond = mir_new_vreg(mut m, MT_BOOL)
    let v_init = mir_new_vreg(mut m, MT_V256)
    let _ = mir_emit(mut m, b_entry, MOP_ARG, MT_BOOL, 0, cond, -1, -1, -1, 0)
    let _ = mir_emit(mut m, b_entry, MOP_ARG, MT_V256, 0, v_init, -1, -1, -1, 1)

    // 1. Float accumulator alloca
    let a_f = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, b_entry, MOP_ALLOCA, MT_PTR, 8, a_f, -1, -1, -1, 8)
    let f1 = mir_new_vreg(mut m, MT_F64)
    let _ = mir_emit(mut m, b_entry, MOP_CONST_F64, MT_F64, 0, f1, -1, -1, -1, math.f64_to_bits(1.25))
    let _ = mir_emit(mut m, b_entry, MOP_STORE, MT_VOID, MW_F64, -1, a_f, f1, -1, 0)

    // 2. SIMD v256 accumulator alloca
    let a_vec = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, b_entry, MOP_ALLOCA, MT_PTR, 32, a_vec, -1, -1, -1, 32)
    let _ = mir_emit(mut m, b_entry, MOP_VSTORE, MT_VOID, VSUB_F64X4, -1, a_vec, v_init, -1, 0)

    // 3. Loop-body-only temp alloca (pruned SSA must NOT insert a PHI at hdr!)
    let a_local = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, b_entry, MOP_ALLOCA, MT_PTR, 8, a_local, -1, -1, -1, 8)

    // 4. Write-only dead alloca (must be eliminated with 0 PHIs)
    let a_dead = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, b_entry, MOP_ALLOCA, MT_PTR, 8, a_dead, -1, -1, -1, 8)
    let _ = mir_emit(mut m, b_entry, MOP_STORE, MT_VOID, MW_F64, -1, a_dead, f1, -1, 0)

    // 5. Uninitialized float alloca (read in exit without prior store -> lazy zero const)
    let a_uninit = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, b_entry, MOP_ALLOCA, MT_PTR, 8, a_uninit, -1, -1, -1, 8)

    let _ = mir_emit(mut m, b_entry, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, b_hdr)

    // hdr:
    let _ = mir_emit(mut m, b_hdr, MOP_BR, MT_VOID, 0, -1, cond, b_body, b_exit, 0)

    // body: update float, update v256, store+load a_local, dead store a_dead
    let fc = mir_new_vreg(mut m, MT_F64)
    let _ = mir_emit(mut m, b_body, MOP_LOAD, MT_F64, MW_F64, fc, a_f, -1, -1, 0)
    let _ = mir_emit(mut m, b_body, MOP_STORE, MT_VOID, MW_F64, -1, a_local, fc, -1, 0)
    let fl = mir_new_vreg(mut m, MT_F64)
    let _ = mir_emit(mut m, b_body, MOP_LOAD, MT_F64, MW_F64, fl, a_local, -1, -1, 0)
    let fnxt = mir_new_vreg(mut m, MT_F64)
    let _ = mir_emit(mut m, b_body, MOP_FADD, MT_F64, 0, fnxt, fl, f1, -1, 0)
    let _ = mir_emit(mut m, b_body, MOP_STORE, MT_VOID, MW_F64, -1, a_f, fnxt, -1, 0)
    let _ = mir_emit(mut m, b_body, MOP_STORE, MT_VOID, MW_F64, -1, a_dead, fnxt, -1, 0)

    let vc = mir_new_vreg(mut m, MT_V256)
    let _ = mir_emit(mut m, b_body, MOP_VLOAD, MT_V256, VSUB_F64X4, vc, a_vec, -1, -1, 0)
    let vnxt = mir_new_vreg(mut m, MT_V256)
    let _ = mir_emit(mut m, b_body, MOP_VADD, MT_V256, VSUB_F64X4, vnxt, vc, v_init, -1, 0)
    let _ = mir_emit(mut m, b_body, MOP_VSTORE, MT_VOID, VSUB_F64X4, -1, a_vec, vnxt, -1, 0)
    let _ = mir_emit(mut m, b_body, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, b_hdr)

    // exit: combine final float, reduced v256, and uninit float
    let f_out = mir_new_vreg(mut m, MT_F64)
    let _ = mir_emit(mut m, b_exit, MOP_LOAD, MT_F64, MW_F64, f_out, a_f, -1, -1, 0)
    let v_out = mir_new_vreg(mut m, MT_V256)
    let _ = mir_emit(mut m, b_exit, MOP_VLOAD, MT_V256, VSUB_F64X4, v_out, a_vec, -1, -1, 0)
    let v_red = mir_new_vreg(mut m, MT_F64)
    let _ = mir_emit(mut m, b_exit, MOP_VREDUCE, MT_F64, VSUB_F64X4, v_red, v_out, -1, -1, 0)
    let u_out = mir_new_vreg(mut m, MT_F64)
    let _ = mir_emit(mut m, b_exit, MOP_LOAD, MT_F64, MW_F64, u_out, a_uninit, -1, -1, 0)
    let s1 = mir_new_vreg(mut m, MT_F64)
    let _ = mir_emit(mut m, b_exit, MOP_FADD, MT_F64, 0, s1, f_out, v_red, -1, 0)
    let s2 = mir_new_vreg(mut m, MT_F64)
    let _ = mir_emit(mut m, b_exit, MOP_FADD, MT_F64, 0, s2, s1, u_out, -1, 0)
    let _ = mir_emit(mut m, b_exit, MOP_RET, MT_VOID, 0, -1, s2, -1, -1, 0)

    assert str.eq(mir_verify(m), "")

    let promoted = mir_mem2reg(mut m, fid)
    assert promoted == 5
    assert str.eq(mir_verify(m), "")
    assert count_op_in_fn(m, fid, MOP_ALLOCA) == 0
    assert count_op_in_fn(m, fid, MOP_LOAD) == 0
    assert count_op_in_fn(m, fid, MOP_STORE) == 0
    assert count_op_in_fn(m, fid, MOP_VLOAD) == 0
    assert count_op_in_fn(m, fid, MOP_VSTORE) == 0

    // Pruned SSA: ONLY `a_f` and `a_vec` need PHIs at `b_hdr` (a_local, a_dead, a_uninit need 0!)
    assert count_op_in_fn(m, fid, MOP_PHI) == 2
}

test "mir_verify catches structural and SSA invariant violations" {
    // 1. Missing terminator (empty block)
    var m1 = mir_new()
    let f1 = mir_add_fn(mut m1, "no_term", 0, MT_VOID, 0)
    let _ = mir_add_bb(mut m1, f1)
    assert str.contains(mir_verify(m1), "empty")

    // 2. Instruction after terminator
    var m2 = mir_new()
    let f2 = mir_add_fn(mut m2, "after_term", 0, MT_VOID, 0)
    let b2 = mir_add_bb(mut m2, f2)
    let _ = mir_emit(mut m2, b2, MOP_RET, MT_VOID, 0, -1, -1, -1, -1, 0)
    let _ = mir_emit(mut m2, b2, MOP_NOP, MT_VOID, 0, -1, -1, -1, -1, 0)
    assert str.contains(mir_verify(m2), "after block terminator")

    // 3. PHI placed after non-PHI instruction
    var m3 = mir_new()
    let f3 = mir_add_fn(mut m3, "bad_phi_pos", 0, MT_I64, 0)
    let b3a = mir_add_bb(mut m3, f3)
    let b3b = mir_add_bb(mut m3, f3)
    let c3 = mir_new_vreg(mut m3, MT_I64)
    let _ = mir_emit(mut m3, b3a, MOP_CONST_I64, MT_I64, 0, c3, -1, -1, -1, 1)
    let _ = mir_emit(mut m3, b3a, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, b3b)
    let _ = mir_emit(mut m3, b3b, MOP_NOP, MT_VOID, 0, -1, -1, -1, -1, 0)
    let pv = mir_new_vreg(mut m3, MT_I64)
    let _ = mir_emit(mut m3, b3b, MOP_PHI, MT_I64, 0, pv, -1, -1, -1, 0)
    let _ = mir_emit(mut m3, b3b, MOP_RET, MT_VOID, 0, -1, c3, -1, -1, 0)
    assert str.contains(mir_verify(m3), "phi instruction not at start")

    // 4. Use of vreg not dominated by its definition
    var m4 = mir_new()
    let f4 = mir_add_fn(mut m4, "bad_dom", 1, MT_I64, 0)
    let b4_0 = mir_add_bb(mut m4, f4)
    let b4_1 = mir_add_bb(mut m4, f4)
    let b4_2 = mir_add_bb(mut m4, f4)
    let b4_3 = mir_add_bb(mut m4, f4)
    let c4 = mir_new_vreg(mut m4, MT_BOOL)
    let _ = mir_emit(mut m4, b4_0, MOP_ARG, MT_BOOL, 0, c4, -1, -1, -1, 0)
    let _ = mir_emit(mut m4, b4_0, MOP_BR, MT_VOID, 0, -1, c4, b4_1, b4_2, 0)
    let v_only_b1 = mir_new_vreg(mut m4, MT_I64)
    let _ = mir_emit(mut m4, b4_1, MOP_CONST_I64, MT_I64, 0, v_only_b1, -1, -1, -1, 5)
    let _ = mir_emit(mut m4, b4_1, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, b4_3)
    let _ = mir_emit(mut m4, b4_2, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, b4_3)
    let _ = mir_emit(mut m4, b4_3, MOP_RET, MT_VOID, 0, -1, v_only_b1, -1, -1, 0)
    assert str.contains(mir_verify(m4), "does not dominate")

    // 5. Use before definition in same block
    var m5 = mir_new()
    let f5 = mir_add_fn(mut m5, "use_before_def", 0, MT_I64, 0)
    let b5 = mir_add_bb(mut m5, f5)
    let v_late = mir_new_vreg(mut m5, MT_I64)
    let v_early = mir_new_vreg(mut m5, MT_I64)
    let _ = mir_emit(mut m5, b5, MOP_NEG, MT_I64, 0, v_early, v_late, -1, -1, 0)
    let _ = mir_emit(mut m5, b5, MOP_CONST_I64, MT_I64, 0, v_late, -1, -1, -1, 42)
    let _ = mir_emit(mut m5, b5, MOP_RET, MT_VOID, 0, -1, v_early, -1, -1, 0)
    assert str.contains(mir_verify(m5), "before definition")

    // 6. PHI missing incoming edge
    var m6 = mir_new()
    let f6 = mir_add_fn(mut m6, "missing_phi_edge", 1, MT_I64, 0)
    let b6_0 = mir_add_bb(mut m6, f6)
    let b6_1 = mir_add_bb(mut m6, f6)
    let b6_2 = mir_add_bb(mut m6, f6)
    let b6_3 = mir_add_bb(mut m6, f6)
    let c6 = mir_new_vreg(mut m6, MT_BOOL)
    let _ = mir_emit(mut m6, b6_0, MOP_ARG, MT_BOOL, 0, c6, -1, -1, -1, 0)
    let k6 = mir_new_vreg(mut m6, MT_I64)
    let _ = mir_emit(mut m6, b6_0, MOP_CONST_I64, MT_I64, 0, k6, -1, -1, -1, 1)
    let _ = mir_emit(mut m6, b6_0, MOP_BR, MT_VOID, 0, -1, c6, b6_1, b6_2, 0)
    let _ = mir_emit(mut m6, b6_1, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, b6_3)
    let _ = mir_emit(mut m6, b6_2, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, b6_3)
    var p6b = Vec[i64].with_capacity(1)
    p6b.push(b6_1)
    var p6v = Vec[i64].with_capacity(1)
    p6v.push(k6)
    let phi6 = mir_new_vreg(mut m6, MT_I64)
    let _ = mir_emit_phi(mut m6, b6_3, MT_I64, phi6, p6b, p6v)
    let _ = mir_emit(mut m6, b6_3, MOP_RET, MT_VOID, 0, -1, phi6, -1, -1, 0)
    assert str.contains(mir_verify(m6), "phi missing incoming edge")

    // 7. Cycle in instruction linked list detected without hanging
    var m7 = mir_new()
    let f7 = mir_add_fn(mut m7, "inst_cycle", 0, MT_VOID, 0)
    let b7 = mir_add_bb(mut m7, f7)
    let i7a = mir_emit(mut m7, b7, MOP_NOP, MT_VOID, 0, -1, -1, -1, -1, 0)
    let i7b = mir_emit(mut m7, b7, MOP_RET, MT_VOID, 0, -1, -1, -1, -1, 0)
    m7.in_next[i7b] = i7a
    assert str.contains(mir_verify(m7), "cycle")

    // 8. Duplicate incoming predecessor in PHI rejected
    var m8 = mir_new()
    let f8 = mir_add_fn(mut m8, "dup_phi", 1, MT_I64, 0)
    let b8_0 = mir_add_bb(mut m8, f8)
    let b8_1 = mir_add_bb(mut m8, f8)
    let k8 = mir_new_vreg(mut m8, MT_I64)
    let _ = mir_emit(mut m8, b8_0, MOP_CONST_I64, MT_I64, 0, k8, -1, -1, -1, 1)
    let _ = mir_emit(mut m8, b8_0, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, b8_1)
    var p8b = Vec[i64].with_capacity(2)
    p8b.push(b8_0); p8b.push(b8_0)
    var p8v = Vec[i64].with_capacity(2)
    p8v.push(k8); p8v.push(k8)
    let phi8 = mir_new_vreg(mut m8, MT_I64)
    let _ = mir_emit_phi(mut m8, b8_1, MT_I64, phi8, p8b, p8v)
    let _ = mir_emit(mut m8, b8_1, MOP_RET, MT_VOID, 0, -1, phi8, -1, -1, 0)
    assert str.contains(mir_verify(m8), "duplicate incoming")
}

test "mir_mem2reg diamond partial update, cross-slot copy, self-loop, indexed mem, and syscall" {
    var m = mir_new()
    let fid = mir_add_fn(mut m, "diamond_copy", 2, MT_I64, 0)
    let b0 = mir_add_bb(mut m, fid)
    let b1 = mir_add_bb(mut m, fid)
    let b2 = mir_add_bb(mut m, fid)
    let b3 = mir_add_bb(mut m, fid)
    let b_dead = mir_add_bb(mut m, fid)

    // Mark unused block dead cleanly
    let _ = mir_emit(mut m, b_dead, MOP_UNREACHABLE, MT_VOID, 0, -1, -1, -1, -1, 0)
    mir_mark_bb_dead(mut m, b_dead)

    let p_cond = mir_new_vreg(mut m, MT_BOOL)
    let p_buf = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, b0, MOP_ARG, MT_BOOL, 0, p_cond, -1, -1, -1, 0)
    let _ = mir_emit(mut m, b0, MOP_ARG, MT_PTR, 0, p_buf, -1, -1, -1, 1)

    let a_x = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, b0, MOP_ALLOCA, MT_PTR, 8, a_x, -1, -1, -1, 8)
    let a_y = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, b0, MOP_ALLOCA, MT_PTR, 8, a_y, -1, -1, -1, 8)

    let c10 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b0, MOP_CONST_I64, MT_I64, 0, c10, -1, -1, -1, 10)
    let _ = mir_emit(mut m, b0, MOP_STORE, MT_VOID, MW_I64, -1, a_x, c10, -1, 0)
    let lx0 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b0, MOP_LOAD, MT_I64, MW_I64, lx0, a_x, -1, -1, 0)
    let _ = mir_emit(mut m, b0, MOP_STORE, MT_VOID, MW_I64, -1, a_y, lx0, -1, 0)
    let _ = mir_emit(mut m, b0, MOP_BR, MT_VOID, 0, -1, p_cond, b1, b2, 0)

    // b1: updates only a_x; exercises indexed store/load + syscall
    let c20 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b1, MOP_CONST_I64, MT_I64, 0, c20, -1, -1, -1, 20)
    let _ = mir_emit(mut m, b1, MOP_STORE, MT_VOID, MW_I64, -1, a_x, c20, -1, 0)
    let idx = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b1, MOP_CONST_I64, MT_I64, 0, idx, -1, -1, -1, 2)
    let _ = mir_emit(mut m, b1, MOP_STORE_IDX, MT_VOID, mir_pack_store_idx_sub(MW_I64, 8), -1, p_buf, idx, c20, 16)
    let ld_idx = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b1, MOP_LOAD_IDX, MT_I64, MW_I64, ld_idx, p_buf, idx, 8, 16)
    let sys_nr = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b1, MOP_CONST_I64, MT_I64, 0, sys_nr, -1, -1, -1, 39) // getpid
    var sargs = Vec[i64].new()
    let sys_r = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit_call(mut m, b1, MOP_SYSCALL, MT_I64, sys_r, sys_nr, 0, sargs)
    let _ = mir_emit(mut m, b1, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, b3)

    // b2: self-loop modifying a_y
    let ly = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b2, MOP_LOAD, MT_I64, MW_I64, ly, a_y, -1, -1, 0)
    let ly2 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b2, MOP_ADD, MT_I64, 0, ly2, ly, c10, -1, 0)
    let _ = mir_emit(mut m, b2, MOP_STORE, MT_VOID, MW_I64, -1, a_y, ly2, -1, 0)
    let _ = mir_emit(mut m, b2, MOP_BR, MT_VOID, 0, -1, p_cond, b2, b3, 0)

    // b3: reads both a_x and a_y
    let fx = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b3, MOP_LOAD, MT_I64, MW_I64, fx, a_x, -1, -1, 0)
    let fy = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b3, MOP_LOAD, MT_I64, MW_I64, fy, a_y, -1, -1, 0)
    let fsum = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, b3, MOP_ADD, MT_I64, 0, fsum, fx, fy, -1, 0)
    let _ = mir_emit(mut m, b3, MOP_RET, MT_VOID, 0, -1, fsum, -1, -1, 0)

    assert str.eq(mir_verify(m), "")
    let promoted = mir_mem2reg(mut m, fid)
    assert promoted == 2
    assert str.eq(mir_verify(m), "")
    // b2 self-loop gets 1 PHI (a_y); b3 merge gets 2 PHIs (a_x and a_y) -> total 3 PHIs!
    assert count_op_in_fn(m, fid, MOP_PHI) == 3
    assert m.bb_loop_depth[b2] == 1
    assert m.bb_loop_depth[b3] == 0

    let dump = mir_dump(m)
    assert str.contains(dump, "store_idx.i64")
    assert str.contains(dump, "load_idx.i64")
    assert str.contains(dump, "syscall")

    // Test mir_replace_all_uses
    let c99 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit_before(mut m, m.bb_last[b3], MOP_CONST_I64, MT_I64, 0, c99, -1, -1, -1, 99)
    mir_replace_all_uses(mut m, fid, fsum, c99)
    assert m.in_a[m.bb_last[b3]] == c99
    assert str.eq(mir_verify(m), "")
}

test "deep 256-block CFG chain stresses iterative RPO, CHK dominators, and iterative mem2reg" {
    var m = mir_new()
    let fid = mir_add_fn(mut m, "deep_chain", 0, MT_I64, 0)
    let n_blocks: i64 = 256
    var bbs = Vec[i64].with_capacity(n_blocks)
    var i: i64 = 0
    while i < n_blocks {
        bbs.push(mir_add_bb(mut m, fid))
        i += 1
    }

    let slot = mir_new_vreg(mut m, MT_PTR)
    let _ = mir_emit(mut m, bbs[0], MOP_ALLOCA, MT_PTR, 8, slot, -1, -1, -1, 8)
    let c0 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, bbs[0], MOP_CONST_I64, MT_I64, 0, c0, -1, -1, -1, 0)
    let c1 = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, bbs[0], MOP_CONST_I64, MT_I64, 0, c1, -1, -1, -1, 1)
    let _ = mir_emit(mut m, bbs[0], MOP_STORE, MT_VOID, MW_I64, -1, slot, c0, -1, 0)
    let _ = mir_emit(mut m, bbs[0], MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, bbs[1])

    i = 1
    while i < n_blocks - 1 {
        let cur = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, bbs[i], MOP_LOAD, MT_I64, MW_I64, cur, slot, -1, -1, 0)
        let nxt = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, bbs[i], MOP_ADD, MT_I64, 0, nxt, cur, c1, -1, 0)
        let _ = mir_emit(mut m, bbs[i], MOP_STORE, MT_VOID, MW_I64, -1, slot, nxt, -1, 0)
        let _ = mir_emit(mut m, bbs[i], MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, bbs[i + 1])
        i += 1
    }

    let fin = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, bbs[n_blocks - 1], MOP_LOAD, MT_I64, MW_I64, fin, slot, -1, -1, 0)
    let _ = mir_emit(mut m, bbs[n_blocks - 1], MOP_RET, MT_VOID, 0, -1, fin, -1, -1, 0)

    assert str.eq(mir_verify(m), "")
    let cfg = mir_build_cfg(m, fid)
    assert cfg.n_rpo == n_blocks
    assert mir_dominates(cfg, 0, n_blocks - 1)
    assert cfg.idom[n_blocks - 1] == n_blocks - 2

    let promoted = mir_mem2reg(mut m, fid)
    assert promoted == 1
    assert count_op_in_fn(m, fid, MOP_ALLOCA) == 0
    assert count_op_in_fn(m, fid, MOP_LOAD) == 0
    assert count_op_in_fn(m, fid, MOP_STORE) == 0
    assert count_op_in_fn(m, fid, MOP_PHI) == 0
    assert str.eq(mir_verify(m), "")
}


test "compact CFG indexes only reachable blocks even with interleaved function IDs" {
    var m = mir_new()
    let fid = mir_add_fn(mut m, "sparse", 0, MT_VOID, 0)
    let start = mir_add_bb(mut m, fid)
    var i: i64 = 0
    while i < 512 {
        let other = mir_add_fn(mut m, str.from_i64(i), 0, MT_VOID, 0)
        let bb = mir_add_bb(mut m, other)
        let _ = mir_emit(mut m, bb, MOP_RET, MT_VOID, 0, -1, -1, -1, -1, 0)
        i += 1
    }
    let end = mir_add_bb(mut m, fid)
    let orphan = mir_add_bb(mut m, fid)
    let _ = mir_emit(mut m, start, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, end)
    let _ = mir_emit(mut m, end, MOP_RET, MT_VOID, 0, -1, -1, -1, -1, 0)
    let _ = mir_emit(mut m, orphan, MOP_RET, MT_VOID, 0, -1, -1, -1, -1, 0)

    let cfg = mir_build_local_cfg(m, fid)
    assert cfg.n_rpo == 2 && cfg.bb_to_rpo.len() == 2 && cfg.rpo_idx.len() == 0
    assert cfg.bb_to_rpo.get_or(end, -1) == 1
    assert mir_dominates_bb(cfg, start, end)
    assert !mir_dominates_bb(cfg, start, orphan)
    assert !mir_dominates_bb(cfg, start, start + 1)
    let dense = mir_build_cfg(m, fid)
    assert dense.rpo_idx[end] == 1 && dense.rpo_idx[orphan] == -1 && dense.rpo_idx[start + 1] == -1
    assert str.eq(mir_verify(m), "")
}

test "mem2reg retains the truncation and sign extension of narrow memory operations" {
    var m = mir_new()
    let fid = mir_add_fn(mut m, "narrow", 0, MT_I64, 0)
    let bb = mir_add_bb(mut m, fid)
    let src = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, bb, MOP_CONST_I64, MT_I64, 0, src, -1, -1, -1, 511)
    var mw = MW_U8
    var last = src
    while mw <= MW_I32 {
        let addr = mir_new_vreg(mut m, MT_PTR)
        let _ = mir_emit(mut m, bb, MOP_ALLOCA, MT_PTR, 8, addr, -1, -1, -1, 8)
        let _ = mir_emit(mut m, bb, MOP_STORE, MT_VOID, mw, -1, addr, last, -1, 0)
        last = mir_new_vreg(mut m, MT_I64)
        let _ = mir_emit(mut m, bb, MOP_LOAD, MT_I64, mw, last, addr, -1, -1, 0)
        mw += 1
    }
    let _ = mir_emit(mut m, bb, MOP_RET, MT_VOID, 0, -1, last, -1, -1, 0)
    assert mir_mem2reg(mut m, fid) == 0
    assert count_op_in_fn(m, fid, MOP_LOAD) == 6
    assert str.eq(mir_verify(m), "")
}

test "verifier reports malformed auxiliary ranges and unsafe syscall or trap metadata" {
    var m = mir_new()
    let fid = mir_add_fn(mut m, "bad_metadata", 0, MT_VOID, 0)
    let bb = mir_add_bb(mut m, fid)
    let next = mir_add_bb(mut m, fid)
    let v = mir_new_vreg(mut m, MT_I64)
    let _ = mir_emit(mut m, bb, MOP_CONST_I64, MT_I64, 0, v, -1, -1, -1, 1)
    var vals = Vec[i64].new()
    vals.push(v)
    let call = mir_emit_call(mut m, bb, MOP_SYSCALL, MT_I64, -1, v, 0, vals)
    let _ = mir_emit(mut m, bb, MOP_JMP, MT_VOID, 0, -1, -1, -1, -1, next)
    var preds = Vec[i64].new()
    preds.push(bb)
    let pv = mir_new_vreg(mut m, MT_I64)
    let phi = mir_emit_phi(mut m, next, MT_I64, pv, preds, vals)
    let trap = mir_emit(mut m, next, MOP_TRAP, MT_VOID, 0, -1, -1, -1, -1, -1)
    assert str.eq(mir_verify(m), "")
    m.in_aux_len[call] = -1
    assert str.contains(mir_verify(m), "auxiliary operand range")
    m.in_aux_len[call] = 1
    m.in_sub[call] = 1
    assert str.contains(mir_verify(m), "syscall argument count")
    m.in_sub[call] = 0
    m.in_aux_start[phi] = 9223372036854775807
    assert str.contains(mir_verify(m), "auxiliary operand range")
    m.in_aux_start[phi] = 1
    m.in_imm[trap] = 0
    assert str.contains(mir_verify(m), "trap ro_id")
    m.in_imm[trap] = -1
    let _ = m.aux_b.pop()
    assert str.contains(mir_verify(m), "auxiliary operand range")
}
