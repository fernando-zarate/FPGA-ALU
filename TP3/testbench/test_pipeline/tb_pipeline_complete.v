`timescale 1ns / 1ps

// End-to-end supported-instruction regression. Specialized tests cover
// extensive corner cases; this test executes one coherent program mixing
// every supported instruction family and checks its architectural results.
module tb_pipeline_complete;
    reg clk = 0, reset = 1, clk_en = 0, imem_we = 0;
    always #5 clk = ~clk;
    reg [63:0] imem_addr = 0;
    reg [31:0] imem_data = 0, image [0:63];
    reg [4:0] debug_addr = 0;
    wire [63:0] debug_data;
    integer i, cycles;

    PIPELINE dut (
        .clk(clk), .reset(reset), .clk_en(clk_en),
        .imem_we(imem_we), .imem_addr(imem_addr), .imem_data(imem_data),
        .debug_reg_we(1'b0), .debug_write_addr(5'd0), .debug_write_data(64'd0),
        .debug_reg_addr(debug_addr), .debug_reg_data(debug_data),
        .debug_mem_addr(10'd0)
    );

    function [31:0] rr;
        input [6:0] f7;
        input [2:0] f3;
        input [4:0] rd, rs1, rs2;
        begin rr = {f7, rs2, rs1, f3, rd, 7'h33}; end
    endfunction
    function [31:0] ri;
        input [2:0] f3;
        input [4:0] rd, rs1;
        input [11:0] imm;
        begin ri = {imm, rs1, f3, rd, 7'h13}; end
    endfunction
    function [31:0] lui;
        input [4:0] rd;
        input [19:0] imm;
        begin lui = {imm, rd, 7'h37}; end
    endfunction
    function [31:0] load;
        input [2:0] f3;
        input [4:0] rd, base;
        input [11:0] off;
        begin load = {off, base, f3, rd, 7'h03}; end
    endfunction
    function [31:0] store;
        input [2:0] f3;
        input [4:0] src, base;
        input [11:0] off;
        begin store = {off[11:5], src, base, f3, off[4:0], 7'h23}; end
    endfunction
    function [31:0] branch;
        input [2:0] f3;
        input [4:0] a, b;
        input [12:0] off;
        begin branch = {off[12], off[10:5], b, a, f3, off[4:1], off[11], 7'h63}; end
    endfunction
    function [31:0] jump;
        input [4:0] rd;
        input [20:0] off;
        begin jump = {off[20], off[10:1], off[11], off[19:12], rd, 7'h6f}; end
    endfunction
    function [31:0] jump_reg;
        input [4:0] rd, base;
        input [11:0] off;
        begin jump_reg = {off, base, 3'b000, rd, 7'h67}; end
    endfunction

    task tick;
        begin @(posedge clk); #2; end
    endtask
    task check_reg;
        input [4:0] addr;
        input [63:0] value;
        begin
            debug_addr = addr;
            #1;
            if (debug_data !== value)
                $fatal(1, "x%0d=%h, expected %h", addr, debug_data, value);
        end
    endtask
    task expect_ex;
        input [63:0] address;
        begin
            tick;
            if (dut.valid_ex !== 1'b1 || dut.pc_ex !== address)
                $fatal(1, "Expected instruction at EX PC=%h; got PC=%h valid=%b",
                       address, dut.pc_ex, dut.valid_ex);
        end
    endtask

    initial begin
        for (i = 0; i < 64; i = i + 1) image[i] = 0;
        // 0..6: arithmetic/logical/shift and LUI
        image[0]  = lui(1, 20'h00001);                // x1 = 0x1000
        image[1]  = ri(0, 2, 0, 7);                   // ADDI x2,7
        image[2]  = rr(0, 0, 3, 1, 2);               // ADD
        image[3]  = rr(32, 0, 4, 3, 2);              // SUB
        image[4]  = rr(0, 4, 5, 3, 2);               // XOR
        image[5]  = rr(0, 6, 6, 3, 2);               // OR
        image[6]  = ri(7, 7, 6, 3);                  // ANDI
        image[7]  = rr(0, 1, 8, 2, 2);               // SLL
        image[8]  = ri(5, 9, 8, 1);                  // SRLI
        image[9]  = rr(32, 5, 10, 8, 2);             // SRA
        image[10] = rr(0, 2, 11, 2, 3);              // SLT
        image[11] = rr(0, 3, 12, 2, 3);              // SLTU
        image[12] = ri(4, 13, 3, 5);                 // XORI
        image[13] = ri(6, 14, 3, 8);                 // ORI
        image[14] = ri(2, 15, 3, 8);                 // SLTI
        image[15] = ri(3, 16, 3, -1);                // SLTIU
        image[16] = ri(1, 17, 3, 4);                 // SLLI
        image[17] = ri(5, 18, 8, 1);                 // SRLI
        image[18] = ri(5, 19, 8, 12'h401);           // SRAI
        // Data memory widths/sign, then dependent load-use consumer
        image[19] = store(0, 2, 0, 1);               // SB x2,1(x0)
        image[20] = store(1, 3, 0, 2);               // SH x3,2(x0)
        image[21] = store(2, 1, 0, 4);               // SW x1,4(x0)
        image[22] = load(4, 20, 0, 1);              // LBU
        image[23] = load(5, 21, 0, 2);              // LHU
        image[24] = load(2, 22, 0, 4);              // LW
        image[25] = ri(0, 23, 22, 1);               // load-use stall
        // Branches flush wrong-path instructions, then JAL and JALR link.
        image[26] = branch(0, 2, 2, 8);             // taken -> slot 28
        image[27] = ri(0, 31, 0, 99);               // squashed
        image[28] = branch(1, 2, 3, 8);             // taken -> slot 30
        image[29] = ri(0, 31, 0, 98);               // squashed
        image[30] = jump(24, 8);                    // PC 120 -> PC 128
        image[32] = jump_reg(26, 0, 156);           // PC 128 -> PC 156
        image[33] = ri(0, 31, 0, 66);               // JALR wrong path
        image[39] = ri(0, 27, 0, 77);               // target PC 156
        image[40] = 32'h0000000b;                   // HALT at PC 160
        image[41] = ri(0, 31, 0, 55);               // younger, squashed

        reset = 1; clk_en = 0; imem_we = 1;
        for (i = 0; i < 64; i = i + 1) begin
            imem_addr = i*4;
            imem_data = image[i];
            tick;
        end
        imem_we = 0;
        reset = 0;
        clk_en = 1;

        // Bound the run even if a redirect or HALT is broken.
        for (cycles = 0; cycles < 180 && !dut.o_halted; cycles = cycles + 1)
            tick;
        if (!dut.o_halted) $fatal(1, "TB_REVISION_2: Pipeline failed to reach HALT");
        if (dut.pc_curr !== 64'd160) $fatal(1, "Unexpected HALT PC %h", dut.pc_curr);

        check_reg(0, 0);
        check_reg(1, 64'h1000);
        check_reg(2, 7);
        check_reg(3, 64'h1007);
        check_reg(4, 64'h1000);
        check_reg(5, 64'h1000);
        check_reg(6, 64'h1007);
        check_reg(7, 3);
        check_reg(8, 896);
        check_reg(9, 448);
        check_reg(10, 7);
        check_reg(11, 1);
        check_reg(12, 1);
        check_reg(13, 4098);
        check_reg(14, 4111);
        check_reg(15, 0);
        check_reg(16, 1);
        check_reg(17, 65648);
        check_reg(18, 448);
        check_reg(19, 448);
        check_reg(20, 7);
        check_reg(21, 4103);
        check_reg(22, 4096);
        check_reg(23, 4097);
        check_reg(24, 124);                         // JAL link at PC 120
        check_reg(26, 132);                         // JALR link at PC 128
        check_reg(27, 77);
        check_reg(31, 0);
        if (dut.u_dmem.banks[1].bytes[0] !== 8'h07)
            $fatal(1, "SB byte1=%h, expected 07", dut.u_dmem.banks[1].bytes[0]);
        if (dut.u_dmem.banks[2].bytes[0] !== 8'h07 ||
            dut.u_dmem.banks[3].bytes[0] !== 8'h10)
            $fatal(1, "SH bytes2..3=%h%h, expected 0710",
                   dut.u_dmem.banks[3].bytes[0], dut.u_dmem.banks[2].bytes[0]);
        if (dut.u_dmem.banks[0].bytes[1] !== 8'h00 ||
            dut.u_dmem.banks[1].bytes[1] !== 8'h10 ||
            dut.u_dmem.banks[2].bytes[1] !== 8'h00 ||
            dut.u_dmem.banks[3].bytes[1] !== 8'h00)
            $fatal(1, "SW bytes4..7 mismatch");
        $display("TEST PASSED: mixed RV64 subset program, memory, branches/jumps, links and HALT");
        $finish;
    end

    initial begin
        #1000000;
        $fatal(1, "Watchdog: timeout en regresión integral del pipeline");
    end
endmodule
