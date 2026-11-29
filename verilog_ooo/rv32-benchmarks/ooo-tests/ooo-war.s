# =============================================================================
# ooo-war.s - write-after-read holds a younger writer at writeback (5.6, D4)
#
# An older reader waits for a slow producer (MUL) on one source and must read
# the OLD value of another register from the RF. A younger, fast instruction
# overwrites that register. Covered for an rs2 read by an ALU op and for the
# store-data read (rs2) of a store. Contains NO branches or jumps (plan.md D5).
#
# Expected OoO behaviour:
#   - the old values (x7 = 100, x9 = 0x55) are written at the start, so they
#     are in the RF (no tag) when the readers dispatch: the readers must read
#     them from the RF at issue (a source still in flight at dispatch would be
#     captured from the writeback broadcast instead, and no WAR hold happens);
#   - case 1: `addi x7` ([X] long before the MUL finishes) is WAR-blocked: its
#     [W] is not earlier than the [I] of `add x6, x5, x7`, so the add reads
#     x7 = 100 (x6 = 142), not 1;
#   - case 2: `addi x9` is held the same way until `sw x9, 0(x11)` issues, so
#     the store writes the old x9 (0x55) to memory;
#   - final registers and the store sequence match spike (cmp_ooo_spike.py).
# =============================================================================
.section .text.init
.globl _start

_start:
    addi    x7, x0, 100         # x7 = 100    (old value, case 1)
    addi    x9, x0, 0x55        # x9 = 0x55   (old value, case 2)
    addi    x1, x0, 6           # x1 = 6
    addi    x2, x0, 7           # x2 = 7

    # ---- case 1: ALU reader, rs2 = old value ----
    mul     x5, x1, x2          # x5 = 42     (slow producer)
    add     x6, x5, x7          # x6 = 142    (older reader: waits on x5, reads old x7)
    addi    x7, x0, 1           # x7 = 1      (younger writer: WB held by WAR)
    add     x8, x7, x6          # x8 = 143    (reads the new x7)

    # ---- case 2: store reader, store data = old value ----
    la      x10, test_data      # x10 = &test_data
    addi    x3, x0, 1           # x3 = 1
    mul     x11, x10, x3        # x11 = &test_data (slow address producer)
    sw      x9, 0(x11)          # older reader: waits on x11, stores old x9
    addi    x9, x0, 0x66        # x9 = 0x66   (younger writer: WB held by WAR)
    lw      x12, 0(x10)         # x12 = 0x55  (after the store, D6)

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
    .word 0x00000000
