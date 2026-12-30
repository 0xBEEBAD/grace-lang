#[inline(always)]
fn enc_r(op: i64, a: i64, b: i64, c: i64) -> i64 {
    op | (a << 8) | (b << 16) | (c << 24)
}

#[inline(always)]
fn enc_i(op: i64, a: i64, imm: i64) -> i64 {
    op | (a << 8) | (imm << 16)
}

fn main() {
    const OP_HALT: i64 = 0;
    const OP_LOAD_CONST: i64 = 1;
    const OP_ADD: i64 = 2;
    const OP_SUB: i64 = 3;
    const OP_MUL: i64 = 4;
    const OP_XOR: i64 = 5;
    const OP_SHR: i64 = 6;
    const OP_CMP_LT: i64 = 7;
    const OP_JZ: i64 = 8;
    const OP_JNZ: i64 = 9;
    const OP_JMP: i64 = 10;
    const OP_LOAD_REG: i64 = 11;
    const OP_STORE_REG: i64 = 12;
    const OP_MOV: i64 = 13;

    let code: Vec<i64> = vec![
        // 0..10: constants
        enc_i(OP_LOAD_CONST, 0, 0),
        enc_i(OP_LOAD_CONST, 1, 256),
        enc_i(OP_LOAD_CONST, 2, 1),
        enc_i(OP_LOAD_CONST, 3, 1103515245),
        enc_i(OP_LOAD_CONST, 4, 12345),
        enc_i(OP_LOAD_CONST, 5, 42),
        enc_i(OP_LOAD_CONST, 6, 0),
        enc_i(OP_LOAD_CONST, 7, 3),
        enc_i(OP_LOAD_CONST, 8, 500000000),
        enc_i(OP_LOAD_CONST, 9, 31),
        enc_i(OP_LOAD_CONST, 10, 7),
        // 11..16: mem init loop
        enc_r(OP_MUL, 5, 5, 3),
        enc_r(OP_ADD, 5, 5, 4),
        enc_r(OP_STORE_REG, 5, 0, 0),
        enc_r(OP_ADD, 0, 0, 2),
        enc_r(OP_CMP_LT, 14, 0, 1),
        enc_i(OP_JNZ, 14, 11),
        // 17..18: main loop bounds
        enc_i(OP_LOAD_CONST, 0, 0),
        enc_i(OP_LOAD_CONST, 1, 2500000),
        // 19..27: body preamble
        enc_r(OP_MUL, 5, 5, 3),
        enc_r(OP_ADD, 5, 5, 4),
        enc_r(OP_SHR, 11, 5, 7),
        enc_r(OP_LOAD_REG, 12, 11, 0),
        enc_r(OP_XOR, 12, 12, 5),
        enc_r(OP_ADD, 13, 11, 2),
        enc_r(OP_STORE_REG, 12, 13, 0),
        enc_r(OP_CMP_LT, 14, 5, 8),
        enc_i(OP_JZ, 14, 32),
        // 28..31: then
        enc_r(OP_ADD, 6, 6, 12),
        enc_r(OP_MUL, 6, 6, 9),
        enc_r(OP_XOR, 6, 6, 11),
        enc_i(OP_JMP, 0, 36),
        // 32..35: else
        enc_r(OP_SUB, 6, 6, 12),
        enc_r(OP_XOR, 6, 6, 11),
        enc_r(OP_SUB, 6, 6, 10),
        enc_r(OP_ADD, 6, 6, 5),
        // 36..42: merge & loop control
        enc_r(OP_MOV, 15, 6, 0),
        enc_r(OP_ADD, 15, 15, 5),
        enc_i(OP_LOAD_CONST, 14, 17),
        enc_r(OP_XOR, 6, 6, 14),
        enc_r(OP_ADD, 0, 0, 2),
        enc_r(OP_CMP_LT, 14, 0, 1),
        enc_i(OP_JNZ, 14, 19),
        // 43: halt
        enc_r(OP_HALT, 0, 0, 0),
    ];

    let mut regs = [0i64; 16];
    let mut mem = [0i64; 256];
    let mask: i64 = 2147483647;
    let mut pc: usize = 0;

    loop {
        let inst = code[pc];
        pc += 1;
        let op = inst & 255;
        let a = ((inst >> 8) & 15) as usize;
        match op {
            OP_HALT => break,
            OP_LOAD_CONST => regs[a] = inst >> 16,
            OP_ADD => {
                let b = ((inst >> 16) & 15) as usize;
                let c = ((inst >> 24) & 15) as usize;
                regs[a] = (regs[b] + regs[c]) & mask;
            }
            OP_SUB => {
                let b = ((inst >> 16) & 15) as usize;
                let c = ((inst >> 24) & 15) as usize;
                regs[a] = (regs[b] - regs[c]) & mask;
            }
            OP_MUL => {
                let b = ((inst >> 16) & 15) as usize;
                let c = ((inst >> 24) & 15) as usize;
                regs[a] = (regs[b] * regs[c]) & mask;
            }
            OP_XOR => {
                let b = ((inst >> 16) & 15) as usize;
                let c = ((inst >> 24) & 15) as usize;
                regs[a] = regs[b] ^ regs[c];
            }
            OP_SHR => {
                let b = ((inst >> 16) & 15) as usize;
                let c = ((inst >> 24) & 15) as usize;
                regs[a] = regs[b] >> (regs[c] & 31);
            }
            OP_CMP_LT => {
                let b = ((inst >> 16) & 15) as usize;
                let c = ((inst >> 24) & 15) as usize;
                regs[a] = if regs[b] < regs[c] { 1 } else { 0 };
            }
            OP_JZ => {
                if regs[a] == 0 {
                    pc = (inst >> 16) as usize;
                }
            }
            OP_JNZ => {
                if regs[a] != 0 {
                    pc = (inst >> 16) as usize;
                }
            }
            OP_JMP => pc = (inst >> 16) as usize,
            OP_LOAD_REG => {
                let b = ((inst >> 16) & 15) as usize;
                regs[a] = mem[(regs[b] & 255) as usize];
            }
            OP_STORE_REG => {
                let b = ((inst >> 16) & 15) as usize;
                mem[(regs[b] & 255) as usize] = regs[a];
            }
            OP_MOV => {
                let b = ((inst >> 16) & 15) as usize;
                regs[a] = regs[b];
            }
            _ => break,
        }
    }

    let mut chk: i64 = 0;
    for &r in &regs {
        chk = (chk * 31 + r) & mask;
    }
    for &m in &mem {
        chk = (chk * 31 + m) & mask;
    }
    println!("{}", chk);
}
