# =============================================================================
# ooo-mcm.s - MUL on the MCM and DIV/DIVU on the ALUs (plan.md 5.3, D7, D7a)
#
# MUL with zero, negative, large and INT_MIN operands (low 32 bits of the
# product). DIV/DIVU with divide-by-zero, signed overflow (INT_MIN / -1) and
# rounding toward zero, placed right after a MUL. Contains NO branches or jumps
# (plan.md D5).
#
# Expected OoO behaviour:
#   - every MUL runs on the MCM (FU 2); MULs are serialised on that one FU: the
#     next MUL stalls at dispatch ([S] fu_busy) until the previous one writes
#     back;
#   - DIV/DIVU run on ALU / ALU_2 (FU 5/6) in one EX cycle, so the divides that
#     follow a MUL write back BEFORE that MUL;
#   - final registers match spike (cmp_ooo_spike.py).
# =============================================================================
.section .text.init
.globl _start

_start:
    # ---- operands ----
    addi    x1, x0, -7          # x1 = -7
    addi    x2, x0, 2           # x2 = 2
    addi    x3, x0, -1          # x3 = -1
    lui     x4, 0x80000         # x4 = 0x80000000 (INT_MIN)
    lui     x5, 0x12345
    addi    x5, x5, 0x678       # x5 = 0x12345678
    addi    x6, x0, 0           # x6 = 0

    # ---- MUL 1, divides underneath it ----
    mul     x10, x1, x2         # -14
    div     x11, x1, x2         # -3   (rounds toward zero)
    divu    x12, x1, x2         # 0x7ffffffc
    div     x13, x1, x6         # -1   (divide by zero)
    divu    x14, x1, x6         # 0xffffffff (divide by zero)

    # ---- MUL 2, divides underneath it ----
    mul     x15, x1, x3         # 7    (neg * neg)
    div     x16, x4, x3         # INT_MIN (signed overflow)
    divu    x17, x4, x3         # 0    (0x80000000 / 0xffffffff)
    div     x18, x5, x1         # -0x0299c5ba (pos / neg)
    divu    x19, x3, x2         # 0x7fffffff

    # ---- more MUL edge cases ----
    mul     x20, x5, x6         # 0    (x * 0)
    mul     x21, x4, x3         # INT_MIN (INT_MIN * -1, low 32 bits)
    mul     x22, x5, x5         # low 32 bits of 0x12345678^2
    mul     x23, x3, x3         # 1
    mul     x24, x4, x4         # 0    (low 32 bits of 2^62)

pass:
    fence   iorw, iorw
    la      t0, tohost
    addi    a0, x0, 1           # HTIF: 1 = pass
    sw      a0, 0(t0)
    ecall
    unimp
