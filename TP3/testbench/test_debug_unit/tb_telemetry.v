`timescale 1ns / 1ps

// Validates UART commands 07 (STATUS) and 08 (TELEMETRY) over the real
// DEBUG_UNIT with the actual PIPELINE telemetry bus and DMEM debug probe.
// 05 legacy 337-byte dump must remain unchanged.
module tb_telemetry;
    reg clk = 0, reset = 1, rx_done = 0, tx_done = 0;
    reg [7:0] incoming = 0;
    wire [7:0] rx_data, tx_data, serial_data;
    wire rx_empty, rx_rd, tx_full, tx_wr, tx_start;
    wire cpu_reset, cpu_en, halted, draining, imem_we, debug_we;
    wire [63:0] imem_addr, debug_value, reg_data;
    wire [31:0] imem_data, instr_id;
    wire [4:0] reg_addr, debug_addr, rd_ex, rd_mem, rd_wb;
    wire [63:0] pc_if, pc_id, pc_ex, pc_mem, pc_wb, a, b, alu_mem, alu_wb;
    wire [615:0] telemetry;
    wire [7:0] debug_mem_data;
    wire [9:0] debug_mem_addr;
    reg [7:0] response [0:8191];
    integer received = 0, sent = 0, reads = 0, enables = 0;
    integer base, n, steps, wait_cycles;
    reg store_seen;
    reg [615:0] expected_telemetry;
    always #5 clk = ~clk;

    INTF_RX rx (.i_clock(clk), .i_reset(reset), .i_rx_data(incoming),
        .i_rx_done(rx_done), .i_rd(rx_rd), .o_r_data(rx_data), .o_rx_empty(rx_empty));
    INTF_TX tx (.i_clock(clk), .i_reset(reset), .i_w_data(tx_data), .i_wr(tx_wr),
        .i_tx_done(tx_done), .o_tx_data(serial_data), .o_tx_start(tx_start), .o_tx_full(tx_full));
    DEBUG_UNIT dut (.i_clock(clk), .i_reset(reset), .i_rx_data(rx_data),
        .i_pipeline_halted(halted), .i_pipeline_draining(draining),
        .i_telemetry(telemetry), .i_debug_mem_data(debug_mem_data),
        .o_debug_mem_addr(debug_mem_addr),
        .i_rx_empty(rx_empty), .o_rx_rd(rx_rd), .i_tx_full(tx_full),
        .o_tx_data(tx_data), .o_tx_wr(tx_wr), .o_pipeline_reset(cpu_reset),
        .o_pipeline_clk_en(cpu_en), .o_imem_we(imem_we), .o_imem_addr(imem_addr),
        .o_imem_data(imem_data), .o_debug_reg_we(debug_we),
        .o_debug_write_addr(debug_addr), .o_debug_write_data(debug_value),
        .i_pc_if(pc_if), .i_pc_id(pc_id), .i_pc_ex(pc_ex), .i_pc_mem(pc_mem), .i_pc_wb(pc_wb),
        .i_instr_id(instr_id), .i_rdata1_ex(a), .i_rdata2_ex(b), .i_rd_ex(rd_ex),
        .i_alu_res_mem(alu_mem), .i_rd_mem(rd_mem), .i_alu_res_wb(alu_wb), .i_rd_wb(rd_wb),
        .o_debug_reg_addr(reg_addr), .i_debug_reg_data(reg_data));
    PIPELINE cpu (.clk(clk), .reset(cpu_reset), .clk_en(cpu_en),
        .o_halted(halted), .o_draining(draining), .o_telemetry(telemetry),
        .debug_mem_addr(debug_mem_addr), .debug_mem_data(debug_mem_data),
        .imem_we(imem_we), .imem_addr(imem_addr), .imem_data(imem_data),
        .debug_reg_we(debug_we), .debug_write_addr(debug_addr), .debug_write_data(debug_value),
        .debug_reg_addr(reg_addr), .debug_reg_data(reg_data),
        .o_pc_if(pc_if), .o_pc_id(pc_id), .o_pc_ex(pc_ex), .o_pc_mem(pc_mem), .o_pc_wb(pc_wb),
        .o_instr_id(instr_id), .o_rdata1_ex(a), .o_rdata2_ex(b), .o_rd_ex(rd_ex),
        .o_alu_res_mem(alu_mem), .o_rd_mem(rd_mem), .o_alu_res_wb(alu_wb), .o_rd_wb(rd_wb));

    always @(posedge clk) begin
        tx_done <= !reset && tx_start;
        if (!reset) begin
            if (rx_rd) begin
                if (rx_empty) $fatal(1, "Empty RX read");
                reads = reads + 1;
            end
            if (tx_start) begin
                response[received] = serial_data;
                received = received + 1;
            end
        end
    end
    always @(posedge clk) begin
        if (!reset && cpu_en) begin
            enables = enables + 1;
        end
    end

    task arrive(input [7:0] value);
        begin incoming = value; rx_done = 1; sent = sent + 1;
            @(negedge clk); rx_done = 0; end
    endtask
    task spaced(input [7:0] value);
        begin repeat (12) @(negedge clk); arrive(value); end
    endtask
    task replace_byte(input [7:0] value);
        begin @(negedge clk); while (!rx_rd) @(negedge clk); arrive(value); end
    endtask
    task settled;
        begin repeat (60) @(negedge clk);
            if (reads != sent || !rx_empty || rx_rd || tx_full)
                $fatal(1, "RX/TX not settled sent=%0d reads=%0d rx_empty=%b rx_rd=%b tx_full=%b",
                       sent, reads, rx_empty, rx_rd, tx_full); end
    endtask
    task command_ack(input [7:0] command_byte);
        integer start, wait_cycles;
        begin
            start = received;
            spaced(command_byte);
            wait_cycles = 0;
            while (received == start && wait_cycles < 100) begin
                @(negedge clk);
                wait_cycles = wait_cycles + 1;
            end
            if (received != start + 1 || response[start] !== command_byte)
                $fatal(1, "Command %h ACK missing/incorrect; got count=%0d byte=%h",
                       command_byte, received-start, response[start]);
            repeat (12) @(negedge clk);
        end
    endtask
    task upload(input [7:0] addr, input [31:0] word);
        integer j; begin
            spaced(8'h02); replace_byte(addr);
            for (j = 3; j >= 0; j = j - 1) replace_byte(word[j*8 +: 8]);
            settled();
            if (response[received-1] !== 8'hAA) $fatal(1, "IMEM ACK"); end
    endtask
    initial begin
        #100000000;
        $fatal(1, "Watchdog: timeout en test STATUS/TELEMETRY");
    end

    initial begin
        reset = 1;
        repeat (3) @(negedge clk);
        reset = 0;

        // Program creates a RAW dependency and writes nonzero DMEM before HALT.
        upload(8'd0, 32'h112230b7);  // LUI x1,0x11223
        upload(8'd4, 32'h34408093);  // ADDI x1,x1,0x344
        upload(8'd8, 32'h00108113);  // ADDI x2,x1,1
        upload(8'd12, 32'h00202423); // SW x2,8(x0)
        upload(8'd16, 32'h00000013); // NOP for a stable observation window
        upload(8'd20, 32'h0000000b); // HALT

        // Execute from the board-reset state before querying STATUS, because
        // issuing a query closes the initial run window in DEBUG_UNIT.
        command_ack(8'h04);
        wait_cycles = 0;
        while (!halted && wait_cycles < 100) begin
            @(negedge clk);
            wait_cycles = wait_cycles + 1;
        end
        if (!halted) $fatal(1, "Pipeline did not reach program HALT");
        if (cpu.u_dmem.banks[0].bytes[2] !== 8'h45)
            $fatal(1, "Program store did not commit before HALT");

        // 07 STATUS after execution must report halted.
        base = received; spaced(8'h07);
        wait (received >= base + 4);
        if (received != base + 4 || response[base] !== 8'hD7 ||
            response[base+1] !== 8'h01 || response[base+2] !== 8'h04 ||
            response[base+3] !== 8'hFF)
            $fatal(1, "Post-RUN STATUS frame wrong");

        // 08 snapshots the halted pipeline bus; compare all 77 bytes in
        // MSB-first wire order, including active counters and memory data.
        base = received; spaced(8'h08);
        wait (received >= base + 1105);
        if (response[base] !== 8'hD8 || response[base+1] !== 8'h01 || response[base+1104] !== 8'hFF)
            $fatal(1, "TELEMETRY frame markers wrong len=%0d", received - base);
        if (received != base + 1105)
            $fatal(1, "TELEMETRY frame length %0d != 1105", received - base);
        expected_telemetry = dut.telemetry_snapshot;
        if (response[base+2] !== 8'h04)
            $fatal(1, "TELEMETRY status should report halted: %h", response[base+2]);
        if (cpu.cycles < 5 || cpu.stalls !== 0 || cpu.flushes !== 0 || cpu.forwards === 0)
            $fatal(1, "Program did not exercise cycles/forwarding: cycles=%0d forwards=%0d",
                   cpu.cycles, cpu.forwards);
        for (n = 0; n < 77; n = n + 1)
            if (response[base + 3 + n] !== expected_telemetry[(76-n)*8 +: 8])
                $fatal(1, "TELEMETRY byte %0d: got %h expected %h", n,
                       response[base + 3 + n], expected_telemetry[(76-n)*8 +: 8]);
        if (expected_telemetry[511:480] !== cpu.cycles ||
            expected_telemetry[479:448] !== cpu.stalls ||
            expected_telemetry[447:416] !== cpu.flushes ||
            expected_telemetry[415:384] !== cpu.forwards)
            $fatal(1, "Snapshot counter packing mismatch");
        // The SW stores 0x11223345 little-endian at addresses 8..11.
        for (n = 0; n < 1024; n = n + 1)
            if (response[base + 80 + n] !==
                (n == 8 ? 8'h45 : n == 9 ? 8'h33 : n == 10 ? 8'h22 : n == 11 ? 8'h11 : 8'h00))
                $fatal(1, "DMEM byte %0d mismatch: %h", n, response[base+80+n]);
        // 05 legacy dump still exactly 337 bytes with DD/FF markers.
        base = received; spaced(8'h05);
        wait (received >= base + 337);
        if (response[base] !== 8'hDD || response[base+336] !== 8'hFF)
            $fatal(1, "Legacy dump changed");
        if (received != base + 337)
            $fatal(1, "Legacy dump length %0d != 337", received - base);

        $display("TEST PASSED: STATUS/TELEMETRY live counters+DMEM, legacy dump intact");
        $finish;
    end
endmodule
