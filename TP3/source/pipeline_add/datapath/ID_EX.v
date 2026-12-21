`timescale 1ns / 1ps

module ID_EX #(
    parameter DATA_WIDTH = 64,
    parameter ADDR_WIDTH = 64
)(
    input  wire                  clk,
    input  wire                  reset,
    input  wire                  clk_en,
    input  wire                  valid_in,
    output reg                   valid_out,
    input  wire                  beq_in, bne_in, jal_in, jalr_in,
    output reg                   beq_out, bne_out, jal_out, jalr_out,
    input  wire [4:0]            rs1_in, rs2_in,
    output reg  [4:0]            rs1_out, rs2_out,
    input  wire                  uses_rs1_in, uses_rs2_in,
    output reg                   uses_rs1_out, uses_rs2_out,
    input  wire [2:0]            alu_func_in,
    output reg  [2:0]            alu_func_out,
    input  wire [DATA_WIDTH-1:0] read_data1_in, // Operando A leído de rs1
    input  wire [DATA_WIDTH-1:0] read_data2_in, // Operando B leído de rs2
    input  wire [4:0]            rd_in,         // Registro destino rd (bits [11:7])
    input  wire [ADDR_WIDTH-1:0]  pc_in,         // PC proveniente de ID
    output reg  [DATA_WIDTH-1:0] read_data1_out,// Operando A hacia la ALU
    output reg  [DATA_WIDTH-1:0] read_data2_out,// Operando B hacia la ALU
    output reg  [4:0]            rd_out,        // Registro destino rd hacia EX/MEM
    output reg  [ADDR_WIDTH-1:0]  pc_out,        // PC que viaja hacia EX
    input  wire [DATA_WIDTH-1:0] immediate_in,
    input  wire [1:0]            alu_op_in,
    input  wire                  alu_src_in,
    input  wire                  reg_write_in,
    input  wire                  mem_to_reg_in,
    input  wire                  mem_write_in,
    input  wire [2:0]            mem_func_in,
    output reg                   mem_write_out,
    output reg  [2:0]            mem_func_out,
    output reg  [DATA_WIDTH-1:0] immediate_out,
    output reg  [1:0]            alu_op_out,
    output reg                   alu_src_out,
    output reg                   reg_write_out,
    output reg                   mem_to_reg_out
);
    always @(posedge clk or posedge reset) begin
        if (reset) begin
            valid_out      <= 1'b0;
            beq_out        <= 1'b0;
            bne_out        <= 1'b0;
            jal_out        <= 1'b0;
            jalr_out       <= 1'b0;
            rs1_out        <= 5'b0;
            rs2_out        <= 5'b0;
            uses_rs1_out   <= 1'b0;
            uses_rs2_out   <= 1'b0;
            alu_func_out   <= 3'b0;
            read_data1_out <= {DATA_WIDTH{1'b0}};
            read_data2_out <= {DATA_WIDTH{1'b0}};
            rd_out         <= 5'b0;
            pc_out         <= {ADDR_WIDTH{1'b0}};
            immediate_out  <= {DATA_WIDTH{1'b0}};
            alu_op_out     <= 2'b00;
            alu_src_out    <= 1'b0;
            reg_write_out  <= 1'b0;
            mem_to_reg_out <= 1'b0;
            mem_write_out  <= 1'b0;
            mem_func_out   <= 3'b0;
        end else if (clk_en) begin
            valid_out      <= valid_in;
            beq_out        <= valid_in && beq_in;
            bne_out        <= valid_in && bne_in;
            jal_out        <= valid_in && jal_in;
            jalr_out       <= valid_in && jalr_in;
            rs1_out        <= rs1_in;
            rs2_out        <= rs2_in;
            uses_rs1_out   <= valid_in && uses_rs1_in;
            uses_rs2_out   <= valid_in && uses_rs2_in;
            alu_func_out   <= alu_func_in;
            // The UART dump has no valid bit. Hide squashed operands and rd.
            read_data1_out <= valid_in ? read_data1_in : {DATA_WIDTH{1'b0}};
            read_data2_out <= valid_in ? read_data2_in : {DATA_WIDTH{1'b0}};
            rd_out         <= valid_in ? rd_in : 5'd0;
            pc_out         <= valid_in ? pc_in : {ADDR_WIDTH{1'b0}};
            immediate_out  <= immediate_in;
            alu_op_out     <= valid_in ? alu_op_in : 2'b00;
            alu_src_out    <= valid_in && alu_src_in;
            reg_write_out  <= valid_in && reg_write_in;
            mem_to_reg_out <= valid_in && mem_to_reg_in;
            mem_write_out  <= valid_in && mem_write_in;
            mem_func_out   <= mem_func_in;
        end
    end
endmodule
