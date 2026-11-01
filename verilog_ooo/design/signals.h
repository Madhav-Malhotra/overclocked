/* Trace probes for the out-of-order (scoreboard) core in design/code/pd.v.
 * verif/tests/trace_dump.h writes a stage's trace line only if that stage's
 * macros are defined here (define all of a stage's macros or none). */
// ----- signals -----
// Fetch
`define F_PC                f_pc
`define F_INSN              f_instr_out

// Decode / dispatch (in order)
`define D_PC                d_pc
`define D_OPCODE            d_opcode
`define D_RD                d_addr_rd
`define D_RS1               d_addr_rs1
`define D_RS2               d_addr_rs2
`define D_FUNCT3            d_funct3
`define D_FUNCT7            d_funct7
`define D_IMM               d_imm
`define D_SHAMT             d_shamt

// No single R / E / M stage in a scoreboard: R_*, E_*, M_* stay undefined.

// Write Result -- REQUIRED for `make run_all_benchmarks` (Spike comparison).
// The core has no writeback stage yet. When it does, point these at the
// register write that completes this cycle and uncomment them:
//   W_PC          pc of the instruction writing back
//   W_ENABLE      1 if a register is written this cycle, else 0
//   W_DESTINATION rd being written
//   W_DATA        value being written
//   W_SEQ         program-order number of this register write: 0, 1, 2, ...
//                 handed out at issue, counting only instructions that write
//                 rd != x0, starting at 0 after reset (verif/SPIKE_COMPARE.md)
// `define W_PC                w_pc
// `define W_ENABLE            w_enable
// `define W_DESTINATION       w_dest
// `define W_DATA              w_data
// `define W_SEQ               w_seq

`define IMEMORY             imem
`define DMEMORY             dmem
// ----- signals -----

// ----- design -----
`define TOP_MODULE                 pd
// ----- design -----
