# =============================================================================
# ooo-mem-disambig.s - a load passes an older store to other bytes (D6)
#
# Split store: a store issues once its address (rs1) is ready and waits in the
# store FU for its data. Here every store's data comes from a slow MUL, so the
# store holds its address (pending write) for ~30 cycles. A younger load is
# compared with it in the load's memory cycle: other bytes -> it reads at
# once; overlapping bytes -> it waits for the store's write. Branch-free.
#
# Expected OoO behaviour (plan.md D6):
#   - each store ([D] rs2_tag = 2, MCM) issues ([I]) long before the MUL's
#     [W]; its [M] comes right after the MUL's [W] (data from the broadcast);
#   - case 1: `lw x3, 4(x10)` (another word) has its [X] BEFORE the MUL's [W]
#     and the store's [M]; `addi x4` writes back before the MUL too;
#     `lw x5, 0(x10)` (same word) has its [X] AFTER the store's [M] (x5 = 49);
#   - case 2: `lw x7, 8(x10)` overlaps the byte store `sb x6, 9(x10)`: its
#     [X] comes after that [M] (x7 = 0x2222eb22);
#   - case 3: `lhu x9, 14(x10)` touches bytes 14..15, next to the pending
#     `sh x8, 12(x10)` (bytes 12..13): its [X] comes before that [M]
#     (x9 = 0x3333); `lw x12, 12(x10)` overlaps and waits (x12 = 0x3333ffeb);
#   - final registers and the store sequence match spike (cmp_ooo_spike.py).
# =============================================================================

.section .text.init
.globl _start

_start:
    la      x10, test_data      # x10 = &test_data
    addi    x1, x0, 7           # x1 = 7
    addi    x11, x0, -3         # x11 = 0xfffffffd

    # ---- case 1: older store waits for data; load of another word passes it ----
    mul     x2, x1, x1          # x2 = 49 (slow)
    sw      x2, 0(x10)          # word 0 = 49: address ready, data waits on the MUL
    lw      x3, 4(x10)          # x3 = 0x11111111: other word, reads before the store
    addi    x4, x3, 1           # x4 = 0x11111112
    lw      x5, 0(x10)          # x5 = 49: same word, waits for the store's write

    # ---- case 2: byte store inside the word a load reads ----
    mul     x6, x11, x1         # x6 = -21 = 0xffffffeb (slow)
    sb      x6, 9(x10)          # byte 9 = 0xeb: data waits on the MUL
    lw      x7, 8(x10)          # x7 = 0x2222eb22: overlaps byte 9, waits

    # ---- case 3: adjacent bytes do not overlap ----
    mul     x8, x1, x11         # x8 = -21 (slow)
    sh      x8, 12(x10)         # bytes 12..13 = 0xffeb: data waits on the MUL
    lhu     x9, 14(x10)         # x9 = 0x3333: bytes 14..15, reads before the store
    lw      x12, 12(x10)        # x12 = 0x3333ffeb: overlaps, waits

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
    .word 0x00000000            # +0
    .word 0x11111111            # +4
    .word 0x22222222            # +8
    .word 0x33333333            # +12
