// =============================================================================
// Module:      writeback
// Description: Selects the data written back to the register file.
//              Chooses between ALU result, memory load data, and PC+4 (for JAL/JALR).
//              In the OoO core this is the writeback stage: it also selects
//              WHICH functional unit writes back this cycle (one per cycle).
//
//              OoO differences from verilog/design/code/writeback.v:
//              - Writeback select: the candidates are the FUs holding a result
//                (fu_result_valid) whose writeback is not WAR-blocked
//                (war_block, plan.md D4); among them the instruction with the
//                smallest PC wins (min_pc_select, plan.md D2). The winner's FU
//                gets fu_wb_ready (it releases its result) and its id is
//                wb_tag (producer tag broadcast to the scoreboard).
//              - alu / mem / pc4 are formed here from the granted FU: alu =
//                its result, mem = the load FU's result, pc4 = its PC + 4.
//                wb_sel comes from control_signals (decoded for the
//                instruction writing back), as in the scalar core.
// Inputs:      fu_result_valid - per FU: a result is waiting for writeback
//              war_block       - per FU: its writeback must wait (WAR, D4)
//              fu_pc           - per FU: PC of its instruction (flattened)
//              fu_result       - per FU: its result (flattened)
//              wb_sel          - 2-bit selector: WB_MEM=0, WB_ALU=1, WB_PC4=2
// Outputs:     wb_en           - an instruction writes back this cycle
//              wb_tag          - FU id writing back (producer tag)
//              fu_wb_ready     - per FU (one-hot): writeback takes its result this cycle
//              wb_pc           - PC of the instruction writing back
//              wb_data         - value written to the register file
// =============================================================================
module writeback #(
    parameter DATAW = 32,
    parameter NUM_FU = 6,
    parameter FUW = 3
)
(
    input  [NUM_FU-1:0]       fu_result_valid,
    input  [NUM_FU-1:0]       war_block,
    input  [NUM_FU*DATAW-1:0] fu_pc,
    input  [NUM_FU*DATAW-1:0] fu_result,
    input [1:0] wb_sel,
    output              wb_en,
    output [FUW-1:0]    wb_tag,
    output [NUM_FU-1:0] fu_wb_ready,
    output [DATAW-1:0]  wb_pc,
    output [DATAW-1:0] wb_data
);

// WB sel definitions (taken from control_signals.v)
localparam WB_MEM = 2'd0;
localparam WB_ALU = 2'd1;
localparam WB_PC4 = 2'd2;

// FU ids (same values in decoder.v, func_unit_status.v and pd.v)
localparam LOAD = 3;

// ====================
// WRITEBACK SELECT (one FU per cycle, smallest PC first)
// ====================
wire [NUM_FU-1:0] wb_candidate = fu_result_valid & ~war_block;  // FUs allowed to write back this cycle
wire [FUW-1:0]    wb_row;                                       // row (= FU id - 1) that writes back

min_pc_select #(
    .N(NUM_FU),
    .DATAW(DATAW),
    .IDXW(FUW)
) wb_select (
    .valid(wb_candidate),
    .pc(fu_pc),
    .min_pc_valid(wb_en),
    .min_pc_idx(wb_row),
    .min_pc_onehot(fu_wb_ready)
);

assign wb_tag = wb_row + 1'b1;                    // FU id = row + 1 (0 is NONE)
assign wb_pc  = fu_pc[wb_row*DATAW +: DATAW];

// Writeback sources for the granted FU
wire [DATAW-1:0] alu = fu_result[wb_row*DATAW +: DATAW];      // result of the FU writing back
wire [DATAW-1:0] mem = fu_result[(LOAD-1)*DATAW +: DATAW];    // load FU result (already sign/zero-extended)
wire [DATAW-1:0] pc4 = wb_pc + 32'd4;                         // PC+4 for JAL/JALR

// ====================
// WRITEBACK DATA (same mux as verilog/design/code/writeback.v)
// ====================
assign wb_data = (wb_sel == WB_MEM) ? mem :
                 (wb_sel == WB_ALU) ? alu :
                 (wb_sel == WB_PC4) ? pc4 :
                 32'b0;

endmodule
