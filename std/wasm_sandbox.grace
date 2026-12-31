//! Pure-Grace In-Process Wasm32 SFI Sandbox Runtime (`std.wasm_sandbox`).
//!
//! Executes untrusted Wasm32 modules (such as `extern (sandbox: wasm)` foreign
//! libraries or compiled `--target wasm32` plugins) inside an isolated, strictly
//! bounds-checked linear memory sandbox. Out-of-bounds memory accesses, division
//! by zero, and `unreachable` instructions trap cleanly inside the sandbox and
//! can never read or corrupt the host Grace process's heap.

use std.str
use std.collections.{StrMap}

const WASM_PAGE_SIZE: i64 = 65536
const WASM_MAX_PAGES: i64 = 256
const WASM_MAX_STEPS: i64 = 20000000

struct WasmReader {
    buf: Bytes,
    pos: i64,
    end: i64,
}

fn wr_u8(mut r: WasmReader) -> i64 {
    if r.pos >= r.end { return 0 }
    let b = r.buf[r.pos]
    r.pos += 1
    b
}

fn wr_leb_u32(mut r: WasmReader) -> i64 {
    var res: i64 = 0
    var sh: i64 = 0
    while r.pos < r.end && sh < 35 {
        let b = r.buf[r.pos]
        r.pos += 1
        res = res | ((b & 0x7F) << sh)
        if (b & 0x80) == 0 { break }
        sh += 7
    }
    res
}

fn wr_leb_i64(mut r: WasmReader) -> i64 {
    var res: i64 = 0
    var sh: i64 = 0
    var b: i64 = 0
    while r.pos < r.end && sh < 70 {
        b = r.buf[r.pos]
        r.pos += 1
        res = res | ((b & 0x7F) << sh)
        sh += 7
        if (b & 0x80) == 0 { break }
    }
    if sh < 64 && (b & 0x40) != 0 {
        res = res | (-1 << sh)
    }
    res
}

fn wr_str(mut r: WasmReader) -> str {
    let n = wr_leb_u32(mut r)
    if n <= 0 || r.pos + n > r.end {
        r.pos = r.end
        return ""
    }
    var sb = StringBuilder.with_capacity(n)
    var i: i64 = 0
    while i < n {
        sb.push_byte(r.buf[r.pos + i])
        i += 1
    }
    r.pos += n
    sb.finish()
}

fn i32_trunc(v: i64) -> i64 {
    let u = v & 0xFFFFFFFF
    if (u & 0x80000000) != 0 { u - 4294967296 } else { u }
}

fn u32_trunc(v: i64) -> i64 {
    v & 0xFFFFFFFF
}

/// Isolated in-process Wasm32 SFI sandbox instance.
pub struct WasmSandbox {
    wasm: Bytes,
    // Parsed sections
    type_nparams: Vec[i64],
    type_nres: Vec[i64],
    fn_type: Vec[i64],
    fn_code_st: Vec[i64],
    fn_code_en: Vec[i64],
    fn_nlocals: Vec[i64],
    exports_fn: StrMap,
    // Isolated linear memory & globals
    mem: Bytes,
    mem_pages: i64,
    mem_max_pages: i64,
    globals: Vec[i64],
    // Trap status (non-empty when sandbox trapped)
    trap_msg: str,
    step_limit: i64,
}

impl WasmSandbox {
    /// Decodes and instantiates a Wasm32 binary module in an isolated SFI sandbox.
    pub fn load(wasm_bytes: Bytes) -> WasmSandbox {
        let n = wasm_bytes.len()
        let owned_wasm = wasm_bytes.slice_copy(0, n)
        var sb = WasmSandbox {
            wasm: owned_wasm,
            type_nparams: Vec[i64].new(),
            type_nres: Vec[i64].new(),
            fn_type: Vec[i64].new(),
            fn_code_st: Vec[i64].new(),
            fn_code_en: Vec[i64].new(),
            fn_nlocals: Vec[i64].new(),
            exports_fn: StrMap.new(),
            mem: Bytes.new(),
            mem_pages: 0,
            mem_max_pages: WASM_MAX_PAGES,
            globals: Vec[i64].new(),
            trap_msg: "",
            step_limit: WASM_MAX_STEPS,
        }
        if n < 8 || owned_wasm[0] != 0 || owned_wasm[1] != 97 || owned_wasm[2] != 115 || owned_wasm[3] != 109 {
            sb.trap_msg = "wasm_load_error: invalid wasm magic header"
            return sb
        }
        var r = WasmReader { buf: owned_wasm, pos: 8, end: n }
        while r.pos < r.end {
            let sec_id = wr_u8(mut r)
            let sec_len = wr_leb_u32(mut r)
            let sec_end = r.pos + sec_len
            if sec_end > r.end {
                sb.trap_msg = "wasm_load_error: truncated section"
                return sb
            }
            if sec_id == 1 {
                // Type section
                let cnt = wr_leb_u32(mut r)
                var i: i64 = 0
                while i < cnt {
                    let _form = wr_u8(mut r)
                    let np = wr_leb_u32(mut r)
                    r.pos += np
                    let nr = wr_leb_u32(mut r)
                    r.pos += nr
                    sb.type_nparams.push(np)
                    sb.type_nres.push(nr)
                    i += 1
                }
            } else if sec_id == 3 {
                // Function section
                let cnt = wr_leb_u32(mut r)
                var i: i64 = 0
                while i < cnt {
                    sb.fn_type.push(wr_leb_u32(mut r))
                    i += 1
                }
            } else if sec_id == 5 {
                // Memory section
                let cnt = wr_leb_u32(mut r)
                if cnt >= 1 {
                    let flags = wr_u8(mut r)
                    let init_p = wr_leb_u32(mut r)
                    var max_p = WASM_MAX_PAGES
                    if (flags & 1) != 0 {
                        max_p = wr_leb_u32(mut r)
                        if max_p > WASM_MAX_PAGES { max_p = WASM_MAX_PAGES }
                    }
                    let alloc_p = if init_p > WASM_MAX_PAGES { WASM_MAX_PAGES } else { init_p }
                    sb.mem_pages = alloc_p
                    sb.mem_max_pages = max_p
                    sb.mem = Bytes.zeroed(alloc_p * WASM_PAGE_SIZE)
                }
            } else if sec_id == 6 {
                // Global section
                let cnt = wr_leb_u32(mut r)
                var i: i64 = 0
                while i < cnt {
                    let _vt = wr_u8(mut r)
                    let _mut = wr_u8(mut r)
                    var gval: i64 = 0
                    while r.pos < sec_end {
                        let op = wr_u8(mut r)
                        if op == 0x0B { break }
                        if op == 0x41 || op == 0x42 { gval = wr_leb_i64(mut r) }
                    }
                    sb.globals.push(gval)
                    i += 1
                }
            } else if sec_id == 7 {
                // Export section
                let cnt = wr_leb_u32(mut r)
                var i: i64 = 0
                while i < cnt {
                    let ename = wr_str(mut r)
                    let ekind = wr_u8(mut r)
                    let eidx = wr_leb_u32(mut r)
                    if ekind == 0 {
                        sb.exports_fn.insert(ename, eidx)
                    }
                    i += 1
                }
            } else if sec_id == 10 {
                // Code section
                let cnt = wr_leb_u32(mut r)
                var i: i64 = 0
                while i < cnt {
                    let body_sz = wr_leb_u32(mut r)
                    let body_end = r.pos + body_sz
                    let ldecl_cnt = wr_leb_u32(mut r)
                    var extra_locs: i64 = 0
                    var li: i64 = 0
                    while li < ldecl_cnt {
                        let lnum = wr_leb_u32(mut r)
                        let _lty = wr_u8(mut r)
                        extra_locs += lnum
                        li += 1
                    }
                    sb.fn_code_st.push(r.pos)
                    sb.fn_code_en.push(body_end)
                    sb.fn_nlocals.push(extra_locs)
                    r.pos = body_end
                    i += 1
                }
            } else if sec_id == 11 {
                // Data section
                let cnt = wr_leb_u32(mut r)
                var i: i64 = 0
                while i < cnt {
                    let flags = wr_leb_u32(mut r)
                    var off: i64 = 0
                    if flags == 0 {
                        while r.pos < sec_end {
                            let op = wr_u8(mut r)
                            if op == 0x0B { break }
                            if op == 0x41 || op == 0x42 { off = wr_leb_i64(mut r) }
                        }
                    }
                    let dlen = wr_leb_u32(mut r)
                    if off >= 0 && off + dlen <= sb.mem.len() && r.pos + dlen <= sec_end {
                        var di: i64 = 0
                        while di < dlen {
                            sb.mem[off + di] = wasm_bytes[r.pos + di]
                            di += 1
                        }
                    }
                    r.pos += dlen
                    i += 1
                }
            }
            r.pos = sec_end
        }
        sb
    }

    /// Returns `true` if the last load or invocation trapped.
    pub fn trapped(self) -> bool {
        str.len(self.trap_msg) > 0
    }

    /// Returns the trap message from the last trap (or `""` if none).
    pub fn last_trap(self) -> str {
        str.concat("", self.trap_msg)
    }

    /// Returns the current isolated linear memory size in bytes.
    pub fn mem_len(self) -> i64 {
        self.mem.len()
    }

    /// Copies bytes out of the sandbox's isolated linear memory (bounds-checked).
    pub fn read_mem(self, off: i64, len: i64) -> Bytes {
        if off < 0 || len <= 0 || off + len > self.mem.len() {
            return Bytes.new()
        }
        self.mem.slice_copy(off, len)
    }

    /// Writes bytes into the sandbox's isolated linear memory (returns false if OOB).
    pub fn write_mem(mut self, off: i64, data: Bytes) -> bool {
        let n = data.len()
        if off < 0 || off + n > self.mem.len() { return false }
        var i: i64 = 0
        while i < n {
            self.mem[off + i] = data[i]
            i += 1
        }
        true
    }

    /// Invokes exported function `name` with `args` inside the SFI sandbox.
    /// Returns the `i64`/`i32` result (or `0` on trap — inspect `.trapped()` / `.last_trap()`).
    pub fn call(mut self, name: str, args: Vec[i64]) -> i64 {
        self.trap_msg = ""
        let fidx = self.exports_fn.get_or(name, -1)
        if fidx < 0 || fidx >= self.fn_code_st.len() {
            self.trap_msg = str.concat("wasm_trap: unknown export `", str.concat(name, "`"))
            return 0
        }
        var steps: i64 = 0
        self.exec_fn(fidx, args, 0, mut steps)
    }

    fn exec_fn(mut self, fidx: i64, args: Vec[i64], depth: i64, mut steps: i64) -> i64 {
        if depth > 128 {
            self.trap_msg = "wasm_trap: call_stack_exhausted"
            return 0
        }
        let tidx = if fidx < self.fn_type.len() { self.fn_type[fidx] } else { 0 }
        let nparams = if tidx < self.type_nparams.len() { self.type_nparams[tidx] } else { args.len() }
        let nres = if tidx < self.type_nres.len() { self.type_nres[tidx] } else { 0 }
        let nextra = self.fn_nlocals[fidx]
        var locs = Vec[i64].zeroed(nparams + nextra)
        var ai: i64 = 0
        while ai < nparams && ai < args.len() {
            locs[ai] = args[ai]
            ai += 1
        }

        let code_st = self.fn_code_st[fidx]
        let code_en = self.fn_code_en[fidx]
        var r = WasmReader { buf: self.wasm, pos: code_st, end: code_en }
        var stk = Vec[i64].with_capacity(64)
        // Control block stack: kind (0=block, 1=loop, 2=if), start_pos, end_pos, else_pos, stk_base
        var blk_kind = Vec[i64].with_capacity(16)
        var blk_st = Vec[i64].with_capacity(16)
        var blk_en = Vec[i64].with_capacity(16)
        var blk_base = Vec[i64].with_capacity(16)
        blk_kind.push(0)
        blk_st.push(code_st)
        blk_en.push(code_en - 1)
        blk_base.push(0)

        while r.pos < code_en {
            steps += 1
            if steps > self.step_limit {
                self.trap_msg = "wasm_trap: step_budget_exceeded"
                return 0
            }
            let op = wr_u8(mut r)
            if op == 0x00 { // unreachable
                self.trap_msg = "wasm_trap: unreachable"
                return 0
            } else if op == 0x01 { // nop
                continue
            } else if op == 0x02 || op == 0x03 || op == 0x04 {
                // block / loop / if
                let _bt = wr_u8(mut r)
                let bstart = r.pos
                // Find matching else/end
                var scan = WasmReader { buf: self.wasm, pos: bstart, end: code_en }
                var nesting: i64 = 1
                var else_p: i64 = -1
                var end_p: i64 = code_en - 1
                while scan.pos < code_en && nesting > 0 {
                    let sop = wr_u8(mut scan)
                    if sop == 0x02 || sop == 0x03 || sop == 0x04 { let _ = wr_u8(mut scan); nesting += 1 }
                    else if sop == 0x05 && nesting == 1 { else_p = scan.pos }
                    else if sop == 0x0B {
                        nesting -= 1
                        if nesting == 0 { end_p = scan.pos - 1 }
                    } else if sop == 0x0C || sop == 0x0D || sop == 0x10 || sop == 0x20 || sop == 0x21 || sop == 0x22 || sop == 0x23 || sop == 0x24 {
                        let _ = wr_leb_u32(mut scan)
                    } else if sop == 0x41 || sop == 0x42 {
                        let _ = wr_leb_i64(mut scan)
                    } else if sop >= 0x28 && sop <= 0x3E {
                        let _ = wr_leb_u32(mut scan)
                        let _ = wr_leb_u32(mut scan)
                    } else if sop == 0x3F || sop == 0x40 {
                        let _ = wr_u8(mut scan)
                    }
                }
                if op == 0x04 {
                    let cond = if stk.len() > 0 { stk.pop() } else { 0 }
                    if cond != 0 {
                        blk_kind.push(2); blk_st.push(bstart); blk_en.push(end_p); blk_base.push(stk.len())
                    } else if else_p >= 0 {
                        blk_kind.push(0); blk_st.push(else_p); blk_en.push(end_p); blk_base.push(stk.len())
                        r.pos = else_p
                    } else {
                        r.pos = end_p + 1
                    }
                } else {
                    blk_kind.push(if op == 0x03 { 1 } else { 0 })
                    blk_st.push(bstart)
                    blk_en.push(end_p)
                    blk_base.push(stk.len())
                }
            } else if op == 0x05 { // else reached from end of true-branch of `if`
                let top = blk_kind.len() - 1
                if top > 0 {
                    r.pos = blk_en[top] + 1
                    let _ = blk_kind.pop(); let _ = blk_st.pop(); let _ = blk_en.pop(); let _ = blk_base.pop()
                }
            } else if op == 0x0B { // end
                if blk_kind.len() <= 1 { break }
                let _ = blk_kind.pop(); let _ = blk_st.pop(); let _ = blk_en.pop(); let _ = blk_base.pop()
            } else if op == 0x0C || op == 0x0D { // br / br_if
                let lbl = wr_leb_u32(mut r)
                var take_br = true
                if op == 0x0D {
                    let cond = if stk.len() > 0 { stk.pop() } else { 0 }
                    take_br = cond != 0
                }
                if take_br {
                    let target_idx = blk_kind.len() - 1 - lbl
                    if target_idx <= 0 { break }
                    let tk = blk_kind[target_idx]
                    if tk == 1 { // loop: jump to start, keep block on stack
                        let keep = target_idx + 1
                        while blk_kind.len() > keep {
                            let _ = blk_kind.pop(); let _ = blk_st.pop(); let _ = blk_en.pop(); let _ = blk_base.pop()
                        }
                        r.pos = blk_st[target_idx]
                    } else { // block/if: jump past end
                        let ep = blk_en[target_idx]
                        while blk_kind.len() > target_idx {
                            let _ = blk_kind.pop(); let _ = blk_st.pop(); let _ = blk_en.pop(); let _ = blk_base.pop()
                        }
                        r.pos = ep + 1
                    }
                }
            } else if op == 0x0F { // return
                break
            } else if op == 0x10 { // call
                let cf = wr_leb_u32(mut r)
                if cf < 0 || cf >= self.fn_code_st.len() {
                    self.trap_msg = "wasm_trap: invalid_function_index"
                    return 0
                }
                let ct = self.fn_type[cf]
                let cnp = self.type_nparams[ct]
                let cnr = self.type_nres[ct]
                var cargs = Vec[i64].zeroed(cnp)
                var ci = cnp - 1
                while ci >= 0 {
                    cargs[ci] = if stk.len() > 0 { stk.pop() } else { 0 }
                    ci -= 1
                }
                let cres = self.exec_fn(cf, cargs, depth + 1, mut steps)
                if str.len(self.trap_msg) > 0 { return 0 }
                if cnr > 0 { stk.push(cres) }
            } else if op == 0x1A { // drop
                if stk.len() > 0 { let _ = stk.pop() }
            } else if op == 0x1B { // select
                let c = stk.pop()
                let v2 = stk.pop()
                let v1 = stk.pop()
                stk.push(if c != 0 { v1 } else { v2 })
            } else if op == 0x20 { // local.get
                let li = wr_leb_u32(mut r)
                stk.push(if li >= 0 && li < locs.len() { locs[li] } else { 0 })
            } else if op == 0x21 { // local.set
                let li = wr_leb_u32(mut r)
                let v = stk.pop()
                if li >= 0 && li < locs.len() { locs[li] = v }
            } else if op == 0x22 { // local.tee
                let li = wr_leb_u32(mut r)
                let v = stk[stk.len() - 1]
                if li >= 0 && li < locs.len() { locs[li] = v }
            } else if op == 0x23 { // global.get
                let gi = wr_leb_u32(mut r)
                stk.push(if gi >= 0 && gi < self.globals.len() { self.globals[gi] } else { 0 })
            } else if op == 0x24 { // global.set
                let gi = wr_leb_u32(mut r)
                let v = stk.pop()
                if gi >= 0 && gi < self.globals.len() { self.globals[gi] = v }
            } else if op == 0x28 || op == 0x29 || op == 0x2C || op == 0x2D {
                // Strictly SFI bounds-checked loads: i32.load, i64.load, i32.load8_s, i32.load8_u
                let _align = wr_leb_u32(mut r)
                let off = wr_leb_u32(mut r)
                let base = u32_trunc(stk.pop())
                let ea = base + off
                let sz = if op == 0x29 { 8 } else if op == 0x28 { 4 } else { 1 }
                if ea < 0 || ea + sz > self.mem.len() {
                    self.trap_msg = "wasm_trap: out_of_bounds_memory_access"
                    return 0
                }
                if op == 0x2C {
                    let b = self.mem[ea]
                    stk.push(if b >= 128 { b - 256 } else { b })
                } else if op == 0x2D {
                    stk.push(self.mem[ea])
                } else if op == 0x28 {
                    let v = self.mem[ea] | (self.mem[ea + 1] << 8) | (self.mem[ea + 2] << 16) | (self.mem[ea + 3] << 24)
                    stk.push(i32_trunc(v))
                } else {
                    let lo = self.mem[ea] | (self.mem[ea + 1] << 8) | (self.mem[ea + 2] << 16) | (self.mem[ea + 3] << 24)
                    let hi = self.mem[ea + 4] | (self.mem[ea + 5] << 8) | (self.mem[ea + 6] << 16) | (self.mem[ea + 7] << 24)
                    stk.push(lo | (hi << 32))
                }
            } else if op == 0x36 || op == 0x37 || op == 0x3A {
                // Strictly SFI bounds-checked stores: i32.store, i64.store, i32.store8
                let _align = wr_leb_u32(mut r)
                let off = wr_leb_u32(mut r)
                let val = stk.pop()
                let base = u32_trunc(stk.pop())
                let ea = base + off
                let sz = if op == 0x37 { 8 } else if op == 0x36 { 4 } else { 1 }
                if ea < 0 || ea + sz > self.mem.len() {
                    self.trap_msg = "wasm_trap: out_of_bounds_memory_access"
                    return 0
                }
                self.mem[ea] = val & 255
                if sz >= 4 {
                    self.mem[ea + 1] = (val >> 8) & 255
                    self.mem[ea + 2] = (val >> 16) & 255
                    self.mem[ea + 3] = (val >> 24) & 255
                }
                if sz == 8 {
                    self.mem[ea + 4] = (val >> 32) & 255
                    self.mem[ea + 5] = (val >> 40) & 255
                    self.mem[ea + 6] = (val >> 48) & 255
                    self.mem[ea + 7] = (val >> 56) & 255
                }
            } else if op == 0x3F { // memory.size
                let _ = wr_u8(mut r)
                stk.push(self.mem_pages)
            } else if op == 0x40 { // memory.grow
                let _ = wr_u8(mut r)
                let delta = u32_trunc(stk.pop())
                if self.mem_pages + delta > self.mem_max_pages {
                    stk.push(-1)
                } else {
                    let old_p = self.mem_pages
                    self.mem_pages += delta
                    let add_b = Bytes.zeroed(delta * WASM_PAGE_SIZE)
                    self.mem.push_bytes(add_b)
                    stk.push(old_p)
                }
            } else if op == 0x41 { // i32.const
                stk.push(i32_trunc(wr_leb_i64(mut r)))
            } else if op == 0x42 { // i64.const
                stk.push(wr_leb_i64(mut r))
            } else if op == 0x45 { // i32.eqz
                stk.push(if i32_trunc(stk.pop()) == 0 { 1 } else { 0 })
            } else if op >= 0x46 && op <= 0x4F { // i32 comparisons
                let b = stk.pop()
                let a = stk.pop()
                let as32 = i32_trunc(a); let bs32 = i32_trunc(b)
                let au32 = u32_trunc(a); let bu32 = u32_trunc(b)
                var res: i64 = 0
                if op == 0x46 { res = if as32 == bs32 { 1 } else { 0 } }
                else if op == 0x47 { res = if as32 != bs32 { 1 } else { 0 } }
                else if op == 0x48 { res = if as32 < bs32 { 1 } else { 0 } }
                else if op == 0x49 { res = if au32 < bu32 { 1 } else { 0 } }
                else if op == 0x4A { res = if as32 > bs32 { 1 } else { 0 } }
                else if op == 0x4B { res = if au32 > bu32 { 1 } else { 0 } }
                else if op == 0x4C { res = if as32 <= bs32 { 1 } else { 0 } }
                else if op == 0x4D { res = if au32 <= bu32 { 1 } else { 0 } }
                else if op == 0x4E { res = if as32 >= bs32 { 1 } else { 0 } }
                else if op == 0x4F { res = if au32 >= bu32 { 1 } else { 0 } }
                stk.push(res)
            } else if op == 0x50 { // i64.eqz
                stk.push(if stk.pop() == 0 { 1 } else { 0 })
            } else if op >= 0x51 && op <= 0x5A { // i64 comparisons
                let b = stk.pop()
                let a = stk.pop()
                var res: i64 = 0
                if op == 0x51 { res = if a == b { 1 } else { 0 } }
                else if op == 0x52 { res = if a != b { 1 } else { 0 } }
                else if op == 0x53 { res = if a < b { 1 } else { 0 } }
                else if op == 0x54 { res = if (a as u64) < (b as u64) { 1 } else { 0 } }
                else if op == 0x55 { res = if a > b { 1 } else { 0 } }
                else if op == 0x56 { res = if (a as u64) > (b as u64) { 1 } else { 0 } }
                else if op == 0x57 { res = if a <= b { 1 } else { 0 } }
                else if op == 0x58 { res = if (a as u64) <= (b as u64) { 1 } else { 0 } }
                else if op == 0x59 { res = if a >= b { 1 } else { 0 } }
                else if op == 0x5A { res = if (a as u64) >= (b as u64) { 1 } else { 0 } }
                stk.push(res)
            } else if op >= 0x6A && op <= 0x76 { // i32 arithmetic & bitwise
                let b = stk.pop()
                let a = stk.pop()
                let as32 = i32_trunc(a); let bs32 = i32_trunc(b)
                let au32 = u32_trunc(a); let bu32 = u32_trunc(b)
                if (op == 0x6D || op == 0x6E || op == 0x6F || op == 0x70) && bs32 == 0 {
                    self.trap_msg = "wasm_trap: integer_divide_by_zero"
                    return 0
                }
                var res: i64 = 0
                if op == 0x6A { res = i32_trunc(as32 + bs32) }
                else if op == 0x6B { res = i32_trunc(as32 - bs32) }
                else if op == 0x6C { res = i32_trunc(as32 * bs32) }
                else if op == 0x6D { res = i32_trunc(as32 / bs32) }
                else if op == 0x6E { res = i32_trunc(au32 / bu32) }
                else if op == 0x6F { res = i32_trunc(as32 % bs32) }
                else if op == 0x70 { res = i32_trunc(au32 % bu32) }
                else if op == 0x71 { res = i32_trunc(as32 & bs32) }
                else if op == 0x72 { res = i32_trunc(as32 | bs32) }
                else if op == 0x73 { res = i32_trunc(as32 ^ bs32) }
                else if op == 0x74 { res = i32_trunc(as32 << (bs32 & 31)) }
                else if op == 0x75 { res = i32_trunc(as32 >> (bs32 & 31)) }
                else if op == 0x76 { res = i32_trunc(au32 >> (bs32 & 31)) }
                stk.push(res)
            } else if op >= 0x7C && op <= 0x88 { // i64 arithmetic & bitwise
                let b = stk.pop()
                let a = stk.pop()
                if (op == 0x7F || op == 0x80 || op == 0x81 || op == 0x82) && b == 0 {
                    self.trap_msg = "wasm_trap: integer_divide_by_zero"
                    return 0
                }
                var res: i64 = 0
                if op == 0x7C { res = a.wrapping_add(b) }
                else if op == 0x7D { res = a.wrapping_sub(b) }
                else if op == 0x7E { res = a.wrapping_mul(b) }
                else if op == 0x7F { res = a / b }
                else if op == 0x80 { res = ((a as u64) / (b as u64)) as i64 }
                else if op == 0x81 { res = a % b }
                else if op == 0x82 { res = ((a as u64) % (b as u64)) as i64 }
                else if op == 0x83 { res = a & b }
                else if op == 0x84 { res = a | b }
                else if op == 0x85 { res = a ^ b }
                else if op == 0x86 { res = a << (b & 63) }
                else if op == 0x87 { res = a >> (b & 63) }
                else if op == 0x88 { res = ((a as u64) >> ((b & 63) as u64)) as i64 }
                stk.push(res)
            } else if op == 0xA7 { // i32.wrap_i64
                stk.push(i32_trunc(stk.pop()))
            } else if op == 0xAC { // i64.extend_i32_s
                stk.push(i32_trunc(stk.pop()))
            } else if op == 0xAD { // i64.extend_i32_u
                stk.push(u32_trunc(stk.pop()))
            } else {
                self.trap_msg = str.concat("wasm_trap: unsupported_opcode_", str.from_i64(op))
                return 0
            }
        }
        if nres > 0 && stk.len() > 0 { return stk[stk.len() - 1] }
        0
    }
}
