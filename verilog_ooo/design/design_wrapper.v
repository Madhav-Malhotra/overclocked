`include "./signals.h"

module design_wrapper(
  // Input to the design
  input wire clock,
  input wire reset,
  // Kept so the shared testbench (test_pd.sv/.cpp) still connects. The OoO core
  // has no multiplier-select port: MUL routing is a pd.v parameter instead.
  /* verilator lint_off UNUSEDSIGNAL */
  input wire USE_MULTICYCLE_MULT
  /* verilator lint_on UNUSEDSIGNAL */
);

  `TOP_MODULE core(
    .clock(clock),
    .reset(reset)
  );

endmodule
