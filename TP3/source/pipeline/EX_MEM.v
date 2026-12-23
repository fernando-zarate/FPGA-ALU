`timescale 1ns / 1ps

module EX_MEM #(
    parameter DATA_WIDTH = 64,
    parameter ADDR_WIDTH = 64
)(
    input  wire                  clk,
    input  wire                  reset,
    input  wire                  clk_en,
    input  wire                  zero_in,
    input  wire [DATA_WIDTH-1:0] alu_result_in, // Resultado / dirección calculada
    input  wire [DATA_WIDTH-1:0] write_data_in, // Dato rs2 para instrucciones Store
    input  wire [4:0]            rd_in,         // Registro destino rd
    input  wire [ADDR_WIDTH-1:0] pc_in,         // PC proveniente de EX
    output reg                   zero_out,
    output reg  [DATA_WIDTH-1:0] alu_result_out,// Dirección o resultado hacia MEM/WB
    output reg  [DATA_WIDTH-1:0] write_data_out,// Dato hacia DATA_MEMORY
    output reg  [4:0]            rd_out,        // Registro destino rd hacia MEM/WB
    output reg  [ADDR_WIDTH-1:0] pc_out,        // PC que viaja hacia MEM
    input  wire                  reg_write_in,
    input  wire                  mem_to_reg_in,
    input  wire                  mem_read_in,   // Control de lectura en MEM
    input  wire                  mem_write_in,  // Control de escritura en MEM
    input  wire [2:0]            mem_op_in,     // Tipo de acceso (funct3)
    output reg                   reg_write_out,
    output reg                   mem_to_reg_out,
    output reg                   mem_read_out,
    output reg                   mem_write_out,
    output reg  [2:0]            mem_op_out
);
    always @(posedge clk or posedge reset) begin
        if (reset) begin
            zero_out       <= 1'b0;
            alu_result_out <= {DATA_WIDTH{1'b0}};
            write_data_out <= {DATA_WIDTH{1'b0}};
            rd_out         <= 5'b0;
            pc_out         <= {ADDR_WIDTH{1'b0}};
            reg_write_out  <= 1'b0;
            mem_to_reg_out <= 1'b0;
            mem_read_out   <= 1'b0;
            mem_write_out  <= 1'b0;
            mem_op_out     <= 3'b000;
        end else if (clk_en) begin
            zero_out       <= zero_in;
            alu_result_out <= alu_result_in;
            write_data_out <= write_data_in;
            rd_out         <= rd_in;
            pc_out         <= pc_in;
            reg_write_out  <= reg_write_in;
            mem_to_reg_out <= mem_to_reg_in;
            mem_read_out   <= mem_read_in;
            mem_write_out  <= mem_write_in;
            mem_op_out     <= mem_op_in;
        end
    end
endmodule
