`timescale 1ns / 1ps

module IMM_GEN #(
    parameter DATA_WIDTH = 64
)(
    input  wire [31:0]           instruction,
    input  wire                  upper,
    output wire [DATA_WIDTH-1:0] immediate
);
    // SLTIU also sign-extends its I-immediate before unsigned comparison.
    assign immediate = upper
        ? {{(DATA_WIDTH-32){instruction[31]}}, instruction[31:12], 12'b0}
        : {{(DATA_WIDTH-12){instruction[31]}}, instruction[31:20]};
endmodule
