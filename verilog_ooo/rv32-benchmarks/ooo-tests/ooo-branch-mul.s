# =============================================================================
# ooo-branch-mul.s - a branch that depends on a slow MUL; buffer-full (6.5)
#
# Case 1/2: a BEQ/BNE whose operand is produced by a MUL (taken and not taken).
# Case 3: five instructions wait on one MUL (MCM, LOAD, STORE, ALU, ALU_2 all
# reserved), then a branch on the MUL result takes the branch FU row: all six
# FU rows and all six instr_status rows are in use.
#
# Expected OoO behaviour (plan.md D5, D9):
#   - the branch dispatches with rs tag 2 (MCM), issues only after the MUL's
#     [W], and dispatch stays drained ([S] br_drain) the whole time;
#   - its [B] comes after the MUL's [W]; taken: the poison write to x31 never
#     dispatches; not taken: the fall-through dispatches the cycle after [B];
#   - case 3: while the branch is in flight the instruction after it stalls
#     with [S] buf_full (and br_drain / fu_busy): the 6-row instruction buffer
#     is full;
#   - final registers and stores match spike, x31 is never written.
# =============================================================================
.section .text.init
.globl _start

_start:
    addi    x1, x0, 6           # x1 = 6
    addi    x2, x0, 7           # x2 = 7
    addi    x3, x0, 42          # x3 = 42

    # ---- case 1: taken branch on a MUL result ----
    mul     x4, x1, x2          # x4 = 42 (slow)
    beq     x4, x3, 1f          # taken once the mul is done
    addi    x31, x0, 1          # poison
1:  addi    x5, x0, 5

    # ---- case 2: not-taken branch on a MUL result ----
    mul     x6, x1, x1          # x6 = 36
    bne     x6, x6, 2f          # never taken
    addi    x7, x0, 7           # fall-through executes
2:
    # ---- case 3: all six rows in use ----
    la      x10, test_data      # x10 = &test_data
    addi    x11, x0, 1          # x11 = 1
    mul     x12, x10, x11       # x12 = &test_data   MCM   (slow)
    lw      x13, 0(x12)         # LOAD  (waits on x12)
    sw      x2, 4(x12)          # STORE (waits on x12)
    add     x14, x12, x11       # ALU   (waits on x12)
    sub     x15, x12, x11       # ALU_2 (waits on x12)
    bne     x12, x10, 3f        # BRANCH (waits on x12), not taken: 6th row
    addi    x16, x0, 16         # stalls: buffer full
3:  lw      x17, 4(x10)         # x17 = 7 (after the store, D6)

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
