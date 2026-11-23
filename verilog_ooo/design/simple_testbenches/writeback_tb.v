// =============================================================================
// writeback_tb - self-checking unit test for writeback.v (the writeback stage:
// writeback select + the scalar writeback data mux)
//
// Covers: no candidate -> no writeback; a single candidate is granted
// (wb_en, wb_tag = FU id, one-hot fu_wb_ready, wb_pc); among several the
// smallest PC wins (plan.md D2), also when it is in a higher row; a WAR-blocked
// FU (plan.md D4) is skipped and the next smallest PC wins; a blocked-only set
// gives no writeback; wb_data follows wb_sel exactly as the scalar mux:
// WB_ALU = granted FU's result, WB_MEM = load FU result, WB_PC4 = wb_pc + 4.
// =============================================================================
`timescale 1ns/1ps
module writeback_tb;
  // ====================
  // Self-checking helpers (each TB carries its own copy; no shared include files)
  // Usage:  `CHECK(actual, expected, "message")   ...   `TB_FINISH
  // ====================
  integer tb_errors = 0;  // number of failed CHECKs
  integer tb_checks = 0;  // number of CHECKs run

`define CHECK(act, exp, msg) \
  begin \
    tb_checks = tb_checks + 1; \
    if ((act) !== (exp)) begin \
      tb_errors = tb_errors + 1; \
      $display("  FAIL @%0t: %s: got %0h, expected %0h", $time, msg, (act), (exp)); \
    end \
  end

`define TB_FINISH \
  begin \
    if (tb_errors == 0) $display("PASS: %m (%0d checks)", tb_checks); \
    else begin \
      $display("FAIL: %m (%0d of %0d checks failed)", tb_errors, tb_checks); \
      $fatal(1); \
    end \
    $finish; \
  end

  localparam NUM_FU = 6;
  localparam NONE = 0, BRANCH = 1, MCM = 2, LOAD = 3, STORE = 4, ALU = 5, ALU_2 = 6;  // FU ids (as in writeback.v)
  localparam WB_MEM = 2'd0, WB_ALU = 2'd1, WB_PC4 = 2'd2;                            // wb_sel

  reg  [NUM_FU-1:0]    fu_result_valid = 0;
  reg  [NUM_FU-1:0]    war_block = 0;
  reg  [NUM_FU*32-1:0] fu_pc = 0;
  reg  [NUM_FU*32-1:0] fu_result = 0;
  reg  [1:0]           wb_sel = WB_ALU;
  wire                 wb_en;
  wire [2:0]           wb_tag;
  wire [NUM_FU-1:0]    fu_wb_ready;
  wire [31:0]          wb_pc, wb_data;

  writeback #(.DATAW(32), .NUM_FU(NUM_FU), .FUW(3)) dut (
    .fu_result_valid(fu_result_valid), .war_block(war_block), .fu_pc(fu_pc), .fu_result(fu_result),
    .wb_sel(wb_sel), .wb_en(wb_en), .wb_tag(wb_tag), .fu_wb_ready(fu_wb_ready), .wb_pc(wb_pc),
    .wb_data(wb_data));

  integer k;  // FU row loop counter

  // Expect FU `fu` (id) to be granted
  task expect_grant(input [2:0] fu, input [255:0] msg);
    begin
      #1;
      `CHECK(wb_en, 1'b1, msg)
      `CHECK(wb_tag, fu, msg)
      `CHECK(fu_wb_ready, 6'b1 << (fu - 1), msg)
      `CHECK(wb_pc, fu_pc[(fu-1)*32 +: 32], msg)
    end
  endtask

  initial begin
    // each FU row: pc = 0x01000000 + 0x10*id, result = 0xA0 + id
    for (k = 0; k < NUM_FU; k = k + 1) begin
      fu_pc[k*32 +: 32]     = 32'h0100_0000 + 32'h10 * (k + 1);
      fu_result[k*32 +: 32] = 32'hA0 + (k + 1);
    end

    // --- no candidate
    #1;
    `CHECK(wb_en, 1'b0, "no result waiting -> no writeback")
    `CHECK(fu_wb_ready, 6'b0, "no grant without a candidate")

    // --- single candidate
    fu_result_valid = 6'b0 | (1 << (MCM-1));
    expect_grant(MCM, "single candidate granted");

    // --- several candidates: smallest PC wins, even in a higher row
    fu_pc[(ALU_2-1)*32 +: 32] = 32'h0100_0004;          // ALU_2 now holds the oldest instruction
    fu_result_valid = (1 << (MCM-1)) | (1 << (LOAD-1)) | (1 << (ALU_2-1));
    expect_grant(ALU_2, "smallest PC wins (higher row)");

    // --- WAR-blocked FU skipped: next smallest PC wins
    war_block = 1 << (ALU_2-1);
    expect_grant(MCM, "WAR-blocked oldest skipped, next smallest PC granted");

    // --- only blocked candidates -> no writeback
    fu_result_valid = 1 << (ALU_2-1);
    #1;
    `CHECK(wb_en, 1'b0, "only a WAR-blocked result -> no writeback")
    `CHECK(fu_wb_ready, 6'b0, "no grant while blocked")
    war_block = 0;
    expect_grant(ALU_2, "granted once no longer blocked");

    // --- data mux (scalar writeback.v behaviour)
    fu_result_valid = 1 << (ALU-1);
    wb_sel = WB_ALU; #1;
    `CHECK(wb_data, 32'hA5, "WB_ALU: granted FU's result")
    fu_result_valid = 1 << (LOAD-1);
    wb_sel = WB_MEM; #1;
    `CHECK(wb_data, 32'hA3, "WB_MEM: load FU result")
    fu_result_valid = 1 << (BRANCH-1);
    wb_sel = WB_PC4; #1;
    `CHECK(wb_data, 32'h0100_0014, "WB_PC4: granted instruction's PC + 4")

    `TB_FINISH
  end
endmodule
