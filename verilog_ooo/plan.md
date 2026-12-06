# Out-of-Order RV32 CPU — Implementation Plan

> Companion to `verilog_ooo/CLAUDE.md` (the design spec/handoff). CLAUDE.md describes *what exists and what is intended*; this file describes *the order of work to get there*. Update the checkboxes and the "Status log" at the bottom as phases land.
>
> **How to use this file when prompting Claude:** say e.g. *"Do Phase 1 of `verilog_ooo/plan.md`"* or *"Continue plan.md from task 3.4"*. Each phase lists its tasks, the files involved, and a "done when" check. Do phases in order: each one assumes the previous one compiles and passes its checks. Before starting any phase, re-read §1 (decisions) — they constrain every phase.

---

## 0. Context

**Branch:** `hw/ooo`. **Commit at time of writing:** `1737ab8` ("Worked on the issuing stage…").

The OoO core (`verilog_ooo/`) is a **scoreboarding** design (not Tomasulo, no ROB). What exists today:

| Piece | File | State |
|---|---|---|
| Fetch (PC+4, no redirect) | `design/code/pd.v` | Written; no redirect |
| Decode + FU classification | `design/code/decoder.v` | Done |
| Dispatch (in-order, WAW stall, FU-slot check, branch drain placeholder) | `design/code/pd.v` | Written, not verified |
| Instruction Status Table (6 rows) | `design/code/instr_status.v` | Keyed by `ist_idx`, issue read port; unit-tested (Phase 2) |
| Functional Unit Status Table (6 rows, one per FU) | `design/code/func_unit_status.v` | Smallest-PC issue select + `iss_valid`/`iss_*` issue signals; unit-tested (Phase 2) |
| Register Status Table (32 entries) | `design/code/reg_status_table.v` | Done |
| Register file, ALU, branch_comp, imem, dmem, writeback mux | `design/code/*.v` | ALU/dmem connected through the FUs (Phase 3); branch_comp and writeback mux not connected |
| Execution units | `design/code/alu.v` (ALU FU), `array_mult.v` (MCM FU), `load.v`, `store.v` (2-cycle, on `dmemory.v`); `control_signals.v` (Execute + Writeback controls) | Done (Phase 3); branch FU (`branch.v`) in Phase 6 |
| Completion / writeback | — | **Missing** (Phase 4) |
| Branching strategy + redirect | — | **Not decided, not implemented** |
| Build, testbench, trace compare | `verif/`, `design/simple_testbenches/`, `run_scripts.py` | **Done (Phase 0)** — see `verif/README.md` |

**Goal, in order:**
1. Build and connect the five stages — **Fetch, Decode/Dispatch, Issue, Execute, Writeback** — and prove them on straight-line (branch-free) programs, with independent instructions really executing/completing out of order.
2. Then decide and implement the scoreboard branching strategy.
3. Then run the full `rv32-benchmarks` suites and add exact per-instruction matching against spike (Phase 8; trace-derived sequence numbers, the `hw/ooo_spike` idea without seq hardware).

### Ground rules (see also the repo-root `AGENTS.md` — keep obeying)
- Never modify `verilog/` or `verilog_ss/`. **Copy** modules/harness pieces into `verilog_ooo/` instead.
- Keep **producer FU tag**, **architectural rd**, and **instruction identity** distinct.
- Read `pd.v`, `instr_status.v`, `func_unit_status.v`, `reg_status_table.v` together before changing interfaces.
- New assembly tests go in `rv32-benchmarks/ooo-tests/`.
- Keep the directory structure identical to `verilog/` and `verilog_ss/`, and follow their conventions (module header blocks, naming, `pd` top, `design.f`, `signals.h`).
- The multicycle multiplier (MCM) is mandatory: no `USE_MULTICYCLE_MULT`-style toggle, no ALU multiply (D7).
- **File names follow `verilog/` and `verilog_ss/`; each functional unit has its own file.** Where `verilog/` already has a file for the unit, its FU logic goes into that file (no duplicate wrapper): `alu.v` is the ALU FU, `array_mult.v` the MCM FU, `branch_comp.v` the branch FU (comparator + target adder in one file). FUs without a counterpart get their own file named after the unit, **without an `fu_` prefix**: `load.v`, `store.v`. Shared helpers keep their `verilog/` names and roles (`dmemory.v` = data memory, `writeback.v`). Other new files only for OoO-only structures (the three scoreboard tables, `min_pc_select.v`).
- **Shared code stays the same as in `verilog/` and `verilog_ss/`.** When a file contains logic that the other CPUs also have, keep that code identical (same signal names, structure, comments); change only what the OoO core needs, and say why in the module header. Do not re-implement or duplicate logic that a module already holds (e.g. no copy of the ALU op encoding in `pd.v`). Control decode lives in `control_signals.v`, organised like the scalar file (per-stage controls: `a_sel`, `b_sel`, `alu_sel`, `reg_wen`, `wb_sel`, with the same encodings); the ALU executes on `alu_sel` like `verilog/alu.v`. As of Phase 3, `branch_comp.v`, `writeback.v`, `register_file.v`, `imemory.v` are identical to `verilog/`; `alu.v`, `array_mult.v`, `control_signals.v`, `decoder.v`, `dmemory.v` differ only by their documented OoO changes.
- **No `.vh` include files** in `design/code/` or `design/simple_testbenches/` (only the existing harness headers `signals.h`/`trace_dump.h` are included, as in the other CPUs). Constants shared by several modules (e.g. FU ids) are a `localparam` copy in each module, with a comment saying which other modules must match. Unit TBs are self-contained `*_tb.v` files.
- **Explicit names, with a comment.** Every new signal/register/parameter gets a descriptive name and a short comment at its declaration saying what it is for. Names must not use "packet"/`pkt`, "launch" or "fire". The `iss_` prefix is only for issue-stage signals (in `pd.v`, `func_unit_status`, `instr_status`); inside an FU, ports and registers use execute-stage names: `ex_valid` for the handed-over instruction, operands like `idata1`/`idata2`/`pc`/`funct3`, and per-EX-cycle register prefixes `addr_` (address cycle), `mem_` (memory cycle), `cmp_` (branch compare cycle); no extra prefix on operands the FU uses directly (keep `idata1`/`idata2`).
- **Ready/valid handshakes.** Stage-to-stage and stage-to-FU interfaces use the ready/valid convention: the producer drives `<name>_valid` plus its data signals, the consumer drives `<name>_ready`; a transfer happens in a cycle where both are high. Issue → FU: `iss_valid` + `iss_*` data, `fu_ready[id-1]`. FU → WB: `result_valid` + result, `wb_ready`. Trace-event macros in `signals.h` are `*_VALID`.
- **Build tests and docs once, not iteratively.** New tests target the behaviour and interfaces of the *finished* scoreboarding CPU. A unit testbench is written/updated when its module's interface is final in this plan. `CLAUDE.md`, the READMEs and `verif/README.md` are **not** edited per phase — they are refreshed once in Phase 9. During Phases 2–8, record progress only in this file (checkboxes, "as built" notes, status log).

### Tools available locally
- `iverilog` and `verilator` (both in `/opt/homebrew/bin`).
- `riscv64-unknown-elf-gcc` (`~/riscv/bin`) and `spike` (`/opt/homebrew/bin`) are installed (found in Phase 0). Build images with `make build_benchmarks` in `verif/scripts`. Fallback: the docker flow in `verilog/verif/scripts/docker/`.

---

## 1. Design decisions

These are the decisions every phase assumes. **Team-confirmed** items are fixed; **default** items are this plan's choice and may be changed (update here first, then the affected phases).

| ID | Decision | Status |
|---|---|---|
| D1 | **Instruction identity = instr_status row index (`ist_idx`).** Tables are keyed by `ist_idx`, not by PC matching. **Sequence numbers are for testing only** — they must not drive any hardware decision (issue, writeback priority, memory ordering, clearing). A proof-of-concept of the seq-number test logic exists on the **`hw/ooo_spike`** branch (implemented in the scalar CPU). **Phase 8 decision (2026-11-29):** the OoO core gets **no seq hardware**: dispatch is in order and never on a wrong path (D5), so the k-th dispatch in the trace *is* the k-th instruction of the program; the testbench-side compare uses that dispatch number as the sequence number (Phase 8). | **Team-confirmed** |
| D2 | **Issue and writeback priority use PC.** Writeback picks the **smallest PC** among WB-ready instructions (the original spec rule); issue also picks the smallest-PC ready row. Both use one shared `min_pc_select` module (task 2.4a). **This is a priority rule, not program age:** once a backward branch has been taken, instructions from the next loop iteration (smaller PCs) can be in flight together with older instructions from the previous iteration (larger PCs). That only changes which ready instruction goes first (performance): correctness does not depend on the order — the WAW dispatch stall keeps one producer per register, the WAR check (D4) needs no age compare, and memory order (D6) uses a dispatch-order bit, not PC. (Phase 6 decision; an age matrix could give true oldest-first priority later, Phase 10.) | **Team-confirmed** (issue + WB) |
| D3 | **Result holding.** Each FU keeps its result in an output register with a `done` flag until WB grants it. The FU row stays reserved (`busy_arr`) dispatch → WB, as `func_unit_status` already does. | Default |
| D4 | **WAR check at WB.** A completing instruction writing `rd` waits while **any other reserved FU row has not yet read its operands, uses `rd` as a source, and that source's tag is 0** (i.e. it intends to read the *old* value from the RF). No age compare is needed because the WAW dispatch stall guarantees a single producer per register. | Default |
| D5 | **Branches: no prediction, no speculation — dispatch drains at a branch.** When a branch/jump dispatches, dispatch stops (`br_busy`) until the branch **resolves in its FU** (D9). Nothing past an unresolved branch is dispatched, so there is never a wrong path to squash: no squash/recovery logic (task 6.4 not needed). Fetch holds the fall-through instruction in decode while the branch is in flight. The branch FU set-up was built early (Phase 3, task 3.10). | **Team-confirmed** (Phase 6) |
| D6 | **Stores write memory in Execute.** Loads and stores take **two EX cycles**, starting in the cycle the issued instruction reaches the FU: EX cycle 1 computes the effective address (`rs1 + imm`) with the FU's own adder, EX cycle 2 accesses `dmemory`. The store FU asserts `dmemory.w_en` in EX cycle 2; the write completes at the end of that cycle, so **the written data is visible in memory by WB**. The store's WB only releases its scoreboard state (no `rd`). Because memory is modified at EX, memory ordering is enforced **at issue** (both FUs take the same two cycles, so the older access reaches memory first): a load may not issue while an **older** store is reserved and hasn't executed (memory RAW), and a store may not issue while an **older** load is reserved and hasn't executed (memory WAR). **Older is decided by dispatch order, not PC** (Phase 6: PC order breaks across loop iterations): one bit in `func_unit_status`, `store_older_than_load`, is written at dispatch — a dispatching load sets it if the store row is reserved, a dispatching store clears it if the load row is reserved. With one load and one store FU this is exact (dispatch is in order) and never wraps; sequence numbers stay test-only (D1). Store→store order is automatic (one store FU, reserved until WB, in-order dispatch). With this rule a load and a store never access `dmemory` in the same cycle, so its `w_pc < r_pc` store→load forward is never used. **Phase 10 (2026-12-06), address-based memory RAW (split store):** a store may issue as soon as its **address source (rs1)** is ready; its data (rs2) may still wait on a producer tag. EX 1 computes and holds the address; the store waits in its FU until the data arrives from the writeback broadcast, then writes `dmemory` (EX 2 = the write cycle). A load still may not issue while an older store has not issued (its address is unknown). Once the older store has issued, the load issues and compares in its memory cycle: if the older store has not written yet (`pending_write`) and their byte ranges overlap, the load waits in that cycle until the write has landed; otherwise it reads at once. So a load passes an older store to a **different** address that is waiting for its data. Memory WAR (store behind an older load) stays order-based at issue. A load never reads in the cycle an overlapping store writes, so the `dmemory` forward stays unused. | **Team-confirmed** (EX write; dispatch-order bit, Phase 6; split store, Phase 10) |
| D7 | **MCM is a core FU and the only multiply path.** **Only `MUL` is implemented** (low 32 bits of the product); it always dispatches to the MCM slot. `MULH/MULHSU/MULHU` are **out of scope** — programs never contain them, so the decoder has no special handling for them. **All multiply logic is removed from `alu.v`** (the unused `MUL` selector and the stale `array_mult`/`multicyc_sel`/`mult_*` header text) — the ALU is never used for multiply, not even as a fallback. MCM uses a copy of `verilog/design/code/array_mult.v` (multicycle, `start_pulse`/`busy`). | **Team-confirmed** |
| D7a | **Divide executes in the ALU; remainder is not supported.** `DIV/DIVU` dispatch to an ALU slot (`ALU`/`ALU_2`) and execute in `alu.v`. MCM handles **multiplication only**. `REM/REMU` are **out of scope** — programs never contain them. Decoder: `is_mcm` matches `MUL` only (`funct7 == 0x01 && funct3 == 000`); `DIV/DIVU` reach `ALU` through the normal R-type path. | **Team-confirmed** |
| D8 | **ECALL / FENCE / unknown.** **ECALL is a bubble that executes as an ADD of zeros:** it dispatches to an ALU slot (`ALU`/`ALU_2`), uses no source registers (rs1 field = x0, imm = 0, so the ALU computes 0 + 0) and writes no `rd` (`writes_rd = 0`). It goes through issue, execute and writeback like any ALU op and frees its rows at WB with no effect on state. There is **no halt**: fetch continues after an ECALL; no trap or environment call is performed. The decoder already implements this (`is_ecall` → `ALU`, `uses_rs1/2 = 0`, `writes_rd = 0`). FENCE/unknown → existing `NONE` no-op path (no table rows). | **Team-confirmed** |
| D9 | **Branch resolution and redirect (Phase 6).** A branch/jump **resolves in the branch FU**, in the first cycle its outcome is valid (`fu_result_valid[BRANCH-1]` while `br_busy` is set; the registered `taken`/`target` of `branch_comp.v`). In that cycle: `br_busy` is cleared at the edge (dispatch resumes). If taken, the instruction memory reads the **target in the same cycle** (its address is muxed to `br_target` and it is enabled although dispatch is stalled): fetch then holds the target (`f_instr_pc`, `f_valid`), `f_pc` = target + 4, and `d_valid` is cleared (the held fall-through instruction is dropped), so the target dispatches 2 cycles after the resolve cycle. Not taken: the held fall-through instruction dispatches the next cycle. The branch's **writeback** comes later and only writes JAL/JALR's `rd` = `pc+4` (`WB_PC4`) and frees its rows; until then target-path readers of that `rd` wait on the BRANCH tag, and a next branch waits for the free branch FU row (`fu_busy`). Redirect uses the registered outcome (not the compare in EX 2) to keep the compare→fetch path short. **Phase 10 (2026-12-06), replaces the timing above:** the branch FU has **one EX cycle** (target adder and compare in the same cycle, the cycle it receives the instruction, like the ALU), and a branch/JALR **resolves in that EX cycle** from the combinational outcome (`control_signals.pc_sel`, decoded from the issuing instruction like the scalar core) and the combinational target: `br_resolve = br_busy && the branch FU's ex_valid`. This applies to every branch and jump, JAL included (JAL takes the same drain and resolve path as the conditional branches and JALR; a JAL redirect at decode was tried in Phase 10 and reverted by team decision). Taken: the target is read from `imemory` in that cycle and dispatches 2 cycles later; not taken: the fall-through dispatches the next cycle. The branch FU still holds its target as its result until writeback (D3). | **Team-confirmed** (Phase 6; one-cycle resolve, Phase 10) |

---

## Phase 0 — Build & verification scaffolding

Every later phase needs a compile + sim check, so do this first.

- [x] **0.1 Lint/elaborate target.** Add a lint step (now `make lint` in `verif/scripts`) that runs:
  `verilator --lint-only -Wall -Wno-fatal --top-module pd -DMEM_PATH='"dummy.x"' -DLINE_COUNT=1 -DMEM_DEPTH=1048576 -f ../../verif/scripts/design.f`
  and `iverilog -g2012 -s pd -o /dev/null …`. Commit `verif/scripts/design.f`.
- [x] **0.2 Copy the scalar harness.** Copy `verilog/verif/{tests,scripts}` → `verilog_ooo/verif/`, and `verilog/design/{design_wrapper.v,signals.h}` → `verilog_ooo/design/`. Fix paths in `verif/scripts/Makefile`, `Makefile.verilator`, `design.f` to point at `verilog_ooo/design/code`.
- [x] **0.3 OoO trace format.** Replace the in-order FDXMW `trace_dump.h`/`fields.h` with event lines (printed only when the event happens):
  - `[F] pc instr`
  - `[D] ist_idx pc fu_id rd rs1 rs2 rs1_tag rs2_tag` (dispatch)
  - `[I] ist_idx pc fu_id op1 op2` (operands read / issued to the FU)
  - `[X] ist_idx pc fu_id result` (FU done; stores also print `addr size data`)
  - `[W] pc we rd data` — **same format as the scalar `[W]` line** so `cmp_wb_spike.py` parsing can be reused
  - `[S] reason` optional stall reason (WAW / FU busy / buffer full / branch drain / WAR / mem order)
  
  (No seq field: Phase 8 uses the dispatch number from the trace as the sequence number.)
- [x] **0.4 Program images.** Get a RISC-V toolchain (docker in `verilog/verif/scripts/docker/`, or local) and build `.x` + `.elf` with `rv32-benchmarks/individual-instructions/Makefile.new` and `simple-programs/Makefile`. Copy `verilog/verif/scripts/spike_trace_gen.py` for spike commit traces. Without a toolchain, hand-assemble tiny `.x` files for the Phase 5 tests.
- [x] **0.5 OoO-aware compare** `verif/scripts/cmp_ooo_spike.py`: writebacks are out of program order, so compare **(a)** the per-register sequence of written values (must match spike exactly — the WAW stall keeps writes to one register ordered), **(b)** the final register file, **(c)** per-address store sequences. Exit 0/1.
- [x] **0.6 Unit testbenches** (iverilog, `verilog_ooo/design/simple_testbenches/`): `reg_status_table_tb.v`, `instr_status_tb.v`, `func_unit_status_tb.v`. Self-checking (`$fatal` on mismatch); `make` in that directory runs all of them.

**Done when:** `make lint` runs (it will report the Phase 1 errors) and `make` in `verilog_ooo/verif/scripts` builds a Verilator sim of `pd`.

**Phase 0 as built (2026-11-15)** — full usage in `verif/README.md`:
- `make lint` in `verif/scripts` (prints errors + per-category warning counts; `VERBOSE=1` for everything; also `lint_verilator`, `lint_iverilog`). `verif/scripts/design.f` is the **single** RTL list; `verif/scripts/Makefile.verilator` reads it too.
- Trace: `[F] [D] [I] [X] [M] [W] [S]` event lines ending in `@cycle`. Each event is enabled by `*_VALID` macros in `design/signals.h` (named `*_FIRE` until 2026-11-22); `[I] [X] [M]` and `SIM_DONE` are `TODO(Phase N)` templates there. `[S]` logs only on stall start/change plus `[S] resume`. Stores are a separate `[M]` event (not part of `[X]`).
- `verif/scripts/spike_trace_gen.py` (copy) also emits store lines `S pc addr size data` and searches `ooo-tests/`. `cmp_ooo_spike.py` options: `--allow-truncated`, `--skip-stores`, `--out`.
- `rv32-benchmarks/ooo-tests/`: `Makefile` (`make`, `make check_branch_free`) + `ooo-smoke.s` (branch-free smoke test). Toolchain + spike turned out to be installed locally (`~/riscv/bin`, `/opt/homebrew/bin/spike`); all 41 individual-instruction and 10 simple-program images build.
- Unit TBs: `design/simple_testbenches/` (`make`; `make RTL=<dir>` to test another RTL copy). `reg_status_table` passes. `instr_status` and `func_unit_status` **fail to compile until Phase 1** — expected. Each TB was validated against a scratch RTL copy with the minimal Phase 1 fixes applied (all 3 then pass).
- **Layout:** directory structure is identical to `verilog/` and `verilog_ss/` (`design/{code,simple_testbenches}`, `verif/{data,diffs,golden_sim,scripts/docker,spike_traces,tests}`, root `README.md` + `run_scripts.py`). Scalar-only files with no OoO meaning (`test_stage_en.*`, `fields.h`, `cmp_wb_spike.py`) are intentionally absent; OoO-only additions: `cmp_ooo_spike.py`, `ooo-tests/`, `simple_testbenches/Makefile`. `verif/data/rv32ui-p-add.x` matches the other CPUs, but the Makefile default `MEM_PATH` stays `ooo-tests/ooo-smoke.x` because rv32ui-p-add needs branches.
- `make all` in `verif/scripts` **cannot build `pd` until Phase 1** (compile errors). Validated against the same scratch-fixed RTL: Verilator builds, sim runs to TIMEOUT, trace shows 2 dispatches then a permanent `fu_busy` stall (nothing writes back yet), and `cmp_ooo_spike.py` reports the missing writes. That is the expected Phase 0 baseline.
- Note: `individual-instructions/template-test.s` writes 0 to `tohost` in `pass:`, which makes spike hang; OoO tests must write 1.

---

## Phase 1 — Make the existing RTL elaborate and well-typed

Fixes only; no new features.

**`instr_status.v`**
- [x] 1.1 `reg [FW-1:0] fu_arr` → `FUW`.
- [x] 1.2 `num_instr <= … (done ? 1:0) …` → `done_ds`; delete the earlier `num_instr <= num_instr - 1` inside `if (wb_en)` (it is overridden by the later assignment anyway).
- [x] 1.3 `rs1_arr/rs2_arr/rd_arr` are `[DATAW-1:0]` → `[ADDRW-1:0]`.
- [x] 1.4 `num_instr` width `$clog2(6)=3` → `$clog2(NUM_BUFFER_ROWS+1)` so "full" is representable for any size.
- [x] 1.5 `initial` block uses `<=` → `=` (or drop it; reset covers it).
- [x] 1.6 `done_ds` is a module-level `reg` written with `=` in a clocked block → compute the free row combinationally (`ds_free_idx` priority encoder as a wire) and export it as `ds_ist_idx` (needed for D1).

**`func_unit_status.v`**
- [x] 1.7 Declare `output reg [FUW-1:0] iss_fu_id` (assigned but undeclared).
- [x] 1.8 `iss_row_index`, `iss_fu_id`, `iss_instr_found`, `iss_tag_found`, `issued_arr[i]` mix `=` and `<=` in one clocked block → split into a **combinational issue-select block** (`always @(*)` → `sel_valid`, `sel_idx`) and a **clocked block** using only `<=`.
- [x] 1.9 `if (issued[iss_row_index])` indexes the 1-bit output `issued` → `issued_arr` (block is redesigned in Phase 2 anyway).
- [x] 1.9a **Confirmed by `func_unit_status_tb`:** `iss_instr_found <= 0` (non-blocking default, ~line 143) overrides the later blocking `iss_instr_found = 1` in the same block, so **`iss_instr_found` never goes high** (same for `iss_fu_id`, `iss_tag_found`). Task 1.8's restructure fixes this; re-run `make` in `design/simple_testbenches` to confirm.
- [x] 1.10 ~~Guard dispatch writes with `ds_fu_id != NONE`~~ — dropped: `ds_en` already requires an assigned FU, so no extra check is needed.

**`pd.v`**
- [x] 1.11 `wire iss_rs1_data; wire iss_rs2_data;` are 1-bit and declared after use → `wire [DATAW-1:0]`, move to the Issue declarations.
- [x] 1.12 `iss_valid` is used (in the `instrStatus` port list) before it is declared → move the declaration up.
- [x] 1.13 Trailing comma after `.wb_data(wb_data),` in the `funcStatus` instance → remove; connect `.busy(fu_busy)` with a `wire [NUM_FU-1:0] fu_busy = 0;` placeholder until Phase 3.
- [x] 1.14 Connect `.iss_instr_found(...)` and `.iss_tag_found(...)` to declared wires.
- [x] 1.15 Fill in the `pd` header comment.
- [x] 1.15a `pd.v` passes `.NUM_REGS(NUM_REGS)` to `functional_unit_status`, which has no `NUM_REGS` parameter → remove it (elaboration error once the syntax error is fixed).
- [x] 1.16 Make `reg_status_table`'s default `NUM_LOAD_STORE` (2) consistent with the rest (1).

**`alu.v`** (D7, D7a)
- [x] 1.17 Remove the `MUL` localparam and the stale header text about `array_mult`, `multicyc_sel`, `mult_start_pulse`, `mult_hold`, `mult_busy`. Drop the unused `clock`/`reset` ports if nothing needs them. **Keep `DIV`/`DIVU`.**
- [x] 1.18 Update `alu.v`'s header comment op list to match (RV32I ops + `DIV`/`DIVU`; no multiply).

**`decoder.v`** (D7a)
- [x] 1.19 Narrow `is_mcm` to `MUL` only: `opcode == 0110011 && funct7 == 7'h01 && funct3 == 3'b000`. `DIV/DIVU` (`funct7 == 7'h01`, `funct3 = 100/101`) fall through to `ALU` (they already satisfy `is_alu`). No handling for `MULH*`/`REM*` (programs never contain them). (The FU-classification list in CLAUDE.md §3 was updated during Phase 1, before the "docs once" rule; Phase 9 re-checks it.)

**Done when:** `make lint` has no errors (warnings about unconnected EX/WB are fine); `make unit_tests` in `verif/scripts` passes all 3 TBs; `make all` in `verif/scripts` (default `ooo-smoke`) reaches TIMEOUT and the trace shows `[D]` lines until the FU slots fill (nothing completes yet — expected).

**Phase 1 as built (2026-11-15):**
- `make lint`: no errors (remaining warnings: unused fields/ports that Phases 2–3 consume, `dmemory`/`imemory` width/undriven from the shared modules, `initial`-value regs in `pd.v`).
- `make unit_tests`: 5/5 pass — added `decoder_tb.v` (MUL→MCM, DIV/DIVU→ALU, MULH*/REM*→NONE, all RV32I classes, x0 rules) and `alu_tb.v` (all selectors, DIV edge cases, old MUL selector returns 0). `func_unit_status_tb` now models the register file's one-edge read latency and checks operand capture (incl. back-to-back issue).
- `make all` (ooo-smoke): builds, runs to TIMEOUT; trace shows `[D] 0 …`, `[D] 1 …` (ist_idx now traced via `D_IST_IDX`), then `[S] fu_busy` because nothing writes back yet. `run_scripts.py --suite ooo`: lint PASS, unit PASS, benchmark FAIL (missing writes) — expected until Phase 4.
- Extra fixes made while touching the same code (beyond the listed tasks):
  - `func_unit_status`: register-file read data is captured one edge after the address is driven, into the row that was read (`rf_capture_valid`/`rf_capture_row`) — previously it was captured a cycle early into the wrong row. Dispatch clears the row's `rs*_fwd` flags (stale forwarded values were reused). `iss_tag_found` now means "some otherwise-ready row waits on a tag".
  - `pd`: `iss_valid` = `iss_instr_found` (one pulse per issue) instead of the sticky `issued` flag.
- Still open for Phase 2 (unchanged by design): no RF write→read bypass (a WB in the same cycle as an RF read returns the old value), row-index issue priority (not smallest PC), PC-keyed `instr_status`.

---

## Phase 2 — Instruction identity + a clean issue/read-operands handshake

**Files:** `instr_status.v`, `func_unit_status.v`, `pd.v`, new `min_pc_select.v`.

- [x] 2.1 **FU-ID constants.** ~~Shared `ooo_defs.vh` include~~ — dropped: `.vh` include files are not part of the repo convention. Each module that needs the FU ids (`NONE, BRANCH, MCM, LOAD, STORE, ALU, ALU_2`) declares its own `localparam` copy with the same values (as `verilog/` does for the ALU ops in `alu.v` and `control_signals.v`), with a comment naming the other modules that must match.
- [x] 2.2 **Key instr_status by `ist_idx` (D1).** At dispatch, write `ds_ist_idx` into the FU row. Replace the PC-match loops (`iss_pc`, `wb_pc`) with direct `iss_ist_idx` / `wb_ist_idx` indexing. PC stays stored (used for D2 priority and tracing). Add a combinational read port: given `iss_ist_idx`, output `opcode, funct3, funct7, imm, shamt, rd, pc` (the commented-out `iss_*` ports in `pd.v`). Stage field: `DS` on dispatch, `IS` on select, `EX` when it is issued to its FU (`iss_valid`), `WB` at writeback (the row's valid bit is cleared at the same time). `WB` is a real stage value and stays in the final design; it is not debug-only.
- [x] 2.3 **FU row additions** (`func_unit_status.v`): store `uses_rs1`, `uses_rs2`, `rd`, `writes_rd`, `ist_idx`, `pc` (already), `ops_read` (operands captured). Keep `rs*_tag`, `rs*_data`, `rs*_fwd`.
- [x] 2.4 **Issue pipeline (fixes CLAUDE.md §6 item 8):**
  - **Cycle N — select (comb):** among rows with `busy_arr && !issued && fu_ready[i] && rs1_tag==0 && rs2_tag==0` (+ D6 memory-order gating, added in 3.6), pick the **smallest PC** (D2) via `min_pc_select` (2.4a). Drive `iss_rs1/iss_rs2` to the RF combinationally from that row.
  - **Edge N→N+1:** RF registers its read data; FU status registers `iss_row_idx <= issue_sel_row`, `iss_valid <= iss_sel_valid`, sets `issued_arr[issue_sel_row]`.
  - **Cycle N+1 — read operands:** `op = rs_fwd ? rs_data_arr : (rf_bypass ? wb_data_q : rf_data)`. **RF bypass is required:** if a WB in cycle N wrote the register being read, the RF's registered output is stale, so register `wb_en && wb_writes_rd && wb_rd == src` and `wb_data` alongside the read. Drive the **issue signals** (`iss_valid` + `iss_*` data: fu_id, ist_idx, op1, op2, decoded fields) to the FU; set `ops_read`.
  - One issue per cycle; back-to-back issue must work (read stage of N+1 overlaps select of N+1).
- [x] 2.4a **`design/code/min_pc_select.v`** — reusable combinational selector: inputs `valid[N-1:0]` and `pc[N]` (flattened `N*DATAW` bus), outputs `min_pc_valid`, `min_pc_idx`, `min_pc_onehot`. Implement as a **balanced comparison tree** (6 rows → 3 → 2 → 1: 5 full-width 32-bit `<` comparators, 3 comparator levels deep), with invalid inputs losing every compare; ties are impossible under D2 but break toward the lower index. Parameterised on `N`, `DATAW`. Use full-width PCs — do **not** truncate to low bits: a 33-cycle `MUL` can stay in flight while many younger instructions dispatch and retire, so the PC distance between in-flight rows is not tightly bounded. Replaces the current first-found `for` loop / `done_is` flag in `func_unit_status.v`. Own unit TB `min_pc_select_tb.v` (random valid masks/PCs vs. a behavioural reference).
- [x] 2.5 Phase 2 fixes the table interfaces for the rest of the plan, so rewrite `instr_status_tb.v` / `func_unit_status_tb.v` against them **once** here (ist_idx keying, issue signals), plus new `min_pc_select_tb.v`. Unit-test in `func_unit_status_tb.v`: two independent rows issue on consecutive cycles with correct operands; a tagged row waits, then issues after a WB broadcast with the forwarded value; same-cycle WB + read of one register returns the new value; the smaller-PC ready row wins.

**Done when:** unit TBs pass; full sim shows `[I]` lines with correct operand values (still no writeback).

**Phase 2 as built (2026-11-22):**
- `make lint`: no errors. `make unit_tests`: 6/6 pass (`func_unit_status_tb` 120 checks, `instr_status_tb` 73, new `min_pc_select_tb` 11 900 incl. 2 000 random trials at N=6 and N=5). Both new TBs were confirmed to fail on mutated RTL (selector picking the larger PC; forwarding removed).
- Full sim: `ooo-smoke` shows `[I] 0 …` and `[I] 1 …` and then stalls on `fu_busy` (no WB yet). A scratch program (`add x5,x2,x2; lw x6,4(x2); sw x2,8(x2); ecall`) showed the right operands (sp = `0x01100000`) on every `[I]` line, and ECALL dispatched to `ALU_2`.
- FU ids: a `localparam` copy in `decoder.v`, `func_unit_status.v`, `pd.v` and `func_unit_status_tb.v` (no `.vh` file, see 2.1). The unit TBs' `CHECK`/`TB_FINISH` helper (`tb_common.vh` from Phase 0) was also inlined into each `*_tb.v` and the `.vh` deleted, so no `.vh` files remain.
- **Interfaces (final for the rest of the plan):**
  - `instr_status`: `iss_sel_valid/iss_sel_ist_idx` (stage IS), `iss_valid/iss_ist_idx` (stage EX + combinational read port `iss_{opcode,funct3,funct7,imm,shamt}`), `wb_en/wb_ist_idx` (clear). The read port does **not** return `rd`/`pc`: the issue signals take them from the FU row, which already has to store them for WAR/WB, so they only come from one place.
  - `functional_unit_status`: dispatch adds `ds_ist_idx, ds_uses_rs1/2, ds_writes_rd`. Select drives `iss_sel_valid, iss_sel_ist_idx, iss_rf_rs1/2` (RF addresses, combinational). The issue outputs are `iss_valid` + `iss_{fu_id,ist_idx,pc,rd,writes_rd,op1,op2}`; the FU-occupancy input is `fu_ready` (ready/valid; was `busy`, inverted). `wb_tag_clear` was renamed `wb_tag`. Removed: `iss_en`, `issued`, `iss_tag_found`, `iss_instr_found`, `iss_pc`, the RF capture registers, and the redundant `!busy_arr` dispatch guard / `wb_tag != NONE` guard.
  - `pd.v`: `wb_ist_idx` placeholder added to the `wb_*` bus. The `iss_*` issue signals are complete (FU row fields + instr_status fields) and unconsumed until Phase 3; `fu_ready` is an all-ones placeholder.
- **Operands go straight to the issue outputs.** The FU row keeps only forwarded values (`rs*_fwd_data_arr`); the RF value is not stored in the row.
- **`ops_read` = `issued_arr`.** The bit is set at the select edge, the same edge at which the RF latches the operands. Phase 4's WAR check (4.2) uses `!issued_arr[j]`.
- **No RF write→read bypass (deviation from 2.4).** A writeback in cycle N cannot be the producer of a source of the row selected in N, because that row would still hold the producer's tag. A dispatch whose producer writes back that cycle gets tag 0 and is selected after the RF write. The only same-cycle writer left is a younger WAR writer, which D4 holds at WB until the reader has issued; a bypass would return the wrong (new) value in that case. `func_unit_status_tb` case C checks the masked-dispatch timing instead of a bypass.
- **Notes for later phases:**
  - 4.2: a source whose value was captured from a broadcast (`rs*_fwd_arr`) no longer reads the RF, so the WAR term can also require `!rs*_fwd_arr[j]`. That removes needless WB stalls; it is optional.
  - 3.8: under D3 a row is reserved dispatch→WB and its FU only ever runs that row's instruction, so `fu_ready[i]` is always 1 for a row that has not issued. The `fu_ready[i]` issue term only matters if Phase 10.1 frees FUs before WB.

---

## Phase 3 — Execute stage (functional units)

Each FU has its own file (see ground rules): `alu.v` (ALU FU, merged into the existing ALU), `array_mult.v` (MCM FU, merged into the existing multiplier), `load.v`, `store.v` (new; both use `dmemory.v`, which stays plain data memory) and `branch_comp.v` (branch FU, merged into the existing comparator). Control decode is in `control_signals.v` (Execute controls for the issuing instruction; Branch controls for the branch FU's compare-cycle instruction; Writeback controls for the instruction writing back). Common FU interface (as built; the result's `ist_idx`/`rd`/`writes_rd`/`pc` are not carried by the FU — WB reads them from the FU's `func_unit_status` row, which holds them until WB):

```verilog
input             clock, reset,
// issue -> FU (ready/valid); pd.v drives ex_valid = fu_iss_valid[id-1] (iss_valid && iss_fu_id == id)
input             ex_valid,       // the issuing instruction is handed to this FU (its issue cycle)
input  [..]       operands,       // idata1/idata2 (pd.v a_sel/b_sel mux), plus per FU: alu_sel; op_a/op_b (MCM);
                                  //   pc, funct3, store_data (store); rs1_data/rs2_data, opcode, funct3 (branch)
output            fu_ready,       // FU can accept an instruction (feeds func_unit_status.fu_ready)
// FU -> WB (ready/valid)
output reg        result_valid,   // result computed, waiting for WB
output reg [31:0] result,         // branch: taken + target instead
input             wb_ready        // WB takes this FU's result this cycle (WB grant)
```

**Stage timing.** The **issue stage** is the select cycle: the row is chosen and the register file is read (the RF registers the operands at its end). In the next cycle the operands reach the FU (`ex_valid`, `instr_status` stage = EX): **that cycle is the FU's first EX cycle** — an FU that receives an instruction is executing it. **ALU: one EX cycle** (`result_valid` from the cycle after it); **MCM:** latches its operands in its first EX cycle and accumulates in the following ones (34 cycles to `result_valid`); **load, store and branch: two EX cycles**, EX 1 being the cycle they receive the instruction — EX 1: address/target adder on `idata1 + idata2`, EX 2: memory access (load/store) or compare (branch) — with `result_valid` from the cycle after EX 2.

- [x] 3.1 **`control_signals.v`** (adapted from `verilog/design/code/control_signals.v`, same structure and encodings). **Execute** controls from the issuing instruction (`iss_opcode/funct3/funct7`): `alu_sel`, `a_sel` (`REG`/`PC`: PC for branch, AUIPC, JAL), `b_sel` (`REG`/`IMM`: rs2 only for R-type). **Branch** controls from the instruction in the branch FU's compare cycle (`cmp_opcode/cmp_funct3`, `br_eq`/`br_lt`): `br_un`, `br_taken`, `pc_sel` — the scalar logic (BEQ/BNE/BLT/BGE/BLTU/BGEU; JAL/JALR always taken); `pc_sel` is for the Phase 6 redirect and not connected. **Writeback** controls from the instruction writing back (`wb_opcode` from `instr_status`'s writeback read port, `wb_rd`): `reg_wen`, `wb_sel` (`WB_MEM`/`WB_ALU`/`WB_PC4`), identical to the scalar logic; consumed in Phase 4. **ECALL → ADD** (`a_sel`=REG → x0, `b_sel`=IMM → 0; D8). **No multiply mapping** (D7); **`DIV/DIVU`** map to the ALU divide selectors (D7a). Not carried over from the scalar file: XM/MW pipeline registers (each stage's instruction is given directly), MX/WX bypass selects (the scoreboard forwards through tags), `mem_rw` (the store FU writes for every instruction it receives). `pd.v` does the ALU input mux (`alu_in1/alu_in2` from `a_sel/b_sel`) like the scalar `pd.v`; the mux feeds the ALUs and the load/store/branch address adders.
- [x] 3.2 **`alu.v` = ALU FU** ×2 (FU IDs 5, 6): **one EX cycle** — the cycle it receives the instruction (`ex_valid`); the scalar operation `case` runs on `idata1`/`idata2`/`alu_sel` and the result is registered at its end. Handles RV32I R/I-type, LUI (pass imm), AUIPC (pc + imm), ECALL (ADD of zeros, result discarded: `writes_rd = 0`; D8), and **`DIV/DIVU` (D7a)**. Never receives a multiply (the decoder sends `MUL` to MCM).
- [x] 3.3 **`array_mult.v` = MCM FU** (FU ID 2) — **the only multiply path (D7):** adapted from `verilog/design/code/array_mult.v` (same shift-and-add algorithm, operands `op_a`/`op_b`). Handles **`MUL` only** (low 32 bits). Starts on `ex_valid` and raises `result_valid` with the product when the last bit is done (34 cycles from the issue cycle). **No divide logic in MCM (D7a).**
- [x] 3.4 **`load.v` = load FU** (FU ID 3): **EX 1** (the cycle it receives the instruction) — address adder `idata1 + idata2` (rs1 + imm), registered; **EX 2** — read `dmemory` at that address, byte/half select + sign/zero extension by `funct3` (LB/LH/LW/LBU/LHU, logic copied from the scalar core's `pd.v`), registered at the end of the cycle.
- [x] 3.5 **`store.v` = store FU** (FU ID 4) — **writes in EX (D6):** **EX 1** (the cycle it receives the instruction) — address adder `idata1 + idata2`, registered with `store_data` (rs2), size and PC; **EX 2** — `w_en=1`, `w_address`, `w_data_in`, `w_access_size`. The write lands at the end of EX 2, so the data is in memory by WB. Then `result_valid=1` with `writes_rd=0`; WB only releases state.
- [x] 3.6 **Memory ordering at issue (D6):** in the issue select, block a LOAD row while the STORE row is reserved with a smaller PC and has not executed; block the STORE row while the LOAD row is reserved with a smaller PC and has not executed. `issued_arr` is the "executed" bit (load and store have the same timing, so the older one reaches memory first).
- [x] 3.7 **`dmemory.v` forwarding.** Its store→load forward uses `w_pc < r_pc`. Under 3.6 a load and an older store are never in EX together (one issue/cycle, older one executes first), so the forward path is never used. Left as is; recorded under D6 that the PC compare is only valid under the D2 assumption; CLAUDE.md picks it up in Phase 9.
- [x] 3.8 **Wire up in `pd.v`:** route `iss_valid` + `iss_*` to the FU whose ID matches (`fu_iss_valid[id-1] = iss_valid && iss_fu_id == id`, connected to the FU's `ex_valid`); build `fu_ready[NUM_FU-1:0]` from the FUs (bit `id-1`) and connect it to `functional_unit_status.fu_ready`.
- [x] 3.9 Unit TBs: `array_mult_tb` (latency + results incl. negative operands), `alu_tb` (all selectors, DIV/DIVU edge cases: divide by zero, `INT_MIN / -1`), `control_signals_tb` (all Execute, Branch and Writeback controls), `load_tb` (2 EX cycles, all 5 widths), `store_tb` (2 EX cycles, sb/sh/sw, data visible the cycle after EX 2), `branch_comp_tb` (2 EX cycles, every B-type taken/not taken, JAL, JALR) — `load_tb`/`store_tb` use `dmemory.v`, `branch_comp_tb` uses `control_signals.v`.
- [x] 3.10 **`branch_comp.v` = branch FU** (FU ID 1; one file: the scalar comparator plus the FU logic) — brought forward from Phase 6 (task 6.2), **set-up only**: **EX 1** (the cycle it receives the instruction) — its own adder computes the target `target_in1 + target_in2` (pc + imm for B/JAL, rs1 + imm for JALR via `a_sel`/`b_sel`; bit 0 cleared for JALR), registered; **EX 2** — the scalar compare (`br_eq`/`br_lt`, `br_un` from `control_signals`) on the registered rs1/rs2 (`idata1`/`idata2`, the scalar port meaning) and `control_signals` returns `br_taken`; `taken` and `target` are registered (`result_valid`). JAL/JALR's rd = pc + 4 is written through `writeback.v`'s `WB_PC4` in Phase 4 (as in the scalar core). **Not done yet (Phase 6):** using the outcome — fetch redirect, flush, stall.

**Done when:** all FUs lint clean, unit TBs pass, and full sim shows correct `[X]` results (still no writeback).

**Phase 3 as built (2026-11-22; restructured the same day, see status log):**
- `make lint`: no errors (remaining `pd.v` warnings are the WB-side signals Phase 4 consumes: `fu_result*`, `iss_rd`, `iss_writes_rd`, `wb_pc`, `reg_wen`, `wb_sel`, plus `uses_rs*` for 4.2, and `pc_sel`/`branch_outcome_taken` for Phase 6). `make unit_tests`: 11/11 pass — `alu_tb` (137 checks), `array_mult_tb` (361), `control_signals_tb` (151), `load_tb` (135), `store_tb` (68), `branch_comp_tb` (169); `func_unit_status_tb` has D6 cases G1–G3 (176). Mutation check — each caught by the matching TB: dropping the D6 gate, LB sign extension, finishing the MUL early, the ALU result appearing a cycle late, SRAI decoded as SRL, the `b_sel` rule, ECALL → ADD, x0 write suppression, BGE condition, a load/store/branch finishing a cycle early or its adder ignoring an operand, the store writing rs1, JALR not clearing bit 0, `br_un` not connected.
- Full sim: `ooo-smoke` shows `[I] 0 … @4`, `[X] 0 … 5 00000005 @5` (EX @4) and `[X] 1 … 6 00000007 @6`, then stalls (no WB). Scratch program 1 (`addi x1,x2,3; auipc x5,1; mul x6,x2,x0; sw x2,-8(x2); lw x7,-8(x2); ecall`): the right `[X]` for every FU; the store's EX 1 @7, it wrote memory @8 (`[M] 0100000c 010ffff8 4 01100000`), done @9; the load's EX 1 @8 (D6: after the store), it read memory @9 (after the write), valid @10 (`0x01100000`); the MUL (issued @6) completed @40 after the younger store and load — out-of-order completion. Scratch program 2 (`addi x1,x2,3; bne x2,x0,skip; …`): the branch's EX 1 (target) @5, compare @6, outcome @7 with target `0x0100000c` (taken); further dispatch waits on the `br_busy` drain placeholder (D5).
- **`dmemory.v`** is plain data memory; its internal offset adder (`r_offset`/`w_offset` ports) was removed because the load/store FUs compute the effective address. Its header describes the combinational read (it said "registered").
- **Control decode in `control_signals.v`** (instance `ctrl` in `pd.v`); `pd.v` muxes `alu_in1`/`alu_in2` from `a_sel`/`b_sel`. `instr_status` gained the writeback read port `wb_opcode` (opcode of row `wb_ist_idx`). `iss_shamt` is not used: the decoder already puts the shift amount in `imm` for I-type shifts.
- **Matching `verilog/`:** `alu.v` is the scalar file with its MUL/`array_mult` path removed (D7) and the FU handshake added (`ex_valid`, `fu_ready`, `result_valid`, `result`, `wb_ready`) — `idata1`/`idata2`/`alu_sel`, the operation `case` and `mask` are unchanged. `array_mult.v` is the scalar file with `ex_valid`/`fu_ready`/`result_valid`/`wb_ready` in place of `start_pulse`/`hold`/`busy` outputs (`op_a`/`op_b`, `go`, `busy`, the algorithm unchanged) and no hold/abort path (no squash yet, Phase 6). `branch_comp.v` is the scalar comparator (`br_un`/`br_eq`/`br_lt`, `idata1`/`idata2` = compared values) with the FU's target adder, two EX cycles and handshake added. `decoder.v` gained only the OoO outputs (`uses_rs*`, `writes_rd`, `fu_id`).
- **`pd.v`:** instances `alu1`, `alu2`, `mcm` (`array_mult`), `load_unit`, `store_unit`, `branch_unit` (`branch_comp`), `dmem`, `ctrl`. Vectors `fu_iss_valid`, `fu_ready`, `fu_result_valid`, `fu_result` (flattened, FU id i+1 at `[i*DATAW +: DATAW]`; the branch slot carries the target PC, shown in `[X]`), `fu_wb_ready` (all-zero placeholder until Phase 4); `dmem_r_*` / `dmem_w_*` wires between the FUs and `dmemory`; `br_cmp_opcode/br_cmp_funct3`, `br_un/br_eq/br_lt/br_taken` between `branch_unit` and `ctrl`; `branch_outcome_taken` and `pc_sel` unused until Phase 6.
- **3.6:** gate `load_waits_for_store` / `store_waits_for_load` in `func_unit_status`, one shared 32-bit PC compare. With both memory FUs taking 2 EX cycles, a row selected in N accesses memory in N+2 and the younger one in N+3 or later.
- **3.7:** `dmemory`'s `w_pc < r_pc` forward is never used; noted in `dmemory.v` and under D6.
- **Trace:** `[M]` comes from the dmemory write port (`dmem_w_*`, the store's EX 2). `[X]` is indexed per FU (`X_NUM_FU`, `X_VALID(i)`, … in `signals.h`); `trace_dump.h` loops over the FUs and prints a line for each FU in the first cycle its `result_valid` is high, so several FUs can complete in one cycle.
- **ALU EX cycle:** the cycle the ALU receives the instruction (`ex_valid`) is its EX cycle; no extra input register stage (an `exec_*` stage was added and removed the same day).

---

## Phase 4 — Writeback stage

Writeback select goes into the existing `design/code/writeback.v` (same file name as in `verilog/`; its old result-source mux is not needed because each FU produces final data), instantiated in `pd.v`.

- [x] 4.1 **Candidates:** `wb_candidate[i] = result_valid[i] && !war_block[i]`.
- [x] 4.2 **WAR (D4)** computed in `func_unit_status` (it owns the source fields): for FU `i` with `writes_rd`, `war_block[i] = OR over rows j≠i of (busy_arr[j] && !ops_read[j] && ((uses_rs1[j] && rs1[j]==rd_i && rs1_tag[j]==0) || (uses_rs2[j] && rs2[j]==rd_i && rs2_tag[j]==0)))`. Export `war_block[NUM_FU-1:0]`.
- [x] 4.3 **Select** the candidate with the **smallest PC** (D2) using a second `min_pc_select` instance (2.4a); its `min_pc_onehot` is `wb_ready[NUM_FU-1:0]` (one FU's result is taken per cycle).
- [x] 4.4 **Drive the `wb_*` bus** (replace the constant assigns in `pd.v`): `wb_en`, `wb_tag` (= ID of the FU whose `wb_ready` is high), `wb_data` from the existing `writeback.v` mux exactly as in the scalar core (`wb_sel` from `control_signals`: `mem` = load FU result, `alu` = the granted FU's `fu_result`, `pc4` = `wb_pc + 4`), `wb_rd`, `wb_writes_rd` (= `control_signals.reg_wen`), `wb_ist_idx` (also drives `instr_status.wb_opcode` for `control_signals`), `wb_pc` (trace, D2, PC+4).
- [x] 4.5 **Clear state on WB:** RF write (`wb_en && wb_writes_rd`; x0 excluded by `reg_wen`); `reg_status_table` clear of `wb_rd`; `instr_status` row by `wb_ist_idx`; FU row free + tag broadcast (existing `func_unit_status` logic); FU `result_valid` cleared by its `wb_ready`. Non-writing instructions (store, ecall) still release everything.
- [x] 4.6 **Same-cycle dispatch vs WB:** keep the `ds_rs*_tag` masking in `pd.v` (a dispatching instruction whose producer writes back this cycle gets tag 0 and reads the RF later — verify in a TB that the RF already holds the value by its issue, and comment why). A WAW-stalled instruction must dispatch the cycle after its blocker's WB.
- [x] 4.7 **Deadlock check:** with WAR blocking, confirm the blocked reader can always issue (its own tags only depend on other producers that are not WAR-blocked by it). Add a sim watchdog: `$error` if no dispatch/issue/WB happens for N cycles while tables are non-empty.

**Done when:** the five stages are all connected; full sim of a branch-free program shows `[F] [D] [I] [X] [W]` for every instruction and `cmp_ooo_spike.py` passes on it.

**Phase 4 as built (2026-11-22):**
- **`writeback.v` = the writeback stage** (as this section says): the scalar data mux (`alu`/`mem`/`pc4` by `wb_sel`, header and `assign` kept) plus the writeback select — `wb_candidate = fu_result_valid & ~war_block`, smallest PC via a second `min_pc_select` (`wb_select`), outputs `wb_en`, `wb_tag` (= row + 1), one-hot `fu_wb_ready`, `wb_pc`, `wb_data`. `alu` = the granted FU's `fu_result`, `mem` = the load FU's result, `pc4` = `wb_pc + 4`.
- **`func_unit_status.v`** provides the select's inputs: `war_block` (4.2, below), `fu_pc` (each row's PC, flattened), and a writeback read port `wb_rd` / `wb_ist_idx` for row `wb_tag-1`. The broadcast/row release still use the `wb_en`/`wb_tag`/`wb_data` inputs.
- **WAR (4.2):** `war_block[i] = writes_rd[i] && OR over j≠i of (busy[j] && !issued[j] && ((uses_rs1[j] && rs1[j]==rd[i] && rs1_tag[j]==NONE && !rs1_fwd[j]) || (same for rs2)))`. The `!rs*_fwd` term (noted in Phase 2) is included: a source captured from a broadcast does not read the RF. `issued_arr` is set at the select edge, when the RF latches the operands, so a writer granted in the reader's issue cycle writes the RF one edge after the read.
- **`pd.v`:** `wb_*` placeholders replaced: `wb_en`, `wb_tag`, `wb_pc`, `wb_data`, `fu_wb_ready` from `writeback` (instance `wb`); `wb_rd`, `wb_ist_idx` from `funcStatus`; `wb_writes_rd = control_signals.reg_wen` (from `instr_status.wb_opcode` + `wb_rd`). RF write, `reg_status` clear, `instr_status` clear, `br_busy` clear were already wired to these. Comment added on the dispatch-side tag masking (4.6).
- **`min_pc_select.v`:** keeps the Phase 2 structure and names (`node_valid`/`node_pc`/`node_idx`, `leaf` and `cmp` generate loops), now as one array element per node (`node_pc[2*g]` instead of bit-slices) for readability. The Verilator build reported the node signals as circular logic (UNOPTFLAT, a false positive present since Phase 2); it is switched off with `lint_off UNOPTFLAT` around the three declarations, with a comment. Same logic; `min_pc_select_tb` unchanged and passing.
- **4.7 deadlock:** every wait points to an **older** instruction: a tag waits on an older producer (in-order dispatch), and a WAR block on writer i comes from a reader older than i (D4). So the oldest instruction in flight has no pending tag (its producers already wrote back) and cannot be WAR-blocked (no older reader exists); it issues, executes and writes back, and by induction everything does. The planned `$error` watchdog was **not added** (AGENTS.md: no simulation assertions for guaranteed conditions); a hang shows up as TIMEOUT plus missing writes in `cmp_ooo_spike.py`.
- **Program end (like `verilog/` and `verilog_ss/`):** runs end at TIMEOUT (`SIM_DONE` not defined). The core keeps fetching past the final `ecall` (D8; e.g. `ooo-smoke`'s `.data` word `0xdeadbeef` decodes as `jal t4` and writes x29). `cmp_ooo_spike.py` ignores core writes past the end of spike's sequence — per register and for stores — when their PC lies above every PC spike executed (the scalar compare truncates to spike's length); a trailing write from inside the program still fails ("extra in core").
- **Checks:** `make lint` no errors; no UNOPTFLAT in the Verilator build. `make unit_tests` 12/12 — new `writeback_tb` (23 checks: select, WAR skip, smallest PC in a higher row, scalar mux incl. PC+4), `func_unit_status_tb` + WAR cases H1–H4 and the read port (189). Mutation check: ignoring `war_block`, dropping the `!rs*_fwd` or `!issued` WAR terms, PC+4 without the +4 — each caught. `run_scripts.py --suite ooo`: lint, unit, benchmarks PASS (`ooo-smoke`: 20 reg writes, 2 stores). Scratch program `wb-check` (MUL feeding an add that reads an old x5, a younger `addi x5` = WAR, two writes to x6 = WAW, store→load) passes against spike; trace: the `addi x5` result is ready @10 but writes back @44, the cycle the add issues with the old x5; the second `addi x6` dispatches @49, the cycle after the first x6 writeback @48; the MUL writes back @42 after younger instructions.
- **Test-writing note (for Phase 5):** spike's boot code leaves some registers non-zero (e.g. x5 = `0x01000000`, it jumps to the program through t0) while the core's register file starts at 0 (x2 = sp in both). Directed tests must write a register before reading it.

---

## Phase 5 — Straight-line integration tests (`rv32-benchmarks/ooo-tests/`)

All tests here are **branch-free** and end with `ecall` (D5, D8), and **write every register before reading it** (spike's boot code leaves e.g. x5 non-zero; the core starts at 0 except sp). Each `.s` has a header comment stating the expected OoO behaviour. Check correctness with `cmp_ooo_spike.py` **and** the expected event order in the trace.

- [x] 5.1 `ooo-alu-basic.s`: every RV32I ALU/imm op + LUI/AUIPC (straight-line rewrite of the rv32ui ALU tests' arithmetic).
- [x] 5.2 `ooo-mul-overlap.s`: `mul` then independent `add`s → adds write back before the mul.
- [x] 5.3 `ooo-mcm.s`: mul with negative/zero/large operands; div/divu (on the ALUs) with divide-by-zero and overflow cases, interleaved with a mul to show divides finishing before it.
- [x] 5.4 `ooo-raw-chain.s`: dependency chain through both ALUs and the MCM.
- [x] 5.5 `ooo-waw.s`: two writers to one `rd` → second stalls at dispatch until the first WBs.
- [x] 5.6 `ooo-war.s`: slow producer feeds an older reader of `rX`; a younger fast op writes `rX` → its WB waits until the reader reads operands.
- [x] 5.7 `ooo-fu-full.s`: three independent ALU ops → third stalls (2 ALUs).
- [x] 5.8 `ooo-buffer-full.s`: >6 in flight → buffer-full stall.
- [x] 5.9 `ooo-mem.s`: sw/lw, sb/lbu, sh/lh, store then load same address, load then store same address, sb then lw (partial overlap) — checks D6 ordering and EX-stage store timing.
- [x] 5.10 `ooo-x0.s`: writes to x0 never change the RF or reg_status.
- [x] 5.11 `verilog_ooo/run_scripts.py` exists (lint → unit TBs → `verif/scripts/run_benchmarks_parallel.py` with `cmp_ooo_spike.py`; `--suite ooo` for `ooo-tests/`). Done early, during the layout alignment.

**Done when:** all of 5.1–5.10 pass via `run_scripts.py`; the 5.2 trace shows out-of-order completion. Record cycles per test in the status log.

**Phase 5 as built (2026-11-29):**
- **Tests:** `ooo-alu-basic`, `ooo-mul-overlap`, `ooo-mcm`, `ooo-raw-chain`, `ooo-waw`, `ooo-war`, `ooo-fu-full`, `ooo-buffer-full`, `ooo-mem`, `ooo-x0` in `rv32-benchmarks/ooo-tests/`; each header states the expected OoO behaviour. All branch-free (`make check_branch_free`), every register written before it is read.
- **Checks:** `run_scripts.py --suite ooo`: lint, 12/12 unit TBs, 11/11 benchmarks PASS against spike (`TIMEOUT` 2000 is enough for all of them). The expected event order in each header was checked on the traces: 5.2 x4..x8 write back @10–22, the MUL @42 (out-of-order completion), `add x9` dispatches with the MCM tag; 5.3 every MUL on FU 2, the next MUL dispatches the cycle after the previous MUL's WB, every DIV/DIVU on an ALU and done before the MUL above it; 5.4 every consumer carries its producer's tag and issues with the broadcast value; 5.5 the second writer stalls `waw` and dispatches the cycle after the first writer's WB (MUL, load and ALU first writers); 5.6 `addi x7` done @14 is held to @48, the cycle the older `add` issues (x6 = 142), and the store-data case stores the old x9; 5.7 the third ALU op / second MUL / second load / second store stall `fu_busy` and dispatch the cycle after the blocker's WB; 5.9 memory RAW (load issues after the older store, `[M]` before the load's `[X]`) and memory WAR (store issues after the older load, which reads the old word); 5.10 x0 writes all `we=0`, readers of x0 get tag 0, no WAW stall for x0 writers, `add x3, x0, x1` writes back before `mul x0`.
- **5.8 finding — buffer-full is unreachable without a branch:** every `instr_status` row belongs to a reserved FU row (both are held dispatch → WB) and there are 6 rows for 6 FUs, one of which is the branch FU. Branch-free code has at most 5 instructions in flight, so `buf_full` never rises; the test checks maximum occupancy instead (5 in flight, 5 distinct rows, the next ALU op stalls `fu_busy`, never `buf_full`). A real buffer-full case needs a branch in flight (Phase 6, task 6.5) or more FU rows than buffer rows.
- **5.6 test-writing note:** a reader whose old source is still in flight at its dispatch gets a tag and takes the value from the writeback broadcast (`rs*_fwd`), so no WAR hold happens (correct, D4 + Phase 4 `!rs*_fwd` term). WAR tests must have the old value already in the RF when the reader dispatches.

---

## Phase 6 — Branching (design, then implement)

Starts only after Phase 5 is green. The current `br_busy` drain is a placeholder (D5) and may be replaced.

- [x] 6.1 **Design first.** Decided 2026-11-29: D5 (drain, no prediction), D9 (resolve in the branch FU, redirect), D6 (dispatch-order bit replaces the PC compare), D2 (smallest PC stays as a priority rule only), D1 unchanged. Write the chosen scoreboard branching strategy into §1 of this file (update D2/D5/D6, add a decision row) before writing RTL; CLAUDE.md is updated from it in Phase 9. It must answer:
  - Where a branch resolves (branch FU completion vs. WB) and how fetch is redirected.
  - Whether dispatch continues past an unresolved branch (prediction) or drains (current placeholder).
  - If it continues: how wrong-path instructions are squashed and how their FU rows, instr_status rows, reg_status entries, and pending tags are released/restored; and how stores are prevented from writing memory in EX on the wrong path (D6 writes in EX!).
  - Whether smallest-PC priority (D2) and PC-based memory ordering (D6) still equal program order (they don't once instructions from two loop iterations can be in flight) — and what replaces them in hardware (**not** seq numbers, per D1).
- [x] 6.2 **Done early as task 3.10** (set-up: target adder + taken; outcome not used yet). Original task: **branch FU** (FU ID 1, now `branch_comp.v`). It **contains its own adder** to calculate the new PC to branch to: target = (`a_sel`: `pc` for B/JAL, `rs1` for JALR) + `imm` (`b_sel` = IMM), `& ~1` for JALR. Compare for B-type with `branch_comp.v` (unchanged role, same file name as in `verilog/`). Outputs `taken`, `target`. JAL/JALR write `pc+4` through `writeback.v`'s `WB_PC4` (as in the scalar core), so the branch FU needs no register result. Add the scalar branch controls (`br_un`, `br_taken`, `pc_sel`) to `control_signals.v`. Hook into `fu_ready`, the issue signals (`iss_valid`/`iss_*`), WB (`result_valid`/`wb_ready`).
- [x] 6.3 Redirect (uses `branch_outcome_taken`/target and `control_signals.pc_sel`): update `f_pc`, invalidate `f_valid`/`d_valid`, drop the stale imem read the cycle after redirect.
- [x] 6.4 ~~Implement the squash/recovery logic from 6.1 (if any).~~ — not needed: no speculation (D5), nothing is dispatched past an unresolved branch.
- [x] 6.5 Directed tests in `ooo-tests/`: taken/not-taken for each B-type, `jal`, `jalr`, a tight loop (same PC in flight repeatedly if the strategy allows it), a branch depending on a slow `mul`, a store just after a branch.

**Done when:** 6.5 passes, plus all Phase 5 tests still pass.

**Phase 6 as built (2026-11-29):**
- **Redirect (6.3, D9) in `pd.v`:** `br_resolve = br_busy && fu_result_valid[BRANCH-1]` (first cycle of the branch FU's registered outcome), `br_redirect = br_resolve && branch_outcome_taken`, `br_target` = the branch FU's result. `br_busy` is cleared by `br_resolve` (no longer by the branch's writeback). On `br_redirect` the imem address is muxed to `br_target` and enabled in the resolve cycle (`f_resolved_pc`, `f_imem_enable = !ds_stall || br_redirect`), fetch holds the target and `f_pc` = target + 4, and `d_valid` is cleared. Timing: taken → target dispatches 2 cycles after the resolve cycle; not taken → fall-through dispatches the next cycle. `control_signals.pc_sel` stays unconnected (compare-cycle signal; the redirect uses the registered outcome). No squash logic (6.4, D5).
- **D6 dispatch-order bit in `func_unit_status.v`:** `store_older_than_load` written at dispatch (load: `<= busy_arr[STORE-1]`, store: `<= !busy_arr[LOAD-1]`) replaces the PC compare. `func_unit_status_tb` + G4/G5 (older access has the larger PC, as across loop iterations): 235 checks; with the old PC compare G4 fails.
- **Trace:** new `[B] pc taken target` event (branch resolved, `B_*` macros in `signals.h`). `[W]` and `[M]` carry a trailing `ist_idx` (`W_IST_IDX` = `wb_ist_idx`, `M_IST_IDX` = the store row's `ist_idx`) linking each to its `[D]`; the scalar `[W]` fields stay first.
- **`cmp_ooo_spike.py` program end by dispatch order:** with the redirect working, the core past the final `ecall` executes `.data` words that decode as jumps (e.g. `0xdeadbeef` = `jal x29`) and can jump back into the program at odd PCs, so the old rule (past end = PC above every PC spike executed) failed 5 benchmarks. The end is now the core's k-th dispatch of spike's last recorded instruction (the tohost store; k = spike's executions of that PC); events of instructions dispatched after it are ignored, every event dispatched up to it must match exactly (no PC heuristic; stricter than before).
- **Tests (6.5):** `ooo-branch-btype` (each B-type taken + not taken, poison writes to x31 in every taken shadow), `ooo-jal-jalr` (JAL/JALR call/return, odd JALR offset, rd == rs1, link readers; a jump whose writeback is WAR-held: target-path reader of the link waits on the BRANCH tag, next jump waits `fu_busy` for the branch FU row), `ooo-loop` (countdown loop, same PC in flight again; MUL accumulator across iterations, WAW-ordered), `ooo-branch-mul` (branches on a MUL result, taken / not taken; all 6 FU and instr_status rows in use → `[S] buf_full`, the case 5.8 could not reach), `ooo-store-after-branch` (stores in taken shadows never dispatch, no `[M]`), `ooo-loop-mem` (next iteration's smaller-PC load waits for the previous iteration's store; WAR-held store data). Expected event order checked on the traces (scratch checker), all as in the headers.
- **Mutation checks:** D6 by PC → `ooo-loop-mem` fails; no `d_valid` flush on redirect → all six branch tests fail.
- **Checks:** `python3 run_scripts.py` (all suites): lint no errors, 12/12 unit TBs, **76/76 benchmarks PASS** — `ooo-tests` (17), and the unmodified `individual-instructions` (incl. all branch/jump tests), `simple-programs` (10) and `superscalar-tests` (8). Phase 5 event-order checks still pass.
- **Left for Phase 9:** `ooo-tests/Makefile` `check_branch_free` now fails on the branch tests (task 9.5); `CLAUDE.md`/READMEs describe the trace format and `cmp_ooo_spike.py` end rule (9.1, 9.2).

---

## Phase 7 — Full benchmark suites

- [x] 7.1 Run all `rv32-benchmarks/individual-instructions` (incl. `-WARN` load/store tests, `mul`, `div`, `divu`) through `run_scripts.py`.
- [x] 7.2 Run all `simple-programs` (`SimpleAdd`, `SimpleIf`, `Swap`, `SumArray`, `Fibonacci`, `fact-short`, `gcd`, `BubbleSort`, `CheckVowel`).
- [x] 7.3 Report IPC per program (in the run output, not in this file). ~~Compare with the scalar core's cycle counts~~ — moved to Phase 11: `verilog/` and `verilog_ss/` do not record IPC yet.

**Done when:** all pass.

**Phase 7 as built (2026-11-29):**
- **Result:** `python3 run_scripts.py` and `make run_all_benchmarks` (all suites): **76/76 PASS** against spike, existing benchmarks unmodified — `individual-instructions` 41, `simple-programs` 10, `superscalar-tests` 8, `ooo-tests` 17.
- **Fibonacci "failure" = TIMEOUT:** it needs 3329 cycles; the OoO Makefile default was `TIMEOUT ?= 2000` (cut at cycle ~2000 → "missing in core"). Default raised to **50000**, the same as `verilog/` and `verilog_ss/` (and `run_scripts.py`). `cmp_ooo_spike.py` now says so: when the core never dispatched the program's last instruction it prints, first, "hint: ... the simulation stopped before the program end - raise TIMEOUT".
- **IPC (7.3):** `cmp_ooo_spike.py` reports `IPC <ipc> (<instr> instr / <cycles> cycles)` on the PASS line and in the diff report — instructions = all dispatched instructions (incl. NONE no-ops) up to and including the program-end instruction (= the program's dynamic instruction count: in-order dispatch, no wrong path); cycles = cycle of their last writeback (cycle 0 = first cycle after reset). `run_benchmarks_parallel.py` prints the **average IPC per suite and over all benchmarks** in its summary. Instruction counts match spike's dynamic instruction counts.
- **Observation (for Phase 10.1):** IPC stays below 0.5 even for ALU-only code because an FU row is reserved from dispatch to writeback (~4 cycles for a 1-cycle ALU op) and there are two ALU rows; freeing the FU at completion (10.1) is the main lever.

---

## Phase 8 — Exact per-instruction compare (trace-derived sequence numbers)

Replaces the original plan (port the `hw/ooo_spike` seq numbers into the RTL behind an `ifdef`, plus a lint guard). Decided 2026-11-29: not needed in hardware. Dispatch is in order and never on a wrong path (D5), so the k-th `[D]` line (rows and NONE no-ops) is the k-th instruction of the program, and every `[W]`/`[M]` already links to its `[D]` through its trailing `ist_idx` (Phase 6). That dispatch number is the sequence number. **No RTL change; the existing checks (a)–(c) stay.**

- [x] 8.1 `spike_trace_gen.py`: number every spike commit from `_start` (incl. instructions with no write) and append that commit number to each recorded line (`<pc> <rd> <value> <n>`, `S <pc> <addr> <size> <data> <n>`).
- [x] 8.2 `cmp_ooo_spike.py`: new check **(d) exact per-instruction match** — every in-program core write (`[W]` with a register write, `[M]`) must equal the spike event with the same number (dispatch number = commit number: same pc, rd/value or addr/size/data), and every spike event must be matched by exactly one core event. Report the first mismatch in program order ("instruction #n at pc …"). Kept alongside (a) per-register sequences, (b) final values, (c) store order.
- [x] 8.3 Check that (d) catches what (a)–(c) catch (mutated traces: wrong value, missing / extra write, swapped writes) and gives the first mismatch in program order.

**Done when:** all suites pass `run_scripts.py` with (d) in place; the mutated traces fail with a per-instruction message.

**Phase 8 as built (2026-11-29):**
- **`spike_trace_gen.py`:** counts every committed instruction from `0x01000000` on (incl. no-write ones) and appends the commit number to each line; scalar fields stay first. Spike's last commit number equals the core's dispatch count (e.g. `ooo-loop` 36).
- **`cmp_ooo_spike.py` check (d):** core register writes and stores keyed by dispatch number (`[W]`/`[M]` → `ist_idx` → its `[D]`, counting NONE no-op lines), spike events keyed by commit number; each must match (pc + rd/value or addr/size/data), spike events must each be matched once, a second write from one instruction fails. The first mismatch, in program order, is the first failure line ("first per-instruction mismatch: instruction #n: core …, spike …"). `--allow-truncated` accepts unmatched spike events past the core's last dispatch; `--skip-stores` skips stores in (d) too. PASS line says "exact per-instruction match". (a)–(c), the program-end rule and IPC are unchanged.
- **8.3 mutated traces** (from `ooo-loop-mem`): wrong value, missing write, duplicated write, two registers' values swapped, and a `[W]` linked to the wrong `instr_status` row — all FAIL with an instruction number. The last one (right register and value, wrong instruction identity) passes (a)–(c) and is caught only by (d).
- **Checks:** `python3 run_scripts.py` (all suites): lint no errors, 12/12 unit TBs, 76/76 PASS with the exact match. No RTL change.

---

## Phase 9 — Final documentation and test refresh (once, after Phase 8)

All documentation and any tests written against interim behaviour are brought
in line with the finished core here, in one pass (AGENTS.md "build once" rule).

- [x] 9.0 **Review `control_signals.v` against `verilog/` and `verilog_ss/`** once the OoO core works end to end: every scalar control it does not carry has a documented OoO reason (header), and the encodings still match `alu.v` and `writeback.v`.
- [x] 9.1 **`verilog_ooo/CLAUDE.md`:** rewrite to describe the finished design — final stage behaviour, table fields, FU interfaces, issue/WB selection, WAR check, memory ordering, the chosen branching strategy, supported ISA (RV32I + MUL/DIV/DIVU), and the remaining limitations. Drop the interim "gaps" list; keep a short "known limitations" section.
- [x] 9.2 **`verilog_ooo/README.md`, `verif/README.md`, `rv32-benchmarks/README.md`:** final commands, final trace format (all `[F] [D] [I] [X] [M] [W] [S]` events defined in `design/signals.h`, `SIM_DONE` set), exact per-instruction compare (Phase 8), pass/fail status of each suite.
- [x] 9.3 **`design/signals.h`:** no `TODO(Phase N)` entries left; every macro points at a final signal.
- [x] 9.4 **Unit testbenches:** make every `design/simple_testbenches/*_tb.v` match final interfaces; remove checks of interim behaviour; `make unit_tests` all PASS.
- [x] 9.5 **Directed tests:** review `rv32-benchmarks/ooo-tests/` — branch-free restriction lifted (Phase 6), headers describe final expected OoO behaviour, `check_branch_free` target removed or kept only for the tests that need it.
- [x] 9.6 **Golden traces:** copy passing traces into `verif/golden_sim/` (see its README) so `make diff_golden` guards future timing changes.
- [x] 9.7 **Consistency check against `verilog/` and `verilog_ss/`:** directory tree identical, module header blocks present, `make help` targets named like the other CPUs where they overlap.
- [x] 9.8 Update the repo-root `AGENTS.md` "Current focus" section (OoO core complete; next steps such as bridge/Unity integration).

**Done when:** `python3 run_scripts.py` passes everything it ran in Phases 5–8, docs describe the code as it is, and no interim/TODO notes remain outside this plan.

**Phase 9 as built (2026-12-06):**
- **9.0 `control_signals.v`:** encodings (`alu_sel`, `a_sel`/`b_sel`, `wb_sel`) match `alu.v` and `writeback.v`. The header now accounts for every scalar control not carried: no `clock` (no XM/MW registers; writeback decodes `wb_opcode`), no `MX_BYPASS`/`WX_BYPASS`, `branch_comp_data*_sel`, `addr_rs*_dx`/`addr_rd_*` (scoreboard forwards by tag), no `MUL`/`stall`/`USE_MULTICYCLE_MULT` (D7), no `mem_rw`; ECALL → ADD (scalar: NOP, D8); `pc_sel` kept for parity but unconnected (redirect uses the registered outcome, D9). Logic unchanged.
- **9.1 `CLAUDE.md`** rewritten for the finished core: status, ISA, FU table and timing, stage behaviour, tables, WAR check, branches, memory order, PC priority, module map, signals the game can observe, known limitations, guidance. The interim "gaps" list is gone.
- **9.2 READMEs:** `README.md` (status, run output, compare summary), `verif/README.md` (suite status table, final trace format incl. `[B]` and value radix, checks (a)–(d), program end, IPC, golden flow, test-writing rules), `rv32-benchmarks/README.md` (OoO note, OoO PASS/FAIL and report format), `verif/golden_sim/README.md`, `verif/scripts/docker/README.md` (path). **`SIM_DONE` stays undefined** (deviation from the 9.2 wording, keeping the Phase 4 decision): the core has no halt (D8), and `verilog/`/`verilog_ss/` also run to `TIMEOUT`; documented in `signals.h`, `verif/README.md`, `CLAUDE.md`.
- **9.3 `signals.h`:** no TODOs; every macro points at a final signal (last phase/task reference removed). `trace_dump.h` header corrected: it said all values are hex, but ist_idx/fu/rd/rs/tags are decimal.
- **9.4 Unit TBs:** all on final interfaces. Removed `alu_tb`'s check that the old MUL selector 11 returns 0 (an encoding nothing generates; 137 → 129 checks) and a task reference in `func_unit_status_tb`. `make unit_tests` 12/12.
- **9.5 Directed tests:** `check_branch_free` removed from `ooo-tests/Makefile` (no test needs it; the branch tests would fail it). Headers: phase/task numbers and the stale "(plan.md D5)" branch-free reason removed; the expected-behaviour text was already final and re-checked against the traces in Phases 5–6.
- **9.6 Golden traces:** `verif/golden_sim/<bench>.trace` for all 76 benchmarks (2.5 MB), each cut one cycle after its program end (the IPC `cycles`): full TIMEOUT traces are ~3 MB each (229 MB total) because the core keeps fetching after the final `ecall`; `cmp_sim_trace.py` compares the first `len(golden)-1` lines, so the cut keeps the whole program. Checked: fresh `make run_bench` + `make diff_golden` of `ooo-loop-mem` (220 lines) and `Fibonacci` (8097 lines) match; a golden with one changed cycle gives 1 mismatch. `diff_golden` reports mismatches in `diffs/sim/<bench>.diff` and does not fail the make (as in the copied scalar flow).
- **9.7 Consistency:** tracked tree matches `verilog/`/`verilog_ss/` (plus the OoO-only `plan.md`, `ooo-tests/`). Every `design/code` module has the header block; `array_mult.v` got its `Inputs:`/`Outputs:` lines (the scalar copy has none). Overlapping `make` targets have the same names (`all`, `build_benchmarks`, `diff_spike`, `gen_spike_trace`, `help`, `list_benchmarks`, `run_all_benchmarks[_no_build]`, `run_and_verify`, `run_bench`); the scalar-only `*_stage_test`, `verify_all`, `gen_all_spike_traces`, `diff_all_benchmarks` have no OoO counterpart (`run_all_benchmarks` does all of them). Stale RTL comments fixed: `reg_status_table.v` header (said "registered" outputs, listed only some ports), `decoder.v` header (OoO outputs + FU classes), `array_mult.v` / `pd.v` / `func_unit_status.v` phase references and draft comments. Comment-only RTL changes.
- **9.8 `AGENTS.md`:** OoO core marked done; "Current focus" gives the status and next steps (bridge/Unity integration, Phase 10, Phase 11, all coordinated with the team), branches (D5/D9), D1–D9, exact per-instruction compare and golden traces; branch-free test rule removed.
- **Checks:** `python3 run_scripts.py` (all suites): lint no errors, 12/12 unit TBs, **76/76 PASS** with the exact per-instruction match; IPC averages unchanged (ooo 0.241, individual 0.356, simple 0.282, superscalar 0.389, all 0.324). No interim/TODO/phase notes remain outside this file.

---

## Phase 10 — Performance work (after Phase 9)

Team decision (2026-12-06): **10.1 and 10.4 are not planned.** 10.2 and 10.3 are implemented as below; §1 D5, D6, D9 were updated first.

- ~~10.1 Free an FU at completion with a completion buffer so it can accept a new instruction before WB.~~ — not planned.
- [x] **10.2 Address-based memory RAW: split store (D6).**
  - [x] 10.2a `func_unit_status.v`: the STORE row may be selected when its rs1 tag is 0 (rs2 may be pending); outputs `store_data_pending` (the store row's rs2 still waits on its producer), `store_fwd_data` (its rs2 value captured from the broadcast) and `store_older_than_load`. Load issue gate unchanged (no load issue while an older store has not issued).
  - [x] 10.2b `store.v`: EX 1 computes and holds the address; the data comes from `store_data` at EX 1 if not pending, otherwise from `store_fwd_data` once `store_data_pending` drops; the write (EX 2) is the cycle the store has both. Outputs `pending_write`, `pending_address`, `pending_size` (address known, write not done yet).
  - [x] 10.2c `load.v`: in its memory cycle the load waits while `older_store_pending` (store `pending_write` && `store_older_than_load`) and the byte ranges of the load and that store overlap; otherwise it reads at once.
  - [x] 10.2d Tests: unit TBs (`store_tb` data wait + pending outputs, `load_tb` overlap wait / no wait / partial and misaligned overlap, `func_unit_status_tb` store issue with pending rs2) and a directed test `ooo-mem-disambig.s` (a load passes an older store to another address that waits on a MUL for its data; a load to the same / an overlapping address waits for the write).
- [x] **10.3 Branch improvements (D5, D9).**
  - [x] 10.3a `branch_comp.v`: one EX cycle — target adder and compare in the cycle the FU receives the instruction (scalar comparator on `idata1`/`idata2`); combinational `ex_target` for the redirect; `target` registered as its result, held until writeback.
  - [x] 10.3b `control_signals.v`: branch controls (`br_un`, `br_taken`, `pc_sel`) decoded from the issuing instruction (`iss_opcode`/`iss_funct3`, as the scalar file uses `opcode_dx`); the `cmp_*` inputs are removed.
  - [x] 10.3c `pd.v`: resolve in the branch FU's EX cycle (`br_resolve = br_busy && fu_iss_valid[BRANCH-1]`, `br_redirect = br_resolve && pc_sel`, target = `ex_target`).
  - ~~10.3d `pd.v`: JAL redirect at decode (`ds_jal_redirect`, `ds_jal_target = d_pc + d_imm`); JAL does not set `br_busy`.~~ — built, then **reverted** by team decision (2026-12-06): JAL uses the same drain/resolve path as the other branches (D5, D9).
  - [x] 10.3e Tests: `branch_comp_tb`, `control_signals_tb` for the new interfaces; existing branch tests' headers re-checked against the new timing.
- [x] **10.5 Refresh once, at the end** (AGENTS.md): `CLAUDE.md`, READMEs, `AGENTS.md`, test headers, `signals.h`, golden traces (intended timing change), IPC comparison against Phase 9.
- ~~10.4 Unity bridge integration~~ — not planned in this phase.

**Done when:** lint no errors; all unit TBs pass; `python3 run_scripts.py` passes all suites including the new test; traces show (a) a load issuing and reading memory before an older store to another address that waits for its data, and waiting for an overlapping one; (b) a conditional branch resolving in its first EX cycle and a taken target dispatching 2 cycles later; (c) a JAL draining dispatch and resolving the same way; golden traces regenerated.

**As built (2026-12-06):**
- Lint: no errors (only new warning: `br_taken` unused in `pd.v`, as in the scalar core). Unit TBs 12/12 PASS (`branch_comp_tb` 155, `control_signals_tb` 151, `load_tb` 219, `store_tb` 129, `func_unit_status_tb` 256 checks). `python3 run_scripts.py`: 77/77 PASS (new `ooo-mem-disambig`).
- (a) `ooo-mem-disambig`: the `sw` issues @14 with its data pending; `lw x3, 4(x10)` (other word) has its [X] @17, the MUL's [W] @47, the store's [M] @48, `lw x5, 0(x10)` (same word) [X] @50. `sb`/`lw` overlap: load [X] @87 after [M] @85. `sh 12` / `lhu 14` (adjacent): load [X] @92 before [M] @122; `lw 12` [X] @124.
- (b) `ooo-branch-btype`: branch D@12, [I] = [B] @14, taken target D@16 (Phase 9: D@18). Checked on all six branch tests: every B-type/JALR [B] is in its [I] cycle and the next dispatch is the target 2 cycles later (taken) or the fall-through 1 cycle later (not taken).
- (c) `ooo-jal-jalr`: JAL D@3, `[S] br_drain` @4, [I] = [B] @5, target D@7. On all six branch tests plus `rv32ui-p-jal` every [B] (B-type, JAL, JALR) is in its [I] cycle. The next dispatch is the target 2 cycles later or the fall-through 1 cycle later, with one exception in `rv32ui-p-jal`: the fall-through is itself a branch and waits (`fu_busy`) for the branch FU row until the previous branch's [W].
- Mutation checks: `load.v` with `mem_wait = 0` fails `ooo-mem-disambig` at instruction #9 (x5); `func_unit_status.v` without the store rs2 exception fails `func_unit_status_tb` (G6, 14 checks).
- Test headers updated: `ooo-branch-btype`, `ooo-jal-jalr` (JAL/JALR drain and resolve in the FU EX cycle), `ooo-loop-mem` (the store takes x6 from the broadcast, so no WAR hold: that claim was wrong).
- Golden traces: 77 regenerated (cut at program end + 1); `make diff_golden` on `ooo-mem-disambig` 139/139 lines.
- IPC (Phase 9 → Phase 10): ooo 0.241 → 0.249 (18 programs), individual 0.356 → 0.406, simple 0.282 → 0.332, superscalar 0.389 → 0.410, all 0.324 → 0.360. (With the reverted JAL-at-decode the overall average was 0.362.)

---

## Phase 11 — IPC recording for `verilog/` and `verilog_ss/` (after the OoO core is complete)

Adds the IPC reporting of Phase 7 to the finished CPUs so all three can be compared. It **modifies `verilog/` and `verilog_ss/`**, which the OoO work must not touch (AGENTS.md), so it starts only after the OoO core is complete and is coordinated with the team.

- [ ] 11.1 `verilog/`: report IPC per program (instructions retired / cycles to the program end, same definition as `verilog_ooo`) from its compare (`cmp_wb_spike.py`) and runner (`run_benchmarks_parallel.py`), with the **average IPC per suite and over all benchmarks** in the run log.
- [ ] 11.2 `verilog_ss/`: the same.
- [ ] 11.3 Compare (in the run output) per-program cycle counts and IPC of the scalar, superscalar and OoO cores on the shared suites (`individual-instructions`, `simple-programs`, `superscalar-tests`) — moved here from task 7.3.

**Done when:** all three CPUs print per-program and average IPC in their run output (IPC values are not recorded in this file).

---

## Verification summary

| Phase | Command | Pass criterion |
|---|---|---|
| 0–1 | `make lint` in `verif/scripts` | No errors |
| 1–3 | `make` in `design/simple_testbenches` (iverilog TBs) | All TBs PASS |
| 4–5 | `python3 verilog_ooo/run_scripts.py` on `ooo-tests/` | All PASS |
| 6–7 | `run_scripts.py` on `ooo-tests/`, `individual-instructions/`, `simple-programs/` | All PASS |
| 8 | `run_scripts.py` (all suites) with the exact per-instruction check (d) | All PASS; mutated traces fail with an instruction number |
| 9 | `python3 run_scripts.py` + doc/TB review | All PASS; no TODOs left in docs/`signals.h` |
| 10 | `python3 run_scripts.py`, `make diff_golden` | All PASS (77); trace checks (a)–(c) |
| 11 | `run_scripts.py` in `verilog/`, `verilog_ss/`, `verilog_ooo/` | Each prints per-program and average IPC |

---

## Critical files

- **Modify:** `design/code/pd.v`, `instr_status.v`, `func_unit_status.v`, `reg_status_table.v`, `alu.v` (ALU FU; no multiply; divide), `control_signals.v` (Execute + Writeback controls; branch controls in Phase 6), `array_mult.v` (MCM FU), `dmemory.v` (offset adder removed), `writeback.v` (WB select, Phase 4), `decoder.v` (multiply-only MCM routing), `verif/scripts/design.f`, `CLAUDE.md`
- **New:** `array_mult.v` (copied from `verilog/`, then adapted), `load.v`, `store.v`, `min_pc_select.v`, `design/simple_testbenches/*`, `verif/**` (copied + adapted), `verif/scripts/cmp_ooo_spike.py`, `run_scripts.py`, `rv32-benchmarks/ooo-tests/*.s`
- **Reference only (do not edit):** `verilog/design/code/{array_mult,control_signals,pd}.v`, `verilog/verif/**`, `verilog/run_scripts.py`, branch `hw/ooo_spike`

---

## Open questions for the team

None currently.

---

## Status log

| Date | Phase/Task | Notes |
|---|---|---|
| 2026-11-15 | Plan written | Based on commit `1737ab8`. No phases started. |
| 2026-11-15 | Plan revised | Team input: seq numbers test-only (from `hw/ooo_spike`, Phase 8); branch strategy deferred to Phase 6, drain is a placeholder; stores write in EX, data visible by WB; MCM is the only multiply path, multiply removed from ALU. |
| 2026-11-15 | Plan revised | D7a confirmed: divide executes in the ALU; MCM is multiply-only; decoder `is_mcm` to be narrowed (task 1.19). |
| 2026-11-15 | Plan revised | REM/REMU dropped from scope (decoded as `NONE`); only DIV/DIVU on the ALU. |
| 2026-11-15 | Plan revised | Only `MUL` implemented on the MCM; MULH/MULHSU/MULHU dropped from scope (decoded as `NONE`). |
| 2026-11-15 | Plan revised | D2 confirmed: issue (and WB) pick the smallest PC via shared `min_pc_select` tree (task 2.4a). |
| 2026-11-15 | Phase 0 done | Lint script, OoO harness + event trace, spike store capture, `cmp_ooo_spike.py`, `ooo-tests/` + smoke test, 3 unit TBs. `pd`/2 TBs blocked on Phase 1 compile errors (validated on a scratch-fixed copy). Added Phase 1 tasks 1.9a, 1.15a. |
| 2026-11-15 | Layout aligned | Moved `scripts/{design.f,lint.sh}` → `verif/scripts/`, `design/unit_tb/` → `design/simple_testbenches/`; added `verif/data/rv32ui-p-add.x` to match `verilog/` and `verilog_ss/`. |
| 2026-11-15 | Layout identical | Added root `README.md` + `run_scripts.py`, `verif/golden_sim/`, `verif/scripts/{check_fatal.sh,cmp_sim_trace.py,run_benchmarks_parallel.py,format.gtkw,waves.tcl,docker/}`, `rv32-benchmarks/{README.md,ISS_ARCHITECTURE.md}`; folded `lint.sh` into `make lint`; superscalar-tests added to all runners. |
| 2026-11-15 | Phase 1 done | RTL elaborates (lint clean of errors), 5/5 unit TBs pass (new: decoder, alu), full sim runs to TIMEOUT with dispatch trace. Extra fixes: no-hit WB count, operand-capture alignment, stale fwd flags, `iss_valid` pulse. |
| 2026-11-15 | Plan revised | Added repo-root `AGENTS.md`. New rule: build tests/docs once — docs refreshed only in new Phase 9 (final documentation and test refresh); optional performance work renumbered to Phase 10. Ground rules updated (identical layout, conventions, mandatory MCM). |
| 2026-11-15 | Cleanup | Explanatory names/comments for new RTL signals (`free_row_idx`, `ready_row_found/idx`, `row_waiting_on_tag`, `issue_now`, `rf_capture_valid/row`, `INSTR_ROW_W`, ...). Removed unnecessary checks: `is_m_unsupported` decode, no-hit WB guard, free-row-found guard, `ds_fu_id != NONE` guard, row-count size guards; dropped planned sim assertions (3.2, 3.3, 3.7) and the defensive reg_status check (4.5). |
| 2026-11-22 | Plan revised | D8 team-confirmed: ECALL is a bubble executed as an ADD of zeros on an ALU slot, writes nothing, no halt (fetch continues). Already matches the decoder; tasks 3.1/3.2 updated. |
| 2026-11-22 | Phase 2 done | `min_pc_select` (balanced tree), instr_status keyed by `ist_idx` with IS/EX stages + read port, FU rows store identity/uses/rd, 2-cycle issue (select → issue) with smallest-PC priority. No RF bypass (not needed under D4 + dispatch tag masking; see as-built). 6/6 TBs pass; full sim shows correct `[I]` operands. |
| 2026-11-22 | Convention fixes | Removed `ooo_defs.vh` (FU ids are per-module localparams again) and `tb_common.vh` (helper inlined in each TB): no `.vh` files. Renamed `iss_pkt_*` → `iss_launch_*` (no "packet" naming), `min_pc_select` outputs `sel_valid/sel_idx/sel_onehot` → `min_pc_found/min_pc_idx/min_pc_onehot`, `sel_row` → `issue_sel_row`. Added per-declaration comments for the new signals. Ground rules updated. Lint clean, 6/6 TBs pass, `make all` trace unchanged. |
| 2026-11-22 | Ready/valid naming | No "launch"/"fire" in names: `iss_launch_*` → `iss_valid` + `iss_*`, `launch_row` → `iss_row_idx`, FU `busy` → `fu_ready` (inverted), `row_ready` → `row_can_issue`, `min_pc_found` → `min_pc_valid`, trace macros `*_FIRE` → `*_VALID`. Phase 3/4 FU interface rewritten as ready/valid (`iss_valid`/`fu_ready`, `result_valid`/`wb_ready`). Lint clean, 6/6 TBs pass, trace unchanged. |
| 2026-11-22 | instr_status stage | `WB` stage value is part of the design (set at writeback with the valid clear), not debug-only; comments and task 2.2 updated. |
| 2026-11-22 | Phase 3 done | `control_signals` (one instance at issue), `fu_alu` ×2, `fu_mcm` (+ `array_mult` copy, 35-cycle MUL), `fu_load`, `fu_store` (writes in EX), D6 issue gate on `issued_arr`, FUs wired in `pd.v` with `fu_iss_valid`/`fu_ready`/`fu_result_valid`/`fu_result`/`fu_wb_ready`. Per-FU `[X]` trace + `[M]`. 10/10 TBs pass (4 new FU TBs + D6 cases); full sim shows correct `[X]`/`[M]` and out-of-order completion. |
| 2026-11-22 | Phase 3 restructured | File-name convention: merged `fu_alu.v` into `alu.v`, `fu_mcm.v` into `array_mult.v` (FSM drives `result_valid` directly: MUL 34 cycles), `fu_load.v`/`fu_store.v` into `dmemory.v`; removed `control_signals.v` (decode now in `pd.v`; separate file in new task 9.0). TBs: `alu_tb`, `array_mult_tb`, `dmemory_tb`. Phase 4 WB select → `writeback.v`, Phase 6 branch FU → `branch_comp.v`. Lint clean, 8/8 TBs pass, same `[X]`/`[M]` trace. |
| 2026-11-22 | Load/store FU files | Each FU has its own file: `load.v`, `store.v` (no `fu_` prefix); `alu.v`/`array_mult.v` stay merged. Load/store are 2 cycles (address adder, then memory); `dmemory.v` back to plain memory (offset adder removed). D6 text and memory-order comment updated for the 2-cycle FUs. Plan: branch FU in its own `branch.v` with its own adder for the target PC (6.2). TBs `load_tb`, `store_tb` replace `dmemory_tb`. Lint clean, 9/9 TBs pass. |
| 2026-11-22 | Match verilog/ conventions | Removed the ALU op encoding/decode from `pd.v`: `alu.v` decodes its own operation and operand selects (one copy of ADD..DIVU); `load.v`/`store.v` take `funct3`. `alu.v` and `array_mult.v` rebuilt from the scalar files so only documented OoO changes differ; `decoder.v` comment, `register_file.v`/`imemory.v` trailing newline restored. New ground rule: shared code stays the same as in `verilog/`/`verilog_ss/`. Task 9.0 → decode placement review. 9/9 TBs (alu_tb now drives opcode/funct3/funct7), lint clean, trace unchanged. |
| 2026-11-22 | control_signals.v back | Decode moved out of `alu.v` into `control_signals.v`, organised like the scalar file: Execute (`alu_sel`, `a_sel`, `b_sel`) and Writeback (`reg_wen`, `wb_sel`) controls; branch controls in Phase 6. `alu.v` executes on `idata1/idata2/alu_sel` again (scalar ports); ALU input mux in `pd.v` as in the scalar core. `instr_status` writeback read port `wb_opcode`. Plan: Phase 4 WB data through the scalar `writeback.v` mux; 6.2 JAL/JALR `pc+4` via `WB_PC4`, branch adder uses `a_sel`/`b_sel`. 10/10 TBs (new `control_signals_tb`), lint clean, trace unchanged. |
| 2026-11-22 | EX timing + branch FU | Load/store: issue cycle, then 2 EX cycles (address adder, memory access); address operands from the `a_sel`/`b_sel` mux. Branch FU `branch.v` built early (task 3.10): issue, EX 1 target adder, EX 2 compare (`branch_comp.v` inside, `br_un`/`br_taken`/`pc_sel` in `control_signals.v`, scalar logic); outcome not used yet (no redirect/flush/stall, Phase 6). FU ports no longer use `iss_` (`ex_valid`, `idata1/2`, `op_a/op_b`, `pc`, `funct3`; stage regs `addr_`/`mem_`/`cmp_`). D5/D6 updated. 11/11 TBs (new `branch_tb`), lint clean. |
| 2026-11-22 | Branch FU in one file | Merged `branch.v` into `branch_comp.v` (one file for the branch FU, like `alu.v`): scalar comparator kept (`idata1`/`idata2` = compared values, `br_un`/`br_eq`/`br_lt`), target operands `target_in1`/`target_in2`. TB `branch_comp_tb`. 11/11 TBs, lint clean, branch trace unchanged. |
| 2026-11-22 | ALU EX cycle | ALU executes only after issue: operands/`alu_sel` registered at the end of the issue cycle, operation in the next (EX) cycle, `result_valid` the cycle after. `ooo-smoke`: ALU issue @4, valid @6. 11/11 TBs, lint clean. |
| 2026-11-22 | ALU EX cycle fixed | Removed the `exec_*` input stage: the cycle an FU receives an issued instruction (`ex_valid`) is its EX cycle, so the ALU executes in that cycle (back to `idata1`/`idata2`). Stage timing defined in Phase 3: issue = select + RF read; first EX cycle = `ex_valid` cycle. Load/store/branch still have a hand-over cycle before their two EX cycles (open question). 11/11 TBs, lint clean. |
| 2026-11-22 | Load/store/branch consistent | Removed the hand-over register stage (`addr_*`): EX 1 (address/target adder) is the cycle the FU receives the instruction, EX 2 the memory access / compare, `result_valid` the cycle after. Same stage definition for every FU. 11/11 TBs, lint clean; full sim: store writes @8, load reads @9, branch outcome @7. |
| 2026-11-22 | Phase 4 done | Writeback stage in `writeback.v` (select + scalar mux); `func_unit_status` exports `war_block` (WAR, incl. forwarded-source exclusion), `fu_pc` and the `wb_rd`/`wb_ist_idx` read port; `pd.v` wb_* bus driven, `wb_writes_rd = reg_wen`. Program end like the other CPUs: TIMEOUT + `cmp_ooo_spike.py` ignores past-end writes. `min_pc_select`: UNOPTFLAT false positive switched off (lint_off). No watchdog (no-assertion rule). 12/12 TBs; `ooo-smoke` and scratch `wb-check` pass against spike. |
| 2026-11-29 | min_pc_select readability | Back to the Phase 2 style and names (`node_valid/node_pc/node_idx`, `leaf`/`cmp` loops), with one array element per node instead of bit-slices; UNOPTFLAT false positive suppressed with `lint_off` (commented). TBs pass, lint/build clean, `--suite ooo` PASS. |
| 2026-11-29 | Phase 5 done | 10 directed branch-free tests in `ooo-tests/`, all PASS vs spike via `run_scripts.py --suite ooo` (11/11 with `ooo-smoke`); expected event order checked on the traces (see as-built). Cycles to the last program writeback (static instrs incl. pass sequence): alu-basic 115 (54), mul-overlap 45 (15), mcm 274 (28), raw-chain 145 (17), waw 82 (19), war 104 (21), fu-full 96 (17), buffer-full 71 (18), mem 160 (36), x0 47 (20). Finding: buffer-full stall unreachable without a branch in flight (5.8 note). |
| 2026-11-29 | Phase 6 done | No prediction: drain at a branch, resolve in the branch FU, redirect with the target read in the resolve cycle (taken: target dispatches 2 cycles later); D6 dispatch-order bit replaces the PC compare (loop bug); D2 kept as priority only; `[B]` trace event, `ist_idx` on `[W]`/`[M]`, `cmp_ooo_spike.py` program end by dispatch order. 6 new tests; `run_scripts.py` all suites 76/76 PASS (existing benchmarks unmodified). Cycles to the final `ecall`'s dispatch (instructions dispatched): branch-btype 101 (37), jal-jalr 146 (36), loop 195 (37), branch-mul 156 (26), store-after-branch 80 (19), loop-mem 169 (35). |
| 2026-11-29 | Phase 7 done | All suites 76/76 PASS vs spike, existing benchmarks unmodified. Fibonacci failure was the Makefile `TIMEOUT ?= 2000` (needs ~3300 cycles): default now 50000 like `verilog/`/`verilog_ss/`; truncated runs print a TIMEOUT hint. IPC per program reported by `cmp_ooo_spike.py`, average per suite and overall in the runner summary. Scalar/superscalar IPC recording + comparison moved to new Phase 11. |
| 2026-11-29 | Phase 8 done (replaced) | Seq hardware port dropped: dispatch order = program order (in-order dispatch, no wrong path), so the trace's dispatch number is the sequence number. `spike_trace_gen.py` appends commit numbers; `cmp_ooo_spike.py` adds check (d), exact per-instruction match, first mismatch in program order; (a)–(c) kept. Mutated traces caught (incl. a wrong-instruction write that only (d) sees). All suites 76/76 PASS. No RTL change. |
| 2026-12-06 | Phase 9 done | Docs rewritten for the finished core (`CLAUDE.md`, READMEs, `AGENTS.md`); `control_signals.v` reviewed (header only); interim notes removed from RTL/TBs/tests/scripts; `check_branch_free` removed; 76 golden traces (cut at program end) in `verif/golden_sim/`; `SIM_DONE` stays undefined (no halt, like the other cores). All suites 76/76 PASS, 12/12 TBs, lint clean. |
| 2026-12-06 | Phase 10 done | 10.1/10.4 not planned. 10.2 split store + address-based memory RAW in the load's memory cycle; 10.3 one-cycle branch FU (resolve via `control_signals.pc_sel`). New test `ooo-mem-disambig`; TBs updated; 77/77 PASS, 12/12 TBs, lint clean; goldens regenerated. Average IPC 0.324 → 0.360. |
| 2026-12-06 | 10.3d reverted | Team decision: no JAL redirect at decode. JAL drains and resolves in the branch FU EX cycle like B-type/JALR (D5, D9 updated first); `ds_jal_redirect` removed from `pd.v`/`signals.h`. 77/77 PASS, 12/12 TBs, lint clean; goldens regenerated. |
