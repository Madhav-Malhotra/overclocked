// =============================================================================
// Module:      branch_comp
// Description: Evaluates branch conditions for RV32I branch instructions.
//              Computes equality and less-than (signed or unsigned).
//              In the OoO core this is the branch functional unit (FU id 1):
//              conditional branches, JAL and JALR.
//
//              OoO differences from verilog/design/code/branch_comp.v:
//              - One EX cycle, the cycle the issued instruction arrives
//                (ex_valid), like the ALU (plan.md D9): in that cycle the
//                comparison below runs on the rs1/rs2 values (idata1/idata2;
//                control_signals turns br_eq/br_lt into br_taken / pc_sel for
//                the issuing instruction) and the FU's adder computes the
//                target PC, ex_target = target_in1 + target_in2 (pc + imm for
//                branches and JAL, rs1 + imm for JALR with bit 0 cleared;
//                selected by control_signals' a_sel/b_sel in pd.v).
//              - pd.v resolves a branch/jump (B-type, JAL, JALR) in that EX
//                cycle from pc_sel and ex_target (combinational): it releases
//                the dispatch drain and, if taken, redirects fetch (D9).
//              - The target is registered as the FU's result and held
//                (result_valid) until writeback takes it (D3). JAL/JALR's
//                rd = pc + 4 is written through writeback.v's WB_PC4 (as in
//                the scalar core), so the FU has no register result.
// Inputs:      clock, reset
//              ex_valid       - an issued branch/jump is in this FU's EX cycle
//              idata1, idata2 - 32-bit operands to compare (rs1, rs2 values)
//              target_in1, target_in2 - target adder operands (pc or rs1 value, immediate)
//              opcode         - opcode of the issuing instruction (JALR clears target bit 0)
//              br_un          - 1 selects unsigned comparison, 0 selects signed
//                               (control_signals, issuing instruction)
//              wb_ready       - writeback takes this FU's result this cycle
// Outputs:     fu_ready       - FU can accept an instruction (holds none)
//              br_eq          - asserted when idata1 == idata2
//              br_lt          - asserted when idata1 < idata2
//              ex_target      - target PC computed in the EX cycle (combinational, for the redirect)
//              result_valid   - target held, waiting for writeback
//              target         - the held target PC (the FU's result)
// =============================================================================
module branch_comp #(
    parameter IDATAW = 32
) (
    input                   clock,
    input                   reset,

    // ====================
    // Issue -> FU (ready/valid)
    // ====================
    input                   ex_valid,
    input signed [IDATAW-1:0] idata1,
    input signed [IDATAW-1:0] idata2,
    input      [IDATAW-1:0] target_in1,
    input      [IDATAW-1:0] target_in2,
    input      [6:0]        opcode,
    output                  fu_ready,

    // ====================
    // EX cycle <-> control_signals / fetch redirect
    // ====================
    // Unsigned branch
    input br_un,
    // If !(br_eq || br_lt), then br_gt inferred
    output br_eq,
    output br_lt,
    output     [IDATAW-1:0] ex_target,      // target PC of the instruction in its EX cycle (redirect)

    // ====================
    // FU -> writeback (ready/valid)
    // ====================
    output reg              result_valid,
    output reg [IDATAW-1:0] target,
    input                   wb_ready
);

localparam OP_JALR = 7'b1100111;

// ====================
// EX CYCLE: COMPARE + TARGET ADDRESS
// ====================
assign br_eq = (idata1 == idata2);
assign br_lt = (br_un) ?
    ( $unsigned(idata1) < $unsigned(idata2) ) :
    ( idata1 < idata2 );

wire [IDATAW-1:0] target_sum = target_in1 + target_in2;  // target adder: pc + imm or rs1 + imm
assign ex_target = (opcode == OP_JALR) ? {target_sum[IDATAW-1:1], 1'b0} : target_sum;  // JALR clears bit 0

// ====================
// RESULT REGISTER (target held until writeback)
// ====================
always @(posedge clock) begin
    if (reset) begin
        result_valid <= 1'b0;
        target       <= {IDATAW{1'b0}};
    end else begin
        if (wb_ready) result_valid <= 1'b0;
        if (ex_valid) begin
            result_valid <= 1'b1;
            target       <= ex_target;
        end
    end
end

assign fu_ready = !result_valid;

endmodule
