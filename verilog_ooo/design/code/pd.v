// =============================================================================
// Module:      pd
// Description: Top level of the out-of-order RV32 core (scoreboarding).
//              Fetch -> in-order Decode/Dispatch -> out-of-order Issue ->
//              Execute -> out-of-order Writeback, one instruction per cycle per
//              stage. Dispatch allocates rows in three tables:
//                instr_status           - decoded instruction buffer
//                functional_unit_status - one row per FU slot (operands, tags)
//                reg_status_table       - architectural reg -> producer FU id
//              Issue selects the smallest-PC ready row (cycle N, RF read
//              addresses driven), then issues it to its FU with its
//              operands and decoded fields (cycle N+1). Instructions are
//              identified by their instr_status row (ist_idx, plan.md D1).
//              Execute: one FU per FU id - alu x2, array_mult (MCM), load,
//              store (both on dmemory), branch_comp (branch) - each
//              holding its result (result_valid) until writeback takes it
//              (fu_wb_ready). control_signals.v decodes the issuing
//              instruction (ALU op, input selects, branch taken / pc_sel) and
//              the instruction writing back (register write enable,
//              writeback source); load.v/store.v take the size and sign from
//              funct3. A store issues once its address is ready and waits in
//              its FU for its data; a load waits in its memory cycle only for
//              an older store's pending write to overlapping bytes (D6).
//              Writeback (writeback.v): one FU per cycle, the smallest-PC
//              result that is not WAR-blocked; it writes the RF, broadcasts
//              its tag/value, and frees its table rows.
//              Branches (plan.md D5, D9): no prediction. Dispatch drains
//              while a branch/jump (B-type, JAL, JALR) is in flight (br_busy)
//              and resumes when it resolves in the branch FU's EX cycle; a
//              taken branch redirects fetch to its target and drops the held
//              fall-through instruction. Its writeback only writes JAL/JALR's
//              rd (pc+4) and frees its rows.
// Inputs:      clock - processor clock
//              reset - synchronous reset; returns PC to BASE_ADDR
// Outputs:     (none - all state is internal; testbench probes internal signals)
// =============================================================================
module pd #(
  parameter NUM_REGS = 32,
  parameter DATAW = 32,
  parameter BASE_ADDR = 32'h01000000,
  parameter ADDRW = $clog2(DATAW),
  parameter N_BITS = $clog2(DATAW),
  
  parameter NUM_BUFFER_ROWS = 6,

  // functional units
  parameter NUM_ALU = 2,
  parameter NUM_MULTICYCLE_MULT = 1,
  parameter NUM_LOAD_STORE = 1,
  parameter FUW = $clog2(NUM_ALU + NUM_MULTICYCLE_MULT + 2*NUM_LOAD_STORE + 1 + 1) // + 1 for branch_comparator + 1 for N/A

)(
  input clock,
  input reset
);

/* WIRES/REGISTERS */
localparam NUM_FU = NUM_ALU + NUM_MULTICYCLE_MULT + 2*NUM_LOAD_STORE + 1; // + 1 for branch_comparator
localparam INSTR_ROW_W = $clog2(NUM_BUFFER_ROWS);  // width of an instr_status row index

// FU ids (same values in decoder.v and func_unit_status.v)
localparam NONE   = 0;  // no FU: FENCE / unknown no-op; also "no pending producer"
localparam BRANCH = 1;
localparam MCM    = 2;
localparam LOAD   = 3;
localparam STORE  = 4;
localparam ALU    = 5;
localparam ALU_2  = 6;

// Fetch
reg [DATAW-1:0]   f_pc = BASE_ADDR;
reg [DATAW-1:0]   f_imem_in;
reg               f_imem_rw = 0;
wire              f_imem_enable;
wire [DATAW-1:0]  f_instr_out;
reg [DATAW-1:0]   f_instr_pc;
reg               f_valid;
wire [DATAW-1:0]  f_resolved_pc;        // address read from imem this cycle: the branch target on a redirect, else f_pc

// Decode/Dispatch
reg [DATAW-1:0]   d_pc;
reg [DATAW-1:0]   d_instr;
reg               d_valid;
wire [6:0]        d_opcode;
wire [ADDRW-1:0]  d_addr_rd;
wire [ADDRW-1:0]  d_addr_rs1;
wire [ADDRW-1:0]  d_addr_rs2;
wire [2:0]        d_funct3;
wire [6:0]        d_funct7;
wire [DATAW-1:0]  d_imm;
wire [N_BITS-1:0] d_shamt;
wire              d_is_u_type_w;
wire              d_is_j_type_w;
wire              d_is_i_type_w;
wire              d_uses_rs1;
wire              d_uses_rs2;
wire              d_writes_rd;
wire [FUW-1:0]    d_fu_id;
wire [FUW-1:0]    ds_assigned_fu_id;
wire [FUW-1:0]    ds_curr_WAW;
wire              ds_en;
wire              ds_stall;
wire              ds_instr_buffer_full;
wire [INSTR_ROW_W-1:0] ds_ist_idx;       // instr_status row the dispatching instruction is written to
reg               br_busy;              // branch drain: a branch/jump is dispatched and not resolved yet (D5)

// Issue select (cycle N)
wire                   iss_sel_valid;     // a row is selected for issue this cycle
wire [INSTR_ROW_W-1:0] iss_sel_ist_idx;   // its instr_status row
wire [ADDRW-1:0]       iss_rf_rs1;        // register-file read address: rs1 of the selected row
wire [ADDRW-1:0]       iss_rf_rs2;        // register-file read address: rs2 of the selected row
wire [DATAW-1:0]       iss_rf_rs1_data;   // registered RF read data for rs1 (used in cycle N+1)
wire [DATAW-1:0]       iss_rf_rs2_data;   // registered RF read data for rs2 (used in cycle N+1)

// Issue (cycle N+1): everything the FU needs to execute the instruction
wire                   iss_valid;         // an instruction issues to FU iss_fu_id this cycle
wire [FUW-1:0]         iss_fu_id;         // FU it executes on
wire [INSTR_ROW_W-1:0] iss_ist_idx;       // its instr_status row (instruction identity, D1)
wire [DATAW-1:0]       iss_pc;            // its PC
wire [ADDRW-1:0]       iss_rd;            // its destination register number
wire                   iss_writes_rd;     // it writes rd at writeback
wire [DATAW-1:0]       iss_op1;           // rs1 value (forwarded or read from the RF)
wire [DATAW-1:0]       iss_op2;           // rs2 value (forwarded or read from the RF)
wire [6:0]             iss_opcode;        // decoded fields, from instr_status
wire [2:0]             iss_funct3;
wire [6:0]             iss_funct7;
wire [DATAW-1:0]       iss_imm;
wire [4:0]             iss_shamt;

// Writeback (writeback.v selects one FU per cycle)
wire              wb_en;                // an instruction writes back this cycle
wire [FUW-1:0]    wb_tag;               // FU id writing back (producer tag broadcast)
wire [DATAW-1:0]  wb_data;              // value written to the RF and broadcast to waiting operands
wire [ADDRW-1:0]  wb_rd;                // its destination register (func_unit_status row)
wire              wb_writes_rd;         // it writes rd (control_signals reg_wen)
wire [INSTR_ROW_W-1:0] wb_ist_idx;      // instr_status row of the writing-back instruction
wire [DATAW-1:0]  wb_pc;                // its PC (trace, PC+4 for JAL/JALR)
wire [NUM_FU-1:0] war_block;            // per FU: writeback must wait for an older reader (WAR, D4)
wire [NUM_FU*DATAW-1:0] fu_pc;          // per FU: PC of its instruction (writeback select, D2)

// Execute: per-FU handshake vectors, bit id-1 = FU id
wire [NUM_FU-1:0]       fu_iss_valid;     // ready/valid: the issuing instruction goes to this FU this cycle
wire [NUM_FU-1:0]       fu_ready;         // ready/valid: FU can accept an instruction
wire [NUM_FU-1:0]       fu_result_valid;  // ready/valid: FU holds a result waiting for writeback
wire [NUM_FU*DATAW-1:0] fu_result;        // FU results: FU id i+1 at [i*DATAW +: DATAW]
wire [NUM_FU-1:0]       fu_wb_ready;      // ready/valid: writeback takes this FU's result (one-hot)

// Control signals (control_signals.v)
wire [1:0]        a_sel;                // ALU input 1 select: REG (rs1) or PC
wire [1:0]        b_sel;                // ALU input 2 select: REG (rs2) or IMM
wire [3:0]        alu_sel;              // ALU operation (encoding as in alu.v)
wire              reg_wen;              // writeback: register file write enable
wire [1:0]        wb_sel;               // writeback: source select for writeback.v
wire [DATAW-1:0]  alu_in1;              // ALU input 1 of the issuing instruction (rs1 value or PC)
wire [DATAW-1:0]  alu_in2;              // ALU input 2 of the issuing instruction (rs2 value or immediate)
wire [6:0]        wb_opcode;            // opcode of the instruction writing back (instr_status read port)
wire              br_un;                // branch FU EX cycle: unsigned compare (BLTU/BGEU)
wire              br_eq;                // branch FU EX cycle: rs1 == rs2
wire              br_lt;                // branch FU EX cycle: rs1 < rs2
wire              br_taken;             // issuing branch/jump is taken (scalar control, as in the scalar harness)
wire              pc_sel;               // issuing branch/jump takes its target (redirect when it is the in-flight branch, D9)
wire              br_resolve;           // the in-flight branch/JALR is in the branch FU's EX cycle: it resolves now (D9)
wire              br_redirect;          // it is taken: fetch restarts at br_target, held fall-through dropped
wire [DATAW-1:0]  br_target;            // target PC of the resolving branch (branch FU ex_target)

// A sel / B sel definitions (as in control_signals.v)
localparam REG = 2'b00;

// Execute: dmemory ports (read = load FU, write = store FU; both in the FU's memory cycle)
wire              dmem_r_en;            // load FU reads this cycle
wire [DATAW-1:0]  dmem_r_pc;            // PC of that load
wire [1:0]        dmem_r_access_size;   // its size
wire [DATAW-1:0]  dmem_r_address;       // its effective address
wire [DATAW-1:0]  dmem_r_data;          // read data (combinational)
wire              dmem_w_en;            // store FU writes at the end of this cycle (D6: in Execute)
wire [DATAW-1:0]  dmem_w_pc;            // PC of that store
wire [1:0]        dmem_w_access_size;   // its size
wire [DATAW-1:0]  dmem_w_address;       // its effective address
wire [DATAW-1:0]  dmem_w_data;          // data to write (rs2 value)

// Execute: split store and memory RAW check (D6)
wire              store_data_pending;   // the store's data (rs2) still waits on its producer
wire [DATAW-1:0]  store_fwd_data;       // the store's data captured from the writeback broadcast
wire              store_older_than_load;// the reserved store was dispatched before the reserved load
wire              store_pending_write;  // the store FU holds its address, memory not written yet
wire [DATAW-1:0]  store_pending_address;// that address
wire [1:0]        store_pending_size;   // its access size


/* FETCH STAGE: Imemory */
always @(posedge clock) begin 
  f_imem_in <= 0;
  f_imem_rw <= 0;

  if(reset) begin 
    f_pc <= BASE_ADDR;  
    f_valid <= 0;
  end else if (br_redirect) begin  // taken branch resolved: the target is read this cycle (D9)
    f_instr_pc <= br_target;       // replaces the held fall-through instruction
    f_valid <= 1;
    f_pc <= br_target + 4;
  end else if (!ds_stall) begin  // hold pc while dispatch is stalled
    f_instr_pc <=f_pc;
    f_valid <= 1;
    f_pc <= f_pc + 4;
  end 

end 

// hold the fetched instruction while dispatch is stalled; on a redirect read
// the target in the same cycle (dispatch is still stalled by the drain)
assign f_resolved_pc = br_redirect ? br_target : f_pc;
assign f_imem_enable = !ds_stall || br_redirect;

imemory imem (
  .clock(clock),
  .address(f_resolved_pc),
  .data_in(f_imem_in),
  .read_write(f_imem_rw),
  .enable(f_imem_enable),
  .data_out(f_instr_out)
);


/* DISPATCH STAGE: decoder, in-order dispatch into the three scoreboard tables, WAW / structural / branch-drain stalls */

always @(posedge clock) begin 
   if(reset) begin 
     d_pc <= 0;  
     d_valid <= 0;
  end else if (br_redirect) begin
    d_valid <= 0;                 // drop the fall-through instruction (D9)
  end else if (!ds_stall)begin 
    d_pc <= f_instr_pc;
    d_valid <= f_valid;
    d_instr <= f_instr_out;
  end 

end 


decoder #(
  .FUW(FUW)
)dec(
  .instr(d_instr),
  .opcode(d_opcode),
  .addr_rd(d_addr_rd),
  .addr_rs1(d_addr_rs1),
  .addr_rs2(d_addr_rs2),
  .funct3(d_funct3),
  .funct7(d_funct7),
  .imm(d_imm),
  .shamt(d_shamt),
  .is_u_type_w(d_is_u_type_w),
  .is_j_type_w(d_is_j_type_w),
  .is_i_type_w(d_is_i_type_w),
  .uses_rs1(d_uses_rs1),
  .uses_rs2(d_uses_rs2),
  .writes_rd(d_writes_rd),
  .fu_id(d_fu_id)
);

// Branch drain (D5): block dispatch while a branch/jump (B-type, JAL, JALR)
// is in flight. It resolves in the branch FU's EX cycle (D9): the cycle the branch
// FU receives it while br_busy is set (a later branch cannot dispatch before
// this one writes back: the branch FU row is reserved until then, so the
// instruction seen here is always the in-flight branch). pc_sel (decoded for
// the issuing instruction) and the FU's ex_target give the outcome. The drain
// is released at that edge; a taken branch also redirects fetch (fetch and
// decode blocks above).
assign br_resolve  = br_busy && fu_iss_valid[BRANCH-1];
assign br_redirect = br_resolve && pc_sel;

always @(posedge clock) begin
  if (reset) br_busy <= 0;
  else if (ds_en && ds_assigned_fu_id == BRANCH) br_busy <= 1;
  else if (br_resolve) br_busy <= 0;
end

// Dispatch needs: a free instr_status row, a free FU row of the class, no
// pending producer of rd (WAW), and no branch/jump in flight (D5). Otherwise stall.
wire ds_WAW_status = d_writes_rd && (ds_curr_WAW != 0);
assign ds_en = d_valid && !ds_instr_buffer_full && (ds_assigned_fu_id != 0) && !ds_WAW_status && !br_busy;

// NONE (e.g. fence) needs no FU row: treat as a nop and just move on
wire ds_is_nop = (d_fu_id == NONE) && !br_busy;
assign ds_stall = d_valid && !ds_en && !ds_is_nop;

wire [FUW-1:0] ds_rs1_tag_initial;
wire [FUW-1:0] ds_rs2_tag_initial;

// A source whose producer writes back this cycle gets tag 0: the producer's
// value is written to the RF at this edge, and the dispatching instruction
// reads the RF no earlier than its issue select in the next cycle, so the RF
// already holds the value (plan.md 4.6).
wire [FUW-1:0] ds_rs1_tag = (!d_uses_rs1 || (wb_en && ds_rs1_tag_initial == wb_tag)) ? 0 : ds_rs1_tag_initial;
wire [FUW-1:0] ds_rs2_tag = (!d_uses_rs2 || (wb_en && ds_rs2_tag_initial == wb_tag)) ? 0 : ds_rs2_tag_initial;

instr_status # (
  .DATAW(DATAW),
  .ADDRW(ADDRW),
  .NUM_BUFFER_ROWS(NUM_BUFFER_ROWS),
  .N_BITS(INSTR_ROW_W),
  .NUM_FU(NUM_FU),
  .FUW(FUW)
) instrStatus (
  .clock(clock),
  .reset(reset),
    
  // DS: decoded fields of the dispatching instruction (all kept in the row so the
  // game/bridge can show the instruction; issue and writeback read their fields)
  .ds_en(ds_en),
  .ds_pc(d_pc),
  .ds_opcode(d_opcode),
  .ds_funct3(d_funct3),
  .ds_funct7(d_funct7),
  .ds_imm(d_imm),
  .ds_shamt(d_shamt),
  .ds_rs1(d_addr_rs1),
  .ds_rs2(d_addr_rs2),
  .ds_rd(d_addr_rd),
  .ds_fu_id(ds_assigned_fu_id),

  .buffer_full(ds_instr_buffer_full),
  .ds_ist_idx(ds_ist_idx),

  // IS: mark the selected row IS, the issuing row EX; read the issuing row's fields
  .iss_sel_valid(iss_sel_valid),
  .iss_sel_ist_idx(iss_sel_ist_idx),
  .iss_valid(iss_valid),
  .iss_ist_idx(iss_ist_idx),
  .iss_opcode(iss_opcode),
  .iss_funct3(iss_funct3),
  .iss_funct7(iss_funct7),
  .iss_imm(iss_imm),
  .iss_shamt(iss_shamt),

  // clear row in WB
  .wb_en(wb_en),
  .wb_ist_idx(wb_ist_idx),
  .wb_opcode(wb_opcode)
);

functional_unit_status # (
    .DATAW(DATAW),
    .NUM_ALU(NUM_ALU),
    .NUM_MULTICYCLE_MULT(NUM_MULTICYCLE_MULT),
    .NUM_LOAD_STORE(NUM_LOAD_STORE),
    .FUW(FUW),
    .IST_W(INSTR_ROW_W)
) funcStatus (
    .clock(clock),
    .reset(reset),
    // Slot assignment for the dispatching instruction's FU class
    .ds_fu_type(d_fu_id),
    .ds_assigned_fu_id(ds_assigned_fu_id), // output

    // Populate row in dispatch
    .ds_en(ds_en),
    .ds_fu_id(ds_assigned_fu_id), // actual functional unit id
    .ds_pc(d_pc),
    .ds_ist_idx(ds_ist_idx),
    .ds_rs1(d_addr_rs1),
    .ds_rs2(d_addr_rs2),
    .ds_uses_rs1(d_uses_rs1),
    .ds_uses_rs2(d_uses_rs2),
    .ds_rd(d_addr_rd),
    .ds_writes_rd(d_writes_rd),
    .ds_rs1_tag(ds_rs1_tag),
    .ds_rs2_tag(ds_rs2_tag),

    // Issue select (cycle N): RF read addresses
    .fu_ready(fu_ready),             // per FU: it can accept an instruction (from the FUs)
    .iss_sel_valid(iss_sel_valid),
    .iss_sel_ist_idx(iss_sel_ist_idx),
    .iss_rf_rs1(iss_rf_rs1),
    .iss_rf_rs2(iss_rf_rs2),

    // Issue (cycle N+1): instruction and operands to its FU
    .iss_rf_rs1_data(iss_rf_rs1_data),
    .iss_rf_rs2_data(iss_rf_rs2_data),
    .iss_valid(iss_valid),
    .iss_fu_id(iss_fu_id),
    .iss_ist_idx(iss_ist_idx),
    .iss_pc(iss_pc),
    .iss_rd(iss_rd),
    .iss_writes_rd(iss_writes_rd),
    .iss_op1(iss_op1),
    .iss_op2(iss_op2),

    // Split store: store data status, load/store dispatch order (D6)
    .store_data_pending(store_data_pending),
    .store_fwd_data(store_fwd_data),
    .store_older_than_load(store_older_than_load),

    .wb_en(wb_en),
    .wb_tag(wb_tag),
    .wb_data(wb_data),

    // Writeback select inputs (writeback.v) and read port
    .war_block(war_block),
    .fu_pc(fu_pc),
    .wb_rd(wb_rd),
    .wb_ist_idx(wb_ist_idx)
);


reg_status_table  #(
    .DATAW(DATAW),
    .NUM_REGS(NUM_REGS),
    .NUM_ALU(NUM_ALU),
    .NUM_MULTICYCLE_MULT(NUM_MULTICYCLE_MULT),
    .NUM_LOAD_STORE(NUM_LOAD_STORE),
    .FUW(FUW)
)regStatus(
    .clock(clock),
    .reset(reset),

    .ds_check_rd(d_addr_rd),
    .ds_check_rs1(d_addr_rs1),
    .ds_check_rs2(d_addr_rs2),

    .ds_write_enable(ds_en && d_writes_rd),
    .ds_reg_id_in(d_addr_rd),
    .ds_fu_id_in(ds_assigned_fu_id),
    
    .wb_clear_enable(wb_en && wb_writes_rd),
    .wb_clear_id(wb_rd),
    
    .ds_fu_id_out(ds_curr_WAW),
    .ds_fu_id_out_rs1(ds_rs1_tag_initial),
    .ds_fu_id_out_rs2(ds_rs2_tag_initial)
);



/* ISSUE STAGE */
// Cycle N  : funcStatus selects the smallest-PC ready row (no pending tags, FU
//            free) and drives its source registers to the RF read ports.
// Cycle N+1: funcStatus drives the iss_* outputs (operands: forwarded WB
//            value or RF data); instrStatus supplies the decoded fields of the
//            same row.

register_file #(
  .DATAW(DATAW),
  .NUM_REGS(NUM_REGS),
  .BASE_ADDR(BASE_ADDR)
) regfile (
  .clock(clock),
  .write_enable(wb_en && wb_writes_rd),
  .addr_rs1(iss_rf_rs1), // IS select
  .addr_rs2(iss_rf_rs2), // IS select
  .addr_rd(wb_rd), // WB
  .data_rd(wb_data), // WB
  .data_rs1(iss_rf_rs1_data), // IS read data
  .data_rs2(iss_rf_rs2_data) // IS read data
);



/* EXECUTE STAGE */
// The issuing instruction (iss_valid + iss_*) goes to the FU named by
// iss_fu_id. Each FU computes, registers its result and holds it
// (fu_result_valid) until writeback takes it (fu_wb_ready). FUs:
//   alu x2 (ids 5, 6) and branch_comp (id 1, target adder + compare): one EX
//   cycle; array_mult = MCM (id 2, MUL only, 34 cycles); load (id 3) and
//   store (id 4): an address cycle, then the dmemory access (the store writes
//   memory in Execute once it has its data; the load waits for an older
//   overlapping store's write, D6).

// Control signals: Execute and branch controls for the issuing instruction,
// Writeback controls for the instruction writing back
control_signals #(
  .DATAW(DATAW),
  .ADDRW(ADDRW)
) ctrl (
  .reset(reset),
  .iss_opcode(iss_opcode),      // input
  .iss_funct3(iss_funct3),      // input
  .iss_funct7(iss_funct7),      // input
  .br_eq(br_eq),                // input
  .br_lt(br_lt),                // input
  .wb_opcode(wb_opcode),        // input
  .wb_rd(wb_rd),                // input
  .br_taken(br_taken),          // output
  .pc_sel(pc_sel),              // output
  .br_un(br_un),                // output
  .a_sel(a_sel),                // output
  .b_sel(b_sel),                // output
  .alu_sel(alu_sel),            // output
  .reg_wen(reg_wen),            // output
  .wb_sel(wb_sel)               // output
);

// ALU inputs (A sel / B sel encodings as in control_signals.v)
assign alu_in1 = (a_sel == REG) ? iss_op1 : iss_pc;
assign alu_in2 = (b_sel == REG) ? iss_op2 : iss_imm;

// Route the issuing instruction to its FU
genvar g;
generate
  for (g = 0; g < NUM_FU; g = g + 1) begin : route_issue
    assign fu_iss_valid[g] = iss_valid && (iss_fu_id == g + 1);
  end
endgenerate

// Branch FU: target adder and compare in its EX cycle. The compare
// (br_eq/br_lt -> control_signals pc_sel) and ex_target resolve the branch
// drain and redirect fetch in that cycle (br_resolve/br_redirect, D9); the
// target is held as its result until writeback. JAL/JALR write pc+4 through
// writeback.v (WB_PC4).
branch_comp #(.IDATAW(DATAW)) branch_unit (
  .clock(clock),
  .reset(reset),
  .ex_valid(fu_iss_valid[BRANCH-1]),
  .idata1(iss_op1),
  .idata2(iss_op2),
  .target_in1(alu_in1),
  .target_in2(alu_in2),
  .opcode(iss_opcode),
  .fu_ready(fu_ready[BRANCH-1]),
  .br_un(br_un),
  .br_eq(br_eq),
  .br_lt(br_lt),
  .ex_target(br_target),
  .result_valid(fu_result_valid[BRANCH-1]),
  .target(fu_result[(BRANCH-1)*DATAW +: DATAW]),
  .wb_ready(fu_wb_ready[BRANCH-1])
);

alu #(.IDATAW(DATAW), .ODATAW(DATAW)) alu1 (
  .clock(clock),
  .reset(reset),
  .ex_valid(fu_iss_valid[ALU-1]),
  .idata1(alu_in1),
  .idata2(alu_in2),
  .alu_sel(alu_sel),
  .fu_ready(fu_ready[ALU-1]),
  .result_valid(fu_result_valid[ALU-1]),
  .result(fu_result[(ALU-1)*DATAW +: DATAW]),
  .wb_ready(fu_wb_ready[ALU-1])
);

alu #(.IDATAW(DATAW), .ODATAW(DATAW)) alu2 (
  .clock(clock),
  .reset(reset),
  .ex_valid(fu_iss_valid[ALU_2-1]),
  .idata1(alu_in1),
  .idata2(alu_in2),
  .alu_sel(alu_sel),
  .fu_ready(fu_ready[ALU_2-1]),
  .result_valid(fu_result_valid[ALU_2-1]),
  .result(fu_result[(ALU_2-1)*DATAW +: DATAW]),
  .wb_ready(fu_wb_ready[ALU_2-1])
);

array_mult #(.DATAW(DATAW)) mcm (
  .clock(clock),
  .reset(reset),
  .ex_valid(fu_iss_valid[MCM-1]),
  .op_a(iss_op1),
  .op_b(iss_op2),
  .fu_ready(fu_ready[MCM-1]),
  .result_valid(fu_result_valid[MCM-1]),
  .result(fu_result[(MCM-1)*DATAW +: DATAW]),
  .wb_ready(fu_wb_ready[MCM-1])
);

load #(.DATAW(DATAW)) load_unit (
  .clock(clock),
  .reset(reset),
  .ex_valid(fu_iss_valid[LOAD-1]),
  .idata1(alu_in1),
  .idata2(alu_in2),
  .pc(iss_pc),
  .funct3(iss_funct3),
  .fu_ready(fu_ready[LOAD-1]),
  .older_store_pending(store_pending_write && store_older_than_load),
  .older_store_address(store_pending_address),
  .older_store_size(store_pending_size),
  .dmem_r_en(dmem_r_en),
  .dmem_r_pc(dmem_r_pc),
  .dmem_r_access_size(dmem_r_access_size),
  .dmem_r_address(dmem_r_address),
  .dmem_r_data(dmem_r_data),
  .result_valid(fu_result_valid[LOAD-1]),
  .result(fu_result[(LOAD-1)*DATAW +: DATAW]),
  .wb_ready(fu_wb_ready[LOAD-1])
);

store #(.DATAW(DATAW)) store_unit (
  .clock(clock),
  .reset(reset),
  .ex_valid(fu_iss_valid[STORE-1]),
  .idata1(alu_in1),
  .idata2(alu_in2),
  .store_data(iss_op2),
  .store_data_pending(store_data_pending),
  .store_fwd_data(store_fwd_data),
  .pc(iss_pc),
  .funct3(iss_funct3),
  .fu_ready(fu_ready[STORE-1]),
  .dmem_w_en(dmem_w_en),
  .dmem_w_pc(dmem_w_pc),
  .dmem_w_access_size(dmem_w_access_size),
  .dmem_w_address(dmem_w_address),
  .dmem_w_data(dmem_w_data),
  .pending_write(store_pending_write),
  .pending_address(store_pending_address),
  .pending_size(store_pending_size),
  .result_valid(fu_result_valid[STORE-1]),
  .result(fu_result[(STORE-1)*DATAW +: DATAW]),
  .wb_ready(fu_wb_ready[STORE-1])
);

// Data memory: read port = load FU, write port = store FU (both in their
// memory cycle). Its store->load forward is never used: a load never reads in
// the cycle an older store writes overlapping bytes (D6).
dmemory dmem (
  .clock(clock),
  .r_en(dmem_r_en),
  .r_pc(dmem_r_pc),
  .r_access_size(dmem_r_access_size),
  .r_address(dmem_r_address),

  .w_en(dmem_w_en),
  .w_pc(dmem_w_pc),
  .w_access_size(dmem_w_access_size),
  .w_address(dmem_w_address),
  .w_data_in(dmem_w_data),

  .r_data_out(dmem_r_data)
);

/* WRITEBACK STAGE */
// writeback.v picks one FU per cycle (smallest PC among results that are not
// WAR-blocked) and muxes its data (wb_sel from control_signals). At the edge:
// RF write (wb_writes_rd), reg_status clear of wb_rd, instr_status row clear,
// func_unit_status tag broadcast + row release, the FU's result released
// (fu_wb_ready). A branch's writeback only writes JAL/JALR's rd and frees its
// rows: its drain was already released when it resolved (D9).
writeback #(
  .DATAW(DATAW),
  .NUM_FU(NUM_FU),
  .FUW(FUW)
) wb (
  .fu_result_valid(fu_result_valid),  // input
  .war_block(war_block),              // input
  .fu_pc(fu_pc),                      // input
  .fu_result(fu_result),              // input
  .wb_sel(wb_sel),                    // input
  .wb_en(wb_en),                      // output
  .wb_tag(wb_tag),                    // output
  .fu_wb_ready(fu_wb_ready),          // output
  .wb_pc(wb_pc),                      // output
  .wb_data(wb_data)                   // output
);

assign wb_writes_rd = reg_wen;








endmodule