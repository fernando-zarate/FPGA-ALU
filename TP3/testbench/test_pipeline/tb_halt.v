`timescale 1ns / 1ps

module tb_halt;
    localparam [31:0] HALT = 32'h0000000b;
    reg clk = 0, reset = 1, clk_en = 0, imem_we = 0;
    always #5 clk = ~clk;
    reg [31:0] image [0:63], imem_data;
    reg [63:0] imem_addr;
    reg [4:0] debug_addr;
    wire [63:0] debug_data, pc;
    wire [31:0] instr;
    wire halted;
    PIPELINE dut (
        .debug_mem_addr(10'b0),
        .clk(clk), .reset(reset), .clk_en(clk_en), .o_halted(halted),
        .imem_we(imem_we), .imem_addr(imem_addr), .imem_data(imem_data),
        .debug_reg_we(1'b0), .debug_write_addr(5'd0), .debug_write_data(64'd0),
        .debug_reg_addr(debug_addr), .debug_reg_data(debug_data),
        .o_pc_if(pc), .o_instr_id(instr)
    );

    wire [3:0] slots = {dut.valid_id, dut.valid_ex, dut.valid_mem, dut.valid_wb};
    integer writes, stores, redirects, stalls, i;
    always @(posedge clk) begin
        if (reset) begin
            writes = 0;
            stores = 0;
            redirects = 0;
            stalls = 0;
        end else begin
            if ((!clk_en || halted) && (dut.u_regfile.reg_write || dut.u_dmem.write_en))
                $fatal(1, "Commit during pause or after completion");
            if (dut.u_regfile.reg_write) begin
                if (dut.rd_wb == 31) $fatal(1, "Younger register write escaped HALT");
                writes = writes + 1;
            end
            if (dut.u_dmem.write_en) stores = stores + 1;
            if (clk_en && dut.redirect_ex) redirects = redirects + 1;
            if (clk_en && dut.stall_id) stalls = stalls + 1;
        end
    end

    task tick;
        begin @(posedge clk); #1; end
    endtask
    task clear_image;
        integer j;
        begin
            for (j = 0; j < 64; j = j+1) image[j] = 0;
        end
    endtask
    task restart;
        integer j;
        begin
            clk_en = 0;
            reset = 1;
            imem_we = 1;
            for (j = 0; j < 64; j = j+1) begin
                imem_addr = 4*j;
                imem_data = image[j];
                tick;
            end
            if (halted !== 0 || pc !== 0 || slots !== 0) $fatal(1, "Reset did not clear execution state");
            imem_we = 0;
            reset = 0;
            clk_en = 1;
        end
    endtask
    task check_reg(input [4:0] rd, input [63:0] expected);
        begin
            debug_addr = rd;
            #1;
            if (debug_data !== expected)
                $fatal(1, "x%0d=%h expected %h", rd, debug_data, expected);
        end
    endtask
    task pause;
        reg [319:0] pcs;
        reg [31:0] saved_instr;
        reg [3:0] saved_slots;
        reg saved_halt;
        begin
            clk_en = 0;
            pcs = {pc,dut.pc_id,dut.pc_ex,dut.pc_mem,dut.pc_wb};
            saved_instr = instr;
            saved_slots = slots;
            saved_halt = halted;
            repeat (3) begin
                tick;
                if ({pc,dut.pc_id,dut.pc_ex,dut.pc_mem,dut.pc_wb} !== pcs ||
                    {instr,slots,halted} !== {saved_instr,saved_slots,saved_halt})
                    $fatal(1, "Pause advanced the pipeline");
            end
            clk_en = 1;
        end
    endtask
    task completed(input [63:0] address, input integer expected_writes, input integer expected_stores);
        integer j;
        begin
            // Sample immediately, then keep requesting execution without reset.
            for (j = 0; j < 8; j = j+1) begin
                if (halted !== 1 || slots !== 0 || instr !== 0 || pc !== address ||
                    writes != expected_writes || stores != expected_stores || dut.redirect_ex !== 0)
                    $fatal(1, "HALT pc=%h halted=%b slots=%b writes=%0d stores=%0d",
                           pc, halted, slots, writes, stores);
                if (j == 3) pause;
                tick;
            end
        end
    endtask
    task run_chain(input stepped);
        integer edge_num;
        begin
            restart;
            // Six older instructions, one load-use stall, four edges to retire.
            for (edge_num = 1; edge_num <= 11; edge_num = edge_num+1) begin
                if (stepped) pause;
                tick;
                if (edge_num < 11 && halted !== 0) $fatal(1, "Early HALT on edge %0d", edge_num);
                if (edge_num == 8 && (instr !== HALT || pc !== 28)) $fatal(1, "Missing HALT in ID");
                if (edge_num == 9 && (pc !== 24 || slots !== 4'b0011 || instr !== 0))
                    $fatal(1, "HALT must consume ID and squash IF");
                if (edge_num == 10 && (slots !== 4'b0001 || writes != 3))
                    $fatal(1, "Load should be pending in WB");
            end
            completed(24,4,2);
            if (stalls != 1 || redirects != 0) $fatal(1, "Unexpected stall or younger redirect");
            check_reg(1,41); check_reg(2,41); check_reg(3,42); check_reg(4,42);
        end
    endtask

    initial begin
        clear_image;
        image[0] = HALT;
        image[1] = 32'h00100f93; // ADDI x31,x0,1
        restart;
        tick;
        if (halted !== 0 || instr !== HALT || slots !== 4'b1000 ||
            dut.uses_rs1_id || dut.uses_rs2_id || dut.reg_write_id || dut.mem_write_id)
            $fatal(1, "First HALT must wait in ID without effects");
        pause;
        tick;
        completed(0,0,0);

        clear_image;
        image[0] = 32'h02900093; // ADDI x1,x0,41
        image[1] = 32'h00102023; // SW x1,0(x0)
        image[2] = 32'h00002103; // LW x2,0(x0)
        image[3] = 32'h00110193; // ADDI x3,x2,1
        image[4] = 32'h00302223; // SW x3,4(x0)
        image[5] = 32'h00402203; // LW x4,4(x0)
        image[6] = HALT;
        image[7] = 32'h00002223; // younger SW x0,4(x0)
        image[8] = 32'h00000fef; // younger JAL x31,0
        run_chain(0);
        run_chain(1);

        // Both wrong-path HALTs (ID and IF) lose to each older redirect.
        clear_image;
        image[0] = 32'h00000663; // BEQ x0,x0,+12
        image[1] = HALT;
        image[2] = HALT;
        image[3] = 32'h00c002ef; // JAL x5,+12
        image[4] = HALT;
        image[5] = HALT;
        image[6] = HALT;         // real target, link in WB on acceptance
        image[7] = 32'h00000fef;
        restart;
        repeat (7) tick;
        if (redirects != 2 || halted !== 0 || slots !== 4'b1001 || dut.pc_id !== 24)
            $fatal(1, "Wrong-path HALT or missing link");
        pause;
        tick;
        completed(24,1,0);
        check_reg(5,16);

        clear_image;
        image[0] = 32'h06300093; // ADDI x1,x0,99
        image[1] = 32'h00102423; // SW x1,8(x0)
        image[2] = HALT;
        image[3] = 32'h00000fef;
        restart;
        repeat (4) tick;
        if (slots !== 4'b0011 || halted || writes != 0 || stores != 0)
            $fatal(1, "Store and ALU should still be pending");
        pause;
        tick;
        if (slots !== 4'b0001 || halted || stores != 1 || writes != 1)
            $fatal(1, "Lost MEM store or WB write while draining");
        tick;
        completed(8,1,1);
        check_reg(1,99);

        // Reset during the same drain cancels a pending overwrite, not DMEM.
        image[0] = 32'h04d00093; // ADDI x1,x0,77
        restart;
        repeat (4) tick;
        if (!dut.u_dmem.write_en || !dut.u_regfile.reg_write) $fatal(1, "Expected pending writes");
        reset = 1;
        #1;
        if (slots !== 0 || halted !== 0 || pc !== 0 || dut.u_dmem.write_en)
            $fatal(1, "Reset did not abort drain");
        clear_image;
        image[0] = 32'h00802383; // LW x7,8(x0)
        image[1] = HALT;
        restart;
        repeat (5) tick;
        completed(4,1,0);
        check_reg(1,0); check_reg(7,99);

        // No sentinel: PC continues past the end of IMEM and fetches slot 0 again.
        clear_image;
        image[0] = 32'h00108093; // ADDI x1,x1,1
        image[2] = 32'h00000013; // NOP
        image[3] = 32'hffffffff;
        image[4] = 32'h0000008b;
        image[5] = 32'h8000000b;
        image[6] = 32'hxxxxxx0b;
        image[7] = 32'hxxxxxxxx;
        restart;
        for (i = 1; i <= 69; i = i+1) begin
            tick;
            if (halted !== 0 || pc !== 4*i) $fatal(1, "False HALT on edge %0d", i);
        end
        check_reg(1,2);
        $display("TEST PASSED: exact HALT, RUN/STEP drain, final commits, redirects, reset and IMEM wrap");
        $finish;
    end
endmodule
