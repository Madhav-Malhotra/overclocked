#!/usr/bin/env python3
"""
Compare an out-of-order core trace against a spike commit trace.

The OoO core writes registers back out of program order, so the scalar
commit-by-commit comparison (verilog/verif/scripts/cmp_wb_spike.py) does not
apply. Instead this script checks three things:

  (a) Per-register write sequences. For every architectural register, the
      ordered list of (pc, value) writes in the core trace must equal spike's.
      This is valid because the WAW dispatch stall keeps all writes to one
      register in program order, even though writes to *different*
      registers interleave freely.
  (b) Final register values (last write per register). Mostly implied by (a);
      reported as a readable summary.
  (c) Stores. The ordered list of (pc, addr, size, data) memory writes must
      equal spike's. Stores reach memory in program order in this design
      (one store FU, reserved dispatch -> WB, in-order dispatch).
  (d) Exact per-instruction match (plan.md Phase 8). Dispatch is in order and
      never on a wrong path, so the k-th [D] line (rows and NONE no-ops) is the
      k-th instruction of the program: its dispatch number is its sequence
      number. Each core register write / store is matched to the spike event
      with the same commit number (spike_trace_gen.py appends it), which must
      be the same instruction (pc) with the same rd/value or addr/size/data,
      and every spike event must be matched once. The first mismatch is
      reported in program order ("instruction #n").

Program end: the simulation runs to TIMEOUT and the core keeps fetching past
the program's final ecall (plan.md D8), so it executes whatever follows -
including data words that decode as jumps, which redirect fetch anywhere, even
back into the program at odd PCs. The end is therefore taken from dispatch
order, which is program order: every spike trace ends with the program's last
recorded event (the tohost store); its instruction is the k-th dispatch of
that PC in the core trace (k = how often spike executed it). Core events of
instructions dispatched AFTER it are past the end and ignored ("past end");
every event dispatched up to it must match spike exactly - an extra write is a
failure ("extra in core"), a missing one too (unless --allow-truncated). Each
[W]/[M] line carries its instr_status row (ist_idx), which links it to the
last [D] with that row before it.

IPC (reported when the program end is reached): instructions = every
instruction the core dispatched up to and including the program-end
instruction (incl. NONE no-ops such as fence; dispatch is in order and never
on a wrong path, so this is the program's dynamic instruction count);
cycles = the cycle of the last writeback of those instructions (cycle 0 = the
first cycle after reset). Printed on the PASS line as
"IPC <ipc> (<instr> instr / <cycles> cycles)".

Inputs
  proc trace  : OoO event trace (verif/tests/trace_dump.h). Uses
                  [D] ist_idx pc ... @cycle
                  [W] pc we rd data ist_idx @cycle
                  [M] pc addr size_bytes data ist_idx @cycle
  spike trace : verif/scripts/spike_trace_gen.py output
                  <pc> <rd_dec> <value> <n>
                  S <pc> <addr> <size_bytes> <data> <n>     (n = commit number)

Options
  --allow-truncated  the simulation stopped early (e.g. TIMEOUT): accept each
                     core sequence being a *prefix* of spike's. Extra or
                     different writes still fail.
  --skip-stores      do not compare stores (e.g. before the [M] event exists).

Exit: 0 = PASS, 1 = FAIL, 2 = usage / missing file.
"""

import argparse
import sys
from collections import OrderedDict, defaultdict
from pathlib import Path


def _hex8(s: str) -> str:
    return s.lower().removeprefix("0x").zfill(8)


def parse_proc_trace(path: Path):
    """Return (reg_writes, stores, x0_writes, dispatch_pcs, dispatch_count, wb_cycles) from an OoO trace.

    reg_writes:   list of (pc, rd, value, d) in trace order, we=1 and rd!=0 only
    stores:       list of (pc, addr, size, data, d) in trace order
    x0_writes:    list of (pc, value, d) for any we=1 write to x0 (always a bug)
    dispatch_pcs: PC of every dispatched instruction, in dispatch order
    dispatch_count: for each entry of dispatch_pcs, the number of [D] lines up
                  to and including it (also counts NONE no-ops, which have no row)
    wb_cycles:    (d, cycle) of every [W] line (also stores / no-write instructions)
    d = index into dispatch_pcs of the event's instruction (via its ist_idx)
    """
    reg_writes, stores, x0_writes, dispatch_pcs, dispatch_count, wb_cycles = [], [], [], [], [], []
    last_dispatch = {}   # ist_idx -> index of the last [D] into that instr_status row
    n_dispatch_lines = 0  # [D] lines so far (rows and no-ops)
    with open(path) as f:
        for lineno, line in enumerate(f, 1):
            parts = line.split()
            if not parts:
                continue
            tag = parts[0]
            if tag == "[D]":
                n_dispatch_lines += 1
                if parts[1] != "-":                    # "[D] - pc 0 nop": no row, no events
                    last_dispatch[parts[1]] = len(dispatch_pcs)
                    dispatch_pcs.append(_hex8(parts[2]))
                    dispatch_count.append(n_dispatch_lines)
            elif tag in ("[W]", "[M]"):
                if len(parts) < 7:
                    raise ValueError(f"{path}:{lineno}: malformed {tag} line (needs ist_idx): {line.rstrip()}")
                d = last_dispatch[parts[5]]
                if tag == "[W]":
                    wb_cycles.append((d, int(parts[-1].lstrip("@"))))
                    pc, we, rd, val = parts[1], parts[2], parts[3], parts[4]
                    if int(we, 16) == 0:
                        continue
                    rd_i = int(rd, 16)
                    if rd_i == 0:
                        x0_writes.append((_hex8(pc), _hex8(val), d))
                    else:
                        reg_writes.append((_hex8(pc), rd_i, _hex8(val), d))
                else:
                    stores.append((_hex8(parts[1]), _hex8(parts[2]), int(parts[3]), _hex8(parts[4]), d))
    return reg_writes, stores, x0_writes, dispatch_pcs, dispatch_count, wb_cycles


def parse_spike_trace(path: Path):
    """Return (reg_writes, stores, last_pc, events) in program order from a spike commit trace.
    last_pc: PC of the last event (the program's final recorded instruction).
    events:  commit number -> ("R", pc, rd, value) or ("S", pc, addr, size, data)."""
    reg_writes, stores, last_pc, events = [], [], None, {}
    with open(path) as f:
        for lineno, line in enumerate(f, 1):
            parts = line.split()
            if not parts:
                continue
            if parts[0] == "S":
                if len(parts) < 6:
                    raise ValueError(f"{path}:{lineno}: malformed store line (needs commit number): {line.rstrip()}")
                st = (_hex8(parts[1]), _hex8(parts[2]), int(parts[3]), _hex8(parts[4]))
                stores.append(st)
                events[int(parts[5])] = ("S",) + st
                last_pc = st[0]
            else:
                if len(parts) < 4:
                    raise ValueError(f"{path}:{lineno}: malformed line (needs commit number): {line.rstrip()}")
                rd = int(parts[1])
                last_pc = _hex8(parts[0])
                if rd == 0:
                    continue
                w = (_hex8(parts[0]), rd, _hex8(parts[2]))
                reg_writes.append(w)
                events[int(parts[3])] = ("R",) + w
    return reg_writes, stores, last_pc, events


def group_by_reg(writes):
    groups = defaultdict(list)
    for pc, rd, val in writes:
        groups[rd].append((pc, val))
    return groups


def compare_seq(proc, spike, allow_truncated):
    """Compare two in-program sequences exactly.
    Returns (ok, first_bad_index or None, reason)."""
    n = min(len(proc), len(spike))
    for i in range(n):
        if proc[i] != spike[i]:
            return False, i, "differs"
    if len(proc) > len(spike):
        return False, n, "extra in core"
    if len(proc) < len(spike) and not allow_truncated:
        return False, n, "missing in core"
    return True, None, ""


def main() -> int:
    ap = argparse.ArgumentParser(description="Compare OoO core trace vs spike (order-insensitive across registers)")
    ap.add_argument("proc_trace")
    ap.add_argument("spike_trace")
    ap.add_argument("--out", help="write a detailed report here")
    ap.add_argument("--allow-truncated", action="store_true",
                    help="accept core sequences that are prefixes of spike's (sim stopped early)")
    ap.add_argument("--skip-stores", action="store_true", help="do not compare stores")
    args = ap.parse_args()

    proc_path, spike_path = Path(args.proc_trace), Path(args.spike_trace)
    for p in (proc_path, spike_path):
        if not p.exists():
            print(f"ERROR: not found: {p}", file=sys.stderr)
            return 2

    try:
        p_regs, p_stores, p_x0, p_dispatch, p_dispatch_count, p_wb_cycles = parse_proc_trace(proc_path)
        s_regs, s_stores, s_last_pc, s_events = parse_spike_trace(spike_path)
    except ValueError as e:
        print(f"ERROR: {e}", file=sys.stderr)
        return 2

    bench = proc_path.stem

    # Program end = the core's dispatch of spike's last recorded instruction
    # (its k-th dispatch, k = spike's executions of that PC); later dispatches are past the end
    k = sum(1 for w in s_regs if w[0] == s_last_pc) + sum(1 for st in s_stores if st[0] == s_last_pc)
    hits = [i for i, pc in enumerate(p_dispatch) if pc == s_last_pc]
    end_reached = len(hits) >= k > 0
    end_d = hits[k - 1] if end_reached else len(p_dispatch)   # not reached: all events are in-program
    if end_reached:   # IPC of the program (see the module docstring)
        n_instr = p_dispatch_count[end_d]
        n_cycles = max(c for d, c in p_wb_cycles if d <= end_d)
        ipc_text = f"IPC {n_instr / n_cycles:.3f} ({n_instr} instr / {n_cycles} cycles)"
    else:
        ipc_text = "IPC n/a (program end not reached)"
    in_prog = lambda e: e[-1] <= end_d

    # (d) core events keyed by dispatch number (= program-order instruction number)
    c_events, c_dups = {}, []
    for e in [("R",) + w for w in p_regs] + [("S",) + st for st in p_stores]:
        if in_prog(e):
            n = p_dispatch_count[e[-1]]
            (c_dups.append(n) if n in c_events else c_events.__setitem__(n, e[:-1]))
    last_core_n = p_dispatch_count[min(end_d, len(p_dispatch) - 1)] if p_dispatch else 0
    n_past_regs = sum(1 for w in p_regs if not in_prog(w))
    n_past_stores = sum(1 for st in p_stores if not in_prog(st))
    p_regs = [w[:-1] for w in p_regs if in_prog(w)]
    p_stores = [st[:-1] for st in p_stores if in_prog(st)]
    p_x0 = [w[:-1] for w in p_x0 if in_prog(w)]
    report = [f"Benchmark: {bench}",
              f"Core reg writes: {len(p_regs)}   Spike reg writes: {len(s_regs)}",
              f"Core stores:     {len(p_stores)}   Spike stores:     {len(s_stores)}",
              f"Mode: {'allow-truncated' if args.allow_truncated else 'exact'}"
              f"{', stores skipped' if args.skip_stores else ''}",
              f"Program end: dispatch #{end_d} (pc {s_last_pc}); past end, ignored: "
              f"{n_past_regs} reg writes, {n_past_stores} stores",
              ipc_text,
              ""]
    failures = []

    # x0 must never be written
    for pc, val in p_x0:
        failures.append(f"x0 written: pc={pc} val={val}")

    # (a) per-register sequences
    p_by, s_by = group_by_reg(p_regs), group_by_reg(s_regs)
    report.append("(a) Per-register write sequences")
    for rd in sorted(set(p_by) | set(s_by)):
        p_seq, s_seq = p_by.get(rd, []), s_by.get(rd, [])
        ok, idx, why = compare_seq(p_seq, s_seq, args.allow_truncated)
        status = "OK" if ok else "MISMATCH"
        report.append(f"  x{rd:<2} {status:8} core={len(p_seq):<4} spike={len(s_seq):<4}"
                      + ("" if ok else f" first bad #{idx} ({why})"))
        if not ok:
            pc_c = p_seq[idx] if idx < len(p_seq) else None
            pc_s = s_seq[idx] if idx < len(s_seq) else None
            failures.append(f"x{rd} write #{idx} {why}: core={pc_c} spike={pc_s}  (pc, value)")

    # (b) final register values
    report.append("")
    report.append("(b) Final register values (last write)")
    for rd in sorted(set(p_by) | set(s_by)):
        p_seq = p_by.get(rd, [])
        p_last = p_seq[-1][1] if p_seq else "--------"
        s_last = s_by[rd][-1][1] if s_by.get(rd) else "--------"
        mark = "" if p_last == s_last else "   <-- differs"
        report.append(f"  x{rd:<2} core={p_last} spike={s_last}{mark}")

    # (c) stores
    report.append("")
    if args.skip_stores:
        report.append("(c) Stores: SKIPPED")
    else:
        ok, idx, why = compare_seq(p_stores, s_stores, args.allow_truncated)
        report.append(f"(c) Stores (program order): {'OK' if ok else 'MISMATCH'}")
        if not ok:
            c = p_stores[idx] if idx < len(p_stores) else None
            s = s_stores[idx] if idx < len(s_stores) else None
            failures.append(f"store #{idx} {why}: core={c} spike={s}  (pc, addr, size, data)")
            if not p_stores and s_stores:
                failures.append("hint: core trace has no [M] lines; define M_VALID in design/signals.h "
                                "or pass --skip-stores")

    # (d) exact per-instruction match
    report.append("")
    fmt = lambda e: ("--" if e is None else
                     f"x{e[2]} = {e[3]} (pc {e[1]})" if e[0] == "R" else
                     f"store {e[2]} [{e[3]} B] = {e[4]} (pc {e[1]})")
    exact_bad = []
    for n in sorted(set(c_events) | set(s_events)):
        c, sp = c_events.get(n), s_events.get(n)
        if args.skip_stores and ((c and c[0] == "S") or (sp and sp[0] == "S")):
            continue
        if c != sp and not (c is None and args.allow_truncated and n > last_core_n):
            exact_bad.append(f"instruction #{n}: core {fmt(c)}, spike {fmt(sp)}")
    exact_bad = [f"instruction #{n}: more than one core write" for n in c_dups] + exact_bad
    report.append(f"(d) Exact per-instruction match (dispatch number = commit number): "
                  f"{'OK' if not exact_bad else 'MISMATCH'} ({len(s_events)} spike events)")
    report.extend(f"  {m}" for m in exact_bad[:20])
    if exact_bad:
        failures.insert(0, f"first per-instruction mismatch: {exact_bad[0]}")

    if failures and not end_reached:
        failures.insert(0, f"hint: the core never dispatched the program's last instruction (pc {s_last_pc}): "
                        "the simulation stopped before the program end - raise TIMEOUT")
    passed = not failures
    report.append("")
    report.append("RESULT: " + ("PASS" if passed else f"FAIL ({len(failures)} problem(s))"))
    report.extend(f"  - {f}" for f in failures)

    if args.out:
        Path(args.out).parent.mkdir(parents=True, exist_ok=True)
        Path(args.out).write_text("\n".join(report) + "\n")

    if passed:
        print(f"PASS: {bench} ({len(p_regs)} reg writes, {len(p_stores)} stores, exact per-instruction match, {ipc_text})")
    else:
        print(f"FAIL: {bench}")
        for f in failures[:8]:
            print(f"  - {f}")
        if len(failures) > 8:
            print(f"  ... {len(failures) - 8} more" + (f" (see {args.out})" if args.out else ""))
    return 0 if passed else 1


if __name__ == "__main__":
    sys.exit(main())
