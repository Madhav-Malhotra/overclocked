# =============================================================================
# ooo-waw.s - write-after-write stalls at dispatch (plan.md 5.5)
#
# Pairs of instructions that write the same rd: a slow MUL then a fast ALU op,
# a load then an ALU op, and two ALU ops. Contains NO branches or jumps
# (plan.md D5).
#
# Expected OoO behaviour:
#   - the second writer of an rd stalls at dispatch ([S] waw) while the first
#     writer is in flight, and dispatches the cycle after the first writer's
#     [W];
#   - writes to one register therefore reach the RF in program order: x3 ends
#     as 5 (not 42), x7 ends as 9 (not the loaded value);
#   - readers after the second writer see its value (x4 = 11);
#   - final registers match spike (cmp_ooo_spike.py).
# =============================================================================
.section .text.init
.globl _start

_start:
    addi    x1, x0, 6           # x1 = 6
    addi    x2, x0, 7           # x2 = 7
    la      x10, test_data      # x10 = &test_data

    # ---- MUL then ALU, same rd ----
    mul     x3, x1, x2          # x3 = 42     (slow first writer)
    addi    x3, x0, 5           # x3 = 5      (WAW: waits for the mul's WB)
    add     x4, x3, x1          # x4 = 11     (reads the second x3)

    # ---- LOAD then ALU, same rd ----
    lw      x7, 0(x10)          # x7 = 0x13579bdf
    addi    x7, x0, 9           # x7 = 9      (WAW: waits for the load's WB)

    # ---- ALU then ALU, same rd (second also reads it: RAW + WAW) ----
    addi    x8, x0, 1           # x8 = 1
    addi    x8, x8, 1           # x8 = 2
    addi    x8, x8, 1           # x8 = 3
    add     x9, x8, x4          # x9 = 14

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
    .word 0x13579bdf
