# =============================================================================
# ooo-buffer-full.s - maximum occupancy of the scoreboard tables (5.8)
#
# A MUL produces a base address; a load, a store and two ALU ops all depend on
# it, so MCM, LOAD, STORE, ALU and ALU_2 are all reserved at once while the
# MUL runs. Then more independent instructions follow. Contains NO branches or
# jumps (plan.md D5).
#
# Expected OoO behaviour:
#   - five instructions are in flight at once (one per non-branch FU), using
#     five of the six instr_status rows;
#   - the next instruction (`addi x8`, an ALU op) stalls at dispatch with
#     fu_busy: both ALU rows hold dependents of the MUL. Every instr_status row
#     belongs to a reserved FU row and the sixth FU is the branch FU, so
#     without a branch in flight the stall reason is fu_busy, never buf_full;
#   - once the MUL writes back, the dependents issue (D6: the load, older,
#     before the store); `addi x8` dispatches the cycle after the first of
#     `add x6` / `sub x7` writes back, and the rest follow in order;
#   - final registers and stores match spike (cmp_ooo_spike.py).
# =============================================================================
.section .text.init
.globl _start

_start:
    la      x1, test_data       # x1 = &test_data
    addi    x2, x0, 1           # x2 = 1
    addi    x3, x0, 0x77        # x3 = 0x77

    mul     x4, x1, x2          # x4 = &test_data   MCM   (slow)
    lw      x5, 0(x4)           # x5 = 0x0badf00d   LOAD  (waits on x4)
    sw      x3, 4(x4)           # mem[4] = 0x77     STORE (waits on x4)
    add     x6, x4, x2          # x6 = x4 + 1       ALU   (waits on x4)
    sub     x7, x4, x2          # x7 = x4 - 1       ALU_2 (waits on x4)
    addi    x8, x0, 8           # x8 = 8            stalls: tables full for its class
    addi    x9, x0, 9           # x9 = 9
    lw      x10, 4(x1)          # x10 = 0x77        (after the store, D6)

pass:
    fence   iorw, iorw
    la      t0, tohost
    addi    a0, x0, 1           # HTIF: 1 = pass
    sw      a0, 0(t0)
    ecall
    unimp

.section .data
.align 4
test_data:
    .word 0x0badf00d
    .word 0x00000000
