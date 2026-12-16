`timescale 1ns / 1ps

module CONTROL_UNIT (
    input  wire [31:0] instruction,
    output wire [1:0]  ALUOp,
    output wire        RegWrite,
    output wire        ALUSrc,
    output wire        MemtoReg,
    output wire [2:0]  alu_func,
    output wire        legal,
    output wire        upper,
    output wire        uses_rs1,
    output wire        uses_rs2
);
    wire is_r   = instruction[6:0] == 7'b0110011;
    wire is_i   = instruction[6:0] == 7'b0010011;
    wire is_lui = instruction[6:0] == 7'b0110111;

    ALU_CONTROL u_alu_control (
        .is_r(is_r), .is_i(is_i), .is_lui(is_lui),
        .funct7(instruction[31:25]), .funct3(instruction[14:12]),
        .ALUOp(ALUOp), .alu_func(alu_func)
    );

    assign legal    = ALUOp[1];
    assign RegWrite = legal;
    assign ALUSrc   = legal && (is_i || is_lui);
    assign MemtoReg = 1'b0;
    assign upper    = legal && is_lui;
    assign uses_rs1 = legal && (is_r || is_i);
    assign uses_rs2 = legal && is_r;
endmodule
