`timescale 1ns / 1ps

// ALUOp[1] enables execution; ALUOp[0] selects SUB/SRA instead of ADD/SRL.
// The other three operation bits are the ISA's funct3, shared by R and I.
module ALU_CONTROL (
    input  wire       is_r,
    input  wire       is_i,
    input  wire       force_add,
    input  wire [6:0] funct7,
    input  wire [2:0] funct3,
    output reg  [1:0] ALUOp,
    output wire [2:0] alu_func
);
    localparam DISABLED = 2'b00, BASE = 2'b10, ALTERNATE = 2'b11;
    localparam ADD = 3'b000, SLL = 3'b001, SRL = 3'b101;

    wire base_r = is_r && funct7 == 7'b0000000;
    wire alt_r  = is_r && funct7 == 7'b0100000;
    // RV64 shamt[5] occupies bit 25: only funct6 identifies an I-shift.
    wire base_shift_i = is_i && funct7[6:1] == 6'b000000;
    wire alt_shift_i  = is_i && funct7[6:1] == 6'b010000;

    assign alu_func = force_add ? ADD : funct3;

    always @(*) begin
        ALUOp = DISABLED;
        if (force_add) begin
            ALUOp = BASE; // LUI, memory address or jump link
        end else begin
            case (funct3)
                ADD: if (base_r || is_i) ALUOp = BASE;
                     else if (alt_r) ALUOp = ALTERNATE;
                SLL: if (base_r || base_shift_i) ALUOp = BASE;
                SRL: if (base_r || base_shift_i) ALUOp = BASE;
                     else if (alt_r || alt_shift_i) ALUOp = ALTERNATE;
                3'b010, 3'b011, 3'b100, 3'b110, 3'b111:
                     if (base_r || is_i) ALUOp = BASE;
                default: ALUOp = DISABLED;
            endcase
        end
    end
endmodule
