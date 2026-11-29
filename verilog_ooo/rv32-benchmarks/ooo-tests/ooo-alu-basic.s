# =============================================================================
# ooo-alu-basic.s - every RV32I ALU / immediate op + LUI/AUIPC (plan.md 5.1)
#
# Straight-line rewrite of the rv32ui ALU tests' arithmetic: R-type ops, I-type
# ops and shifts on edge values (INT_MIN, INT_MAX, -1, sign bits, shift amounts
# >= 32 that use only the low 5 bits), LUI and AUIPC. Contains NO branches or
# jumps (plan.md D5); every register is written before it is read.
#
# Expected OoO behaviour:
#   - every op runs on ALU (FU 5) or ALU_2 (FU 6), one EX cycle each;
#   - a third ALU op in a row stalls at dispatch ([S] fu_busy) until one of
#     the two ALU rows writes back;
#   - final registers match spike (cmp_ooo_spike.py).
# =============================================================================
.section .text.init
.globl _start

_start:
    # ---- operands ----
    lui     x1, 0x80000         # x1 = 0x80000000 (INT_MIN)
    addi    x2, x0, -1          # x2 = 0xffffffff
    lui     x3, 0x12345
    addi    x3, x3, 0x678       # x3 = 0x12345678
    addi    x4, x0, 7           # x4 = 7 (shift amount / small value)
    lui     x5, 0x80000
    addi    x5, x5, -1          # x5 = 0x7fffffff (INT_MAX)
    addi    x16, x0, 33         # x16 = 33 (shift amount, low 5 bits = 1)

    # ---- R-type ----
    add     x6, x1, x2          # 0x7fffffff   (wraps)
    add     x7, x5, x4          # 0x80000006   (overflow wraps)
    sub     x8, x1, x4          # 0x7ffffff9
    sub     x9, x0, x3          # -0x12345678
    sll     x10, x3, x4         # 0x1a2b3c00
    sll     x11, x3, x16        # shift by 33 -> by 1 = 0x2468acf0
    slt     x12, x1, x4         # 1 (INT_MIN < 7)
    slt     x13, x5, x1         # 0
    sltu    x14, x1, x4         # 0 (0x80000000 > 7 unsigned)
    sltu    x15, x4, x2         # 1
    xor     x17, x3, x2         # ~x3 = 0xedcba987
    srl     x18, x1, x4         # 0x01000000
    srl     x19, x2, x16        # 0x7fffffff (by 1)
    sra     x20, x1, x4         # 0xff000000
    sra     x21, x2, x16        # 0xffffffff
    or      x22, x3, x1         # 0x92345678
    and     x23, x3, x5         # 0x12345678

    # ---- I-type ----
    addi    x24, x3, -2048      # 0x12344e78
    addi    x25, x5, 1          # 0x80000000 (wraps)
    slti    x26, x2, 0          # 1
    slti    x27, x4, -1         # 0
    sltiu   x28, x2, -1         # 0 (0xffffffff < 0xffffffff is false)
    sltiu   x29, x4, -1         # 1
    sltiu   x30, x0, 1          # 1 (seqz idiom)
    xori    x31, x3, -1         # ~x3
    ori     x6, x3, 0x7ff       # 0x12345fff
    ori     x7, x0, -2048       # 0xfffff800
    andi    x8, x3, 0x0f0       # 0x00000070
    andi    x9, x2, -16         # 0xfffffff0
    slli    x10, x3, 31         # 0x00000000
    slli    x11, x4, 28         # 0x70000000
    srli    x12, x1, 31         # 1
    srli    x13, x2, 1          # 0x7fffffff
    srai    x14, x1, 31         # 0xffffffff
    srai    x15, x5, 30         # 1

    # ---- LUI / AUIPC ----
    lui     x16, 0xfffff        # 0xfffff000
    lui     x17, 0              # 0
    auipc   x18, 0              # pc
    auipc   x19, 0x80000        # pc + 0x80000000
    auipc   x20, 0xfffff        # pc - 0x1000

pass:
    fence   iorw, iorw
    la      t0, tohost
    addi    a0, x0, 1           # HTIF: 1 = pass
    sw      a0, 0(t0)
    ecall
    unimp
