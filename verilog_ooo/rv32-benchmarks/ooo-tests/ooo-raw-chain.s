# =============================================================================
# ooo-raw-chain.s - RAW dependency chain through both ALUs and the MCM (5.4)
#
# Every instruction after the first reads the result of the one before it, so
# the chain alternates producers: ALU -> ALU -> MCM -> ALU -> MCM -> ALU ...
# Contains NO branches or jumps (plan.md D5).
#
# Expected OoO behaviour:
#   - each consumer dispatches with a non-zero tag ([D] rs*_tag = producer FU
#     id) for every source whose producer has not written back yet;
#   - a consumer issues only after its producers' writeback (it captures the
#     value from the broadcast), so its [I] operands equal the producers' [W]
#     data;
#   - both ALU rows (FU 5 and FU 6) and the MCM (FU 2) are used;
#   - final registers match spike (cmp_ooo_spike.py).
# =============================================================================
.section .text.init
.globl _start

_start:
    addi    x1, x0, 3           # x1 = 3
    addi    x2, x1, 4           # x2 = 7      ALU -> ALU
    mul     x3, x2, x1          # x3 = 21     ALU -> MCM
    add     x4, x3, x2          # x4 = 28     MCM -> ALU
    mul     x5, x4, x3          # x5 = 588    ALU + MCM -> MCM
    sub     x6, x5, x4          # x6 = 560    MCM -> ALU
    slli    x7, x6, 2           # x7 = 2240   ALU -> ALU
    xor     x8, x7, x6          # x8          ALU -> ALU (two sources in flight)
    mul     x9, x8, x7          # x9          ALU -> MCM
    add     x10, x9, x1         # x10         MCM -> ALU
    sltu    x11, x10, x9        # x11         ALU + MCM -> ALU

pass:
    fence   iorw, iorw
    la      t0, tohost
    addi    a0, x0, 1           # HTIF: 1 = pass
    sw      a0, 0(t0)
    ecall
    unimp
