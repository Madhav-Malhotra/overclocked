# Out-of-Order RV32 CPU (Scoreboarding): Design Specification

This document describes the out-of-order core in `verilog_ooo/` as it is built.
The design decisions it implements are recorded in `plan.md` §1 (D1–D9); the
order in which it was built and the measurements taken along the way are in
the rest of `plan.md`. The repo-root `AGENTS.md` holds the rules for changing it.

## 1. Status

The core is **complete and passes every benchmark against spike**, including
the Phase 10 performance work (one-cycle branch FU, split store with
address-based load/store overlap check):

| Check | Result |
|---|---|
| `make lint` (Verilator lint + Icarus elaboration of `pd`) | no errors |
| `make unit_tests` (`design/simple_testbenches/`) | 12/12 PASS |
| `ooo-tests` (18 directed OoO tests) | 18/18 PASS |
| `individual-instructions` (41, incl. all branches/jumps, loads/stores, `mul`, `div`, `divu`) | 41/41 PASS |
| `simple-programs` (10) | 10/10 PASS |
| `superscalar-tests` (8) | 8/8 PASS |

`python3 run_scripts.py` runs all of the above. Every benchmark passes the
**exact per-instruction compare** (each register write and store matched to the
same dynamic instruction in spike), not only the final register state. The
benchmark sources are the same as in `verilog/` and `verilog_ss/`; none was
modified for this core.

It is a **scoreboarding** design: in-order fetch and dispatch, out-of-order
issue, execute and writeback, with three tables (instruction status,
functional-unit status, register status). It is not Tomasulo: there is no
register renaming and no reorder buffer, so there is no precise retirement
order — correctness comes from the WAW dispatch stall, the producer tags (RAW),
the WAR check at writeback and in-order dispatch with no speculation.

## 2. Processor variants in this repository

| Variant | Architecture |
|---|---|
| Scalar (`verilog/`) | 5-stage in-order pipeline, forwarding, not-taken branch prediction resolved in Execute. |
| Superscalar (`verilog_ss/`) | 2-way in-order 5-stage pipeline. |
| Out of order (`verilog_ooo/`) | Scoreboarding: one instruction per cycle fetched, dispatched, issued and written back; six functional units execute concurrently and complete out of order. |

Shared modules keep the code of `verilog/` and differ only by documented OoO
changes (each module header has an "OoO differences" list). `register_file.v`
and `imemory.v` are identical to `verilog/`.

## 3. ISA

- **RV32I** (all integer, load/store, branch and jump instructions).
- **M subset:** `MUL` (low 32 bits; on the multicycle MCM unit), `DIV`, `DIVU`
  (on the ALUs; RISC-V divide-by-zero and overflow results). `MULH`, `MULHSU`,
  `MULHU`, `REM`, `REMU` are **not supported** and programs must not contain
  them: there is no special decode, so they would reach an ALU and produce a
  wrong value (plan.md D7, D7a).
- **`ECALL` is a bubble** (D8): it runs on an ALU slot as an ADD of zeros,
  reads no register, writes no register, and does not trap or halt. Fetch
  continues past it.
- **`FENCE` and unknown encodings** (FU class NONE) are consumed at dispatch as
  no-ops without a table row (`[D] - pc 0 nop` in the trace).
- No CSRs, exceptions or interrupts.

## 4. Parameters and functional units

`pd.v` defaults: `DATAW = 32`, `NUM_REGS = 32`, `BASE_ADDR = 32'h01000000`,
`NUM_BUFFER_ROWS = 6` (instruction-status rows), `NUM_ALU = 2`,
`NUM_MULTICYCLE_MULT = 1`, `NUM_LOAD_STORE = 1` (one load and one store FU),
`NUM_FU = 6`, `FUW = 3` (FU id width, including 0 = NONE). Memory macros
`MEM_PATH`, `LINE_COUNT`, `MEM_DEPTH` come from the build.

FU ids are also the producer tags. Each module that needs them has its own
`localparam` copy (`decoder.v`, `func_unit_status.v`, `pd.v`, `writeback.v`;
no include file).

| FU id | Name | File | Executes | EX timing (cycle 1 = the cycle it receives the instruction) |
|---:|---|---|---|---|
| 0 | NONE | — | FENCE / unknown (no-op); "no pending producer" as a tag | — |
| 1 | BRANCH | `branch_comp.v` | B-type, JAL, JALR | one EX cycle: compare + target adder (`pc + imm`, JALR `(rs1 + imm) & ~1`); the redirect is decided in that cycle; target held from the cycle after |
| 2 | MCM | `array_mult.v` | MUL only | serial shift-and-add; result valid 34 cycles after EX 1 |
| 3 | LOAD | `load.v` | LB/LH/LW/LBU/LHU | EX 1: address adder; EX 2: `dmemory` read + extension (held while an older pending store overlaps its bytes, §8); result valid the cycle after |
| 4 | STORE | `store.v` | SB/SH/SW | EX 1: address adder (address held); EX 2: `dmemory` write, in the first cycle the store also has its data (the cycle after EX 1 if the data was ready at issue); done the cycle after |
| 5, 6 | ALU, ALU_2 | `alu.v` (two instances) | ALU/ALU-imm ops, LUI, AUIPC, DIV/DIVU, ECALL | one EX cycle; result valid the cycle after |

Dispatch takes `ALU` before `ALU_2`. Every FU uses the same ready/valid
interface: `ex_valid` (+ operands) in, `fu_ready` out; `result_valid` +
`result` out, `wb_ready` in. An FU holds its result until writeback takes it
(D3), and it accepts no new instruction until then (`fu_ready` low), so an FU
row is reserved from dispatch to writeback. The branch FU's result is the
target PC (its outcome is used in its EX cycle, §7); the store FU's result is
0.

## 5. Pipeline

One instruction per cycle per stage. Example timing (independent `addi`, from
`ooo-branch-btype`): fetched @1, dispatched @2, selected @3, issued / EX @4,
result valid and written back @5.

### Fetch

`f_pc` starts at `BASE_ADDR` and advances by 4 whenever dispatch is not
stalled; `imemory` has a one-cycle registered read. While dispatch stalls,
fetch and decode hold their instruction. On a branch redirect (below) the
target is read from `imemory` in the resolve cycle.

### Decode and dispatch (in order)

`decoder.v` produces the fields, immediates, `uses_rs1`/`uses_rs2`/`writes_rd`
(all false for x0) and the FU class. An instruction dispatches (`ds_en`) when:

1. a decoded instruction is valid,
2. `instr_status` has a free row (`buf_full` otherwise),
3. a FU row of its class is free (`fu_busy` otherwise),
4. its `rd` has no pending producer in `reg_status_table` (`waw` otherwise),
5. no branch or jump is in flight (`br_drain` otherwise, D5).

Otherwise `ds_stall` holds fetch and decode. NONE-class instructions are
consumed without a row (unless a branch is in flight).

At dispatch the instruction gets an `instr_status` row (its **identity**,
`ist_idx`, D1), the FU row of its FU id, and — if it writes `rd` — its FU id
in `rd`'s register-status entry. Its source tags are the register-status
entries of `rs1`/`rs2` (0 if the source is unused). A source whose producer
writes back in the same cycle gets tag 0: the value lands in the RF at that
edge, before the instruction's issue select reads it.

### Issue (out of order, one per cycle)

- **Select (cycle N):** among the FU rows that are reserved, not yet issued,
  whose FU is ready, with both source tags 0 (for the store only rs1, §8) and
  allowed by memory order (D6), `min_pc_select` picks the **smallest PC** (D2). Its `rs1`/`rs2` drive the
  register-file read addresses; the RF registers the data at the edge, and
  the row is marked issued (`instr_status` stage IS).
- **Issue (cycle N+1):** `iss_valid` + `iss_*` (FU id, `ist_idx`, PC, `rd`,
  operands, decoded fields from `instr_status`'s read port) go to the FU
  (`fu_iss_valid[id-1]` → its `ex_valid`); stage EX. Each operand is the
  value captured from a writeback broadcast if the row waited on a tag,
  otherwise the RF data. `control_signals.v` decodes `alu_sel`, `a_sel`,
  `b_sel` for the issuing instruction, and `pd.v` muxes the ALU inputs
  (`rs1`/PC, `rs2`/immediate), which feed the ALUs and the load/store/branch
  adders.

No RF write→read bypass is needed: a row still waiting on a producer has its
tag, and a younger writer of a register an unissued row still has to read is
held by the WAR check.

### Execute

The FUs run concurrently (§4). Results are held in each FU until writeback.
The store FU writes memory in Execute (D6), so the data is in memory by the
store's writeback.

### Writeback (out of order, one per cycle)

`writeback.v` picks, among the FUs with `result_valid` and not WAR-blocked,
the **smallest PC** (second `min_pc_select`, D2) and grants it `wb_ready`.
`wb_data` comes from the scalar writeback mux (`wb_sel` from
`control_signals.v`: load result, FU result, or PC+4 for JAL/JALR);
`reg_wen` excludes stores, branches, ECALL and x0. At the edge: RF write,
register-status clear of `rd`, `instr_status` row cleared (stage WB), the FU
row released, and the tag broadcast — every row waiting on this FU id clears
its tag and captures `wb_data`. The FU drops its result. A dispatch stalled on
`fu_busy` or `waw` by this instruction dispatches in the next cycle.

**WAR check (D4):** FU *i* (writing `rd_i`) may not write back while another
reserved row *j* has not issued, uses `rd_i` as a source with tag 0, and did
not capture that source from a broadcast — i.e. *j* still has to read the old
value from the RF. No age compare is needed: the WAW stall keeps one producer
per register, so such a reader is always older than *i*.

**No deadlock:** every wait points to an older instruction (a tag to an older
producer, a WAR block to an older reader), so the oldest instruction in flight
can always issue and write back.

## 6. Scoreboard tables

**Instruction status (`instr_status.v`, 6 rows).** Per row: valid, PC, opcode,
funct3, funct7, immediate, shamt, rs1, rs2, rd, FU id, stage (`DS` → `IS` →
`EX` → `WB`). Allocated at the lowest free index (no FIFO order); the row
index `ist_idx` is the instruction's identity throughout (D1), so two dynamic
instances of one PC are never confused. Read ports: decoded fields of the
issuing row (`iss_*`), opcode of the writing-back row (`wb_opcode`). Because
every row belongs to a reserved FU row and there are six FU rows, the
buffer only fills (`buf_full`) when all six FUs, including the branch FU, are
in use.

**Functional-unit status (`func_unit_status.v`, one row per FU, row = id − 1).**
Per row: busy (dispatch → writeback), issued, `ist_idx`, PC, rs1/rs2 numbers,
`uses_rs1/2`, `rd`, `writes_rd`, rs1/rs2 producer tags, forwarded flags and
values. Also one bit `store_older_than_load` (D6). It assigns the FU slot at
dispatch, does the issue select and the WAR check (`war_block`), receives the
writeback broadcast, and provides `fu_pc`, `wb_rd`, `wb_ist_idx` to writeback.

**Register status (`reg_status_table.v`, 32 entries).** Architectural register
→ FU id of its pending producer (0 = value is in the RF). Read at dispatch for
`rd` (WAW) and `rs1`/`rs2` (tags), written at dispatch, cleared at writeback.
x0 is never written (control, not the table).

## 7. Branches (D5, D9)

**No prediction and no speculation.** Nothing after an unresolved branch is
dispatched, so there is never a wrong path and no squash or recovery logic.

**Every branch and jump (B-type, JAL, JALR)** stops dispatch (`br_busy`, `[S] br_drain`)
from the cycle after they dispatch until they **resolve in the branch FU's one
EX cycle** (`br_resolve`, the cycle of their `[I]`, trace `[B]`). In that cycle
`branch_comp.v` compares `idata1`/`idata2` and adds the target
(`ex_target`); `control_signals.v` turns `br_eq`/`br_lt` into `pc_sel` for the
issuing instruction (as the scalar file does for the DX instruction), and
`pd.v` redirects when `br_redirect = br_resolve && pc_sel`.

- **Taken:** in the resolve cycle `imemory` reads the target
  (`f_resolved_pc = br_target`), `f_pc` becomes target + 4 and the held
  fall-through instruction is dropped. The target dispatches **2 cycles after**
  the resolve cycle.
- **Not taken:** the held fall-through instruction dispatches the next cycle.

With ready operands, a taken branch dispatched at cycle N issues and resolves
at N+2 and its target dispatches at N+4 (`ooo-branch-btype`: D@12, [B]@14,
target D@16).

JAL takes the same path (always taken, target `pc + imm` from the branch FU's
adder): `ooo-jal-jalr` JAL D@3, [B]@5, target D@7.

A branch's **writeback** is separate and later: it writes JAL/JALR's `rd` =
PC + 4 (`WB_PC4`) and frees the rows. Until then, target-path readers of that
`rd` wait on the BRANCH tag, and a following branch or jump waits for the branch FU row
(`fu_busy`). The compare → `pc_sel` → fetch-address path is combinational in
the resolve cycle, as in the scalar core's Execute-stage redirect.

## 8. Memory and memory ordering (D6)

`dmemory.v` is byte addressable (byte/half/word) with a combinational read port
(load FU) and a write port (store FU) that writes at the clock edge. Loads
sign/zero-extend in `load.v`. Address `0x01000000` is the base of both
memories; the data image is loaded from `MEM_PATH`.

Stores write memory in Execute. **Split store:** the store row may issue as
soon as its address source (rs1) is ready; its data (rs2) may still wait on a
producer. The store FU holds the address (`pending_write`,
`pending_address`, `pending_size`) and writes in the first cycle it has the
data — from the RF at issue, or from the writeback broadcast that
`func_unit_status` captures for the row (`store_data_pending` drops,
`store_fwd_data`).

Ordering:

- **at issue:** a load may not issue while an **older** store has not issued
  (its address is unknown); a store may not issue while an **older** load has
  not issued (memory WAR);
- **in the load's memory cycle (memory RAW):** a load waits while an older
  store holds its address and has not written yet **and their byte ranges
  overlap** (`load.v`: `older_store_pending && overlaps_store`); a load to
  other bytes reads at once, before the older store's write
  (`ooo-mem-disambig`).

"Older" is **dispatch order**, kept in `store_older_than_load` (a dispatching
load sets it if the store row is reserved, a dispatching store clears it if the
load row is reserved), not PC order — across loop iterations a younger access
can have a smaller PC. A younger store never writes before an older load
reads: it issues only after the load, and a load in its memory cycle only
waits for the store already in the single store FU, which the younger store
has to wait behind. Store→store order
is automatic (one store FU, reserved to writeback). A load never reads bytes
that a store writes in the same cycle, so `dmemory`'s `w_pc < r_pc`
store→load forward is never used.

## 9. Priority by PC (D2)

Issue and writeback both pick the smallest PC among their candidates. This is a
**priority rule, not program age**: once a backward branch has been taken,
instructions from the next loop iteration (smaller PCs) can be in flight with
older ones (larger PCs). Only the order among ready instructions changes;
correctness never depends on it (WAW stall, WAR check, dispatch-order memory
bit). `min_pc_select.v` is a balanced tree of full-width 32-bit comparators
(6 inputs: 5 comparators, 3 levels).

## 10. Module map

| File | Role |
|---|---|
| `design/code/pd.v` | Top: fetch, decode/dispatch, branch drain and redirect, table/FU/memory instances, ALU input mux |
| `design/code/decoder.v` | Fields, immediates, source/destination use, FU class |
| `design/code/instr_status.v` | Instruction status table (identity `ist_idx`, decoded fields, stage) |
| `design/code/func_unit_status.v` | FU status table: slot assignment, issue select, memory order, WAR check, broadcast |
| `design/code/reg_status_table.v` | Register status table (register → producer FU id) |
| `design/code/min_pc_select.v` | Smallest-PC selector (issue and writeback) |
| `design/code/control_signals.v` | Execute (`alu_sel`, `a_sel`, `b_sel`), branch (`br_un`, `br_taken`, `pc_sel`) and writeback (`reg_wen`, `wb_sel`) controls, scalar encodings |
| `design/code/alu.v` | ALU FU (ids 5, 6) |
| `design/code/array_mult.v` | MCM FU (id 2), MUL |
| `design/code/branch_comp.v` | Branch FU (id 1): comparator + target adder, one EX cycle |
| `design/code/load.v`, `store.v` | Load FU (id 3, overlap wait on an older pending store), store FU (id 4, split store) |
| `design/code/dmemory.v`, `imemory.v` | Data memory, instruction memory |
| `design/code/register_file.v` | 32 × 32 register file, registered reads (x2 = `BASE_ADDR + MEM_DEPTH`) |
| `design/code/writeback.v` | Writeback select (smallest PC, not WAR-blocked) + scalar data mux |
| `design/design_wrapper.v` | Instantiates `pd` as `dut.core` |
| `design/signals.h` | Trace events → core signals (`*_VALID` macros) |
| `design/simple_testbenches/` | Self-checking Icarus unit testbenches, one per module (except `pd`, memories, RF) |
| `verif/` | Verilator harness, event trace, spike compare (`verif/README.md`) |
| `rv32-benchmarks/ooo-tests/` | Directed OoO tests; each header states the expected OoO behaviour |

## 11. Observing the core (game / bridge)

Internal state is kept in named registers so the game can show instructions
moving through the CPU: `instr_status` stage per row, `func_unit_status` busy /
issued / tags per FU, `reg_status_table` entries, the `iss_*` and `wb_*` buses,
`br_busy`, and each FU's `result_valid`. The event trace (`[F] [D] [I] [X] [M]
[W] [B] [S]`, see `verif/README.md`) is defined in `design/signals.h` and shows
the same events. Bridge/Unity integration of this core has not been done yet.

## 12. Known limitations

- **Low IPC (0.10–0.47 per benchmark, 0.36 average over all 77).** An FU
  row stays reserved from dispatch to writeback (an ALU op holds its row about
  4 cycles) and there are only two ALU rows; freeing an FU at completion with
  a completion buffer would be the main lever (plan.md 10.1, not planned).
- **Branches and jumps drain dispatch** (no prediction): each one costs its
  resolve latency (2 cycles from dispatch with ready operands, more while an
  operand waits), JAL included.
- **A load still waits at issue for any older unissued store** (its address
  is unknown), and a store for any older unissued load (memory WAR is order
  based); only the RAW wait in the memory cycle is address based.
- **Issue/writeback priority is by PC, not age** (D2): can pick a younger
  instruction first across loop iterations (performance only).
- **No halt:** `ECALL` is a bubble, so the core keeps fetching after the
  program's last instruction (and may execute data words, including ones that
  decode as jumps). Simulations end at `TIMEOUT`, like `verilog/` and
  `verilog_ss/`; `cmp_ooo_spike.py` finds the program end by dispatch order.
  `SIM_DONE` in `signals.h` is left undefined for that reason.
- `MULH*`/`REM*`, CSRs, exceptions and interrupts are not implemented (§3).
- One instruction fetched, dispatched, issued and written back per cycle.

## 13. Guidance for changing the core

1. Read `pd.v`, `instr_status.v`, `func_unit_status.v` and `reg_status_table.v`
   together before changing a stage interface; they are tightly coupled.
2. Keep the producer FU tag, the architectural register number and the
   instruction identity (`ist_idx`) distinct. Sequence numbers are for testing
   only (the compare derives them from dispatch order) — never use them, or
   PCs, for correctness decisions.
3. Change a design decision in `plan.md` §1 first, then the RTL.
4. Keep shared code identical to `verilog/` apart from documented OoO changes;
   never edit `verilog/` or `verilog_ss/` from OoO work.
5. After any RTL change run `python3 run_scripts.py`; for timing changes also
   `make diff_golden` against `verif/golden_sim/` and refresh the golden traces
   only when the change is intended.
