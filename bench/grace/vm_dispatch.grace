// bench/grace/vm_dispatch.grace — 14-Opcode Register Bytecode VM (~50M instructions)
// Tests switch/match dispatch throughput, register file indexing, and branchy VM loops.

fn enc_r(op: i64, a: i64, b: i64, c: i64) -> i64 {
    op | (a << 8) | (b << 16) | (c << 24)
}

fn enc_i(op: i64, a: i64, imm: i64) -> i64 {
    op | (a << 8) | (imm << 16)
}

pub fn main() -> i64 {
    let op_halt: i64 = 0
    let op_load_const: i64 = 1
    let op_add: i64 = 2
    let op_sub: i64 = 3
    let op_mul: i64 = 4
    let op_xor: i64 = 5
    let op_shr: i64 = 6
    let op_cmp_lt: i64 = 7
    let op_jz: i64 = 8
    let op_jnz: i64 = 9
    let op_jmp: i64 = 10
    let op_load_reg: i64 = 11
    let op_store_reg: i64 = 12
    let op_mov: i64 = 13

    var code = Vec[i64].with_capacity(64)
    // 0..10: constants
    code.push(enc_i(op_load_const, 0, 0))
    code.push(enc_i(op_load_const, 1, 256))
    code.push(enc_i(op_load_const, 2, 1))
    code.push(enc_i(op_load_const, 3, 1103515245))
    code.push(enc_i(op_load_const, 4, 12345))
    code.push(enc_i(op_load_const, 5, 42))
    code.push(enc_i(op_load_const, 6, 0))
    code.push(enc_i(op_load_const, 7, 3))
    code.push(enc_i(op_load_const, 8, 500000000))
    code.push(enc_i(op_load_const, 9, 31))
    code.push(enc_i(op_load_const, 10, 7))
    // 11..16: mem init loop (256 slots)
    code.push(enc_r(op_mul, 5, 5, 3))
    code.push(enc_r(op_add, 5, 5, 4))
    code.push(enc_r(op_store_reg, 5, 0, 0))
    code.push(enc_r(op_add, 0, 0, 2))
    code.push(enc_r(op_cmp_lt, 14, 0, 1))
    code.push(enc_i(op_jnz, 14, 11))
    // 17..18: main loop bounds (2,500,000 iters * 20 insts = 50M insts)
    code.push(enc_i(op_load_const, 0, 0))
    code.push(enc_i(op_load_const, 1, 2500000))
    // 19..27: body preamble (9 insts)
    code.push(enc_r(op_mul, 5, 5, 3))
    code.push(enc_r(op_add, 5, 5, 4))
    code.push(enc_r(op_shr, 11, 5, 7))
    code.push(enc_r(op_load_reg, 12, 11, 0))
    code.push(enc_r(op_xor, 12, 12, 5))
    code.push(enc_r(op_add, 13, 11, 2))
    code.push(enc_r(op_store_reg, 12, 13, 0))
    code.push(enc_r(op_cmp_lt, 14, 5, 8))
    code.push(enc_i(op_jz, 14, 32))
    // 28..31: then branch (4 insts)
    code.push(enc_r(op_add, 6, 6, 12))
    code.push(enc_r(op_mul, 6, 6, 9))
    code.push(enc_r(op_xor, 6, 6, 11))
    code.push(enc_i(op_jmp, 0, 36))
    // 32..35: else branch (4 insts)
    code.push(enc_r(op_sub, 6, 6, 12))
    code.push(enc_r(op_xor, 6, 6, 11))
    code.push(enc_r(op_sub, 6, 6, 10))
    code.push(enc_r(op_add, 6, 6, 5))
    // 36..42: merge & loop control (7 insts)
    code.push(enc_r(op_mov, 15, 6, 0))
    code.push(enc_r(op_add, 15, 15, 5))
    code.push(enc_i(op_load_const, 14, 17))
    code.push(enc_r(op_xor, 6, 6, 14))
    code.push(enc_r(op_add, 0, 0, 2))
    code.push(enc_r(op_cmp_lt, 14, 0, 1))
    code.push(enc_i(op_jnz, 14, 19))
    // 43: halt
    code.push(enc_r(op_halt, 0, 0, 0))

    var regs = Vec[i64].zeroed(16)
    var mem = Vec[i64].zeroed(256)
    let mask: i64 = 2147483647
    var pc: i64 = 0

    while true {
        let inst = code[pc]
        pc += 1
        let op = inst & 255
        let a = (inst >> 8) & 15
        match op {
            0 => { break }
            1 => { regs[a] = inst >> 16 }
            2 => {
                let b = (inst >> 16) & 15
                let c = (inst >> 24) & 15
                regs[a] = (regs[b] + regs[c]) & mask
            }
            3 => {
                let b = (inst >> 16) & 15
                let c = (inst >> 24) & 15
                regs[a] = (regs[b] - regs[c]) & mask
            }
            4 => {
                let b = (inst >> 16) & 15
                let c = (inst >> 24) & 15
                regs[a] = (regs[b] * regs[c]) & mask
            }
            5 => {
                let b = (inst >> 16) & 15
                let c = (inst >> 24) & 15
                regs[a] = regs[b] ^ regs[c]
            }
            6 => {
                let b = (inst >> 16) & 15
                let c = (inst >> 24) & 15
                regs[a] = regs[b] >> (regs[c] & 31)
            }
            7 => {
                let b = (inst >> 16) & 15
                let c = (inst >> 24) & 15
                regs[a] = if regs[b] < regs[c] { 1 } else { 0 }
            }
            8 => {
                if regs[a] == 0 {
                    pc = inst >> 16
                }
            }
            9 => {
                if regs[a] != 0 {
                    pc = inst >> 16
                }
            }
            10 => { pc = inst >> 16 }
            11 => {
                let b = (inst >> 16) & 15
                regs[a] = mem[regs[b] & 255]
            }
            12 => {
                let b = (inst >> 16) & 15
                mem[regs[b] & 255] = regs[a]
            }
            13 => {
                let b = (inst >> 16) & 15
                regs[a] = regs[b]
            }
            _ => { break }
        }
    }

    var chk: i64 = 0
    for i in 0..16 {
        chk = (chk * 31 + regs[i]) & mask
    }
    for i in 0..256 {
        chk = (chk * 31 + mem[i]) & mask
    }
    println(chk)
    0
}
