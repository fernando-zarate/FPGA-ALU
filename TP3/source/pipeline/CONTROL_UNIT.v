`timescale 1ns / 1ps

module CONTROL_UNIT (
    input  wire [31:0] instruction,
    output reg  [3:0]  ALUOp,    // Selector de operación de la ALU (4 bits)
    output reg         RegWrite, // Habilita escritura en Banco de Registros
    output reg         ALUSrc,   // 0: rs2 | 1: inmediato
    output reg         MemtoReg, // 0: ALU | 1: Memoria de Datos
    output reg  [1:0]  ImmSel,   // 00: Tipo I | 01: Tipo U | 10: Tipo S
    output reg         MemRead,  // Habilita lectura en DATA_MEMORY
    output reg         MemWrite, // Habilita escritura en DATA_MEMORY
    output reg  [2:0]  MemOp     // funct3 para tamaño/signo de acceso a memoria
);
    `include "alu_ops.vh"

    wire [6:0] opcode = instruction[6:0];
    wire [2:0] funct3 = instruction[14:12];
    wire [6:0] funct7 = instruction[31:25];
    wire [5:0] funct6 = instruction[31:26]; // Para shifts inmediatos (RV64I)

    always @(*) begin
        // Valores por defecto (burbuja / NOP inerte)
        ALUOp    = ALU_ADD;
        RegWrite = 1'b0;
        ALUSrc   = 1'b0;
        MemtoReg = 1'b0;
        ImmSel   = 2'b00;
        MemRead  = 1'b0;
        MemWrite = 1'b0;
        MemOp    = 3'b000;

        case (opcode)
            // 1. Instrucciones Tipo R (add, sub, sll, slt, sltu, xor, srl, sra, or, and)
            7'b0110011: begin
                ALUSrc = 1'b0;
                case (funct3)
                    3'b000: begin
                        if (funct7 == 7'b0000000)      begin ALUOp = ALU_ADD; RegWrite = 1'b1; end
                        else if (funct7 == 7'b0100000) begin ALUOp = ALU_SUB; RegWrite = 1'b1; end
                    end
                    3'b001: if (funct7 == 7'b0000000) begin ALUOp = ALU_SLL;  RegWrite = 1'b1; end
                    3'b010: if (funct7 == 7'b0000000) begin ALUOp = ALU_SLT;  RegWrite = 1'b1; end
                    3'b011: if (funct7 == 7'b0000000) begin ALUOp = ALU_SLTU; RegWrite = 1'b1; end
                    3'b100: if (funct7 == 7'b0000000) begin ALUOp = ALU_XOR;  RegWrite = 1'b1; end
                    3'b101: begin
                        if (funct7 == 7'b0000000)      begin ALUOp = ALU_SRL; RegWrite = 1'b1; end
                        else if (funct7 == 7'b0100000) begin ALUOp = ALU_SRA; RegWrite = 1'b1; end
                    end
                    3'b110: if (funct7 == 7'b0000000) begin ALUOp = ALU_OR;   RegWrite = 1'b1; end
                    3'b111: if (funct7 == 7'b0000000) begin ALUOp = ALU_AND;  RegWrite = 1'b1; end
                    default: RegWrite = 1'b0;
                endcase
            end

            // 2. Instrucciones Tipo I Aritmético-Lógicas (addi, slti, sltiu, xori, ori, andi, slli, srli, srai)
            7'b0010011: begin
                ALUSrc = 1'b1;
                ImmSel = 2'b00;
                case (funct3)
                    3'b000: begin ALUOp = ALU_ADD;  RegWrite = 1'b1; end
                    3'b010: begin ALUOp = ALU_SLT;  RegWrite = 1'b1; end
                    3'b011: begin ALUOp = ALU_SLTU; RegWrite = 1'b1; end
                    3'b100: begin ALUOp = ALU_XOR;  RegWrite = 1'b1; end
                    3'b110: begin ALUOp = ALU_OR;   RegWrite = 1'b1; end
                    3'b111: begin ALUOp = ALU_AND;  RegWrite = 1'b1; end
                    3'b001: if (funct6 == 6'b000000) begin ALUOp = ALU_SLL; RegWrite = 1'b1; end
                    3'b101: begin
                        if (funct6 == 6'b000000)      begin ALUOp = ALU_SRL; RegWrite = 1'b1; end
                        else if (funct6 == 6'b010000) begin ALUOp = ALU_SRA; RegWrite = 1'b1; end
                    end
                    default: RegWrite = 1'b0;
                endcase
            end

            // 3. Instrucción Tipo U: LUI (Load Upper Immediate)
            7'b0110111: begin
                ALUSrc   = 1'b1;
                ImmSel   = 2'b01;
                ALUOp    = ALU_PASS_B;
                RegWrite = 1'b1;
            end

            // 4. Instrucciones Tipo I Carga (lb, lh, lw, lbu, lhu)
            7'b0000011: begin
                ALUSrc   = 1'b1;
                ImmSel   = 2'b00;
                ALUOp    = ALU_ADD; // Calcula dirección: rs1 + imm
                MemOp    = funct3;
                if (funct3 == 3'b000 || funct3 == 3'b001 || funct3 == 3'b010 ||
                    funct3 == 3'b100 || funct3 == 3'b101) begin
                    MemRead  = 1'b1;
                    MemtoReg = 1'b1;
                    RegWrite = 1'b1;
                end
            end

            // 5. Instrucciones Tipo S Almacenamiento (sb, sh, sw)
            7'b0100011: begin
                ALUSrc = 1'b1;
                ImmSel = 2'b10;     // Inmediato Tipo S
                ALUOp  = ALU_ADD;   // Calcula dirección: rs1 + imm
                MemOp  = funct3;
                if (funct3 == 3'b000 || funct3 == 3'b001 || funct3 == 3'b010) begin
                    MemWrite = 1'b1;
                end
            end

            default: begin end
        endcase
    end
endmodule
