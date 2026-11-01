#!/usr/bin/env python3
"""
Compare processor writeback trace vs spike commit trace.

Reads [W] lines from a processor trace and a spike commit trace,
then compares register write sequences commit-by-commit.

Out-of-order writeback (W_SEQ):
    An out-of-order core can complete register writes in any order, so
    trace-line order no longer matches Spike's commit order. Each [W] line
    may therefore carry a 6th field, W_SEQ, printed in hex like the others:

        [W] 01000004 1 02 00000005 00000003
        prefix pc      we rd value    seq

    seq is the program-order number of that register write: the core hands
    out 0, 1, 2, ... at issue, counting only instructions that write a
    register other than x0, which is exactly the set of commits in Spike's
    log. Write N is therefore compared with Spike commit N, whatever order
    the writebacks happened in. A seq with no writeback is reported as
    MISSING; a seq written back twice, a seq that is not hex, or a seq on
    only some lines is a FAIL.

    Traces without the field (in-order cores) are compared in trace-line
    order, as before.

The processor may keep committing after the program ends (it spins until
TIMEOUT), so processor commits past the end of Spike's log are ignored.
Spike commits with no matching processor commit are a FAIL.

Usage:
    python3 cmp_wb_spike.py <proc_trace> <spike_trace> [--out <report>]

Exit: 0 = PASS, 1 = FAIL
"""

import argparse
import sys
from pathlib import Path

BAD_SEQ = -1  # a 6th field was present but was not hex


def parse_proc_trace(path: Path) -> list:
    """Extract register commits from processor [W] trace lines.

    Looks for lines like:
        [W] 01000004 1 02 00000005             (no seq)
        [W] 01000004 1 02 00000005 00000003    (with W_SEQ)
        prefix pc write_enable rd value [seq]

    Returns list of (pc, rd, value, seq) tuples where write_enable=1 and
    rd != 0. seq is None if the line has no 6th field, BAD_SEQ if the field
    is not hex.
    """
    commits = []
    with open(path) as f:
        for line in f:
            line = line.strip()
            if not line.startswith("[W]"):
                continue
            parts = line.split()
            # [W] pc write_enable rd value [seq]
            if len(parts) < 5:
                continue
            we = parts[2]
            rd = parts[3]
            val = parts[4]
            if we != "1":
                continue
            if rd == "00" or rd == "0":
                continue
            pc = parts[1].lower().zfill(8)
            rd_int = int(rd, 16) if len(rd) <= 2 else int(rd)
            val_norm = val.lower().zfill(8)
            seq = None
            if len(parts) >= 6:
                try:
                    seq = int(parts[5], 16)
                except ValueError:
                    seq = BAD_SEQ
            commits.append((pc, rd_int, val_norm, seq))
    return commits


def parse_spike_trace(path: Path) -> list:
    """Load spike commit trace.

    Format: <pc_hex8> <rd_dec> <value_hex8>
    Returns list of (pc, rd, value) tuples
    """
    commits = []
    with open(path) as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            parts = line.split()
            if len(parts) < 3:
                continue
            pc = parts[0].lower().zfill(8)
            rd_int = int(parts[1])
            val = parts[2].lower().zfill(8)
            commits.append((pc, rd_int, val))
    return commits


def align(proc_commits: list, n_spike: int) -> tuple:
    """Line processor commits up with Spike's commit numbers 0..n_spike-1.

    Returns (aligned, by_seq, problems): aligned[i] is the processor's
    (pc, rd, value) for Spike commit i, or None if it never wrote back;
    by_seq says whether W_SEQ was used; problems lists FAIL reasons that
    are not plain value mismatches.
    """
    problems = []
    seqs = [c[3] for c in proc_commits]
    n_with_seq = sum(1 for s in seqs if s is not None)

    if n_with_seq == 0:
        aligned = [(pc, rd, val) for pc, rd, val, _ in proc_commits[:n_spike]]
        return aligned + [None] * (n_spike - len(aligned)), False, problems

    n_bad = seqs.count(BAD_SEQ)
    if n_bad:
        problems.append(f"{n_bad} [W] line(s) have a W_SEQ field that is not hex")
    if n_with_seq != len(proc_commits):
        problems.append(f"only {n_with_seq}/{len(proc_commits)} register writes carry a W_SEQ field")

    by_seq = {}
    dups = set()
    for pc, rd, val, seq in proc_commits:
        if seq is None or seq == BAD_SEQ:
            continue
        if seq in by_seq:
            dups.add(seq)
        else:
            by_seq[seq] = (pc, rd, val)
    if dups:
        shown = ", ".join(f"{s:x}" for s in sorted(dups)[:5])
        problems.append(f"{len(dups)} W_SEQ value(s) written back more than once (seq {shown})")
    return [by_seq.get(i) for i in range(n_spike)], True, problems


def compare(proc_commits: list, spike_commits: list, bench_name: str, out_path=None):
    """Compare processor commits (from parse_proc_trace) with Spike's.

    Returns (passed, n_mismatches, n_missing, n_compared, by_seq, problems, aligned).
    """
    aligned, by_seq, problems = align(proc_commits, len(spike_commits))
    if not spike_commits:
        problems.append("spike trace has no commits; nothing to compare against")

    n = len(spike_commits)
    mismatches = 0
    missing = 0
    rows = []
    for i in range(n):
        p = aligned[i]
        s = spike_commits[i]
        if p is None:
            missing += 1
            rows.append((i, "MISSING ", ("-", "-", "-"), s))
            continue
        ok = p == s
        if not ok:
            mismatches += 1
        rows.append((i, "OK      " if ok else "MISMATCH", p, s))
    if missing:
        problems.append(f"{missing} of {n} spike commits were never written back")

    passed = mismatches == 0 and not problems

    if out_path:
        Path(out_path).parent.mkdir(parents=True, exist_ok=True)
        with open(out_path, "w") as f:
            f.write(f"Benchmark: {bench_name}\n")
            f.write(f"Compared: {n} commits  Mismatches: {mismatches}  Missing: {missing}\n")
            f.write(f"Proc commits: {len(proc_commits)}  Spike commits: {n}\n")
            f.write(f"Matched by: {'W_SEQ' if by_seq else 'trace order'}\n")
            for p in problems:
                f.write(f"PROBLEM: {p}\n")
            f.write("\n")
            header = f"{'#':>4}  {'':8}  {'PROC_PC':8}  {'RD':>3}  {'PROC_VAL':8}    {'SPIKE_PC':8}  {'RD':>3}  {'SPIKE_VAL':8}\n"
            f.write(header)
            f.write("-" * len(header) + "\n")
            for i, status, (p_pc, p_rd, p_val), (s_pc, s_rd, s_val) in rows:
                f.write(f"{i:>4}  {status}  {p_pc:8}  {p_rd:>3}  {p_val:8}    {s_pc}  {s_rd:>3}  {s_val}\n")

    return passed, mismatches, missing, n, by_seq, problems, aligned


def summarize(bench_name, spike_commits, result, max_show=5) -> list:
    """PASS/FAIL line, any problems, and the first few mismatching commits."""
    passed, mismatches, missing, n, by_seq, problems, aligned = result
    tag = " [matched by W_SEQ]" if by_seq else ""
    if passed:
        return [f"PASS: {bench_name} ({n} commits){tag}"]
    lines = [f"FAIL: {bench_name} ({mismatches} mismatches, {missing} missing, {n} commits){tag}"]
    lines += [f"  PROBLEM: {p}" for p in problems]
    shown = 0
    for i in range(n):
        if shown >= max_show:
            break
        p, s = aligned[i], spike_commits[i]
        if p != s:
            got = "never written back" if p is None else f"pc={p[0]} rd={p[1]} val={p[2]}"
            lines.append(f"  [{i}] PROC:  {got}")
            lines.append(f"  [{i}] SPIKE: pc={s[0]} rd={s[1]} val={s[2]}")
            shown += 1
    return lines


def main() -> int:
    parser = argparse.ArgumentParser(description="Compare processor vs spike register commits")
    parser.add_argument("proc_trace", help="Processor trace file (FDXMW format)")
    parser.add_argument("spike_trace", help="Spike commit trace file")
    parser.add_argument("--out", help="Write detailed report to this file")
    args = parser.parse_args()

    proc_path = Path(args.proc_trace)
    spike_path = Path(args.spike_trace)
    bench_name = proc_path.stem

    if not proc_path.exists():
        print(f"ERROR: processor trace not found: {proc_path}", file=sys.stderr)
        return 1
    if not spike_path.exists():
        print(f"ERROR: spike trace not found: {spike_path}", file=sys.stderr)
        return 1

    proc_commits = parse_proc_trace(proc_path)
    spike_commits = parse_spike_trace(spike_path)

    result = compare(proc_commits, spike_commits, bench_name, args.out)
    print("\n".join(summarize(bench_name, spike_commits, result)))
    return 0 if result[0] else 1


if __name__ == "__main__":
    sys.exit(main())
