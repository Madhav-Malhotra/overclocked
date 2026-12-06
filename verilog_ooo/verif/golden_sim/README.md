# golden_sim

Known-good OoO event traces (`<bench>.trace`, format in `../README.md`) of every
benchmark that passes against spike, used as timing regression references.

Each golden trace is the simulation trace **cut one cycle after the program
end** (the cycle of the program's last writeback, the `cycles` of the IPC line):
the core keeps fetching after the final `ecall` until `TIMEOUT`, and those
lines carry no information. `cmp_sim_trace.py` compares the first
`len(golden) - 1` lines, so the cut keeps the whole program in the compare.

Compare a new run against it (cycle numbers included, so this flags timing
changes too):

```sh
cd ../scripts
make run_bench BENCH=<name>                         # writes ../sim/verilator/test_pd/<name>.trace
make diff_golden MEM_PATH=<path/to/name.x>          # report: ../diffs/sim/<name>.diff
```

To add or refresh a golden trace after an **intended** timing change (and only
once the benchmark passes `make run_and_verify BENCH=<name>`), take `<cycles>`
from its PASS line (`IPC ... (<instr> instr / <cycles> cycles)`) and run, from
`verif/scripts`:

```sh
awk -v end=<cycles> '{ c = substr($NF, 2) + 0 } c <= end + 1' \
    ../sim/verilator/test_pd/<name>.trace > ../golden_sim/<name>.trace
```

Correctness is always judged against spike (`cmp_ooo_spike.py`); golden traces
only detect unintended changes in OoO timing/ordering.
