# array mult
Summary


claude --resume f762c33f-9b78-46e5-b08c-0fcd1fdc4ade

The verilog_ss files had a broken, half-finished prior attempt at multicycle-multiply support — signal names that didn't exist in the 2-way superscalar naming convention, a control_signals module missing the ports being passed to it, and shared (not per-way) multiply control signals. I rewrote the integration from scratch:

alu.v — already correct (each ALU instance owns its own array_mult unit, so way 0 and way 1 get independent multiplier hardware).

pd.v — added per-way multicycle-stall detection (mul_stall_0/mul_stall_1), each driving its own array_mult start/hold/busy signals. The tricky part was pipeline ordering:
- A way's own MUL holds its DX register (not NOP) so array_mult keeps seeing stable operands, with XM bubbled so the in-flight MUL isn't re-latched.
- The other way must not retire ahead of a still-computing MUL — both directions needed explicit fixes (way 1 held behind a way-0 MUL, and way 0 blocked behind a way-1 MUL) to avoid committing out of program order relative to Spike's strict in-order retirement.

register_file.v — added a combinational (unregistered) read port keyed off way 1's DX-stage address, needed because way 1 can sit held in DX for ~34 cycles behind a MUL while decode drifts elsewhere; the existing registered read port would otherwise transiently return a stale, unrelated register's value.

control_signals.v — added mul_stall_0/mul_stall_1 inputs to bubble its internal XM-stage tracking registers.

verif/scripts/design.f — added the missing array_mult.v to the build file list.

Verified against the full benchmark suite (make run_all_benchmarks): all 59 benchmarks pass, including every RV32I instruction test, div/divu, the 52-case MUL hazard torture suite (bypass, load-use, WAR/WAW, pipeline stress), all 8 dedicated superscalar stress tests, and every C program.

