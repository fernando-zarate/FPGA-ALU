`timescale 1ns / 1ps

module IMM_GEN #(
    parameter DATA_WIDTH = 64
)(
    input  wire [31:0]           instruction,
    input  wire                  upper,
    input  wire                  store,
    input  wire                  branch,
    input  wire                  jal,
    output wire [DATA_WIDTH-1:0] immediate
);
    // S and I share imm[11:5]; stores use the rd field for imm[4:0].
    wire [4:0] low = store ? instruction[11:7] : instruction[24:20];
    // B/J offsets are signed byte displacements with an implicit low zero.
    wire [12:0] b_offset = {instruction[31], instruction[7], instruction[30:25],
                            instruction[11:8], 1'b0};
    wire [20:0] j_offset = {instruction[31], instruction[19:12], instruction[20],
                            instruction[30:21], 1'b0};
    assign immediate =
        branch ? {{(DATA_WIDTH-13){b_offset[12]}}, b_offset} :
        jal    ? {{(DATA_WIDTH-21){j_offset[20]}}, j_offset} :
        upper  ? {{(DATA_WIDTH-32){instruction[31]}}, instruction[31:12], 12'b0} :
                 {{(DATA_WIDTH-12){instruction[31]}}, instruction[31:25], low};
endmodule
