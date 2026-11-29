# =============================================================================
# ooo-fu-full.s - structural stall when no FU of the class is free (5.7)
#
# Three independent ALU ops (two ALU rows), two independent MULs (one MCM),
# two independent loads (one load FU) and two independent stores (one store
# FU). Contains NO branches or jumps (plan.md D5).
#
# Expected OoO behaviour:
#   - the third ALU op stalls at dispatch ([S] fu_busy) until ALU or ALU_2
#     writes back, then takes the freed row;
#   - the second MUL stalls ([S] fu_busy) until the first MUL's [W]
#     (~34 cycles), and dispatches the cycle after it;
#   - the second load / second store each wait for the first one's [W];
#   - final registers and stores match spike (cmp_ooo_spike.py).
# =============================================================================
.section .text.init
.globl _start

_start:
    # ---- 3 ALU ops, 2 ALU rows ----
    addi    x1, x0, 1           # x1 = 1     ALU
    addi    x2, x0, 2           # x2 = 2     ALU_2
    addi    x3, x0, 3           # x3 = 3     stalls: no free ALU row

    # ---- 2 MULs, 1 MCM ----
    mul     x4, x2, x3          # x4 = 6
    mul     x5, x3, x3          # x5 = 9     stalls until the first mul's WB

    # ---- 2 loads, 1 load FU; 2 stores, 1 store FU ----
    la      x10, test_data      # x10 = &test_data
    lw      x6, 0(x10)          # x6 = 0x11111111
    lw      x7, 4(x10)          # x7 = 0x22222222  stalls until the first load's WB
    sw      x1, 8(x10)          # mem[8]  = 1
    sw      x2, 12(x10)         # mem[12] = 2      stalls until the first store's WB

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
    .word 0x11111111
    .word 0x22222222
    .word 0x00000000
    .word 0x00000000
