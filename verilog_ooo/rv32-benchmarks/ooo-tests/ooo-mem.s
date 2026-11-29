# =============================================================================
# ooo-mem.s - loads, stores and memory ordering (plan.md 5.9, D6)
#
# Word/half/byte stores and loads (signed and unsigned), store then load of the
# same address, load then store of the same address, and partial overlaps
# (byte/half stores inside a word that is loaded back). Contains NO branches or
# jumps (plan.md D5).
#
# Expected OoO behaviour (D6: stores write memory in EX; ordering at issue):
#   - [M] of a store comes before the [X] of any younger load of that address;
#   - memory RAW: `sw x1, 12(x12)` waits for a MUL to produce its address; the
#     younger `lw x13, 12(x10)` has its address ready but must not issue before
#     the store has issued (its [I] is later than the store's [I]);
#   - memory WAR: `lw x15, 16(x14)` waits for a MUL; the younger
#     `sw x3, 16(x10)` must not issue before the load has issued, so x15 gets
#     the OLD word (0xcafef00d);
#   - final registers and the store sequence match spike (cmp_ooo_spike.py).
# =============================================================================
.section .text.init
.globl _start

_start:
    la      x10, test_data      # x10 = &test_data
    lui     x1, 0x12345
    addi    x1, x1, 0x678       # x1 = 0x12345678
    addi    x3, x0, -5          # x3 = 0xfffffffb
    addi    x6, x0, -300        # x6 = 0xfffffed4
    addi    x11, x0, 1          # x11 = 1

    # ---- sw/lw, sb/lbu/lb, sh/lh/lhu ----
    sw      x1, 0(x10)          # word 0 = 0x12345678
    lw      x2, 0(x10)          # x2 = 0x12345678
    sb      x3, 4(x10)          # byte 4 = 0xfb
    lbu     x4, 4(x10)          # x4 = 0x000000fb
    lb      x5, 4(x10)          # x5 = 0xfffffffb
    sh      x6, 8(x10)          # half 8 = 0xfed4
    lh      x7, 8(x10)          # x7 = 0xfffffed4
    lhu     x8, 8(x10)          # x8 = 0x0000fed4
    lb      x9, 3(x10)          # x9 = 0x00000012 (top byte of word 0)
    lhu     x9, 2(x10)          # x9 = 0x00001234 (top half of word 0)

    # ---- store then load, same address: store address waits on a MUL ----
    mul     x12, x10, x11       # x12 = &test_data (slow)
    sw      x1, 12(x12)         # word 12 = 0x12345678 (waits on x12)
    lw      x13, 12(x10)        # x13 = 0x12345678     (must issue after the store)

    # ---- load then store, same address: load address waits on a MUL ----
    mul     x14, x10, x11       # x14 = &test_data (slow)
    lw      x15, 16(x14)        # x15 = 0xcafef00d (old word, waits on x14)
    sw      x3, 16(x10)         # word 16 = 0xfffffffb (must issue after the load)
    lw      x16, 16(x10)        # x16 = 0xfffffffb

    # ---- partial overlaps: byte / half stores inside a word ----
    sw      x1, 20(x10)         # word 20 = 0x12345678
    sb      x3, 21(x10)         # byte 21 = 0xfb   -> 0x1234fb78
    lw      x17, 20(x10)        # x17 = 0x1234fb78
    sh      x6, 22(x10)         # half 22 = 0xfed4 -> 0xfed4fb78
    lw      x18, 20(x10)        # x18 = 0xfed4fb78
    lbu     x19, 23(x10)        # x19 = 0x000000fe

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
    .word 0x00000000            # +4
    .word 0x00000000            # +8
    .word 0x00000000            # +12
    .word 0xcafef00d            # +16
    .word 0x00000000            # +20
