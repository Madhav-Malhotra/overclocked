# Testing the writeback sequence numbers (W_SEQ)

How the sequence number works, and the exact commands to test it in
**`verilog/`** (option 1, in-order core) and **`verilog_ooo/`** (option 2,
out-of-order core). Every command and output below was run and checked.
More detail: `verilog/verif/SPIKE_COMPARE.md` (same file in `verilog_ooo/verif/`).

---

## 1. How it works (2-minute version)

`make run_all_benchmarks` compares the processor's register writes against
**Spike**, which lists every register write in program order. An out-of-order
core can finish a younger instruction before an older one, so its write-backs
come out in the wrong order and a line-by-line comparison fails even when every
value is right.

**Fix:** every instruction that writes a register gets a number in program order.

- The number is handed out at **issue** (issue is always in program order).
- Only instructions that write **rd ≠ x0** get one (not stores, branches, ecall).
- It starts at **0** after reset and goes 0, 1, 2, ...
- It travels with the instruction and is printed as the **6th field** of its `[W]` line (hex).

Because Spike's list contains exactly those writes, **seq N = Spike commit N**:

```
program              seq     write-backs happen as:          Spike's list:
0: addi x1,x0,5   ->  0      [W] ... 01 00000005 00000000     commit 0: x1 = 5
1: sw   x1,0(x2)  ->  -      [W] ... 04 00000001 00000002     commit 1: x3 = 25
2: mul  x3,x1,x1  ->  1      [W] ... 03 00000019 00000001     commit 2: x4 = 1
3: addi x4,x0,1   ->  2        (mul finished last)
```

The comparator puts seq 0 next to commit 0, seq 1 next to commit 1, and so on,
so the order the lines appear in doesn't matter.

`[W]` line format: `[W] pc write_enable rd value seq`

---

## 2. Option 1: `verilog/` (in-order core, working now)

The in-order pipeline's write-backs are already in order, but it prints the seq
number anyway, so the full check works here today.

**Where it's done**

| File | What it does |
|---|---|
| `design/code/pd.v` ("WRITEBACK SEQUENCE NUMBER") | gives the number when an instruction moves Decode→Execute (not stalled/flushed) and will write rd ≠ x0; carries it to `seq_mw_r` |
| `design/signals.h` | `` `define W_SEQ seq_mw_r `` |
| `verif/tests/trace_dump.h` | prints it as the 6th `[W]` field |
| `verif/scripts/cmp_wb_spike.py` | matches seq N to Spike commit N |
| `verif/scripts/run_benchmarks_parallel.py` | what `make run_all_benchmarks` runs; uses `cmp_wb_spike.py` |
| `verif/scripts/test_ooo_compare.py` | `make test_ooo_compare`: tests the out-of-order matching |

### Step 1: run everything
```bash
cd ~/Repositories/Design_proj/overclocked/verilog/verif/scripts
make run_all_benchmarks
```
Expected (about 1–2 min):
```
PASS: gcd (42 commits) [matched by W_SEQ]
...
  Passed:  53
  Failed:  0
  Skipped: 0
```
Every line must say **`[matched by W_SEQ]`**, which means the seq numbers were used.
(`make run_all_benchmarks_no_build` is the same without rebuilding the programs.)

### Step 2: look at the seq numbers
```bash
cd ~/Repositories/Design_proj/overclocked/verilog/verif
grep '^\[W\]' sim/verilator/parallel/bench_gcd/gcd.trace | awk '$3=="1"' | head -5
head -5 spike_traces/gcd.trace
```
The two outputs, side by side:
```
[W] 01000000 1 02 01100000 00000000        01000000 2 01100000
[W] 01000004 1 02 01100000 00000001        01000004 2 01100000
[W] 01000008 1 01 0100000c 00000002        01000008 1 0100000c
[W] 0100002c 1 0a 00001000 00000003        0100002c 10 00001000
[W] 01000030 1 0a 00000800 00000004   ...
  processor trace (last field = seq)         Spike (pc rd value)
```
(`awk '$3=="1"'` hides cycles with no register write. Spike's rd is decimal, the trace's is hex: `0a` = 10.)

### Step 3: compare one benchmark by hand
```bash
python3 scripts/cmp_wb_spike.py sim/verilator/parallel/bench_gcd/gcd.trace spike_traces/gcd.trace --out /tmp/gcd.diff
head -10 /tmp/gcd.diff
```
Output (abridged):
```
PASS: gcd (42 commits) [matched by W_SEQ]

Benchmark: gcd
Compared: 42 commits  Mismatches: 0  Missing: 0
Matched by: W_SEQ
   #            PROC_PC    RD  PROC_VAL    SPIKE_PC   RD  SPIKE_VAL
   0  OK        01000000    2  01100000    01000000    2  01100000
```
The `#` column is the seq number / Spike commit number.

### Step 4: test out-of-order write-backs
```bash
cd ~/Repositories/Design_proj/overclocked/verilog/verif/scripts
make test_ooo_compare
```
This takes the traces from Step 1, **shuffles their write-backs out of order**
(keeping each one's seq number, as an out-of-order core would), writes them to
`verif/sim/ooo_test/`, and checks the comparator on each one:

| Check | Must give |
|---|---|
| shuffled trace | PASS |
| shuffled trace with seq numbers removed | FAIL (proves the seq is what makes it pass) |
| one wrong value / one lost write-back / one duplicate / two swapped seq numbers | FAIL |

Expected:
```
rv32uim-p-div                         150          135  OK (6 checks)
...
53/53 benchmarks behaved as expected (1 skipped); 7493 writebacks were out of program order
```
(The skip is an old `rv32uim-p-mul8` folder from an earlier run; it's harmless.)
Options: `python3 test_ooo_compare.py --max-delay 20 --seed 5 --bench gcd`.

### Step 5: break it yourself
Run Steps 1 and 4 first (they make the traces this uses), then:
```bash
bash ~/Repositories/Design_proj/overclocked/verilog/verif/scripts/break_seq_demo.sh
```
It works from any folder. It takes the shuffled trace `sim/ooo_test/rv32uim-p-div.trace`,
breaks the write-back with seq `00000010` (= commit 16) in four ways, and shows
what you should get next to what you got:

```
== 0. shuffled trace, unchanged
   expect: PASS ... [matched by W_SEQ]
   got:    PASS: rv32uim-p-div (150 commits) [matched by W_SEQ]

== 1. lose a write-back (delete seq 00000010)
   expect: FAIL ... 1 missing ... [16] PROC: never written back
   got:    FAIL: lost (0 mismatches, 1 missing, 150 commits) [matched by W_SEQ]
   got:      PROBLEM: 1 of 150 spike commits were never written back
   got:      [16] PROC:  never written back

== 2. write back twice (copy seq 00000010)
   expect: FAIL ... written back more than once (seq 10)
   got:    FAIL: dup (0 mismatches, 0 missing, 150 commits) [matched by W_SEQ]
   got:      PROBLEM: 1 W_SEQ value(s) written back more than once (seq 10)

== 3. wrong value (seq 00000010 -> deadbeef)
   expect: FAIL ... 1 mismatches ... [16] PROC: ... val=deadbeef
   got:    FAIL: value (1 mismatches, 0 missing, 150 commits) [matched by W_SEQ]
   got:      [16] PROC:  pc=0100004c rd=2 val=deadbeef

== 4. remove all seq numbers
   expect: FAIL ... many mismatches (out of order without seq)
   got:    FAIL: noseq (135 mismatches, 0 missing, 150 commits)
```
Case 4 shows why the seq number is needed: the same write-backs, out of order,
fail without it. Another benchmark: `bash .../break_seq_demo.sh gcd`.
If it says `Missing ...`, run Steps 1 and 4 first.

To do one case by hand instead (all in one terminal, from `verilog/verif`):
```bash
cd ~/Repositories/Design_proj/overclocked/verilog/verif
grep -v ' 00000010$' sim/ooo_test/rv32uim-p-div.trace > /tmp/t.trace
python3 scripts/cmp_wb_spike.py /tmp/t.trace spike_traces/rv32uim-p-div.trace
```

---

## 3. Option 2: `verilog_ooo/` (out-of-order core from `hw/ooo`)

**Status:** the test setup is ready, but the out-of-order core doesn't compile
yet and has no Write Result stage, so `make` fails for now:
```bash
cd ~/Repositories/Design_proj/overclocked/verilog_ooo/verif/scripts
make run_bench BENCH=rv32ui-p-add
# %Error: design/code/pd.v:90:9: syntax error, unexpected IDENTIFIER-for-type
```

**What's set up**

| File | State |
|---|---|
| `design/signals.h` | F and D point at the OoO `pd.v` (`f_pc`, `d_opcode`, ...). The `W_*` + `W_SEQ` lines are a **commented template** to fill in. |
| `verif/tests/trace_dump.h` | prints a stage's line **only if that stage is defined** in `signals.h`. A scoreboard has no single R/E/M stage, so only `W_*` + `W_SEQ` are needed. |
| `verif/scripts/design.f` | the OoO modules |
| `design/design_wrapper.v` | doesn't pass `USE_MULTICYCLE_MULT` (the OoO `pd` has no such port) |
| `verif/scripts/` | same comparator, runner and `test_ooo_compare` as `verilog/` |

### Test A: prove the setup works now (stand-in core)
Copies `verilog_ooo` to `/tmp`, swaps in the in-order core, and uses a
`signals.h` with **only** what the OoO core must provide. Nothing in the repo changes.
```bash
cd ~/Repositories/Design_proj/overclocked
D=/tmp/ooo_standin
rm -rf $D && mkdir -p $D
rsync -a --exclude 'verif/sim/' --exclude 'verif/diffs/' verilog_ooo/ $D/
rm -rf $D/design/code && cp -R verilog/design/code $D/design/code
cp verilog/verif/scripts/design.f $D/verif/scripts/design.f
cp verilog/design/design_wrapper.v $D/design/design_wrapper.v
cat > $D/design/signals.h <<'EOF'
`define W_PC                pc_mw_r
`define W_ENABLE            reg_wen
`define W_DESTINATION       addr_rd_mw_r
`define W_DATA              data_rd_w
`define W_SEQ               seq_mw_r
`define TOP_MODULE          pd
EOF
cd $D/verif/scripts
make run_all_benchmarks_no_build
make test_ooo_compare
```
Expected:
```
  Passed:  59
  Failed:  0
59/59 benchmarks behaved as expected; 7644 writebacks were out of program order
```
And the traces contain **only** `[W]` lines (no F/D/R/E/M defined):
```bash
cut -c1-3 $D/verif/sim/verilator/parallel/bench_gcd/gcd.trace | sort -u     # -> [W]
```

### Test B: when the out-of-order core is finished
1. **Fix the compile errors** (found by Verilator, in the `hw/ooo` code):
   - `pd.v:90`: parameters go before the instance name: `decoder #(...) dec (...)` (same for `reg_status_table`); missing `,` before `.fu_id_out()`; missing `;` after `dmemory dmem(...)`
   - `decoder.v:24`: syntax error in the port list
   - `dmemory.v:22`: `input [DATAW-1] r_pc` → `[DATAW-1:0]` (same on `w_pc`)
   - `func_unit_status.v:7`: `;` should be `,` in the parameter list
   - `instr_status.v:102`: `ds_func3`/`ds_func7` → `ds_funct3`/`ds_funct7`
   - `reg_status_table.v`: `ADDRQ` → `ADDRW`, undeclared `i`, `reg_id_out` doesn't exist
   - also: `f_pc`, `d_pc`, `f_instr_out` are `reg [32:0]` (33 bits); probably meant `[31:0]`
2. **Add the counter at issue** (copy the idea from `verilog/design/code/pd.v`):
   ```verilog
   reg [31:0] wb_seq_next;                         // next number to hand out
   always @(posedge clock)
     if (reset)                          wb_seq_next <= 0;
     else if (issue && issue_writes_reg) wb_seq_next <= wb_seq_next + 1;
   // on issue:      fu_wb_seq[issue_fu] <= wb_seq_next;
   // on writeback:  assign w_seq = fu_wb_seq[writing_fu];
   ```
   `issue_writes_reg` = writes rd ≠ x0 and is not a store/branch/ecall.
   This is separate from the scoreboard's own `Seq` age field, which numbers
   *every* instruction (stores and branches too).
3. **Uncomment the `W_*` lines in `design/signals.h`** and point them at the
   core's write-back signals (pc, write enable, rd, data, `w_seq`).
4. **Run it:**
   ```bash
   cd ~/Repositories/Design_proj/overclocked/verilog_ooo/verif/scripts
   make run_all_benchmarks
   ```
   Every PASS line must say `[matched by W_SEQ]`. Then `make test_ooo_compare`
   and Steps 2, 3 and 5 from option 1 work the same here (use `verilog_ooo/verif`;
   the script is `verilog_ooo/verif/scripts/break_seq_demo.sh`).

---

## 4. If something's wrong

| You see | Likely cause |
|---|---|
| PASS lines **without** `[matched by W_SEQ]` | `W_SEQ` not defined in `signals.h` (trace compared in line order; wrong for OoO) |
| every commit `MISSING` | `W_*` not defined, or the core never writes back |
| every commit `MISMATCH` from #0 | counter doesn't start at 0, or counts the wrong instructions (stores/branches/x0) |
| one `MISSING`, everything else OK | an instruction got a number but never wrote back |
| `written back more than once` | a number was re-used, or a write-back was reported twice |
| `SKIP (no W_SEQ ...)` in `test_ooo_compare` | that sim folder is from an old run; re-run `make run_all_benchmarks_no_build` |
| by-hand compare fails but `make` passed | old `spike_traces/` file; `make` regenerates them, so run it again first |
| `make run_all_benchmarks` runs 53 or 59, not 54/61 | `rv32uim-p-mul8` / `superscalar_mul_branch` have no `.s` source and the rebuild deletes them; `make run_all_benchmarks_no_build` keeps them if their `.x` files exist |
