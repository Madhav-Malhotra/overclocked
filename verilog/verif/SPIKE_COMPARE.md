# Comparing the processor against Spike (including out-of-order writeback)

`make run_all_benchmarks` runs every benchmark on the processor, runs the same
program on **Spike** (the reference RISC-V simulator), and checks that the
processor wrote the same values to the same registers, in the same program order.

This file explains how that check works when writebacks happen **out of order**,
what the sequence number (`W_SEQ`) is, and which commands to run.

---

## 1. What gets compared

| File | Made by | Contains |
|---|---|---|
| `sim/verilator/parallel/bench_<name>/<name>.trace` | the processor (Verilator sim) | one `[W]` line per cycle: the register write that finished that cycle |
| `spike_traces/<name>.trace` | Spike (`spike --log-commits`) | every register write, **in program order**: `pc rd value` |
| `diffs/spike/<name>.diff` | `cmp_wb_spike.py` | side-by-side report, one row per Spike commit |

Only register writes to x1–x31 are compared. Stores, branches and writes to x0
don't appear in Spike's list, so they're ignored on the processor side too.

## 2. Why order is a problem

An in-order pipeline finishes instructions in program order, so its N-th `[W]`
write lines up with Spike's N-th commit and you can compare line by line.

An out-of-order core doesn't. A slow instruction (multiply, load) can finish
**after** a younger, fast one:

```
program order          finishes (writeback order)
0: addi x1, x0, 5      addi x1      <- fast
1: sw   x1, 0(x2)      addi x4      <- fast, but younger than the mul
2: mul  x3, x1, x1     mul  x3      <- slow, finishes last
3: addi x4, x0, 1
```

Spike's list is `x1=5, x3=25, x4=1`. The processor's writes, in the order they
happened, are `x1, x4, x3`, so comparing line by line says "line 1 is wrong",
even though every value is correct.

## 3. The sequence number (W_SEQ)

The fix is to label each register write with **its position in program order**,
and compare by label instead of by line.

**Rule:** when an instruction **issues** (issue is in program order, even in an
out-of-order core), if it will write a register other than x0 it gets the next
number: 0, 1, 2, ... Stores, branches, ecalls and writes to x0 don't get a number.
The number travels with the instruction and is printed on its `[W]` line.

Same example:

| Program | Writes a register? | seq |
|---|---|---|
| `addi x1, x0, 5` | yes | 0 |
| `sw x1, 0(x2)` | no | — |
| `mul x3, x1, x1` | yes | 1 |
| `addi x4, x0, 1` | yes | 2 |

The trace (6th field = seq, in hex like every other field):

```
[W] 01000000 1 01 00000005 00000000    <- seq 0 : x1 = 5
[W] 0100000c 1 04 00000001 00000002    <- seq 2 : x4 = 1   (finished early)
[W] 01000008 1 03 00000019 00000001    <- seq 1 : x3 = 25  (finished late)
```

Because only register writes get numbers, **seq N is exactly Spike's commit N**:

| seq | processor wrote | Spike commit N | result |
|---|---|---|---|
| 0 | x1 = 5 | x1 = 5 | OK |
| 1 | x3 = 25 | x3 = 25 | OK |
| 2 | x4 = 1 | x4 = 1 | OK |

The order the lines appear in no longer matters.

### Why not just sort by PC?
The PC says *where* an instruction is, not *when* it ran. A loop runs the same PC
many times (e.g. `gcd` writes x10 from PC `0100003c` 15 times), so the PC can't
tell the 1st run from the 15th, and jumps/calls go to lower PCs.

### What the seq number also catches
| Problem in the core | What the comparator reports |
|---|---|
| A write-back never happened | that commit is `MISSING` (seq N absent) |
| A write-back happened twice | `seq ... written back more than once` |
| Wrong value / wrong register | `MISMATCH` on that commit |
| Seq not hex, or on only some lines | FAIL with the reason |

Writes after the end of Spike's list are ignored: the processor keeps spinning
after the program ends until `TIMEOUT`.

## 4. Commands

Run from `verif/scripts/`:

```bash
cd verif/scripts

# Full flow: build benchmarks -> simulate -> Spike -> compare
make run_all_benchmarks

# Same, without rebuilding the benchmark programs (faster; also keeps rv32uim-p-mul8,
# which has no .s source and is deleted by the rebuild)
make run_all_benchmarks_no_build

# Use the multicycle multiplier
make run_all_benchmarks_no_build MULTICYCLE=1

# Test the out-of-order comparison itself (no OoO core needed): shuffles the
# last run's write-backs out of order and checks the comparator still PASSes
# them and still catches injected bugs. Run one of the commands above first.
make test_ooo_compare
python3 test_ooo_compare.py --max-delay 20 --seed 5 --bench gcd rv32uim-p-div
```

Compare one benchmark by hand (from `verif/`):

```bash
cd verif
python3 scripts/cmp_wb_spike.py sim/verilator/parallel/bench_gcd/gcd.trace \
    spike_traces/gcd.trace --out gcd.diff
```

Look at the seq numbers in a trace (`$3=="1"` hides cycles with no register write):

```bash
grep '^\[W\]' sim/verilator/parallel/bench_gcd/gcd.trace | awk '$3=="1"' | head
```

Look at a shuffled (out-of-order) trace from `make test_ooo_compare`, and compare it:

```bash
head sim/ooo_test/rv32uim-p-div.trace
python3 scripts/cmp_wb_spike.py sim/ooo_test/rv32uim-p-div.trace spike_traces/rv32uim-p-div.trace
```

## 5. Reading the results

```
PASS: gcd (42 commits) [matched by W_SEQ]
```
`[matched by W_SEQ]` means the trace had seq numbers and they were used. Without
it, the trace had no seq field and was compared in line order (fine for an
in-order core, wrong for an out-of-order one).

```
FAIL: gcd (1 mismatches, 1 missing, 42 commits) [matched by W_SEQ]
  PROBLEM: 1 of 42 spike commits were never written back
  [17] PROC:  never written back
  [17] SPIKE: pc=0100003c rd=10 val=00000420
```
The number in brackets is the commit/seq number. The full side-by-side report is
`diffs/spike/<name>.diff` (`OK`, `MISMATCH` or `MISSING` per commit).

`make test_ooo_compare` prints one row per benchmark:
```
rv32uim-p-div        150   135  OK (6 checks)
...
N/N benchmarks behaved as expected; ... writebacks were out of program order
```
`OK` means: the shuffled trace PASSed; with seq numbers removed it FAILed; and
a wrong value, a lost write-back, a duplicated write-back and swapped seq
numbers were each caught. `SKIP` rows are old sim folders from an earlier run.

## 6. How the trace gets the seq number

| File | Role |
|---|---|
| `design/code/pd.v` | the core hands out the numbers and carries them to writeback |
| `design/signals.h` | `` `define W_SEQ <signal> `` points the trace at that signal |
| `verif/tests/trace_dump.h` | prints `W_SEQ` as the 6th `[W]` field if it's defined |
| `verif/scripts/cmp_wb_spike.py` | matches seq N to Spike commit N |
| `verif/scripts/run_benchmarks_parallel.py` | what `make run_all_benchmarks` runs; uses `cmp_wb_spike.py` |

### In this folder (`verilog`)
This is the in-order 5-stage pipeline, so its write-backs are already in program
order; it prints the seq number anyway so the same check (and
`make test_ooo_compare`) works here. In `design/code/pd.v` ("WRITEBACK SEQUENCE
NUMBER"), an instruction gets its number when it moves from Decode to Execute
without being stalled or flushed, if it will write rd != x0 (the same rule as
`reg_wen` in `control_signals.v`). The number moves down the pipeline to
`seq_mw_r`, and `signals.h` has `` `define W_SEQ seq_mw_r ``. It is
verification-only and doesn't change what the processor does.

`make run_all_benchmarks` here covers `individual-instructions/` and
`simple-programs/` (53 benchmarks). `verilog_ooo` also runs `superscalar-tests/`.

The golden-trace diff (`cmp_sim_trace.py`, `make diff_all_benchmarks`) ignores
the extra `[W]` field, since the stored golden traces predate it.

### If the seq numbers are wrong
| Report | Likely cause |
|---|---|
| Many commits `MISSING`, nothing else | `W_SEQ`/`W_*` not defined, or nothing writes back |
| Every commit `MISMATCH` from the start | counter doesn't start at 0, or counts the wrong instructions (stores, branches, x0) |
| One `MISSING`, the rest OK | an instruction got a number but never wrote back |
| `written back more than once` | a number was re-used, or one write-back was reported twice |
