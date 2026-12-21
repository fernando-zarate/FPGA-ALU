`timescale 1ns / 1ps

module FORWARDING_UNIT #(
    parameter DATA_WIDTH = 64
)(
    input  wire                  valid_ex,
    input  wire                  uses_rs1_ex, uses_rs2_ex,
    input  wire [4:0]            rs1_ex, rs2_ex,
    input  wire [DATA_WIDTH-1:0] rdata1_ex, rdata2_ex,
    input  wire                  writes_mem, mem_to_reg_mem,
    input  wire [4:0]            rd_mem,
    input  wire [DATA_WIDTH-1:0] alu_res_mem,
    input  wire                  writes_wb,
    input  wire [4:0]            rd_wb,
    input  wire [DATA_WIDTH-1:0] write_data_wb,
    output reg  [DATA_WIDTH-1:0] operand1_ex, operand2_ex,
    output reg  [1:0]            forward_a, forward_b
);
    localparam [1:0] FROM_ID = 0, FROM_MEM = 1, FROM_WB = 2;

    // A younger MEM writer masks WB even when its ALU result is an address.
    always @(*) begin
        forward_a = FROM_ID;
        forward_b = FROM_ID;
        if (valid_ex && uses_rs1_ex) begin
            if (writes_mem && rd_mem == rs1_ex) begin
                if (!mem_to_reg_mem) forward_a = FROM_MEM;
            end else if (writes_wb && rd_wb == rs1_ex)
                forward_a = FROM_WB;
        end
        if (valid_ex && uses_rs2_ex) begin
            if (writes_mem && rd_mem == rs2_ex) begin
                if (!mem_to_reg_mem) forward_b = FROM_MEM;
            end else if (writes_wb && rd_wb == rs2_ex)
                forward_b = FROM_WB;
        end
        operand1_ex = forward_a == FROM_MEM ? alu_res_mem :
                      forward_a == FROM_WB ? write_data_wb : rdata1_ex;
        operand2_ex = forward_b == FROM_MEM ? alu_res_mem :
                      forward_b == FROM_WB ? write_data_wb : rdata2_ex;
    end
endmodule
