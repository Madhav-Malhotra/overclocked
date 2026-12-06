// =============================================================================
// Module:      store
// Description: Store functional unit (FU id 4). Writes memory in Execute
//              (plan.md D6). The store is issued as soon as its address source
//              (rs1) is ready; its data (rs2) may still wait on a producer
//              (split store, D6):
//                EX cycle 1 (address): adds the ALU input operands (rs1 + imm,
//                         selected by control_signals' a_sel/b_sel in pd.v) to
//                         get the effective address, registered. The data is
//                         taken from store_data if it is not pending.
//                (wait):  while the data is still pending, the address is
//                         held (pending_write) until func_unit_status has
//                         captured the data from the writeback broadcast
//                         (store_data_pending low, value on store_fwd_data).
//                EX cycle 2 (memory): the first cycle the store holds an
//                         address and has its data: drives the dmemory write
//                         port; the write lands at the end of the cycle, so
//                         the data is in memory by writeback.
//              pending_write/pending_address/pending_size tell the load FU
//              that a store address is known but not yet written (memory RAW
//              check in load.v). A store writes no register, so its writeback
//              only releases scoreboard state: result_valid marks the store
//              done until writeback takes it (result is 0).
// Inputs:      clock, reset
//              ex_valid       - an issued store is in this FU's EX cycle 1
//              idata1, idata2 - address operands (rs1 value, sign-extended offset)
//              store_data     - data to store (rs2 value at issue; valid if not store_data_pending)
//              store_data_pending - the store's rs2 still waits on its producer (func_unit_status)
//              store_fwd_data - rs2 value captured from the writeback broadcast (func_unit_status)
//              pc             - PC of the store
//              funct3         - store type: [1:0] = size (0 byte, 1 half, 2 word)
//              wb_ready       - writeback takes this FU's result this cycle
// Outputs:     fu_ready       - FU can accept an instruction (holds none)
//              dmem_w_*       - dmemory write port (driven in the memory cycle)
//              pending_write  - the store's address is known and memory is not written yet
//              pending_address, pending_size - that address and access size
//              result_valid   - store done, waiting for writeback
//              result         - always 0 (no register result)
// =============================================================================
module store #(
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
    input      [DATAW-1:0] store_data,
    input                  store_data_pending,  // rs2 still waits on its producer's writeback
    input      [DATAW-1:0] store_fwd_data,      // rs2 value captured from the writeback broadcast
    input      [DATAW-1:0] pc,
    input      [2:0]       funct3,
    output                 fu_ready,

    // ====================
    // dmemory write port (memory cycle)
    // ====================
    output                 dmem_w_en,           // write at the end of this cycle
    output     [DATAW-1:0] dmem_w_pc,           // PC of the store (dmemory store->load forward compare)
    output     [1:0]       dmem_w_access_size,  // 0 = byte, 1 = half, 2 = word
    output     [DATAW-1:0] dmem_w_address,      // effective address
    output     [DATAW-1:0] dmem_w_data,         // data to write (rs2 value; low bytes used for sb/sh)

    // ====================
    // Pending write -> load FU (memory RAW check, D6)
    // ====================
    output                 pending_write,       // address known, memory not written yet
    output     [DATAW-1:0] pending_address,     // that address
    output     [1:0]       pending_size,        // its access size (0 byte, 1 half, 2 word)

    // ====================
    // FU -> writeback (ready/valid)
    // ====================
    output reg             result_valid,
    output     [DATAW-1:0] result,
    input                  wb_ready
);

// ====================
// EX CYCLE 1: ADDRESS
// ====================
wire [DATAW-1:0] effective_address = idata1 + idata2;  // address adder: rs1 + imm

// ====================
// HELD ADDRESS, DATA WAIT, EX CYCLE 2: MEMORY WRITE
// ====================
reg             mem_addr_valid;  // the store holds its address and has not written memory yet
reg             mem_data_valid;  // it also holds its data
reg [DATAW-1:0] mem_address;     // its effective address
reg [DATAW-1:0] mem_data;        // its data (valid with mem_data_valid)
reg [DATAW-1:0] mem_pc;          // its PC
reg [1:0]       mem_size;        // its access size

// The write cycle: address held and data held, or arriving now from the broadcast
wire            mem_write   = mem_addr_valid && (mem_data_valid || !store_data_pending);
wire [DATAW-1:0] write_data = mem_data_valid ? mem_data : store_fwd_data;  // data written this cycle

assign dmem_w_en          = mem_write;
assign dmem_w_pc          = mem_pc;
assign dmem_w_access_size = mem_size;
assign dmem_w_address     = mem_address;
assign dmem_w_data        = write_data;

assign pending_write   = mem_addr_valid;
assign pending_address = mem_address;
assign pending_size    = mem_size;

// ====================
// STAGE REGISTERS + DONE FLAG (held until writeback)
// ====================
always @(posedge clock) begin
    if (reset) begin
        mem_addr_valid <= 1'b0;
        mem_data_valid <= 1'b0;
        result_valid   <= 1'b0;
    end else begin
        // address cycle -> held address (+ data if it is already there)
        if (ex_valid) begin
            mem_addr_valid <= 1'b1;
            mem_data_valid <= !store_data_pending;
            mem_address    <= effective_address;
            mem_data       <= store_data;
            mem_pc         <= pc;
            mem_size       <= funct3[1:0];
        end
        // memory cycle -> done
        if (wb_ready) result_valid <= 1'b0;
        if (mem_write) begin
            mem_addr_valid <= 1'b0;
            mem_data_valid <= 1'b0;
            result_valid   <= 1'b1;
        end
    end
end

assign result   = {DATAW{1'b0}};
assign fu_ready = !mem_addr_valid && !result_valid;

endmodule
