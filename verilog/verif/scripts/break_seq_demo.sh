#!/usr/bin/env bash
# Break a shuffled (out-of-order) trace on purpose and show that cmp_wb_spike.py
# catches each problem. Needs the traces from:
#   make run_all_benchmarks_no_build   (or make run_all_benchmarks)
#   make test_ooo_compare
#
# Usage (from anywhere):  bash break_seq_demo.sh [benchmark]   (default rv32uim-p-div)
set -u

SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VERIF="$(dirname "$SCRIPTS")"
BENCH="${1:-rv32uim-p-div}"
T="$VERIF/sim/ooo_test/$BENCH.trace"     # shuffled trace from make test_ooo_compare
S="$VERIF/spike_traces/$BENCH.trace"     # Spike's commit list
CMP="$SCRIPTS/cmp_wb_spike.py"
SEQ=00000010                             # the write to break: seq 0x10 = commit 16

for f in "$T" "$S"; do
  if [ ! -f "$f" ]; then
    echo "Missing $f"
    echo "Run these first (in $SCRIPTS):"
    echo "  make run_all_benchmarks_no_build"
    echo "  make test_ooo_compare"
    exit 1
  fi
done
if ! grep -q " $SEQ\$" "$T"; then
  echo "$BENCH has no write with seq $SEQ (too short); pick a longer benchmark."
  exit 1
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

run() {  # run <title> <expected> <trace>
  echo "== $1"
  echo "   expect: $2"
  python3 "$CMP" "$3" "$S" | head -4 | sed 's/^/   got:    /'
  echo
}

echo "Benchmark: $BENCH"
echo "First 6 write-backs of the shuffled trace (last field = seq, out of order):"
grep '^\[W\]' "$T" | head -6 | sed 's/^/   /'
echo

run "0. shuffled trace, unchanged" "PASS ... [matched by W_SEQ]" "$T"

grep -v " $SEQ\$" "$T" > "$TMP/lost.trace"
run "1. lose a write-back (delete seq $SEQ)" "FAIL ... 1 missing ... [16] PROC: never written back" "$TMP/lost.trace"

{ cat "$T"; grep " $SEQ\$" "$T"; } > "$TMP/dup.trace"
run "2. write back twice (copy seq $SEQ)" "FAIL ... written back more than once (seq 10)" "$TMP/dup.trace"

awk -v s="$SEQ" '$6==s {$5="deadbeef"} {print}' "$T" > "$TMP/value.trace"
run "3. wrong value (seq $SEQ -> deadbeef)" "FAIL ... 1 mismatches ... [16] PROC: ... val=deadbeef" "$TMP/value.trace"

awk '/^\[W\]/ {NF=5} {print}' "$T" > "$TMP/noseq.trace"
run "4. remove all seq numbers" "FAIL ... many mismatches (out of order without seq)" "$TMP/noseq.trace"
