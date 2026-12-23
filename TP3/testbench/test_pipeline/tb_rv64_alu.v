`timescale 1ns / 1ps

module tb_rv64_alu;
    reg clk = 0, reset = 1, clk_en = 0, imem_we = 0;
    always #5 clk = ~clk;
    reg [63:0] imem_addr;
    reg [31:0] imem_data;
    reg [4:0] debug_addr;
    wire [63:0] debug_data;
    PIPELINE dut (
        .debug_mem_addr(10'b0),
        .clk(clk), .reset(reset), .clk_en(clk_en),
        .imem_we(imem_we), .imem_addr(imem_addr), .imem_data(imem_data),
        .debug_reg_we(1'b0), .debug_write_addr(5'd0), .debug_write_data(64'd0),
        .debug_reg_addr(debug_addr), .debug_reg_data(debug_data)
    );

    function [31:0] r;
        input [6:0] funct7;
        input [2:0] funct3;
        input [4:0] rd, rs1, rs2;
        r = {funct7, rs2, rs1, funct3, rd, 7'h33};
    endfunction

    function [31:0] i;
        input [2:0] funct3;
        input [4:0] rd, rs1;
        input [11:0] imm;
        i = {imm, rs1, funct3, rd, 7'h13};
    endfunction

    reg [31:0] image [0:63];
    reg [63:0] result [0:63];
    integer n = 0, retired = 0, enabled_edges = 0, pos, pause_at;
    task emit;
        input [31:0] word;
        input [63:0] expected;
        begin
            image[n] = word;
            result[n] = expected;
            n = n + 1;
        end
    endtask

    // Compare every valid WB slot in order, then read the actual bank after
    // the edge. Even writes of zero and attempted x0 writes are observable.
    always @(posedge clk) begin
        if (!reset) begin
            if (clk_en) begin
                enabled_edges = enabled_edges + 1;
                if (dut.valid_wb !== (enabled_edges >= 5 && enabled_edges <= n+4))
                    $fatal(1, "Unexpected WB validity on enabled edge %0d", enabled_edges);
            end
            if (dut.u_regfile.reg_write !== (clk_en && dut.valid_wb && dut.rd_wb != 0))
                $fatal(1, "Unexpected write enable at PC %h", dut.pc_wb);
            if (clk_en && dut.valid_wb) begin
                debug_addr = image[retired][11:7];
                if (retired >= n || dut.pc_wb !== retired*4 || dut.rd_wb !== debug_addr ||
                    dut.alu_res_wb !== result[retired])
                    $fatal(1, "WB #%0d: PC=%h rd=%d data=%h expected=%h",
                           retired, dut.pc_wb, dut.rd_wb, dut.alu_res_wb, result[retired]);
                #1;
                if (debug_data !== (debug_addr == 0 ? 64'd0 : result[retired]))
                    $fatal(1, "Bank mismatch at #%0d x%0d=%h", retired, debug_addr, debug_data);
                retired = retired + 1;
            end
        end
    end

    task tick;
        begin @(posedge clk); #2; end
    endtask

    task pause;
        reg [319:0] pcs;
        reg [3:0] valids;
        begin
            clk_en = 0;
            pcs = {dut.pc_curr, dut.pc_id, dut.pc_ex, dut.pc_mem, dut.pc_wb};
            valids = {dut.valid_id, dut.valid_ex, dut.valid_mem, dut.valid_wb};
            repeat (3) begin
                tick;
                if ({dut.pc_curr, dut.pc_id, dut.pc_ex, dut.pc_mem, dut.pc_wb} !== pcs ||
                    {dut.valid_id, dut.valid_ex, dut.valid_mem, dut.valid_wb} !== valids)
                    $fatal(1, "Pause advanced the pipeline");
                if (dut.alu_res_ex !== result[pause_at])
                    $fatal(1, "Pause lost forwarded operands");
            end
            clk_en = 1;
        end
    endtask

    localparam [63:0] MSB = 64'h8000_0000_0000_0000;
    initial begin
        for (pos = 0; pos < 64; pos = pos + 1) image[pos] = 0;
        emit(i(0, 1, 0, -8), -64'd8);
        emit(i(0, 2, 0, 63), 63);
        emit(i(0, 3, 0, 1), 1);                   // imm aliases pending x1
        emit(32'h80218237, 64'hffffffff80218000); // LUI fields alias x3 and x2
        emit(r(0, 0, 5, 1, 2), 55);               // ADD, x2 from WB
        emit(r(32, 0, 6, 5, 3), 54);              // SUB, adjacent RAW
        emit(r(0, 1, 7, 3, 2), MSB);              // SLL
        emit(r(0, 5, 8, 7, 2), 1);                // SRL
        emit(r(32, 5, 9, 7, 2), -64'd1);          // SRA
        emit(r(0, 2, 10, 1, 2), 1);               // SLT
        emit(r(0, 3, 11, 1, 2), 0);               // SLTU
        emit(r(0, 4, 12, 1, 2), -64'd57);         // XOR
        emit(r(0, 6, 13, 1, 2), -64'd1);          // OR
        emit(r(0, 7, 14, 1, 2), 56);              // AND
        emit(i(7, 15, 2, -16), 48);               // ANDI
        emit(i(6, 16, 3, -8), -64'd7);            // ORI
        emit(i(4, 17, 1, -1), 7);                 // XORI
        emit(i(2, 18, 1, 0), 1);                  // SLTI
        emit(i(3, 19, 7, -1), 1);                 // SLTIU, sign-extend -1 first
        emit(i(1, 20, 3, 32), 64'h100000000);     // SLLI
        emit(i(5, 21, 7, 63), 1);                 // SRLI
        emit(i(5, 22, 7, 12'h428), 64'hffffffffff800000); // SRAI 40
        emit(r(0, 0, 23, 20, 20), 64'h200000000); // WB bypass to both sources
        emit(i(0, 24, 0, 127), 127);
        emit(i(0, 25, 0, 24), 24);
        emit(r(0, 1, 26, 3, 24), MSB);            // WB shift count masked
        emit(32'h0010fdb7, 64'h10f000);           // LUI, x1 already nonzero
        emit(i(0, 27, 27, -1), 64'h10efff);       // ADDI consumes preceding LUI
        emit(i(3, 19, 2, -1), 1);                 // SLTIU: unsigned 63 < UINT64_MAX
        emit(i(2, 18, 2, -1), 0);                 // SLTI: signed 63 >= -1
        emit(i(0, 0, 0, 37), 37);                 // x0 cannot produce a RAW
        emit(r(0, 0, 28, 0, 0), 0);
        emit(r(0, 0, 29, 0, 0), 0);
        emit(i(0, 30, 0, -2048), -64'd2048);      // x0 cannot bypass from WB
        emit(i(0, 31, 0, 9), 9);
        emit(i(0, 31, 0, 10), 10);
        emit(r(0, 0, 31, 30, 31), -64'd2038);     // youngest writer wins
        emit(i(0, 5, 0, 3), 3);
        emit(i(1, 6, 5, 5), 96);                  // SLLI: forward x5, preserve shamt=5
        pause_at = n;
        emit(r(32, 0, 7, 6, 5), 93);              // MEM - WB while paused
        emit(r(32, 0, 8, 6, 7), 3);               // WB - MEM on resume

        // Invalid suffix: no stalls, valid EX slots or writes allowed.
        image[n]   = i(5, 31, 31, 12'h040);
        image[n+1] = r(1, 0, 31, 31, 31); // MUL
        image[n+2] = 32'h00000f97;        // AUIPC
        image[n+3] = 32'h00002063;        // Reserved branch funct3
        image[n+4] = 32'h00001fe7;        // Reserved JALR funct3
        image[n+5] = 32'h00004063;        // BLT (unsupported)
        image[n+6] = 32'h00103023;        // SD
        image[n+7] = 32'h00003f83;        // LD
        image[n+8] = 32'hffffffff;

        tick;
        reset = 0;
        imem_we = 1;
        for (pos = 0; pos < 64; pos = pos + 1) begin
            imem_addr = pos*4;
            imem_data = image[pos];
            tick;
        end
        imem_we = 0;
        clk_en = 1;
        tick;
        for (pos = 0; pos < n+13; pos = pos + 1) begin
            tick;
            if (pos == pause_at) pause;
            if (dut.pc_curr !== (pos+2)*4 || dut.valid_ex !== (pos < n))
                $fatal(1, "Unexpected stall or validity at #%0d", pos);
            if (pos == 2 && {dut.uses_rs1_ex, dut.uses_rs2_ex, dut.rs2_ex} !== {2'b10, 5'd0})
                $fatal(1, "I-immediate treated as rs2");
            if (pos == 3 && {dut.uses_rs1_ex, dut.uses_rs2_ex} !== 2'b00)
                $fatal(1, "LUI has a register dependency");
            if (pos == 5 && {dut.uses_rs1_ex, dut.uses_rs2_ex, dut.rs1_ex, dut.rs2_ex}
                            !== {2'b11, 5'd5, 5'd3})
                $fatal(1, "R source metadata lost");
        end
        if (retired != n) $fatal(1, "Retired %0d of %0d", retired, n);
        $display("TEST PASSED: all 20 RV64 ALU instructions, %0d valid slots in %0d enabled edges, pause/resume", n, n+4);
        $finish;
    end
endmodule
