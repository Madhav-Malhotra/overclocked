# =============================================================================
# ooo-mul-overlap.s - independent ALU work completes under a MUL (plan.md 5.2)
#
# A MUL (MCM, FU 2, ~34 cycles) is followed by a run of ALU instructions that
# do not depend on it, then one instruction that does. Contains NO branches or
# jumps (plan.md D5).
#
# Expected OoO behaviour:
#   - the MUL (x3) dispatches and issues first;
#   - x4..x8 (independent, incl. their own RAW chain) issue, execute and write
#     back while the MUL is still running: their [W] lines come BEFORE the
#     MUL's [W] (out-of-order completion);
#   - x9 = x3 + x8 dispatches with a tag on the MCM and issues only after the
#     MUL's writeback broadcast;
#   - final registers match spike (cmp_ooo_spike.py).
# =============================================================================
.section .text.init
.globl _start

_start:
    addi    x1, x0, 123         # x1 = 123
    addi    x2, x0, -45         # x2 = -45
    mul     x3, x1, x2          # x3 = -5535        (MCM, long latency)
    addi    x4, x0, 1           # x4 = 1            (independent of the mul)
    addi    x5, x4, 2           # x5 = 3            (RAW on x4)
    add     x6, x4, x5          # x6 = 4
    xor     x7, x6, x1          # x7 = 127
    sub     x8, x7, x4          # x8 = 126
    add     x9, x3, x8          # x9 = -5409        (waits on the mul)

pass:
    fence   iorw, iorw
    la      t0, tohost
    addi    a0, x0, 1           # HTIF: 1 = pass
    sw      a0, 0(t0)
    ecall
    unimp
