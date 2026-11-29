# =============================================================================
# ooo-loop.s - tight loops: the same PCs in flight again (plan.md 6.5)
#
# Loop 1: a 1-instruction-body countdown (backward BNE taken 5 times, then not
# taken). Loop 2: each iteration starts a MUL into an accumulator; the next
# iteration's ALU instructions (smaller PCs) dispatch and execute while the
# previous iteration's MUL (larger PC) is still running.
#
# Expected OoO behaviour (plan.md D2, D5, D9):
#   - loop 1: [B] taken 4 times then not taken; after each taken [B] the loop
#     top dispatches again (same PC as before);
#   - loop 2: the next iteration's `addi x5` dispatches and writes back while
#     the previous iteration's MUL is in flight; the next MUL into x6 stalls
#     [S] waw until the previous one writes back (writes to x6 stay in order);
#   - smallest-PC priority (D2) is not program age here; results are still
#     correct (WAW stall, WAR check, D6 dispatch order);
#   - final registers match spike.
# =============================================================================
.section .text.init
.globl _start

_start:
    # ---- loop 1: countdown ----
    addi    x1, x0, 5           # x1 = 5
1:  addi    x1, x1, -1
    bne     x1, x0, 1b          # taken 4 times

    # ---- loop 2: MUL accumulator across iterations ----
    addi    x2, x0, 4           # x2 = iteration count
    addi    x6, x0, 1           # x6 = product accumulator
    addi    x5, x0, 2           # x5 = factor
2:  addi    x5, x5, 1           # factor = 3, 4, 5, 6
    mul     x6, x6, x5          # x6 *= factor (slow)
    addi    x2, x2, -1
    bne     x2, x0, 2b
    add     x7, x6, x0          # x7 = 3*4*5*6 = 360

pass:
    fence   iorw, iorw
    la      t0, tohost
    addi    a0, x0, 1           # HTIF: 1 = pass
    sw      a0, 0(t0)
    ecall
    unimp
