# Build OoO directed tests: *.s -> .elf (for Spike) + .x (for the core's $readmemh)
# Same flow as ../individual-instructions/Makefile.new.
#
# Every test ends with the pass sequence (fence / la t0,tohost / sw 1 / ecall)
# and states its expected out-of-order behaviour in its header comment.

RISCV_PREFIX = riscv64-unknown-elf-
CC      = $(RISCV_PREFIX)gcc
OBJCOPY = $(RISCV_PREFIX)objcopy
OBJDUMP = $(RISCV_PREFIX)objdump

ASFLAGS = -march=rv32im -mabi=ilp32
LDFLAGS = -T../riscv32.ld -nostdlib

TEST_FILES  = $(wildcard *.s)
ELF_TARGETS = $(TEST_FILES:.s=.elf)
X_TARGETS   = $(TEST_FILES:.s=.x)

all: $(ELF_TARGETS) $(X_TARGETS)
	@echo "Built $(words $(ELF_TARGETS)) ooo tests (.elf + .x)"

%.elf: %.s
	@echo "  AS  $@"
	@$(CC) $(ASFLAGS) $(LDFLAGS) -o $@ $<

%.x: %.elf
	@echo "  X   $@"
	@$(OBJCOPY) -O binary $< $*.bin
	@od -An -tx4 -v $*.bin | tr -s ' \t' '\n' | grep -v '^$$' > $@ || true
	@rm -f $*.bin

%.dis: %.elf
	$(OBJDUMP) -d $< > $@

clean:
	rm -f *.elf *.x *.bin *.dis

.PHONY: all clean
