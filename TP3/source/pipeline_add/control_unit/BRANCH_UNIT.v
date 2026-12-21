`timescale 1ns / 1ps

// Resolve control flow in EX using the forwarded register operands.
module BRANCH_UNIT #(
    parameter DATA_WIDTH = 64,
    parameter ADDR_WIDTH = 64
)(
    input  wire                  valid,
    input  wire                  beq, bne, jal, jalr,
    input  wire [ADDR_WIDTH-1:0] pc,
    input  wire [DATA_WIDTH-1:0] rs1_data, rs2_data, immediate,
    output wire [ADDR_WIDTH-1:0] target,
    output wire                  redirect,
    output wire                  misaligned
);
    wire equal = rs1_data == rs2_data;
    wire taken = valid && (jal || jalr || (beq && equal) || (bne && !equal));
    wire [ADDR_WIDTH-1:0] base = jalr ? rs1_data : pc;
    wire [ADDR_WIDTH-1:0] sum = base + immediate;
    assign target = jalr ? {sum[ADDR_WIDTH-1:1], 1'b0} : sum;

    // IALIGN=32, no trap interface: a misaligned taken instruction is inert.
    // Suppress its link as well as the redirect; never round to a nearby word.
    assign misaligned = taken && target[1:0] != 2'b00;
    assign redirect = taken && !misaligned;
endmodule
