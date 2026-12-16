`timescale 1ns / 1ps

module DATA_MEMORY #(
    parameter ADDR_WIDTH = 64,
    parameter DATA_WIDTH = 64,
    parameter MEM_SIZE   = 256 // 256 bytes direccionables por byte (little-endian)
)(
    input  wire                  clk,
    input  wire                  reset,
    input  wire                  clk_en,     // Habilitador para evitar escrituras con CPU pausada
    input  wire                  mem_read,   // Habilita lectura (lb, lh, lw, lbu, lhu)
    input  wire                  mem_write,  // Habilita escritura (sb, sh, sw)
    input  wire [2:0]            mem_op,     // funct3: define tamaño y signo del acceso
    input  wire [ADDR_WIDTH-1:0] addr,       // Dirección calculada por la ALU (rs1 + imm)
    input  wire [DATA_WIDTH-1:0] write_data, // Dato proveniente de rs2
    output reg  [DATA_WIDTH-1:0] read_data   // Dato leído con extensión de signo o cero
);
    reg [7:0] mem [0:MEM_SIZE-1];
    wire [7:0] idx = addr[7:0];
    integer i;

    // Escritura sincrónica little-endian controlada por clk_en
    always @(posedge clk or posedge reset) begin
        if (reset) begin
            for (i = 0; i < MEM_SIZE; i = i + 1) begin
                mem[i] <= 8'h00;
            end
        end else if (clk_en && mem_write) begin
            case (mem_op)
                3'b000: begin // sb (1 byte)
                    mem[idx] <= write_data[7:0];
                end
                3'b001: begin // sh (2 bytes)
                    mem[idx]     <= write_data[7:0];
                    mem[idx + 1] <= write_data[15:8];
                end
                3'b010: begin // sw (4 bytes)
                    mem[idx]     <= write_data[7:0];
                    mem[idx + 1] <= write_data[15:8];
                    mem[idx + 2] <= write_data[23:16];
                    mem[idx + 3] <= write_data[31:24];
                end
                default: begin end
            endcase
        end
    end

    // Lectura combinacional con extensión de signo o cero
    always @(*) begin
        read_data = {DATA_WIDTH{1'b0}};
        if (mem_read) begin
            case (mem_op)
                3'b000: read_data = {{(DATA_WIDTH-8){mem[idx][7]}}, mem[idx]};                                          // lb
                3'b001: read_data = {{(DATA_WIDTH-16){mem[idx+1][7]}}, mem[idx+1], mem[idx]};                           // lh
                3'b010: read_data = {{(DATA_WIDTH-32){mem[idx+3][7]}}, mem[idx+3], mem[idx+2], mem[idx+1], mem[idx]};   // lw
                3'b100: read_data = {{(DATA_WIDTH-8){1'b0}}, mem[idx]};                                                 // lbu
                3'b101: read_data = {{(DATA_WIDTH-16){1'b0}}, mem[idx+1], mem[idx]};                                    // lhu
                default: read_data = {DATA_WIDTH{1'b0}};
            endcase
        end
    end
endmodule
