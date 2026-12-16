`timescale 1ns / 1ps

module IMM_GEN #(
    parameter DATA_WIDTH = 64
)(
    input  wire [31:0]           instruction,
    input  wire                  upper,
    input  wire                  store,
    output wire [DATA_WIDTH-1:0] immediate
);
    // S and I share imm[11:5]; stores use the rd field for imm[4:0].
    wire [4:0] low = store ? instruction[11:7] : instruction[24:20];
    assign immediate = upper
        ? {{(DATA_WIDTH-32){instruction[31]}}, instruction[31:12], 12'b0}
        : {{(DATA_WIDTH-12){instruction[31]}}, instruction[31:25], low};
endmodule
