`timescale 1ns / 1ps

// UART byte boundary + actual RX/TX buffers + actual pipeline/register bank.
// No hierarchical seeds or forced handshakes. Not a physical serial/board test.
module tb_debug_init;
    reg clk = 0, reset = 1, rx_done = 0, tx_done = 0;
    reg [7:0] incoming = 0;
    wire [7:0] rx_data, tx_data, serial_data;
    wire rx_empty, rx_rd, tx_full, tx_wr, tx_start;
    wire cpu_reset, cpu_en, halted, imem_we, debug_we;
    wire [63:0] imem_addr, debug_value, reg_data;
    wire [31:0] imem_data, instr_id;
    wire [4:0] reg_addr, debug_addr, rd_ex, rd_mem, rd_wb;
    wire [63:0] pc_if, pc_id, pc_ex, pc_mem, pc_wb, a, b, alu_mem, alu_wb;
    reg [7:0] response [0:4095];
    integer received = 0, sent = 0, reads = 0, replacements = 0, commits = 0;
    integer n, base, before_count, enables = 0;
    always #5 clk = ~clk;

    INTF_RX rx (.i_clock(clk), .i_reset(reset), .i_rx_data(incoming),
        .i_rx_done(rx_done), .i_rd(rx_rd), .o_r_data(rx_data), .o_rx_empty(rx_empty));
    INTF_TX tx (.i_clock(clk), .i_reset(reset), .i_w_data(tx_data), .i_wr(tx_wr),
        .i_tx_done(tx_done), .o_tx_data(serial_data), .o_tx_start(tx_start), .o_tx_full(tx_full));
    DEBUG_UNIT dut (.i_clock(clk), .i_reset(reset), .i_rx_data(rx_data),
        .i_pipeline_halted(halted),
        .i_pipeline_draining(1'b0), .i_telemetry(616'b0), .i_debug_mem_data(8'b0),
        .i_rx_empty(rx_empty), .o_rx_rd(rx_rd), .i_tx_full(tx_full),
        .o_tx_data(tx_data), .o_tx_wr(tx_wr), .o_pipeline_reset(cpu_reset),
        .o_pipeline_clk_en(cpu_en), .o_imem_we(imem_we), .o_imem_addr(imem_addr),
        .o_imem_data(imem_data), .o_debug_reg_we(debug_we),
        .o_debug_write_addr(debug_addr), .o_debug_write_data(debug_value),
        .i_pc_if(pc_if), .i_pc_id(pc_id), .i_pc_ex(pc_ex), .i_pc_mem(pc_mem), .i_pc_wb(pc_wb),
        .i_instr_id(instr_id), .i_rdata1_ex(a), .i_rdata2_ex(b), .i_rd_ex(rd_ex),
        .i_alu_res_mem(alu_mem), .i_rd_mem(rd_mem), .i_alu_res_wb(alu_wb), .i_rd_wb(rd_wb),
        .o_debug_reg_addr(reg_addr), .i_debug_reg_data(reg_data));
    PIPELINE cpu (.clk(clk), .reset(cpu_reset), .clk_en(cpu_en), .o_halted(halted),
        .debug_mem_addr(10'b0),
        .imem_we(imem_we), .imem_addr(imem_addr), .imem_data(imem_data),
        .debug_reg_we(debug_we), .debug_write_addr(debug_addr), .debug_write_data(debug_value),
        .debug_reg_addr(reg_addr), .debug_reg_data(reg_data),
        .o_pc_if(pc_if), .o_pc_id(pc_id), .o_pc_ex(pc_ex), .o_pc_mem(pc_mem), .o_pc_wb(pc_wb),
        .o_instr_id(instr_id), .o_rdata1_ex(a), .o_rdata2_ex(b), .o_rd_ex(rd_ex),
        .o_alu_res_mem(alu_mem), .o_rd_mem(rd_mem), .o_alu_res_wb(alu_wb), .o_rd_wb(rd_wb));

    // Real TX buffer, synthetic UART completion. Observe bytes when TX starts,
    // not just when the debug unit attempts to enqueue them.
    always @(posedge clk) begin
        tx_done <= !reset && tx_start;
        if (!reset) begin
            if (cpu_en) begin
                if (halted) $fatal(1, "CPU enabled after program HALT");
                enables = enables + 1;
            end
            if (rx_rd) begin
                if (rx_empty) $fatal(1, "Empty RX read");
                reads = reads + 1;
            end
            if (rx_done && rx_rd && !rx_empty) replacements = replacements + 1;
            if (debug_we) begin
                if (cpu_en || cpu_reset || debug_addr == 0) $fatal(1, "Unsafe debug commit");
                commits = commits + 1;
            end
            if (tx_wr && tx_full) $fatal(1, "TX overwrite");
            if (tx_wr && tx_data == 8'h06 && dut.state == 0) begin
                if (cpu.u_regfile.registers[debug_addr] !== debug_value)
                    $fatal(1, "ACK preceded synchronous register commit");
            end
            if (tx_start) begin
                response[received] = serial_data;
                received = received + 1;
            end
        end
    end

    task arrive(input [7:0] value);
        begin
            incoming = value; rx_done = 1; sent = sent + 1;
            @(negedge clk); rx_done = 0;
        end
    endtask
    task spaced(input [7:0] value);
        begin repeat (12) @(negedge clk); arrive(value); end
    endtask
    task replace_byte(input [7:0] value);
        begin
            @(negedge clk);
            while (!rx_rd) @(negedge clk);
            arrive(value);
        end
    endtask
    task settled;
        begin
            repeat (20) @(negedge clk);
            if (reads != sent || !rx_empty || rx_rd || tx_full)
                $fatal(1, "RX/TX not settled sent=%0d reads=%0d", sent, reads);
        end
    endtask
    task command(input [7:0] opcode);
        integer start;
        begin
            start = received; spaced(opcode); settled();
            if (received != start + 1 || response[start] !== opcode)
                $fatal(1, "Command ACK mismatch %h", opcode);
        end
    endtask
    task initialize_reg(input [7:0] index, input [63:0] value, input [7:0] ack, input fast);
        integer start, writes_before, j;
        begin
            start = received; writes_before = commits;
            spaced(8'h06);
            if (fast) replace_byte(index); else spaced(index);
            for (j = 7; j >= 0; j = j - 1)
                if (fast) replace_byte(value[j*8 +: 8]); else spaced(value[j*8 +: 8]);
            settled();
            if (received != start + 1 || response[start] !== ack)
                $fatal(1, "INIT ACK mismatch index=%0d actual=%h expected=%h", index, response[start], ack);
            if (commits - writes_before != (ack == 8'h06 ? 1 : 0))
                $fatal(1, "Missing/duplicate/unexpected register write");
        end
    endtask
    task upload(input [7:0] addr, input [31:0] word);
        integer start, j;
        begin
            start = received;
            spaced(8'h02); replace_byte(addr);
            for (j = 3; j >= 0; j = j - 1) replace_byte(word[j*8 +: 8]);
            settled();
            if (received != start + 1 || response[start] !== 8'hAA) $fatal(1, "IMEM ACK");
        end
    endtask
    task dump;
        begin
            base = received; spaced(8'h05);
            wait (received >= base + 337); settled();
            if (received != base + 337 || response[base] !== 8'hDD || response[base+336] !== 8'hFF)
                $fatal(1, "Dump framing/length changed");
        end
    endtask
    task check_reg(input integer index, input [63:0] expected);
        integer j;
        begin
            for (j = 0; j < 8; j = j + 1)
                if (response[base+80+index*8+j] !== expected[(7-j)*8 +: 8])
                    $fatal(1, "Dump x%0d mismatch byte %0d", index, j);
        end
    endtask

    // Independent real pipeline port test: debug must never steal CPU writeback
    // while enabled, and reset has priority over a paused debug request.
    reg arb_reset = 1, arb_en = 0, arb_we = 0, arb_imem_we = 0;
    reg [63:0] arb_addr = 0, arb_value = 7;
    wire [63:0] arb_read;
    PIPELINE arb (.clk(clk), .reset(arb_reset), .clk_en(arb_en),
        .debug_mem_addr(10'b0),
        .imem_we(arb_imem_we), .imem_addr(arb_addr), .imem_data(32'h001081b3),
        .debug_reg_we(arb_we), .debug_write_addr(5'd1), .debug_write_data(arb_value),
        .debug_reg_addr(5'd1), .debug_reg_data(arb_read));
    initial begin
        repeat (3) @(negedge clk);
        arb_we = 1; // Reset wins.
        @(negedge clk); if (arb_read !== 0) $fatal(1, "Debug defeated reset");
        arb_reset = 0;
        @(negedge clk); if (arb_read !== 7) $fatal(1, "Paused debug write missing");
        arb_we = 0; arb_imem_we = 1;
        repeat (8) begin @(negedge clk); arb_addr = arb_addr + 4; end
        arb_imem_we = 0; arb_en = 1; arb_we = 1; arb_value = 99;
        repeat (5) @(negedge clk);
        if (arb_read !== 7 || arb.u_regfile.registers[3] !== 14)
            $fatal(1, "Debug stole enabled CPU writeback or changed operands");
        arb_en = 0; arb_we = 0;
    end

    initial begin #1000000; $fatal(1, "Watchdog timeout"); end
    initial begin
        repeat (3) @(negedge clk); reset = 0;
        repeat (3) @(negedge clk);
        // Board reset opens the window, all nine payload bytes replace on consume.
        before_count = replacements;
        initialize_reg(31, 64'h80DDFF0102030406, 8'h06, 1);
        if (replacements - before_count != 9) $fatal(1, "Full INIT replacement coverage missing");
        initialize_reg(0, 64'h010203040506DDFF, 8'hE1, 1);
        initialize_reg(32, 64'h0606060606060606, 8'hE1, 1);
        initialize_reg(255, 64'hFFFFFFFFFFFFFFFF, 8'hE1, 0);
        command(8'h00); dump(); check_reg(0, 0); check_reg(31, 64'h80DDFF0102030406);
        // Host ordering: upload the full image, final reset, THEN initial state.
        command(8'h01);
        for (n = 0; n < 64; n = n + 1) upload(n*4, n == 0 ? 32'h002081b3 : 32'd0);
        command(8'h01);
        initialize_reg(1, 7, 8'h06, 0);
        initialize_reg(2, 5, 8'h06, 1);
        initialize_reg(31, 64'hFFFFFFFFFFFFFFFF, 8'h06, 1);
        dump();
        for (n = 0; n < 32; n = n + 1)
            case (n)
                1: check_reg(n, 7);
                2: check_reg(n, 5);
                31: check_reg(n, 64'hFFFFFFFFFFFFFFFF);
                default: check_reg(n, 0);
            endcase
        if ({pc_if, pc_id, pc_ex, pc_mem, pc_wb} !== 320'b0) $fatal(1, "INIT changed PC/latches");
        repeat (4) command(8'h03);
        // Pending WB is unsafe even while paused; it must not be overwritten.
        initialize_reg(3, 99, 8'hE2, 1);
        dump(); check_reg(3, 0);
        command(8'h03); dump(); check_reg(0, 0); check_reg(1, 7); check_reg(2, 5); check_reg(3, 12);
        command(8'h00); initialize_reg(1, 99, 8'hE2, 0);
        command(8'h01); initialize_reg(1, 64'h8000000000000000, 8'h06, 1);
        initialize_reg(1, 7, 8'h06, 1); // Multiple writes in the same safe window.
        command(8'h04); initialize_reg(1, 99, 8'hE2, 1);
        if (!cpu_en) $fatal(1, "Rejected INIT unexpectedly halted RUN");
        command(8'h00); initialize_reg(2, 99, 8'hE2, 1);
        if (cpu_en || halted) $fatal(1, "UART pause completed the program");
        before_count = enables;
        command(8'h03);
        if (enables != before_count+1 || cpu_en || halted) $fatal(1, "Pause was not resumable");
        command(8'h01); initialize_reg(2, 5, 8'h06, 1);
        dump(); check_reg(0, 0); check_reg(1, 0); check_reg(2, 5); check_reg(3, 0);

        upload(0, 32'h02900093);  // ADDI x1,x0,41
        upload(4, 32'h00108113);  // ADDI x2,x1,1
        upload(8, 32'h0000000b);  // HALT
        upload(12, 32'h06300113); // younger ADDI x2,x0,99
        command(8'h01);
        before_count = enables;
        command(8'h04);
        if (enables != before_count+6 || halted !== 1 || cpu_en || dut.run_mode || pc_if !== 8)
            $fatal(1, "RUN did not stop on the final writeback");
        dump(); check_reg(1,41); check_reg(2,42);
        for (n = 1; n <= 8; n = n+1)
            if (response[base+n] !== (n == 8 ? 8'd8 : 8'd0)) $fatal(1, "HALT PC dump");
        before_count = enables;
        command(8'h03); command(8'h04); command(8'h00);
        initialize_reg(2, 99, 8'hE2, 1);
        if (enables != before_count || halted !== 1 || pc_if !== 8 || dut.run_mode)
            $fatal(1, "Commands restarted a completed program");

        // RESET reopens initialization. Each STEP advances exactly one edge,
        // including the two edges after HALT acceptance needed to drain WB.
        command(8'h01);
        if (halted !== 0 || pc_if !== 0 || cpu_en) $fatal(1, "RESET did not clear HALT");
        initialize_reg(2, 7, 8'h06, 1);
        before_count = enables;
        repeat (3) command(8'h03);
        if (instr_id !== 32'h0000000b || halted || enables != before_count+3)
            $fatal(1, "HALT must wait for STEP in ID");
        command(8'h03);
        if (pc_if !== 8 || instr_id !== 0 || halted || cpu_en || enables != before_count+4)
            $fatal(1, "HALT acceptance did not stop fetch");
        command(8'h00);
        command(8'h03);
        if (halted || enables != before_count+5) $fatal(1, "STEP skipped pending WB");
        dump(); check_reg(1,41); check_reg(2,7);
        command(8'h03);
        if (halted !== 1 || cpu_en || enables != before_count+6)
            $fatal(1, "Last STEP did not complete the program");
        dump(); check_reg(1,41); check_reg(2,42);
        $display("TEST PASSED: UART INIT/ACK, pause, RUN/STEP drain, HALT, RESET and 337-byte dump");
        $finish;
    end
endmodule
