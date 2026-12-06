# RV32IM Out-of-Order Processor (Scoreboarding)

An out-of-order RISC-V processor in Verilog using **scoreboarding** (in-order
dispatch, out-of-order issue/execute/writeback), with the same verification
layout as the scalar (`verilog/`) and superscalar (`verilog_ss/`) cores.

ISA: RV32I plus `MUL` (multicycle multiplier), `DIV` and `DIVU`. Six functional
units (branch, multiplier, load, store, two ALUs) execute concurrently; fetch,
dispatch, issue and writeback each handle one instruction per cycle. Branches
are not predicted: dispatch waits for each branch or jump to resolve in
the branch FU's one EX cycle. A store
issues once its address is known and waits in its FU for its data; a younger
load to other bytes may read memory before it.

> **Status:** complete. Lint clean, 12/12 unit testbenches and all 77
> benchmarks (`ooo-tests` 18, `individual-instructions` 41, `simple-programs`
> 10, `superscalar-tests` 8) pass against spike with an exact per-instruction
> compare. Design specification: `CLAUDE.md`. Decisions and build history:
> `plan.md`.

Directory structure (same as `verilog/` and `verilog_ss/`):

```
verilog_ooo/
├── design/
│   ├── code/                 # RTL (pd.v top, scoreboard tables, decoder, ALU, memories)
│   ├── simple_testbenches/   # Self-checking unit testbenches (Icarus) + Makefile
│   ├── design_wrapper.v      # Top-level wrapper (instantiates pd as dut.core)
│   └── signals.h             # Maps OoO trace events to core signals
├── verif/
│   ├── tests/                # Testbench (test_pd.sv/.cpp), OoO event-trace writer
│   ├── scripts/              # Makefiles, design.f, spike/compare/parallel scripts, docker/
│   ├── data/                 # Reference test image (rv32ui-p-add.x)
│   ├── golden_sim/           # Known-good OoO traces (timing regression, make diff_golden)
│   ├── spike_traces/         # Spike reference traces (generated)
│   ├── sim/                  # Simulation outputs (generated, gitignored)
│   ├── diffs/                # Compare reports (generated, gitignored)
│   └── README.md             # Verification flow and trace format
├── rv32-benchmarks/          # individual-instructions, simple-programs,
│                             # superscalar-tests, ooo-tests (OoO directed tests)
├── run_scripts.py            # Top-level runner: lint -> unit TBs -> benchmarks
├── plan.md                   # Design decisions (D1-D9), phases, status log
├── CLAUDE.md                 # Design specification
└── README.md                 # This file
```

## Quick start

```sh
# Everything (lint, unit testbenches, build + simulate + spike-compare all suites)
python3 run_scripts.py

# Or step by step, from verif/scripts:
cd verif/scripts
make help                          # all targets and variables
make lint                          # Verilator lint + Icarus elaboration
make unit_tests                    # design/simple_testbenches
make run_and_verify BENCH=ooo-smoke
make run_all_benchmarks SUITE=ooo  # ooo | individual | simple | superscalar | all
```

Each benchmark prints `PASS: <name> (... exact per-instruction match, IPC <ipc>
(<instr> instr / <cycles> cycles))`; the summary gives the average IPC per
suite and overall. Runs end at `TIMEOUT` (default 50000 cycles), as in the
other cores: the core has no halt, `ecall` is a bubble.

## How verification differs from the in-order cores

The OoO core writes registers back out of program order, so instead of diffing
per-cycle FDXMW traces against golden traces it records an **event trace**
(`[F] [D] [I] [X] [M] [W] [B] [S]` lines) and `verif/scripts/cmp_ooo_spike.py`
checks it against spike: per-register write sequences, final register values,
the ordered store list, and an exact per-instruction match (the k-th dispatch
is the k-th instruction of the program, because dispatch is in order and never
speculative). Golden traces in `verif/golden_sim/` additionally guard the
cycle timing. Details: `verif/README.md`.

## Dependencies

Same as `verilog/README.md`: Verilator (5.x), Icarus Verilog, Python 3.9+,
`spike`, and `riscv64-unknown-elf-gcc` for building benchmarks. The Docker image
in `verif/scripts/docker/` provides the toolchain and spike.
