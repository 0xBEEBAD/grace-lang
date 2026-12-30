#include <stdint.h>
#include <stdio.h>

static inline int64_t enc_r(int64_t op, int64_t a, int64_t b, int64_t c) {
    return op | (a << 8) | (b << 16) | (c << 24);
}

static inline int64_t enc_i(int64_t op, int64_t a, int64_t imm) {
    return op | (a << 8) | (imm << 16);
}

int main(void) {
    enum {
        OP_HALT = 0,
        OP_LOAD_CONST = 1,
        OP_ADD = 2,
        OP_SUB = 3,
        OP_MUL = 4,
        OP_XOR = 5,
        OP_SHR = 6,
        OP_CMP_LT = 7,
        OP_JZ = 8,
        OP_JNZ = 9,
        OP_JMP = 10,
        OP_LOAD_REG = 11,
        OP_STORE_REG = 12,
        OP_MOV = 13
    };

    int64_t code[64];
    int64_t clen = 0;
    code[clen++] = enc_i(OP_LOAD_CONST, 0, 0);
    code[clen++] = enc_i(OP_LOAD_CONST, 1, 256);
    code[clen++] = enc_i(OP_LOAD_CONST, 2, 1);
    code[clen++] = enc_i(OP_LOAD_CONST, 3, 1103515245LL);
    code[clen++] = enc_i(OP_LOAD_CONST, 4, 12345);
    code[clen++] = enc_i(OP_LOAD_CONST, 5, 42);
    code[clen++] = enc_i(OP_LOAD_CONST, 6, 0);
    code[clen++] = enc_i(OP_LOAD_CONST, 7, 3);
    code[clen++] = enc_i(OP_LOAD_CONST, 8, 500000000LL);
    code[clen++] = enc_i(OP_LOAD_CONST, 9, 31);
    code[clen++] = enc_i(OP_LOAD_CONST, 10, 7);
    // 11..16: mem init loop
    code[clen++] = enc_r(OP_MUL, 5, 5, 3);
    code[clen++] = enc_r(OP_ADD, 5, 5, 4);
    code[clen++] = enc_r(OP_STORE_REG, 5, 0, 0);
    code[clen++] = enc_r(OP_ADD, 0, 0, 2);
    code[clen++] = enc_r(OP_CMP_LT, 14, 0, 1);
    code[clen++] = enc_i(OP_JNZ, 14, 11);
    // 17..18: main loop bounds
    code[clen++] = enc_i(OP_LOAD_CONST, 0, 0);
    code[clen++] = enc_i(OP_LOAD_CONST, 1, 2500000LL);
    // 19..27: body preamble
    code[clen++] = enc_r(OP_MUL, 5, 5, 3);
    code[clen++] = enc_r(OP_ADD, 5, 5, 4);
    code[clen++] = enc_r(OP_SHR, 11, 5, 7);
    code[clen++] = enc_r(OP_LOAD_REG, 12, 11, 0);
    code[clen++] = enc_r(OP_XOR, 12, 12, 5);
    code[clen++] = enc_r(OP_ADD, 13, 11, 2);
    code[clen++] = enc_r(OP_STORE_REG, 12, 13, 0);
    code[clen++] = enc_r(OP_CMP_LT, 14, 5, 8);
    code[clen++] = enc_i(OP_JZ, 14, 32);
    // 28..31: then
    code[clen++] = enc_r(OP_ADD, 6, 6, 12);
    code[clen++] = enc_r(OP_MUL, 6, 6, 9);
    code[clen++] = enc_r(OP_XOR, 6, 6, 11);
    code[clen++] = enc_i(OP_JMP, 0, 36);
    // 32..35: else
    code[clen++] = enc_r(OP_SUB, 6, 6, 12);
    code[clen++] = enc_r(OP_XOR, 6, 6, 11);
    code[clen++] = enc_r(OP_SUB, 6, 6, 10);
    code[clen++] = enc_r(OP_ADD, 6, 6, 5);
    // 36..42: merge & loop control
    code[clen++] = enc_r(OP_MOV, 15, 6, 0);
    code[clen++] = enc_r(OP_ADD, 15, 15, 5);
    code[clen++] = enc_i(OP_LOAD_CONST, 14, 17);
    code[clen++] = enc_r(OP_XOR, 6, 6, 14);
    code[clen++] = enc_r(OP_ADD, 0, 0, 2);
    code[clen++] = enc_r(OP_CMP_LT, 14, 0, 1);
    code[clen++] = enc_i(OP_JNZ, 14, 19);
    // 43: halt
    code[clen++] = enc_r(OP_HALT, 0, 0, 0);
    (void)clen;

    int64_t regs[16] = {0};
    int64_t mem[256] = {0};
    const int64_t mask = 2147483647LL;
    int64_t pc = 0;

    for (;;) {
        int64_t inst = code[pc++];
        int64_t op = inst & 255;
        int64_t a = (inst >> 8) & 15;
        switch (op) {
            case OP_HALT:
                goto done;
            case OP_LOAD_CONST:
                regs[a] = inst >> 16;
                break;
            case OP_ADD: {
                int64_t b = (inst >> 16) & 15;
                int64_t c = (inst >> 24) & 15;
                regs[a] = (regs[b] + regs[c]) & mask;
                break;
            }
            case OP_SUB: {
                int64_t b = (inst >> 16) & 15;
                int64_t c = (inst >> 24) & 15;
                regs[a] = (regs[b] - regs[c]) & mask;
                break;
            }
            case OP_MUL: {
                int64_t b = (inst >> 16) & 15;
                int64_t c = (inst >> 24) & 15;
                regs[a] = (regs[b] * regs[c]) & mask;
                break;
            }
            case OP_XOR: {
                int64_t b = (inst >> 16) & 15;
                int64_t c = (inst >> 24) & 15;
                regs[a] = regs[b] ^ regs[c];
                break;
            }
            case OP_SHR: {
                int64_t b = (inst >> 16) & 15;
                int64_t c = (inst >> 24) & 15;
                regs[a] = regs[b] >> (regs[c] & 31);
                break;
            }
            case OP_CMP_LT: {
                int64_t b = (inst >> 16) & 15;
                int64_t c = (inst >> 24) & 15;
                regs[a] = (regs[b] < regs[c]) ? 1 : 0;
                break;
            }
            case OP_JZ:
                if (regs[a] == 0) pc = inst >> 16;
                break;
            case OP_JNZ:
                if (regs[a] != 0) pc = inst >> 16;
                break;
            case OP_JMP:
                pc = inst >> 16;
                break;
            case OP_LOAD_REG: {
                int64_t b = (inst >> 16) & 15;
                regs[a] = mem[regs[b] & 255];
                break;
            }
            case OP_STORE_REG: {
                int64_t b = (inst >> 16) & 15;
                mem[regs[b] & 255] = regs[a];
                break;
            }
            case OP_MOV: {
                int64_t b = (inst >> 16) & 15;
                regs[a] = regs[b];
                break;
            }
            default:
                goto done;
        }
    }

done:;
    int64_t chk = 0;
    for (int64_t i = 0; i < 16; i++) {
        chk = (chk * 31 + regs[i]) & mask;
    }
    for (int64_t i = 0; i < 256; i++) {
        chk = (chk * 31 + mem[i]) & mask;
    }
    printf("%lld\n", (long long)chk);
    return 0;
}
