`timescale 1ns / 1ps

module ALU #(
    parameter DATA_WIDTH = 64
)(
    input  wire [DATA_WIDTH-1:0] a,          // Operando A
    input  wire [DATA_WIDTH-1:0] b,          // Operando B
    output reg  [DATA_WIDTH-1:0] alu_result,
    output wire                  zero,       // Flag de Cero
    input  wire [1:0]            alu_op,
    input  wire [2:0]            alu_func
);
    wire [5:0] shamt = b[5:0];

    always @(*) begin
        alu_result = {DATA_WIDTH{1'b0}};
        if (alu_op[1]) begin
            case ({alu_op[0], alu_func})
                4'b0_000: alu_result = a + b;
                4'b1_000: alu_result = a - b;
                4'b0_001: alu_result = a << shamt;
                4'b0_010: alu_result = $signed(a) < $signed(b);
                4'b0_011: alu_result = a < b;
                4'b0_100: alu_result = a ^ b;
                4'b0_101: alu_result = a >> shamt;
                4'b1_101: alu_result = $signed(a) >>> shamt;
                4'b0_110: alu_result = a | b;
                4'b0_111: alu_result = a & b;
                default:  alu_result = {DATA_WIDTH{1'b0}};
            endcase
        end
    end
    assign zero = (alu_result == {DATA_WIDTH{1'b0}});
endmodule
