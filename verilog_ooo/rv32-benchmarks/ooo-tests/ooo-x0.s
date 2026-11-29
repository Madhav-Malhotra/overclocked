# =============================================================================
# ooo-x0.s - writes to x0 never change the RF or reg_status (plan.md 5.10)
#
# ALU, LUI, AUIPC, MUL and load instructions with rd = x0, mixed with readers
# of x0. Contains NO branches or jumps (plan.md D5).
#
# Expected OoO behaviour:
#   - every [W] with rd = 0 has we = 0 (no RF write; cmp_ooo_spike.py fails on
#     any x0 write);
#   - x0 is never marked busy in reg_status: readers of x0 dispatch with
#     rs*_tag = 0, and back-to-back writers of x0 never stall with [S] waw;
#   - so `add x3, x0, x1` does not wait for `mul x0, x1, x1`: it writes back
#     BEFORE the MUL;
#   - every read of x0 returns 0 (x2 = 5, x3 = 5, x4 = 0, x5 = 0);
#   - final registers and stores match spike (cmp_ooo_spike.py).
# =============================================================================
.section .text.init
.globl _start

_start:
    addi    x1, x0, 5           # x1 = 5
    addi    x0, x1, 1           # write x0 (discarded)
    add     x2, x0, x1          # x2 = 5     (x0 reads 0, tag 0)
    mul     x0, x1, x1          # slow write to x0 (discarded)
    add     x3, x0, x1          # x3 = 5     (must not wait for the mul)
    addi    x0, x0, 7           # write x0 while another x0 write is in flight: no WAW stall
    lui     x0, 0x12345         # write x0
    auipc   x0, 0               # write x0
    la      x10, test_data      # x10 = &test_data
    lw      x0, 0(x10)          # load into x0 (discarded)
    add     x4, x0, x0          # x4 = 0
    sw      x0, 4(x10)          # word 4 = 0
    lw      x5, 4(x10)          # x5 = 0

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
    .word 0xdeadbeef
    .word 0xffffffff
