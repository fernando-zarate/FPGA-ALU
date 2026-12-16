`timescale 1ns / 1ps

module ALU #(
    parameter DATA_WIDTH = 64
)(
    input  wire [DATA_WIDTH-1:0] a,          // Operando A (rs1)
    input  wire [DATA_WIDTH-1:0] b,          // Operando B (rs2 o inmediato)
    output reg  [DATA_WIDTH-1:0] alu_result, // Resultado de la operación
    output wire                  zero,       // Flag de Cero
    input  wire [3:0]            alu_op      // Código de operación de 4 bits
);

    `include "alu_ops.vh" // Códigos de operación
    
    always @(*) begin
        case (alu_op)
            ALU_ADD:    alu_result = a + b;
            ALU_SUB:    alu_result = a - b;
            ALU_SLL:    alu_result = a << b[5:0];          // Desplazamiento máx. 63 bits (RV64)
            ALU_SRL:    alu_result = a >> b[5:0];
            ALU_SRA:    alu_result = $signed(a) >>> b[5:0];// Desplazamiento aritmético con signo
            ALU_AND:    alu_result = a & b;
            ALU_OR:     alu_result = a | b;
            ALU_XOR:    alu_result = a ^ b;
            ALU_SLT:    alu_result = ($signed(a) < $signed(b)) ? {{(DATA_WIDTH-1){1'b0}}, 1'b1} : {DATA_WIDTH{1'b0}};
            ALU_SLTU:   alu_result = (a < b)                   ? {{(DATA_WIDTH-1){1'b0}}, 1'b1} : {DATA_WIDTH{1'b0}};
            ALU_PASS_B: alu_result = b;
            default:    alu_result = {DATA_WIDTH{1'b0}};
        endcase
    end

    assign zero = (alu_result == {DATA_WIDTH{1'b0}});
endmodule
