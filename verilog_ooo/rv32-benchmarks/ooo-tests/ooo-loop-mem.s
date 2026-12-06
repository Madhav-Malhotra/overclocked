# =============================================================================
# ooo-loop-mem.s - memory order across loop iterations (D6)
#
# Each iteration loads a counter word, adds one and stores it back; the store's
# address comes from a MUL, so the store is still waiting when the backward
# branch resolves and the NEXT iteration's load dispatches. That load has a
# SMALLER PC than the older store, so a PC compare would wrongly let it read
# memory first. D6 orders the load and store by dispatch order instead.
#
# Expected OoO behaviour (plan.md D6, D4):
#   - in iterations 2..4 the load dispatches while the previous store is
#     reserved and not issued; the load's [I] comes after that store's [I]
#     and its [X] after the store's [M], so it reads the value just stored
#     (x7 = 1, 2, 3 in iterations 2..4);
#   - the store dispatches with x6's producer tag (ALU / ALU_2) and takes its
#     data from that broadcast, so it never reads x6 from the RF: the next
#     iteration's `addi x6` (a younger writer of x6) writes back right after
#     it executes, with no WAR hold (D4);
#   - final memory word = 4, final registers and stores match spike.
# =============================================================================
.section .text.init
.globl _start

_start:
    la      x10, counter        # x10 = &counter
    addi    x11, x0, 1          # x11 = 1
    addi    x5, x0, 4           # x5 = iteration count
1:  lw      x7, 0(x10)          # x7 = counter       (smaller PC, next iteration)
    addi    x6, x7, 1           # x6 = counter + 1
    mul     x12, x10, x11       # x12 = &counter     (slow address)
    sw      x6, 0(x12)          # counter = x6       (larger PC, waits on the mul)
    addi    x5, x5, -1
    bne     x5, x0, 1b
    lw      x13, 0(x10)         # x13 = 4

pass:
    fence   iorw, iorw
    la      t0, tohost
    addi    a0, x0, 1           # HTIF: 1 = pass
    sw      a0, 0(t0)
    ecall
    unimp

.section .data
.align 4
counter:
    .word 0x00000000
