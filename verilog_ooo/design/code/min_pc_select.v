// =============================================================================
// Module:      min_pc_select
// Description: Combinational selector: among the valid inputs, picks the one
//              with the smallest PC (plan.md D2). Shared by issue select and
//              writeback select. Built as a balanced comparison tree over the
//              inputs padded to a power of two; padding leaves are invalid
//              constants and are optimised away (N = 6: 5 full-width 32-bit
//              comparators, 3 levels deep). An invalid input loses every
//              compare; on equal PCs the lower index wins.
// Inputs:      valid - one bit per candidate
//              pc    - candidate PCs, flattened: candidate i at [i*DATAW +: DATAW]
// Outputs:     min_pc_valid  - at least one candidate is valid
//              min_pc_idx    - index of the smallest-PC valid candidate
//              min_pc_onehot - one-hot of min_pc_idx (all zero when !min_pc_valid)
// =============================================================================
module min_pc_select #(
    parameter N     = 6,
    parameter DATAW = 32,
    parameter IDXW  = (N > 1) ? $clog2(N) : 1   // width of min_pc_idx
)(
    input  [N-1:0]       valid,
    input  [N*DATAW-1:0] pc,
    output               min_pc_valid,
    output [IDXW-1:0]    min_pc_idx,
    output [N-1:0]       min_pc_onehot
);

localparam LEVELS = (N > 1) ? $clog2(N) : 1;  // comparator levels
localparam LEAVES = 1 << LEVELS;              // inputs padded to a power of two

// ====================
// TREE NODES (heap order)
// ====================
// Node 1 is the root, node k has children 2k (lower indices) and 2k+1; the
// leaves are nodes LEAVES .. 2*LEAVES-1. Each node carries the winner so far
// in its own wires (node[k].win_valid / .win_pc / .win_idx), so the tree is not seen as a
// combinational loop through one shared variable.
genvar k;
generate
    for (k = 2*LEAVES-1; k >= 1; k = k - 1) begin : node
        wire             win_valid;  // node holds a valid candidate
        wire [DATAW-1:0] win_pc;     // its PC
        wire [IDXW-1:0]  win_idx;    // its input index
        if (k >= LEAVES + N) begin : padding
            assign win_valid = 1'b0;
            assign win_pc    = {DATAW{1'b0}};
            assign win_idx   = {IDXW{1'b0}};
        end else if (k >= LEAVES) begin : real_input
            assign win_valid = valid[k - LEAVES];
            assign win_pc    = pc[(k - LEAVES)*DATAW +: DATAW];
            assign win_idx   = k - LEAVES;
        end else begin : cmp
            // left child wins if it is valid and the right one is not, or its PC is not larger
            wire take_left = node[2*k].win_valid &&
                             (!node[2*k+1].win_valid || node[2*k].win_pc <= node[2*k+1].win_pc);
            assign win_valid = node[2*k].win_valid || node[2*k+1].win_valid;
            assign win_pc    = take_left ? node[2*k].win_pc  : node[2*k+1].win_pc;
            assign win_idx   = take_left ? node[2*k].win_idx : node[2*k+1].win_idx;
        end
    end
endgenerate

// ====================
// OUTPUTS
// ====================
assign min_pc_valid  = node[1].win_valid;
assign min_pc_idx    = node[1].win_idx;
assign min_pc_onehot = min_pc_valid ? ({{(N-1){1'b0}}, 1'b1} << min_pc_idx) : {N{1'b0}};

endmodule
