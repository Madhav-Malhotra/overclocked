# =============================================================================
# ooo-jal-jalr.s - JAL and JALR: redirect and link register
#
# JAL forward with a link register, JAL x0 (plain jump), JALR call/return
# through ra, JALR with an odd offset (bit 0 of the target is cleared), JALR
# with rd == rs1, and readers of the link register right after the jump. Each
# jump skips a poison write to x31 (spike never writes x31).
#
# Expected OoO behaviour (plan.md D5, D9):
#   - JAL/JALR always resolve taken ([B] ... 1 target): the target dispatches
#     2 cycles after [B]; the poison instruction never dispatches;
#   - JAL and JALR drain dispatch ([S] br_drain) like the conditional
#     branches and resolve in their branch FU EX cycle (their [B] is in the
#     cycle of their [I]);
#   - the link value (pc+4) is written at the jump's WRITEBACK, usually the
#     cycle after [B], so target-path readers find it in the RF;
#   - a jump whose target is another jump: the second one waits for the branch
#     FU row ([S] fu_busy) until the first one's [W];
#   - last section: the jump's writeback is held by WAR (an older reader of the
#     old x18 waits on a MUL), so it comes long after [B]: the target-path
#     reader of x18 dispatches with rs tag 1 (BRANCH) and issues after the
#     jump's [W], and the next jump waits for the branch FU row ([S] fu_busy)
#     and dispatches the cycle after that [W];
#   - final registers match spike, x31 is never written.
# =============================================================================
.section .text.init
.globl _start

_start:
    addi    x1, x0, 3           # x1 = 3

    # ---- JAL forward with link; reader of the link right after ----
    jal     x5, 1f              # x5 = pc+4, jump
    addi    x31, x0, 1          # poison
1:  addi    x6, x5, 0           # x6 = link (waits on the BRANCH tag)

    # ---- JAL x0 (plain jump, no link) ----
    jal     x0, 2f
    addi    x31, x0, 2          # poison
2:
    # ---- JALR call / return through ra ----
    la      x7, func            # x7 = &func
    jalr    ra, 0(x7)           # call: ra = pc+4
    addi    x8, x8, 100         # runs after the return (x8 = 1 + 100)

    # ---- JALR with an odd offset: target bit 0 is cleared ----
    la      x9, 3f
    jalr    x11, 1(x9)          # target = (x9 + 1) & ~1 = 3f, x11 = pc+4
    addi    x31, x0, 3          # poison
3:  sub     x12, x11, x9        # x12 = link - &3f

    # ---- JALR with rd == rs1: target uses the OLD rs1 ----
    la      x13, 4f
    jalr    x13, 0(x13)         # jump to 4f, then x13 = pc+4
    addi    x31, x0, 4          # poison
4:  addi    x14, x13, 0         # x14 = link

    # ---- back-to-back jumps (the first writes back in its resolve cycle) ----
    jal     x15, 5f
5:  jal     x16, 6f
6:  add     x17, x15, x16       # both links

    # ---- link write held by WAR; target-path reader waits on the BRANCH tag ----
    addi    x18, x0, 18         # x18 = 18 (old value, in the RF)
    addi    x2, x0, 4           # x2 = 4
    mul     x20, x1, x2         # x20 = 12 (slow)
    add     x21, x20, x18       # older reader of the old x18: waits on the mul
    jal     x18, 7f             # x18 = pc+4: writeback held (WAR) until the add issues
7:  addi    x22, x18, 0         # reads the link: tag BRANCH, waits for the jal's WB
    jal     x0, 8f              # next jump: waits for the branch FU row
8:  add     x23, x21, x22

    j       pass

func:
    addi    x8, x0, 1           # x8 = 1
    jalr    x0, 0(ra)           # return
    addi    x31, x0, 5          # poison

pass:
    fence   iorw, iorw
    la      t0, tohost
    addi    a0, x0, 1           # HTIF: 1 = pass
    sw      a0, 0(t0)
    ecall
    unimp
