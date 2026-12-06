# OoO Core Verification

Build, simulation and checking flow for the out-of-order core in `verilog_ooo/`.
Adapted from the scalar flow in `verilog/verif/` (copied, not shared — do not edit `verilog/`).
The folder layout matches `verilog/` and `verilog_ss/`.

```
.s / .c test ──riscv gcc──> .elf ──spike──> spike trace (program order, numbered)
                │                                     │
                └──> .x ──Verilator sim of pd──> OoO event trace ──cmp_ooo_spike.py──> PASS/FAIL + IPC
                                                      │
                                                      └──cmp_sim_trace.py vs golden_sim/──> timing diff
```

**Status:** `make lint` no errors, `make unit_tests` 12/12 PASS, and all 77
benchmarks PASS with the exact per-instruction compare:

| Suite (`SUITE=`) | Folder | Benchmarks | Result |
|---|---|---:|---|
| `ooo` | `rv32-benchmarks/ooo-tests/` | 18 | all PASS |
| `individual` | `rv32-benchmarks/individual-instructions/` | 41 | all PASS |
| `simple` | `rv32-benchmarks/simple-programs/` | 10 | all PASS |
| `superscalar` | `rv32-benchmarks/superscalar-tests/` | 8 | all PASS |

## Quick start

```sh
# Everything at once (lint -> unit TBs -> build + simulate + spike-compare all suites)
python3 verilog_ooo/run_scripts.py              # --suite ooo|individual|simple|superscalar|all

# Or step by step, from verilog_ooo/verif/scripts:
make lint                          # Verilator lint + Icarus elaboration (errors + warning counts)
make unit_tests                    # design/simple_testbenches (Icarus)
make build_benchmarks              # all suites (needs riscv64-unknown-elf-*); build_ooo_tests for ooo-tests only
make run_and_verify BENCH=ooo-smoke
#    trace:  verilog_ooo/verif/sim/verilator/test_pd/ooo-smoke.trace
#    report: verilog_ooo/verif/diffs/spike/ooo-smoke.diff
make run_all_benchmarks SUITE=all  # parallel; reports in verif/diffs/spike/, IPC summary at the end
make diff_golden MEM_PATH=../../rv32-benchmarks/ooo-tests/ooo-smoke.x   # after run_bench / run_and_verify
```

`make help` lists every target and variable (`TIMEOUT` default 50000, `VCD`,
`WARN`, `GEN_TRACE`, `CMP_FLAGS`, ...).

**Program end.** The core has no halt (`ecall` is a bubble, plan.md D8), so,
like `verilog/` and `verilog_ss/`, every run ends at `TIMEOUT`; `SIM_DONE` in
`design/signals.h` is left undefined. After the program the core keeps
fetching whatever follows it; `cmp_ooo_spike.py` ignores those instructions
(see below). If `TIMEOUT` is too small for a program, the compare prints a
hint to raise it.

## Layout

| Path | Purpose |
|---|---|
| `../design/signals.h` | Maps trace events to `pd` signals (`*_VALID` macros) |
| `../design/design_wrapper.v` | Instantiates `pd` as `dut.core` |
| `../design/simple_testbenches/` | Self-checking Icarus unit TBs (`make`, `make <name>`, `make RTL=<dir>`) |
| `tests/test_pd.{sv,cpp}`, `tests/clockgen.sv` | Top-level testbench (copied from the scalar flow) |
| `tests/tracegen.v`, `tests/trace_dump.h` | OoO event-trace writer (+ optional `SIM_DONE` end detection, unused) |
| `scripts/design.f` | **Single RTL file list** (used by `make lint` and `Makefile.verilator`) |
| `scripts/Makefile`, `scripts/Makefile.verilator` | Build/run/verify targets, incl. `make lint` (Verilator + Icarus) and `make unit_tests` |
| `scripts/run_benchmarks_parallel.py` | Parallel build → sim → spike → compare, IPC summary (`make run_all_benchmarks SUITE=...`) |
| `scripts/spike_trace_gen.py` | Spike commit trace: register writes **and stores**, each with its commit number |
| `scripts/cmp_ooo_spike.py` | OoO compare against spike (see below) |
| `scripts/cmp_sim_trace.py` | Line-by-line diff of a sim trace vs a golden trace (`make diff_golden`) |
| `scripts/check_fatal.sh`, `scripts/check_warnings.sh` | Log checkers (as in the scalar flow) |
| `scripts/format.gtkw`, `scripts/waves.tcl` | GTKWave layout for OoO signals (`make waves_bench BENCH=...`); xsim VCD script |
| `scripts/docker/` | Docker image with toolchain + spike (`make -C docker build run_all_benchmarks`) |
| `golden_sim/` | Known-good OoO traces of every passing benchmark, cut at the program end (see its README) |
| `data/rv32ui-p-add.x` | Same reference image as `verilog/` and `verilog_ss/` |
| `spike_traces/` | Generated spike traces |
| `sim/`, `diffs/` | Generated (gitignored) |
| `../rv32-benchmarks/ooo-tests/` | OoO directed tests + `Makefile` |

## Trace format

One line per **event** (not per cycle), printed at the negative clock edge,
each ending in `@<cycle>` (cycle 0 = first cycle after reset):

```
[F] pc instr                                   fetch -> decode
[D] ist_idx pc fu rd rs1 rs2 rs1_tag rs2_tag   dispatch into the tables
[D] - pc 0 nop                                 NONE-class instr (FENCE/unknown) consumed, no row
[I] ist_idx pc fu op1 op2                      issued: operands read, handed to its FU (its EX cycle 1)
[X] ist_idx pc fu result                       FU result valid (branch: target; store: 0)
[M] pc addr size_bytes data ist_idx            data-memory write (store EX 2: first cycle with address and data, D6)
[W] pc we rd data ist_idx                      writeback (scalar [W] fields first)
[B] pc taken target                            branch/jump resolved in its branch FU EX cycle (D9; taken: fetch redirect)
[S] reason [reason...]                         dispatch stall started / reasons changed
[S] resume                                     dispatch stall ended
```

- Hex: `pc`, `instr`, `op1`/`op2`, `result`, `addr`, `data`, `target`, and
  `[W]`'s `we`/`rd` (scalar format). Decimal: `ist_idx`, `fu`, `[D]`'s
  `rd`/`rs1`/`rs2`/tags, `taken`, `size_bytes`, the cycle.
- `ist_idx` is the instruction's `instr_status` row (its identity, D1); a
  `[I]`/`[X]`/`[M]`/`[W]` line belongs to the last `[D]` with the same
  `ist_idx` before it. `fu` / tags are FU ids: 1 branch, 2 MCM, 3 load,
  4 store, 5/6 ALU; tag 0 = value ready in the register file.
- `[D]` `rs1`/`rs2` are the instruction's register fields even when unused
  (an I-type's `rs2` is immediate bits); its tag is then 0. `[I]` `op1`/`op2`
  are the raw rs1/rs2 values read.
- `[X]` is printed for every FU whose result becomes valid that cycle (several
  can complete together).
- Stall reasons: `buf_full` (no `instr_status` row), `fu_busy` (no free FU row
  of the class), `waw` (rd has a pending producer), `br_drain` (a branch or
  jump is in flight), `other`.

Every event is defined in `design/signals.h`; an event whose `*_VALID` macro is
undefined is simply not printed, and `trace_dump.h` only needs editing if the
format itself changes.

## How the compare works (`cmp_ooo_spike.py`)

Writebacks are out of program order, so the scalar commit-by-commit compare
does not apply. Instead it checks:

- **(a) Per-register sequences** — for each register, the ordered `(pc, value)` writes must equal spike's. Valid because the WAW dispatch stall keeps writes to one register in program order.
- **(b) Final register values** — summary of the last write per register.
- **(c) Stores** — the ordered `(pc, addr, size, data)` list must equal spike's (one store FU, reserved dispatch → writeback, in-order dispatch ⇒ stores reach memory in program order).
- **(d) Exact per-instruction match** — dispatch is in order and never speculative, so the k-th `[D]` line (rows and no-ops) is the k-th instruction of the program. `spike_trace_gen.py` numbers every spike commit; each core register write / store (linked to its `[D]` through `ist_idx`) must equal the spike event with the same number (same pc, rd/value or addr/size/data), and every spike event must be matched exactly once. The first mismatch is reported in program order (`instruction #n`). This catches a correct value written by the wrong instruction, which (a)–(c) cannot.
- Any write to `x0` fails.

**Program end:** every spike trace ends with the program's tohost store. Its
instruction is the k-th dispatch of that PC in the core trace (k = how often
spike executed it); core events of instructions dispatched after it are
ignored ("past end"), everything up to it must match.

**IPC:** instructions = dispatches up to and including the program-end
instruction (the program's dynamic instruction count); cycles = the cycle of
the last writeback among them. Printed on the PASS line; the runner prints the
average per suite and overall.

Report sections in `verif/diffs/spike/<bench>.diff`: header (counts, program
end, IPC), (a), (b), (c), (d), `RESULT`. Flags: `--allow-truncated` (sim
stopped early: accept prefixes), `--skip-stores`, `--out <file>`. Pass them
through make with `CMP_FLAGS=...`.

## Golden traces (`make diff_golden`)

`golden_sim/<bench>.trace` holds the event trace of each passing benchmark, cut
at the program end. `make diff_golden MEM_PATH=<x>` compares the latest
`sim/verilator/test_pd/<bench>.trace` line by line (cycle numbers included)
against the golden prefix and writes `diffs/sim/<bench>.diff`. Correctness is
always judged by spike; golden traces only flag unintended changes in OoO
timing or ordering. Refresh them (see `golden_sim/README.md`) only after an
intended timing change.

## Writing OoO tests

- Put the test in `rv32-benchmarks/ooo-tests/<name>.s`; `make build_ooo_tests` (or `make` in that folder) builds `.elf` + `.x`, and every runner picks it up by name.
- End with the HTIF pass sequence, and write **1** (not 0) to `tohost` — spike only exits on an odd value:
  ```asm
  fence   iorw, iorw
  la      t0, tohost
  addi    a0, x0, 1
  sw      a0, 0(t0)
  ecall
  ```
  (`individual-instructions/template-test.s` writes 0 in `pass:`, which makes spike hang.)
- **Write every register before reading it.** Spike's boot code leaves some registers non-zero (e.g. x5); the core's register file starts at 0 except sp (x2).
- Do not use `MULH*`/`REM*` (not supported).
- State the expected out-of-order behaviour (which events, in which order) in the header comment, and check it on the trace as well as against spike.
- To provoke a WAR hold, the old value must already be in the RF when the reader dispatches (a source still in flight is captured from the broadcast instead).

## Tools

Verilator ≥ 5, Icarus Verilog, Python 3.9+, `riscv64-unknown-elf-gcc`, `spike`.
The Docker image in `scripts/docker/` provides the toolchain and spike if they are not installed locally.
