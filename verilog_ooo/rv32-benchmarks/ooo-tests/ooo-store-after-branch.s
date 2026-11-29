# =============================================================================
# ooo-store-after-branch.s - stores right after a branch (plan.md 6.5, D6)
#
# Stores write memory in Execute (D6), so a store on the wrong side of a branch
# must never reach the store FU. A store directly after a taken branch, after a
# not-taken branch, and after a taken branch that waits on a slow MUL.
#
# Expected OoO behaviour (plan.md D5, D6, D9):
#   - a store in the shadow of a TAKEN branch never dispatches, so it has no
#     [M] line and memory keeps its old value (loaded back into x6 / x8);
#   - a store after a NOT-TAKEN branch dispatches the cycle after [B] and
#     writes memory ([M]);
#   - the store sequence and final registers match spike.
# =============================================================================
.section .text.init
.globl _start

_start:
    la      x10, test_data      # x10 = &test_data
    addi    x1, x0, 0x11        # x1 = 0x11
    addi    x2, x0, 0x22        # x2 = 0x22
    addi    x3, x0, 3           # x3 = 3

    # ---- store after a taken branch: must not write ----
    beq     x3, x3, 1f          # taken
    sw      x1, 0(x10)          # wrong path: never executes
1:  lw      x6, 0(x10)          # x6 = 0xaaaaaaaa (old value)

    # ---- store after a not-taken branch: writes ----
    bne     x3, x3, 2f          # not taken
    sw      x2, 4(x10)          # word 4 = 0x22
2:  lw      x7, 4(x10)          # x7 = 0x22

    # ---- store after a taken branch that waits on a MUL: must not write ----
    mul     x4, x3, x3          # x4 = 9 (slow)
    blt     x3, x4, 3f          # taken once the mul is done (3 < 9)
    sw      x1, 8(x10)          # wrong path: never executes
3:  lw      x8, 8(x10)          # x8 = 0xcccccccc (old value)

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
    .word 0xaaaaaaaa
    .word 0xbbbbbbbb
    .word 0xcccccccc
