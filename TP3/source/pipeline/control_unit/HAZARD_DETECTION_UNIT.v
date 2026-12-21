`timescale 1ns / 1ps

module HAZARD_DETECTION_UNIT (
    input  wire       consumer_valid,
    input  wire [4:0] rs1_id, rs2_id,
    input  wire       load_ex,
    input  wire [4:0] rd_ex,
    output wire       stall
);
    // Unused source fields are already mapped to x0 in ID. After one bubble
    // the consumer can take the registered load result from WB in EX.
    assign stall = consumer_valid && load_ex && rd_ex != 5'd0 &&
                   (rs1_id == rd_ex || rs2_id == rd_ex);
endmodule
