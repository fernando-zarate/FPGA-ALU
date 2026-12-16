`timescale 1ns / 1ps

module EX_MEM #(
    parameter DATA_WIDTH = 64,
    parameter ADDR_WIDTH = 64
)(
    input  wire                  clk,
    input  wire                  reset,
    input  wire                  clk_en,
    input  wire                  valid_in,
    output reg                   valid_out,
    input  wire                  zero_in,
    input  wire [DATA_WIDTH-1:0] alu_result_in, // Resultado calculado por la ALU
    input  wire [4:0]            rd_in,         // Registro destino rd
    input  wire [ADDR_WIDTH-1:0]  pc_in,         // PC proveniente de EX
    output reg                   zero_out,
    output reg  [DATA_WIDTH-1:0] alu_result_out,// Resultado ALU hacia MEM/WB
    output reg  [4:0]            rd_out,        // Registro destino rd hacia MEM/WB
    output reg  [ADDR_WIDTH-1:0]  pc_out,        // PC que viaja hacia MEM
    input  wire                  reg_write_in,
    input  wire                  mem_to_reg_in,
    input  wire                  mem_write_in,
    input  wire [2:0]            mem_func_in,
    input  wire [31:0]           store_data_in,
    input  wire [ADDR_WIDTH-1:0] target_in,
    output reg                   mem_write_out,
    output reg  [2:0]            mem_func_out,
    output reg  [31:0]           store_data_out,
    output reg  [ADDR_WIDTH-1:0] target_out,
    output reg                   reg_write_out,
    output reg                   mem_to_reg_out
);
    always @(posedge clk or posedge reset) begin
        if (reset) begin
            valid_out      <= 1'b0;
            zero_out       <= 1'b0;
            alu_result_out <= {DATA_WIDTH{1'b0}};
            rd_out         <= 5'b0;
            pc_out         <= {ADDR_WIDTH{1'b0}};
            reg_write_out  <= 1'b0;
            mem_to_reg_out <= 1'b0;
            mem_write_out  <= 1'b0;
            mem_func_out   <= 3'b0;
            store_data_out <= 32'b0;
            target_out     <= {ADDR_WIDTH{1'b0}};
        end else if (clk_en) begin
            valid_out      <= valid_in;
            zero_out       <= zero_in;
            alu_result_out <= alu_result_in;
            rd_out         <= rd_in;
            pc_out         <= pc_in;
            reg_write_out  <= reg_write_in;
            mem_to_reg_out <= mem_to_reg_in;
            mem_write_out  <= mem_write_in;
            mem_func_out   <= mem_func_in;
            store_data_out <= store_data_in;
            target_out     <= target_in;
        end
    end
endmodule
