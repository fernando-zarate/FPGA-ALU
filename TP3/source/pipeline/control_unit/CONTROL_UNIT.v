`timescale 1ns / 1ps

module CONTROL_UNIT (
    input  wire [31:0] instruction,
    output wire [1:0]  ALUOp,
    output wire        RegWrite,
    output wire        ALUSrc,
    output reg         MemtoReg,
    output reg         MemWrite,
    output reg         beq, bne, jal, jalr,
    output wire [2:0]  alu_func,
    output wire        legal,
    output wire        upper,
    output wire        uses_rs1,
    output wire        uses_rs2,
    output reg         halt
);
    wire is_r   = instruction[6:0] == 7'b0110011;
    wire is_i   = instruction[6:0] == 7'b0010011;
    wire is_lui = instruction[6:0] == 7'b0110111;

    // TP3 custom-0 HALT: .word 0x0000000b. Only this complete word stops
    // execution; padding, other custom encodings and uninitialized IMEM do not.
    always @(*) begin
        case (instruction)
            32'h0000000b: halt = 1'b1;
            default:      halt = 1'b0;
        endcase
    end

    always @(*) begin
        MemtoReg = 1'b0;
        MemWrite = 1'b0;
        beq = 1'b0;
        bne = 1'b0;
        jal = 1'b0;
        jalr = 1'b0;
        case (instruction[6:0])
            7'b0000011: case (instruction[14:12])
                3'b000, 3'b001, 3'b010, 3'b100, 3'b101: MemtoReg = 1'b1;
                default: MemtoReg = 1'b0;
            endcase
            7'b0100011: case (instruction[14:12])
                3'b000, 3'b001, 3'b010: MemWrite = 1'b1;
                default: MemWrite = 1'b0;
            endcase
            7'b1100011: case (instruction[14:12])
                3'b000: beq = 1'b1;
                3'b001: bne = 1'b1;
                default: begin end
            endcase
            7'b1101111: jal = 1'b1;
            7'b1100111: if (instruction[14:12] == 3'b000) jalr = 1'b1;
            default: begin end
        endcase
    end

    ALU_CONTROL u_alu_control (
        .is_r(is_r), .is_i(is_i), .force_add(is_lui || MemtoReg || MemWrite || jal || jalr),
        .funct7(instruction[31:25]), .funct3(instruction[14:12]),
        .ALUOp(ALUOp), .alu_func(alu_func)
    );

    assign legal    = ALUOp[1] || beq || bne || halt;
    assign RegWrite = ALUOp[1] && !MemWrite;
    assign ALUSrc   = legal && (is_i || is_lui || MemtoReg || MemWrite);
    assign upper    = legal && is_lui;
    assign uses_rs1 = legal && !is_lui && !jal && !halt;
    assign uses_rs2 = legal && (is_r || MemWrite || beq || bne);
endmodule
