# =============================================================================
# ooo-branch-btype.s - every B-type branch, taken and not taken
#
# BEQ, BNE, BLT, BGE, BLTU, BGEU, each once taken and once not taken, with
# signed/unsigned edge operands (INT_MIN, -1, equal values). Every taken branch
# jumps over a "poison" write to x31: if a wrong-path instruction ever executed,
# x31 would be written and cmp_ooo_spike.py would fail (spike never writes x31).
#
# Expected OoO behaviour (plan.md D5, D9 - no prediction, drain, resolve in FU):
#   - dispatch stops ([S] br_drain) from the cycle after each branch dispatches
#     until its [B] line: the branch resolves in its one branch FU EX cycle,
#     so [B] is in the same cycle as its [I];
#   - taken ([B] ... 1 target): fetch restarts at the target; the target is the
#     next instruction to dispatch, 2 cycles after [B]; the poison instruction
#     never dispatches;
#   - not taken ([B] ... 0 ...): the held fall-through instruction dispatches
#     the cycle after [B];
#   - final registers match spike, x31 is never written.
# =============================================================================
.section .text.init
.globl _start

_start:
    addi    x1, x0, 5           # x1 = 5
    addi    x2, x0, 5           # x2 = 5
    addi    x3, x0, -1          # x3 = -1 (0xffffffff)
    lui     x4, 0x80000         # x4 = INT_MIN
    addi    x5, x0, 7           # x5 = 7
    addi    x10, x0, 0          # x10 = taken-branch counter

    # ---- BEQ ----
    beq     x1, x2, 1f          # taken (5 == 5)
    addi    x31, x0, 1          # poison
1:  addi    x10, x10, 1
    beq     x1, x5, 2f          # not taken (5 != 7)
    addi    x11, x0, 11         # fall-through executes
2:
    # ---- BNE ----
    bne     x1, x5, 3f          # taken
    addi    x31, x0, 2          # poison
3:  addi    x10, x10, 1
    bne     x1, x2, 4f          # not taken
    addi    x12, x0, 12
4:
    # ---- BLT (signed) ----
    blt     x4, x3, 5f          # taken (INT_MIN < -1)
    addi    x31, x0, 3          # poison
5:  addi    x10, x10, 1
    blt     x3, x4, 6f          # not taken (-1 > INT_MIN)
    addi    x13, x0, 13
6:
    # ---- BGE (signed) ----
    bge     x1, x2, 7f          # taken (equal)
    addi    x31, x0, 4          # poison
7:  addi    x10, x10, 1
    bge     x4, x1, 8f          # not taken (INT_MIN < 5)
    addi    x14, x0, 14
8:
    # ---- BLTU (unsigned) ----
    bltu    x1, x3, 9f          # taken (5 < 0xffffffff)
    addi    x31, x0, 5          # poison
9:  addi    x10, x10, 1
    bltu    x3, x4, 10f         # not taken (0xffffffff > 0x80000000)
    addi    x15, x0, 15
10:
    # ---- BGEU (unsigned) ----
    bgeu    x4, x1, 11f         # taken (0x80000000 >= 5)
    addi    x31, x0, 6          # poison
11: addi    x10, x10, 1
    bgeu    x1, x3, 12f         # not taken (5 < 0xffffffff)
    addi    x16, x0, 16
12:
    add     x17, x10, x11       # x17 = 6 + 11 = 17

pass:
    fence   iorw, iorw
    la      t0, tohost
    addi    a0, x0, 1           # HTIF: 1 = pass
    sw      a0, 0(t0)
    ecall
    unimp
