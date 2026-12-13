# IPC Evaluation with Standard Benchmarks — Plan

> Companion to `verilog_ooo/plan.md` (the OoO core plan) and `verilog_ooo/CLAUDE.md`. This file plans how to measure the **IPC of all three cores** (`verilog/`, `verilog_ss/`, `verilog_ooo/`) on **standard benchmarks** (riscv-tests benchmarks and CoreMark; Embench-IoT optionally, Phase 9) rather than only on our own tests, **without any RTL change**. Update the checkboxes and the "Status log" at the bottom as phases land.
>
> **How to use this file when prompting Claude:** say e.g. *"Do Phase 2 of `verilog_ooo/ipc.md`"* or *"Continue ipc.md from task 3.2"*. Each phase lists its tasks, the files involved, and a "done when" check. Do phases in order. Phases 1–8 are the required evaluation; Phase 9 (Embench-IoT) is optional and only starts after Phase 8. Before starting any phase, re-read §1 (decisions): they decide what the numbers mean.

---

## 0. Context

**Branch:** `hw/ipc`. **Commit at time of writing:** `4c061fa` (plan.md Phase 10 complete).

**Goal:** IPC figures that are an **accurate picture of the cores as they are now**. Nothing is tuned to suit the hardware: the benchmarks are not changed to avoid branches, and the ISA is not extended. The cores run what a compiler for *our* ISA would emit for these programs.

**What the cores support (fixed, no RTL change in this plan):**
- RV32I plus `MUL`, `DIV`, `DIVU`. There is no `REM`/`REMU`/`MULH*` and no CSRs (no `rdcycle`/`rdinstret`), and no floating point.
- No branch prediction or speculation in the OoO core (dispatch drains at every branch/jump, plan.md D5/D9). The scalar and superscalar cores keep their own branch handling.
- Ideal memory: single-cycle instruction and data memory, no caches, 1 MiB at `0x01000000` (`MEM_DEPTH`).
- No halt: every run ends at `TIMEOUT`. The program end is found from spike's last commit (`cmp_ooo_spike.py`, Phase 11 for the other cores). `ECALL` is a bubble (D8).
- Existing C flow: `rv32-benchmarks/start.s` (sets `sp`, calls `main`, writes `a0` to `tohost`, `ecall`), `riscv32.ld` (1 MiB RAM), `-march=rv32i -mabi=ilp32 -nostdlib -O2` (`simple-programs/Makefile.iss`). Toolchain: `riscv64-unknown-elf-gcc` 15.2.0, `spike`.

**Prerequisite:** `plan.md` **Phase 11** (IPC reporting in `verilog/` and `verilog_ss/`) is done, or done together with Phase 7 of this file. Both touch the finished CPUs and are **coordinated with the team** (AGENTS.md).

### Ground rules (see also the repo-root `AGENTS.md`)
- **No RTL change** in any core. All work is in `rv32-benchmarks/` and `verif/scripts/`.
- Do not touch `verilog/` or `verilog_ss/` until Phase 7; that phase copies the finished suite and scripts there, coordinated with the team.
- New files go into the existing standard folders. The benchmark suite is one new suite folder, `rv32-benchmarks/standard-benchmarks/`, like `ooo-tests/`. There are no new top-level folders inside a CPU directory.
- Third-party benchmark sources are copied in with their licence files and changed **only** in the port layer (§1 I3). Every change outside the port layer is listed in the suite README.
- **Build tests and docs once:** progress goes in this file (checkboxes, "as built" notes, status log). The READMEs are refreshed once, in Phase 8 (Phase 9 adds only its own Embench section). IPC values are reported in the run output, not recorded in this file.

---

## 1. Design decisions

**Team-confirmed** items are fixed; **default** items are this plan's choice and may be changed (update here first, then the affected phases).

| ID | Decision | Status |
|---|---|---|
| I1 | **Compile for exactly our ISA:** `-march=rv32i -mabi=ilp32`. GCC then never emits `MUL`/`DIV`/`REM`/`MULH*`. It calls the libgcc helpers instead (`__mulsi3`, `__divsi3`, `__udivsi3`, `__modsi3`, `__umodsi3`, and 64-bit `__muldi3`, `__divdi3`, … where a program uses `long long`). | Default |
| I2 | **We supply the helpers** in one file, `mdiv.S`, so the hardware we have is used. `__mulsi3` is one `MUL`; `__divsi3`/`__udivsi3` are one `DIV`/`DIVU`; `__modsi3`/`__umodsi3` are `DIV(U)`, `MUL`, `SUB` (a − (a/b)·b). The instructions are written under `.option arch, +m`. 64-bit helpers are plain C compiled for rv32i (there is no `MULH`), or libgcc's versions if we link it. Each helper costs a call and return (one JAL drain and one JALR drain on the OoO core). This is the real cost of our ISA and is reported, not removed. Division by zero follows the RISC-V rules, as `alu.v` does. | Default |
| I3 | **Benchmark sources are not changed except in the port layer:** the timing hooks (I5), output (`printf` and `putchar` stubbed or removed), the entry point (`start.s`), and the small libc functions GCC or the benchmark needs (`memcpy`, `memset`, `strlen`, …, plain C, rv32i). No source change to avoid branches, unroll loops or remove `%`, and no hardware-specific `-f` flags. | Default |
| I4 | **One image per benchmark, run unchanged on all three cores.** The same `.x`/`.elf` (same SHA-256) gives identical instruction counts, so IPC and cycles compare directly. One compiler (version recorded) and one set of flags: `-O2 -std=gnu99`. The other flags of `Makefile.iss` stay as they are. | Default |
| I5 | **Timed region by marker stores, no CSRs.** `start_time()`/`stop_time()` (CoreMark), `setStats()` (riscv-tests) and, in the optional Phase 9, `start_trigger()`/`stop_trigger()` (Embench) each do one ordinary `sw` to a global word `ipc_marker` (start = 1, stop = 2). The scripts find its address from the ELF symbol table (`nm`) and the two stores in the core trace (`[M]` on the OoO core). **Region IPC** = (commit number of the stop store − commit number of the start store, from spike) / (core cycle of the stop store − core cycle of the start store). Both region IPC and whole-program IPC (plan.md Phase 7/11 definition) are reported. | Default |
| I6 | **Correctness.** Each benchmark's own self-check (CoreMark CRCs, riscv-tests `verify`; Embench `verify_benchmark` in Phase 9) gives `main`'s return value, which goes to `tohost` (`start.s`). A run counts only if that check passes **and** the core trace matches spike (`cmp_ooo_spike.py`; `cmp_wb_spike.py`/the superscalar compare on the other cores). | Default |
| I7 | **Size budget.** Iteration counts and scale factors are chosen so that each run is at most ~5 M dynamic instructions (Verilator, trace on). The counts are fixed in the suite Makefile and stated in every result. CoreMark scores are therefore **unofficial** (the official rules need ≥ 10 s of runtime). | Default |
| I8 | **Benchmark set (required):** riscv-tests `benchmarks/` (median, qsort, rsort, towers, vvadd, multiply, spmv, dhrystone; not `mm`, `mt-*`, `pmp`) and **CoreMark**. **Optional (Phase 9):** the **Embench-IoT integer** benchmarks (aha-mont64, crc32, edn, huffbench, matmult-int, md5sum, nettle-aes, nettle-sha256, nsichneu, picojpeg, primecount, qrduino, sglib-combined, slre, statemate, tarfind, ud; not the floating-point ones, which with soft-float would mostly measure library code). | **Team-confirmed** (2026-12-13: riscv-tests + CoreMark required, Embench optional) |
| I9 | **Reporting label.** Every number is reported with: *"rv32i + MUL/DIV/DIVU (REM in software via `mdiv.S`), GCC 15.2.0 -O2, \<core\> (no branch speculation for the OoO core), ideal single-cycle memory, \<iterations\>, unofficial."* Ideal memory makes IPC optimistic compared with real hardware; this is stated whenever results are compared with published numbers. | Default |

---

## Phase 1 — Build flow, helpers and port layer

Set up the suite so a C program builds for our ISA with our helpers, and passes on the OoO core.

- [ ] 1.1 **Suite folder** `rv32-benchmarks/standard-benchmarks/` with `Makefile` (based on `simple-programs/Makefile.iss`: `.c` → `.elf` for spike + `.x` for `$readmemh`; uses `../start.s`, `../riscv32.ld`; if `verilog_ooo/rv32-benchmarks/` does not have them yet, copy them from `verilog/rv32-benchmarks/`). The third-party sources go in subfolders of this suite (`riscv-tests/`, `coremark/`, `embench/` if Phase 9 is done, plus `port/` for our port layer); there are no new folders elsewhere in the CPU directory.
- [ ] 1.2 **`mdiv.S`** (I2): `__mulsi3`, `__divsi3`, `__udivsi3`, `__modsi3`, `__umodsi3`. **`port/libc_min.c`** (I3): `memcpy`, `memset`, `memmove`, `memcmp`, `strlen`, `strcmp`, `strcpy` in plain C. **`port/ipc_marker.c/.h`** (I5): `volatile uint32_t ipc_marker;` plus `ipc_start()`/`ipc_stop()`.
- [ ] 1.3 64-bit helpers: link `-lgcc` after our objects (our `mdiv.S` symbols take precedence), or add plain-C versions if libgcc's pull in anything outside rv32i. Phase 2's checker decides.
- [ ] 1.4 **Smoke program** `standard-benchmarks/ipc-smoke.c`: signed/unsigned `*`, `/`, `%` (including negative operands, division by zero, `INT_MIN / -1`), a `long long` multiply, `memcpy`/`memset`, and one `ipc_start()`/`ipc_stop()` pair. `main` returns 1 if all results match constants computed on the host.
- [ ] 1.5 **Runner:** add `--suite standard` to `run_benchmarks_parallel.py` and `make run_all_benchmarks SUITE=standard`; per-suite `TIMEOUT` default large enough for I7 (e.g. 20 M cycles), overridable.

**Done when:** `ipc-smoke` builds, spike exits with `tohost` = 1, and `make run_and_verify BENCH=ipc-smoke` passes on the OoO core with the exact per-instruction compare. Its trace shows `MUL`/`DIV`/`DIVU` from `mdiv.S` executing on the MCM/ALU.

---

## Phase 2 — ISA guard

Stop any image with an instruction our cores do not support from being run (it could pass by accident or give misleading IPC).

- [ ] 2.1 **`verif/scripts/check_isa.py`:** reads `objdump -d` of an ELF and fails, listing each offending instruction and its function, on anything outside RV32I + `MUL`/`DIV`/`DIVU`. That includes `REM*`, `MULH*`, any CSR instruction (`csrr*`, `rdcycle`, …), F/D/A/C instructions, and `FENCE`/`FENCE.I`/`WFI`/`MRET` (FENCE decodes as a no-op, but a benchmark that relies on it is flagged for review). `ECALL` is allowed only in `start.s`.
- [ ] 2.2 Run it from the suite `Makefile` after linking; a failure stops the build of that benchmark.
- [ ] 2.3 Check that the guard works: an `-march=rv32im` build of `ipc-smoke` fails (REM/MULH found); a riscv-tests `crt.S` build fails (CSRs found); the Phase 1 build passes.

**Done when:** every image in the suite passes `check_isa.py`, and the three mutated builds in 2.3 fail with the instruction and function named.

---

## Phase 3 — Timed-region measurement

Measure the region between the markers, not start-up and setup code.

- [ ] 3.1 `cmp_ooo_spike.py`: read the `ipc_marker` address from the ELF (`nm`), find the two stores to it in the spike trace (commit numbers) and in the core trace (`[M]` cycle, linked to its dispatch number through `ist_idx`), and print `region IPC <ipc> (<instr> instr / <cycles> cycles)` next to the existing whole-program IPC. Programs without the marker symbol print only the whole-program IPC (no change for existing suites).
- [ ] 3.2 `run_benchmarks_parallel.py`: summary prints per-benchmark cycles, instructions, whole and region IPC, and the suite averages (arithmetic mean of IPC, and total instructions / total cycles).
- [ ] 3.3 Check on `ipc-smoke`: region instruction count equals the count from spike's log between the two stores; region cycles equal the difference of the two `[M]` cycles in the trace.

**Done when:** `ipc-smoke` reports a region IPC whose instruction and cycle counts match the hand count in 3.3, and the existing 77 benchmarks still pass with unchanged IPC.

---

## Phase 4 — riscv-tests benchmarks

The quickest standard set: small and already bare-metal.

- [ ] 4.1 Copy `benchmarks/{common,median,qsort,rsort,towers,vvadd,multiply,spmv,dhrystone}` from riscv-tests (with `LICENSE`) into `standard-benchmarks/riscv-tests/`.
- [ ] 4.2 Port layer: use our `start.s`/`riscv32.ld` instead of `crt.S`/`test.ld` (which use CSRs, `mhartid` and traps); `util.h` `setStats()` → `ipc_start()`/`ipc_stop()`; `syscalls.c` `printf` → no-op; `main` returns the result of `verify()` as pass (1) / fail (0).
- [ ] 4.3 Dhrystone: set the run count to fit I7; keep `-O2` with no other flags (the `-fno-inline` used in riscv-tests stays, since it is part of that benchmark's own build). Report the unofficial DMIPS/MHz = (runs × 10⁶) / (region cycles × 1757).
- [ ] 4.4 Run on the OoO core.

**Done when:** all 8 programs pass `check_isa.py`, their self-check, and the spike compare on the OoO core, and each prints whole and region IPC.

---

## Phase 5 — CoreMark

The industry headline number for embedded cores.

- [ ] 5.1 Copy CoreMark (with `LICENSE.md`) into `standard-benchmarks/coremark/`, the core files unchanged (`core_list_join.c`, `core_main.c`, `core_matrix.c`, `core_state.c`, `core_util.c`, `coremark.h`).
- [ ] 5.2 Port: new `core_portme.c/.h` for our platform: `start_time()`/`stop_time()` → `ipc_start()`/`ipc_stop()`, `get_time()` returns 0 (the time comes from the trace), `ee_printf` stubbed, `HAS_FLOAT 0`, `HAS_PRINTF 0`, `MEM_METHOD MEM_STATIC`, `SEED_METHOD SEED_VOLATILE` with the performance-run seeds (0, 0, 0x66), and `ITERATIONS` fixed to fit I7.
- [ ] 5.3 `main` returns pass only if CoreMark's CRC checks pass (`seedcrc` = 0xe9f5 and the list/matrix/state CRCs for the 2K data size). Remove the `total_errors`-on-time check that needs ≥ 10 s.
- [ ] 5.4 Report **unofficial CoreMark/MHz** = ITERATIONS × 10⁶ / region cycles.

**Done when:** CoreMark passes `check_isa.py`, its CRC validation, and the spike compare on the OoO core, and the runner prints its region IPC and CoreMark/MHz.

---

## Phase 6 — What limits IPC (OoO core)

Explain the numbers with the trace, without changing them.

- [ ] 6.1 Per benchmark, from the spike log: **instruction mix** — branch/jump density (B-type, JAL, JALR per instruction), loads, stores, `MUL`, `DIV(U)`, and the share of instructions spent inside `mdiv.S` helpers.
- [ ] 6.2 From the OoO trace: **dispatch stall cycles by reason** (`[S]`: `br_drain`, `buf_full`, `no_fu`/FU busy, `waw`) in the timed region, as a share of region cycles.
- [ ] 6.3 Print both in the runner summary next to the IPC (optional flag `--breakdown` if it makes the default output too long).
- [ ] 6.4 Check: on `ooo-tests/ooo-loop` (a known program) the `br_drain` cycles equal those counted by hand from its trace.

**Done when:** every standard benchmark prints its instruction mix and stall breakdown, and the 6.4 hand count matches.

---

## Phase 7 — All three cores (coordinate with the team first)

Run the same images on `verilog/` and `verilog_ss/`. This **modifies the finished CPUs' benchmark/script folders** (no RTL), so it starts only after the team agrees, and after (or together with) plan.md Phase 11.

- [ ] 7.1 Copy `rv32-benchmarks/standard-benchmarks/` (sources **and the built images**) into `verilog/` and `verilog_ss/`; check that the SHA-256 of every `.x`/`.elf` is identical across the three (I4).
- [ ] 7.2 Copy `check_isa.py`; add the region-IPC logic (Phase 3) to `cmp_wb_spike.py` and the superscalar compare/runner. Use the cycle of each core's memory-stage write of the marker store (check its trace fields first and record which field is used).
- [ ] 7.3 Raise `TIMEOUT` for the suite as in 1.5; add `--suite standard` to both runners.
- [ ] 7.4 Comparison script `verif/scripts/compare_ipc.py` (in `verilog_ooo/`): reads the three runners' outputs and prints, per benchmark, cycles and region IPC per core, speed-up relative to `verilog/`, and the geometric mean of those speed-ups per suite (relative to our scalar core). It also prints CoreMark/MHz and DMIPS/MHz per core, all with the I9 label.

**Done when:** all standard benchmarks pass on all three cores with identical images, and `compare_ipc.py` prints the comparison table.

---

## Phase 8 — Documentation (once, at the end)

- [ ] 8.1 `rv32-benchmarks/standard-benchmarks/README.md`: sources and versions, licences, every port-layer change (I3), iteration/scale settings (I7), how to build and run, the I9 label.
- [ ] 8.2 `verif/README.md` (all three cores): region IPC, `check_isa.py`, `--suite standard`, `compare_ipc.py`.
- [ ] 8.3 `AGENTS.md` and `verilog_ooo/CLAUDE.md`: a short section pointing at this file and the suite.
- [ ] 8.4 `plan.md`: status-log entry pointing here.

**Done when:** a teammate can rebuild the images and reproduce the comparison table from the READMEs alone.

---

## Phase 9 — Embench-IoT integer benchmarks (optional)

**Optional.** Adds a wider set of real-world kernels after the required evaluation (Phases 1–8) is done. Skipping it does not affect the riscv-tests and CoreMark results. It uses the Phase 1 flow, the Phase 2 guard, the Phase 3 region IPC and the Phase 6 breakdown unchanged.

- [ ] 9.1 Copy the optional I8 benchmarks and `support/` (`beebsc.c`, `support.h`, `main.c`) from Embench-IoT (with licence files) into `standard-benchmarks/embench/`. **Licence check** first (open question Q1).
- [ ] 9.2 Port layer: `boardsupport.c` with `initialise_board()` (empty) and `start_trigger()`/`stop_trigger()` → `ipc_start()`/`ipc_stop()`. Set `CPU_MHZ` = 1 and lower each benchmark's `LOCAL_SCALE_FACTOR` where needed to meet I7 (values listed in the suite README). Keep the warm-up call (`warm_caches`) outside the timed region, as Embench does.
- [ ] 9.3 `main` returns `verify_benchmark()` as pass / fail.
- [ ] 9.4 Separate runner suite `--suite embench` (`SUITE=embench`), so `--suite standard` stays riscv-tests + CoreMark only.
- [ ] 9.5 Run on the OoO core. If a benchmark cannot pass `check_isa.py` without a source change beyond I3, drop it and record why in the "as built" note.
- [ ] 9.6 After team agreement (as in Phase 7), copy `embench/` and the images to `verilog/` and `verilog_ss/` (identical SHA-256), and add the Embench rows and their geometric-mean speed-up to `compare_ipc.py`.
- [ ] 9.7 Add an Embench section to `standard-benchmarks/README.md` (sources, port changes, scale factors, dropped benchmarks).

**Done when:** every kept Embench benchmark passes `check_isa.py`, `verify_benchmark` and the spike compare on all three cores; dropped ones are listed with the reason; `compare_ipc.py` prints the Embench rows.

---

## Verification summary

| Phase | Command / check | Pass criterion |
|---|---|---|
| 1 | `make run_and_verify BENCH=ipc-smoke` | PASS (exact compare), `tohost` = 1 |
| 2 | `check_isa.py` on all images + 3 mutated builds | Suite passes; mutated builds fail with instruction named |
| 3 | `ipc-smoke` region IPC vs hand count; `run_scripts.py` | Counts match; 77/77 PASS, IPC unchanged |
| 4–5 | `make run_all_benchmarks SUITE=standard` (OoO) | All benchmarks PASS (self-check + spike) |
| 6 | `--breakdown`; `ooo-loop` hand count | Breakdown printed; hand count matches |
| 7 | `run_all_benchmarks SUITE=standard` in all three CPUs; `compare_ipc.py` | All PASS; identical image hashes; table printed |
| 8 | Doc review | Reproducible from the READMEs |
| 9 (optional) | `run_all_benchmarks SUITE=embench` in all three CPUs; `compare_ipc.py` | Kept Embench benchmarks PASS; Embench rows in the table |

---

## Critical files

- **New (`verilog_ooo/`):** `rv32-benchmarks/standard-benchmarks/**` (`Makefile`, `mdiv.S`, `port/`, `ipc-smoke.c`, `riscv-tests/`, `coremark/`, `README.md`; `embench/` in optional Phase 9), `verif/scripts/check_isa.py`, `verif/scripts/compare_ipc.py`
- **Modify (`verilog_ooo/`):** `verif/scripts/cmp_ooo_spike.py`, `run_benchmarks_parallel.py`, `Makefile`, `run_scripts.py` (suite option)
- **Phase 7 (and 9) only (`verilog/`, `verilog_ss/`, team-coordinated):** copies of the suite and `check_isa.py`; region IPC in their compare scripts and runners
- **Not modified:** any `design/` file in any core

---

## Open questions for the team

- **Q1** Licences: may the riscv-tests and CoreMark sources (and, for Phase 9, Embench-IoT) be kept in this repository, or should the Makefile fetch a pinned version instead?
- **Q2** Is the ~5 M-instruction budget per run (I7) acceptable for simulation time on all three cores, or should it be smaller?
- **Q3** Phase 7 (and the optional Phase 9) touches `verilog/` and `verilog_ss/` (benchmarks and scripts only): who signs off, and should it be done together with plan.md Phase 11?

---

## Status log

| Date | Phase/Task | Notes |
|---|---|---|
| 2026-12-13 | Plan written | Based on commit `4c061fa` (plan.md Phase 10 complete). No phases started. Approach: compile for rv32i, supply MUL/DIV/DIVU-based helpers (REM in software), no RTL change, timed region by marker stores, ISA guard, same images on all three cores. |
| 2026-12-13 | Plan revised | Team: riscv-tests benchmarks and CoreMark are the required set; Embench-IoT moved to the end as optional Phase 9. CoreMark → Phase 5, breakdown → 6, all three cores → 7, docs → 8; I8 updated. |
