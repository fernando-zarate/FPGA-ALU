`timescale 1ns / 1ps

module tb_memory;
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

    function [31:0] addi;
        input [4:0] rd, rs1;
        input [11:0] imm;
        addi = {imm, rs1, 3'b000, rd, 7'h13};
    endfunction
    function [31:0] load;
        input [2:0] func;
        input [4:0] rd, base;
        input [11:0] offset;
        load = {offset, base, func, rd, 7'h03};
    endfunction
    function [31:0] store;
        input [2:0] func;
        input [4:0] src, base;
        input [11:0] offset;
        store = {offset[11:5], src, base, func, offset[4:0], 7'h23};
    endfunction

    localparam LB=0, LH=1, LW=2, LBU=4, LHU=5, SB=0, SH=1, SW=2;
    localparam OK=0, RAW=1, ILLEGAL=2;
    reg [31:0] image [0:63];
    reg [63:0] expected [0:63];
    integer action [0:63];
    integer n = 0, pause_at = -1, stalls = 0, checked = 0;
    integer ex_slot, mem_slot, wb_slot;

    // For stores the expected value is the effective address, checked in MEM.
    task emit;
        input [31:0] word;
        input [63:0] value;
        input integer behavior;
        begin
            image[n] = word;
            expected[n] = value;
            action[n] = behavior;
            n = n + 1;
        end
    endtask
    task tick;
        begin @(posedge clk); #2; end
    endtask
    task upload;
        integer j;
        begin
            clk_en = 0;
            reset = 1;
            imem_we = 1;
            for (j = 0; j < 64; j = j + 1) begin
                imem_addr = j*4;
                imem_data = j < n ? image[j] : 0;
                tick;
            end
            imem_we = 0;
            reset = 0;
            ex_slot = -1;
            mem_slot = -1;
            wb_slot = -1;
            clk_en = 1;
        end
    endtask

    // Shift the expected instruction indices independently of the RTL. -1 is
    // an empty slot: neither a store nor a register write may escape it.
    task advance;
        input integer next_ex;
        reg store_due, write_due;
        begin
            store_due = mem_slot >= 0 && image[mem_slot][6:0] == 7'h23;
            write_due = wb_slot >= 0 && image[wb_slot][6:0] != 7'h23 && image[wb_slot][11:7] != 0;
            debug_addr = write_due ? image[wb_slot][11:7] : 0;
            if (dut.u_dmem.write_en !== store_due ||
                (store_due && dut.o_alu_res_mem !== expected[mem_slot]))
                $fatal(1, "Unexpected store enable/address in MEM slot %0d", mem_slot);
            if (dut.u_regfile.reg_write !== write_due ||
                (write_due && (dut.rd_wb !== debug_addr || dut.write_data_wb !== expected[wb_slot])))
                $fatal(1, "WB #%0d x%0d=%h, expected x%0d=%h", wb_slot,
                       dut.rd_wb, dut.write_data_wb, debug_addr, expected[wb_slot]);
            tick;
            if (debug_data !== (write_due ? expected[wb_slot] : 64'd0))
                $fatal(1, "Register bank mismatch after WB #%0d", wb_slot);
            wb_slot = mem_slot;
            mem_slot = ex_slot;
            ex_slot = next_ex;
            if ({dut.valid_ex, dut.valid_mem, dut.valid_wb} !==
                {ex_slot >= 0, mem_slot >= 0, wb_slot >= 0})
                $fatal(1, "Validity mismatch: expected EX/MEM/WB %0d/%0d/%0d", ex_slot, mem_slot, wb_slot);
            if ((ex_slot >= 0 && image[ex_slot][6:0] == 7'h23 && dut.o_rd_ex !== 0) ||
                (mem_slot >= 0 && image[mem_slot][6:0] == 7'h23 && dut.o_rd_mem !== 0) ||
                (wb_slot >= 0 && image[wb_slot][6:0] == 7'h23 && dut.o_rd_wb !== 0))
                $fatal(1, "Store offset exposed as a debug destination");
        end
    endtask

    task run_image;
        integer j;
        begin
            upload;
            advance(-1);
            for (j = 0; j < n; j = j + 1) begin
                if (dut.pc_id !== 4*j || dut.instr_id !== image[j] ||
                    dut.stall_id !== (action[j] == RAW))
                    $fatal(1, "Unexpected ID or load-use decision at #%0d (%h)", j, image[j]);
                if (j == pause_at) begin
                    clk_en = 0;
                    repeat (3) begin
                        tick;
                        if (dut.pc_curr !== 4*(j+1) || dut.stall_id !== 1 ||
                            dut.u_dmem.write_en !== 0 || dut.u_regfile.reg_write !== 0 ||
                            dut.load_data_mem !== 0 || dut.mem_write_mem !== 1)
                            $fatal(1, "Pause lost hazard or committed pending store");
                    end
                    clk_en = 1;
                    #1;
                end
                if (action[j] == RAW) begin
                    advance(-1);
                    stalls = stalls + 1;
                    if (dut.pc_curr !== 4*(j+1) || dut.pc_id !== 4*j ||
                        dut.instr_id !== image[j] || dut.stall_id !== 0)
                        $fatal(1, "Load-use did not hold exactly one edge at #%0d", j);
                end
                advance(action[j] == ILLEGAL ? -1 : j);
                if (dut.pc_curr !== 4*(j+2)) $fatal(1, "Fetch stalled at #%0d", j);
            end
            repeat (3) advance(-1);
            clk_en = 0;
            checked = checked + n;
            pause_at = -1;
            n = 0;
        end
    endtask

    initial begin
        emit(load(LW, 21, 0, 0), 0, OK);           // configuration initializes DMEM
        emit(addi(1, 0, 32), 32, OK);
        emit(addi(2, 0, -128), -64'd128, OK);
        emit(store(SW, 2, 1, -29), 3, OK);         // base from WB, data from MEM
        emit(load(LW, 3, 1, -29), -64'd128, OK);   // immediately after unaligned SW
        pause_at = n;                              // SW in MEM, LW in EX
        emit(addi(4, 3, 129), 1, RAW);
        emit(load(LB, 5, 0, 3), -64'd128, OK);
        emit(32'h40508333, 160, RAW);              // SUB x6,x1,x5 (rs2)
        emit(load(LBU, 7, 0, 3), 128, OK);
        emit(32'h00738433, 256, RAW);              // ADD x8,x7,x7 (both)
        emit(load(LH, 9, 0, 3), -64'd128, OK);
        emit(store(SH, 9, 0, 9), 9, RAW);          // load to store data
        emit(load(LHU, 10, 0, 9), 16'hff80, OK);
        emit(store(SB, 10, 0, 11), 11, RAW);
        emit(load(LW, 11, 0, 8), 64'hffffffff80ff8000, OK);
        emit(store(SW, 1, 0, 12), 12, OK);
        emit(load(LW, 12, 0, 12), 32, OK);
        emit(store(SW, 2, 12, -1), 31, RAW);       // load to store base
        emit(load(LW, 13, 0, 31), -64'd128, OK);
        emit(load(LW, 14, 0, 12), 32, OK);
        emit(load(LB, 15, 14, -1), -64'd128, RAW); // load to load base
        emit(store(SH, 1, 0, 3), 3, OK);           // cross a row, preserve neighbors
        emit(store(SB, 4, 0, 5), 5, OK);
        emit(load(LW, 16, 0, 3), 64'hffffffffff010020, OK);
        emit(addi(17, 0, 16), 16, OK);             // immediate aliases x16
        emit(load(LW, 18, 0, 12), 32, OK);
        emit(32'h012909b7, 64'h01290000, OK);      // LUI fields alias x18
        emit(load(LW, 20, 0, 12), 32, OK);
        emit(addi(20, 0, 7), 7, OK);               // same destination, no RAW
        emit(load(LW, 0, 0, 12), 0, OK);
        emit(addi(21, 0, 5), 5, OK);
        emit(load(LW, 22, 0, 12), 32, OK);
        emit(load(3, 23, 22, 0), 0, ILLEGAL);      // LD with apparent dependency
        emit(load(6, 23, 0, 12), 0, ILLEGAL);      // LWU
        emit(load(7, 23, 0, 12), 0, ILLEGAL);
        emit(store(3, 2, 0, 12), 0, ILLEGAL);      // SD
        emit(store(4, 2, 0, 12), 0, ILLEGAL);
        emit(load(LW, 23, 0, 12), 32, OK);
        emit(addi(24, 0, 8), 8, OK);
        emit(addi(25, 0, 9), 9, OK);
        emit(32'h017b8d33, 64, OK);                // ADD x26,x23,x23: WB to ID
        emit(load(LW, 27, 0, 12), 32, OK);
        emit(store(SW, 27, 27, 0), 32, RAW);       // both store operands
        emit(load(LW, 28, 0, 32), 32, OK);
        emit(store(SB, 1, 0, 0), 0, OK);
        run_image;

        // Cancel an in-flight overwrite by resetting before the MEM edge.
        emit(store(SB, 0, 0, 0), 0, OK);
        upload;
        repeat (3) tick;
        if (dut.u_dmem.write_en !== 1) $fatal(1, "Expected pending SB before reset");
        reset = 1;
        tick;
        if (dut.u_dmem.write_en !== 0 || dut.valid_mem !== 0)
            $fatal(1, "Reset failed to cancel store");
        n = 0;

        emit(load(LBU, 1, 0, 0), 32, OK);          // reset preserved the old byte
        emit(addi(2, 0, -128), -64'd128, OK);
        emit(addi(3, 0, 1023), 1023, OK);
        emit(store(SW, 2, 3, -3), 1020, OK);       // MEM base, WB data
        emit(store(SH, 0, 3, 0), 1023, OK);        // no partial writes or wrap
        emit(store(SW, 0, 3, -1), 1022, OK);
        emit(load(LW, 4, 3, -3), -64'd128, OK);
        emit(load(LHU, 5, 3, 0), 0, OK);
        emit(load(LW, 6, 3, -2), 0, OK);
        emit(load(LBU, 7, 3, 0), 255, OK);
        emit(load(LW, 8, 0, 1024), 0, OK);        // DMEM_BYTES must not alias zero
        emit(store(SW, 0, 0, 1024), 1024, OK);
        emit(load(LBU, 8, 0, 0), 32, OK);
        emit(addi(9, 0, -1), -64'd1, OK);
        emit(load(LBU, 10, 9, 1), 32, OK);        // -1 + 1 wraps to zero at XLEN
        emit(store(SW, 2, 9, 1), 0, OK);
        emit(load(LW, 10, 0, 0), -64'd128, OK);   // read wrapped store via direct address
        emit(store(SW, 0, 0, -1), -64'd1, OK);
        emit(load(LW, 11, 0, -1), 0, OK);
        emit(addi(12, 0, 1), 1, OK);
        emit(32'h02061613, 64'h100000000, OK);    // SLLI x12,x12,32
        emit(load(LBU, 13, 12, 0), 0, OK);
        emit(store(SB, 0, 12, 0), 64'h100000000, OK);
        emit(load(LBU, 14, 0, 0), 128, OK);        // high address did not overwrite zero
        emit(load(LBU, 15, 3, 0), 255, OK);
        run_image;
        $display("TEST PASSED: %0d memory program slots, %0d single-cycle load-use stalls, pause/reset and bounds", checked, stalls);
        $finish;
    end
endmodule
