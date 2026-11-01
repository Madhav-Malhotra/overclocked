#!/usr/bin/env python3
"""
Test the out-of-order (W_SEQ) Spike comparison without an out-of-order core.

Takes the processor traces from the last benchmark run (which carry W_SEQ),
shuffles their register writebacks out of program order -- what an OoO core
would produce -- and checks that cmp_wb_spike.py:

  - still PASSes the shuffled trace (it matches write N to Spike commit N),
  - FAILs it once the seq numbers are stripped (so the seq is what makes it pass),
  - catches injected bugs in the shuffled trace: a wrong value, a lost
    writeback, a duplicated writeback, and two swapped seq numbers.

The shuffled traces are written to verif/sim/ooo_test/<bench>.trace ([W] lines
only) so you can look at them or run cmp_wb_spike.py on them yourself.

Run the benchmarks first, then this:
    make run_all_benchmarks_no_build
    python3 test_ooo_compare.py [--max-delay N] [--seed N] [--bench NAME ...]

Exit: 0 if every check behaves as expected, 1 otherwise.
"""

import argparse
import random
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import cmp_wb_spike  # noqa: E402

VERIF = Path(__file__).resolve().parent.parent
SIM_DIR = VERIF / "sim" / "verilator" / "parallel"
SPIKE_DIR = VERIF / "spike_traces"
OUT_DIR = VERIF / "sim" / "ooo_test"


def shuffle(commits: list, max_delay: int, rng: random.Random) -> list:
    """Reorder writebacks: each one completes up to max_delay slots late."""
    return sorted(commits, key=lambda c: c[3] + rng.uniform(0, max_delay))


def write_trace(path: Path, commits: list):
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, "w") as f:
        for pc, rd, val, seq in commits:
            f.write(f"[W] {pc} 1 {rd:02x} {val} {seq:08x}\n")


def passes(commits: list, spike: list) -> bool:
    return cmp_wb_spike.compare(commits, spike, "test")[0]


def run_checks(proc: list, spike: list, max_delay: int, rng: random.Random) -> tuple:
    """Return (shuffled trace, n reordered, [(check name, expected, behaved)])."""
    n = len(spike)
    ooo = shuffle(proc, max_delay, rng)
    reordered = sum(1 for i, c in enumerate(ooo[:n]) if c[3] != i)

    # pick a write inside Spike's range to corrupt
    k = rng.randrange(n)
    i = next(j for j, c in enumerate(ooo) if c[3] == k)
    pc, rd, val, seq = ooo[i]

    checks = [("shuffled", "PASS", passes(ooo, spike))]

    if reordered:
        stripped = [(c[0], c[1], c[2], None) for c in ooo]
        checks.append(("seq stripped", "FAIL", not passes(stripped, spike)))

    bad = list(ooo)
    bad[i] = (pc, rd, f"{int(val, 16) ^ 1:08x}", seq)
    checks.append(("wrong value", "FAIL", not passes(bad, spike)))

    bad = ooo[:i] + ooo[i + 1:]
    r = cmp_wb_spike.compare(bad, spike, "test")
    checks.append(("lost write-back", "FAIL", not r[0] and r[2] == 1))

    bad = ooo + [ooo[i]]
    checks.append(("duplicate write-back", "FAIL", not passes(bad, spike)))

    if n > 1:
        j = next(j for j, c in enumerate(ooo) if c[3] == (k + 1) % n)
        if ooo[i][:3] != ooo[j][:3]:
            bad = list(ooo)
            bad[i] = (*ooo[i][:3], ooo[j][3])
            bad[j] = (*ooo[j][:3], ooo[i][3])
            checks.append(("seqs swapped", "FAIL", not passes(bad, spike)))

    return ooo, reordered, checks


def main() -> int:
    parser = argparse.ArgumentParser(description="Test the W_SEQ comparison on shuffled traces")
    parser.add_argument("--max-delay", type=int, default=8,
                        help="How many slots late a writeback may complete (default 8)")
    parser.add_argument("--seed", type=int, default=1)
    parser.add_argument("--bench", nargs="+", help="Only these benchmarks")
    args = parser.parse_args()

    names = sorted(d.name[len("bench_"):] for d in SIM_DIR.glob("bench_*") if d.is_dir())
    if args.bench:
        names = [n for n in names if n in args.bench]
    if not names:
        print(f"ERROR: no benchmark runs in {SIM_DIR}; run 'make run_all_benchmarks_no_build' first",
              file=sys.stderr)
        return 1

    n_wrong = 0
    n_skip = 0
    total_reordered = 0
    print(f"{'benchmark':34} {'writes':>6} {'out of order':>12}  result")
    for name in names:
        trace = SIM_DIR / f"bench_{name}" / f"{name}.trace"
        spike_path = SPIKE_DIR / f"{name}.trace"
        if not trace.exists() or not spike_path.exists():
            print(f"{name:34} {'':>6} {'':>12}  SKIP (trace or spike trace missing)")
            n_skip += 1
            continue
        proc = cmp_wb_spike.parse_proc_trace(trace)
        spike = cmp_wb_spike.parse_spike_trace(spike_path)
        if not proc or any(c[3] is None or c[3] == cmp_wb_spike.BAD_SEQ for c in proc):
            print(f"{name:34} {'':>6} {'':>12}  SKIP (no W_SEQ: old run, or W_SEQ not defined in signals.h)")
            n_skip += 1
            continue
        if not spike or not passes(proc, spike):
            print(f"{name:34} {'':>6} {'':>12}  SKIP (trace already fails vs Spike; fix that first)")
            n_skip += 1
            continue

        rng = random.Random(f"{args.seed}:{name}")
        ooo, reordered, checks = run_checks(proc, spike, args.max_delay, rng)
        write_trace(OUT_DIR / f"{name}.trace", ooo)
        total_reordered += reordered

        wrong = [f"{c} (expected {exp})" for c, exp, ok in checks if not ok]
        n_wrong += bool(wrong)
        result = f"OK ({len(checks)} checks)" if not wrong else "WRONG: " + ", ".join(wrong)
        print(f"{name:34} {len(spike):>6} {reordered:>12}  {result}")

    n_tested = len(names) - n_skip
    print(f"\n{n_tested - n_wrong}/{n_tested} benchmarks behaved as expected"
          + (f" ({n_skip} skipped)" if n_skip else "")
          + f"; {total_reordered} writebacks were out of program order")
    print(f"Shuffled traces: {OUT_DIR}")
    if n_tested == 0:
        print("ERROR: nothing was tested (no traces with W_SEQ)", file=sys.stderr)
        return 1
    return 1 if n_wrong else 0


if __name__ == "__main__":
    sys.exit(main())
