`include "signals.h"

module design_wrapper (
  // Input to the design
  input wire clock,
  input wire reset,
  input wire USE_MULTICYCLE_MULT,
  input ext_imem_enable,
  input ext_imem_clk, // additional clock to run imem without advancing the rest of the CPU
  input [31:0] ext_imem_addr,
  input [31:0] ext_imem_data_in,
  input ext_imem_rw,
  output[31:0] ext_imem_data_out,
  output [31:0] pc,
  output [31:0] fd_pc,
  output [31:0] fd_pc4,
  output [6:0] opcode_fd,
  output [4:0] addr_rd_fd,
  output [6:0] opcode_dx,
  output [4:0] addr_rd_dx,
  output [31:0] dx_pc,
  output [31:0] dmem_data_in,
  output [6:0] opcode_xm,
  output [4:0] addr_rd_xm,
  output [31:0] xm_pc,
  output [31:0] wb_in_alu,
  output [31:0] mem,
  output [31:0] mw_pc4,
  output [6:0] opcode_mw,
  output [4:0] addr_rd_mw,
  output [31:0] mw_pc
);
  `TOP_MODULE core(
    .clock(clock),
    .reset(reset),
    .USE_MULTICYCLE_MULT(USE_MULTICYCLE_MULT),
    .ext_imem_enable(ext_imem_enable),
    .ext_imem_clk(ext_imem_clk),
    .ext_imem_addr(ext_imem_addr),
    .ext_imem_data_in(ext_imem_data_in),
    .ext_imem_rw(ext_imem_rw),
    .ext_imem_data_out(ext_imem_data_out),
    .pc_o(pc),
    .fd_pc_o(fd_pc),
    .fd_pc4_o(fd_pc4),
    .opcode_fd_o(opcode_fd),
    .addr_rd_fd_o(addr_rd_fd),
    .opcode_dx_o(opcode_dx),
    .addr_rd_dx_o(addr_rd_dx),
    .dx_pc_o(dx_pc),
    .dmem_data_in_o(dmem_data_in),
    .opcode_xm_o(opcode_xm),
    .addr_rd_xm_o(addr_rd_xm),
    .xm_pc_o(xm_pc),
    .wb_in_alu_o(wb_in_alu),
    .mem_o(mem),
    .mw_pc4_o(mw_pc4),
    .opcode_mw_o(opcode_mw),
    .addr_rd_mw_o(addr_rd_mw),
    .mw_pc_o(mw_pc)
  );

  endmodule
