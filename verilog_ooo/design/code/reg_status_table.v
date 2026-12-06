// =============================================================================
// Module:      reg_status_table
// Description: Register Status Table for the scoreboard. One entry per
//              architectural register holding the FU id (producer tag) of
//              the in-flight instruction that will write it; 0 (NONE) means
//              no pending producer, the value is in the register file.
//              Dispatch reads the entries of rd (WAW stall if non-zero) and
//              of rs1/rs2 (their producer tags), and writes rd's entry;
//              writeback clears rd's entry. x0 is never written: dispatch
//              only writes when the instruction writes rd (decoder writes_rd
//              excludes x0). Reads are combinational.
// Inputs:      clock, reset    - reset clears every entry
//              ds_check_rd, ds_check_rs1, ds_check_rs2 - registers looked up at dispatch
//              ds_write_enable - dispatch writes entry ds_reg_id_in at the rising edge
//              ds_reg_id_in    - rd of the dispatching instruction
//              ds_fu_id_in     - its FU id (written to that entry)
//              wb_clear_enable - writeback clears entry wb_clear_id at the rising edge
//              wb_clear_id     - rd of the instruction writing back
//                                (a same-edge dispatch write of the same entry wins)
// Outputs:     ds_fu_id_out     - entry of ds_check_rd (WAW check)
//              ds_fu_id_out_rs1 - entry of ds_check_rs1 (rs1 producer tag)
//              ds_fu_id_out_rs2 - entry of ds_check_rs2 (rs2 producer tag)
// =============================================================================

module reg_status_table #(
    parameter DATAW = 32,
    parameter ADDRW  =  $clog2(DATAW),
    parameter NUM_REGS  =  32,

    parameter NUM_ALU = 2,
    parameter NUM_MULTICYCLE_MULT = 1,
    parameter NUM_LOAD_STORE = 1,  // one load + one store slot (matches pd.v / func_unit_status.v)
    parameter FUW = $clog2(NUM_ALU + NUM_MULTICYCLE_MULT + 2*NUM_LOAD_STORE + 1 + 1) // + 1 for branch_comparator + 1 for N/A
)(
    input clock, 
    input reset,
    input [ADDRW-1:0] ds_check_rd, // check for WAW in dispatch
    input [ADDRW-1:0] ds_check_rs1, // DS get the tags (if applicable)
    input [ADDRW-1:0] ds_check_rs2, // DS get the tags (if applicable)


    input ds_write_enable,         // used in Dispatch stage
    input [ADDRW-1:0] ds_reg_id_in,
    input [FUW-1:0] ds_fu_id_in,
    input wb_clear_enable,         // used in Writeback stage
    input [ADDRW-1:0] wb_clear_id,

    output [FUW-1:0] ds_fu_id_out,
    output [FUW-1:0] ds_fu_id_out_rs1,
    output [FUW-1:0] ds_fu_id_out_rs2


);

// (* ram_style = "block" *) reg [FUW-1:0] regs [0:NUM_REGS-1];
reg [FUW-1:0] regs [0:NUM_REGS-1];
integer i;

initial begin
    for (i = 0; i < NUM_REGS; i = i + 1) begin
        regs[i] = 0; // FU id 0 (NONE): no pending producer
    end
end

localparam CLEAR = 0;

// ====================
// READ/WRITE LOGIC
// ====================
always @(posedge clock) begin
    if (reset) begin
        for (i = 0; i < NUM_REGS; i = i + 1) begin
            regs[i] <= CLEAR;
        end
    end else begin
        if (wb_clear_enable) regs[wb_clear_id] <= CLEAR;

        if (ds_write_enable) regs[ds_reg_id_in] <= ds_fu_id_in; // if clearing and writing to same reg, do the clear and then write (in same cycle)
    end
end

assign ds_fu_id_out = regs[ds_check_rd];
assign ds_fu_id_out_rs1 = regs[ds_check_rs1];
assign ds_fu_id_out_rs2 = regs[ds_check_rs2];

endmodule