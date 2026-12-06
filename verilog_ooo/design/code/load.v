// =============================================================================
// Module:      load
// Description: Load functional unit (FU id 3). Two EX cycles, starting in the
//              cycle the issued instruction arrives (ex_valid):
//                EX cycle 1 (address): adds the ALU input operands (rs1 + imm,
//                         selected by control_signals' a_sel/b_sel in pd.v) to
//                         get the effective address, registered.
//                EX cycle 2 (memory):  reads dmemory combinationally at that
//                         address, size-selects and sign- or zero-extends the
//                         data (LB/LH/LW/LBU/LHU, same logic as the scalar
//                         core's pd.v) and registers it at the end of the cycle.
//              Memory RAW (plan.md D6): a load issues only after every older
//              store has issued (func_unit_status), so an older store's address
//              is known by the load's memory cycle. If that store has not
//              written memory yet (older_store_pending) and its bytes overlap
//              the load's, the load stays in its memory cycle (no read) until
//              the write has landed; a load to other bytes reads at once.
//              The loaded value is held (result_valid) until writeback takes
//              it (plan.md D3).
// Inputs:      clock, reset
//              ex_valid       - an issued load is in this FU's EX cycle 1
//              idata1, idata2 - address operands (rs1 value, sign-extended offset)
//              pc             - PC of the load
//              funct3         - load type: [1:0] = size (0 byte, 1 half, 2 word),
//                               [2] = zero-extend (LBU/LHU)
//              older_store_pending - an older store holds its address and has not written yet
//              older_store_address, older_store_size - its address and size (0 byte, 1 half, 2 word)
//              dmem_r_data    - dmemory read data (combinational)
//              wb_ready       - writeback takes this FU's result this cycle
// Outputs:     fu_ready       - FU can accept an instruction (holds none)
//              dmem_r_*       - dmemory read port (driven in the memory cycle)
//              result_valid   - loaded value ready, waiting for writeback
//              result         - the extended loaded value
// =============================================================================
module load #(
    parameter DATAW = 32
)(
    input                  clock,
    input                  reset,

    // ====================
    // Issue -> FU (ready/valid)
    // ====================
    input                  ex_valid,
    input      [DATAW-1:0] idata1,
    input      [DATAW-1:0] idata2,
    input      [DATAW-1:0] pc,
    input      [2:0]       funct3,
    output                 fu_ready,

    // ====================
    // Older store's pending write (store.v, memory RAW check, D6)
    // ====================
    input                  older_store_pending, // an older store holds its address, memory not written yet
    input      [DATAW-1:0] older_store_address, // its address
    input      [1:0]       older_store_size,    // its access size

    // ====================
    // dmemory read port (memory cycle)
    // ====================
    output                 dmem_r_en,           // read this cycle
    output     [DATAW-1:0] dmem_r_pc,           // PC of the load (dmemory store->load forward compare)
    output     [1:0]       dmem_r_access_size,  // 0 = byte, 1 = half, 2 = word
    output     [DATAW-1:0] dmem_r_address,      // effective address
    input      [DATAW-1:0] dmem_r_data,         // read data: bytes at the address, little-endian

    // ====================
    // FU -> writeback (ready/valid)
    // ====================
    output reg             result_valid,
    output reg [DATAW-1:0] result,
    input                  wb_ready
);

localparam BYTE_OP = 2'd0;
localparam HALF_OP = 2'd1;

// ====================
// EX CYCLE 1: ADDRESS
// ====================
wire [DATAW-1:0] effective_address = idata1 + idata2;  // address adder: rs1 + imm

// ====================
// EX CYCLE 2: MEMORY READ + EXTENSION
// ====================
reg             mem_valid;    // the load is in its memory cycle
reg [DATAW-1:0] mem_address;  // its effective address
reg [DATAW-1:0] mem_pc;       // its PC
reg [2:0]       mem_funct3;   // its load type

wire [1:0] mem_access_size = mem_funct3[1:0];  // 0 = byte, 1 = half, 2 = word
wire       load_unsigned   = mem_funct3[2];    // LBU/LHU zero-extend

// Memory RAW check: byte ranges [address, address + bytes) of the load and the
// older store overlap (33-bit sums: no wrap at the top of the address space)
wire [32:0] load_bytes       = (mem_access_size == BYTE_OP) ? 33'd1 : (mem_access_size == HALF_OP) ? 33'd2 : 33'd4;    // bytes the load reads
wire [32:0] store_bytes      = (older_store_size == BYTE_OP) ? 33'd1 : (older_store_size == HALF_OP) ? 33'd2 : 33'd4;  // bytes the store writes
wire [32:0] load_first_byte  = {1'b0, mem_address};                // first byte the load reads
wire [32:0] store_first_byte = {1'b0, older_store_address};        // first byte the store writes
wire        overlaps_store   = (load_first_byte < store_first_byte + store_bytes) &&
                               (store_first_byte < load_first_byte + load_bytes);   // the byte ranges share a byte
wire        mem_wait         = mem_valid && older_store_pending && overlaps_store;  // hold the memory cycle: older overlapping write not done
wire        mem_read         = mem_valid && !mem_wait;                              // the load reads memory this cycle

assign dmem_r_en          = mem_read;
assign dmem_r_pc          = mem_pc;
assign dmem_r_access_size = mem_access_size;
assign dmem_r_address     = mem_address;

wire [DATAW-1:0] load_value =   // loaded value after size select and extension
    (mem_access_size == BYTE_OP) ?
        (load_unsigned ? {24'b0, dmem_r_data[7:0]}  : {{24{dmem_r_data[7]}},  dmem_r_data[7:0]}) :   // LBU / LB
    (mem_access_size == HALF_OP) ?
        (load_unsigned ? {16'b0, dmem_r_data[15:0]} : {{16{dmem_r_data[15]}}, dmem_r_data[15:0]}) : // LHU / LH
    dmem_r_data;                                                                                     // LW

// ====================
// STAGE + RESULT REGISTERS (result held until writeback)
// ====================
always @(posedge clock) begin
    if (reset) begin
        mem_valid    <= 1'b0;
        result_valid <= 1'b0;
        result       <= {DATAW{1'b0}};
    end else begin
        // address cycle -> memory cycle (held while mem_wait)
        if (ex_valid)      mem_valid <= 1'b1;
        else if (mem_read) mem_valid <= 1'b0;
        if (ex_valid) begin
            mem_address <= effective_address;
            mem_pc      <= pc;
            mem_funct3  <= funct3;
        end
        // memory cycle -> result
        if (wb_ready) result_valid <= 1'b0;
        if (mem_read) begin
            result_valid <= 1'b1;
            result       <= load_value;
        end
    end
end

assign fu_ready = !mem_valid && !result_valid;

endmodule
