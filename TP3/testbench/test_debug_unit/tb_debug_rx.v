`timescale 1ns / 1ps

// Integrated synchronous-buffer regression, not a serial UART/board test.
module tb_debug_rx;
    reg clk = 0, reset = 1, rx_done = 0;
    reg [7:0] incoming = 0;
    wire [7:0] rx_data, tx_data, serial_data;
    wire rx_empty, rx_rd, tx_full, tx_wr, tx_start;
    reg tx_done = 0;
    wire cpu_reset, cpu_en, imem_we;
    wire [63:0] imem_addr;
    wire [31:0] imem_data, instruction;
    wire [4:0] reg_addr;
    reg [63:0] read_addr = 0;
    reg loading = 0;
    reg [7:0] expected_addr;
    reg [31:0] expected_word;
    reg [7:0] responses [0:511];
    integer sent = 0, reads = 0, empty_reads = 0, replacements = 0;
    integer writes = 0, write_limit = 0, received = 0, response_limit = 0;
    integer enables = 0, resets = 0, before_count, n;

    always #5 clk = ~clk;
    INTF_RX rx (.i_clock(clk), .i_reset(reset), .i_rx_data(incoming),
        .i_rx_done(rx_done), .i_rd(rx_rd), .o_r_data(rx_data), .o_rx_empty(rx_empty));
    INTF_TX tx (.i_clock(clk), .i_reset(reset), .i_w_data(tx_data), .i_wr(tx_wr),
        .i_tx_done(tx_done), .o_tx_data(serial_data), .o_tx_start(tx_start), .o_tx_full(tx_full));
    INSTRUCTION_MEMORY imem (.clk(clk), .read_addr(read_addr), .instruction(instruction),
        .we(imem_we), .write_addr(imem_addr), .write_data(imem_data));
    DEBUG_UNIT dut (.i_clock(clk), .i_reset(reset), .i_rx_data(rx_data),
        .i_pipeline_halted(1'b0),
        .i_pipeline_draining(1'b0), .i_telemetry(616'b0), .i_debug_mem_data(8'b0),
        .i_rx_empty(rx_empty), .o_rx_rd(rx_rd), .i_tx_full(tx_full),
        .o_tx_data(tx_data), .o_tx_wr(tx_wr), .o_pipeline_reset(cpu_reset),
        .o_pipeline_clk_en(cpu_en), .o_imem_we(imem_we), .o_imem_addr(imem_addr),
        .o_imem_data(imem_data), .i_pc_if(64'h0102030405060708), .i_pc_id(64'd0),
        .i_pc_ex(64'd0), .i_pc_mem(64'd0), .i_pc_wb(64'd0), .i_instr_id(instruction),
        .i_rdata1_ex(64'd0), .i_rdata2_ex(64'd0), .i_rd_ex(5'd0),
        .i_alu_res_mem(64'd0), .i_rd_mem(5'd0), .i_alu_res_wb(64'd0), .i_rd_wb(5'd0),
        .o_debug_reg_addr(reg_addr), .i_debug_reg_data({59'd0, reg_addr}));

    // Synthetic UART_TX completion, retaining the real registered TX buffer.
    always @(posedge clk) begin
        tx_done <= !reset && tx_start;
        if (!reset) begin
            if (rx_rd) begin
                reads = reads + 1;
                if (rx_empty) empty_reads = empty_reads + 1;
            end
            if (rx_done && rx_rd && !rx_empty) replacements = replacements + 1;
            if (cpu_en) enables = enables + 1;
            if (cpu_reset) resets = resets + 1;
            if (loading && (cpu_en || cpu_reset))
                $fatal(1, "Unexpected CPU execution/reset during upload");
            if (imem_we) begin
                if (writes >= write_limit || imem_addr !== {56'd0, expected_addr} || imem_data !== expected_word)
                    $fatal(1, "IMEM write mismatch: addr=%h data=%h expected=%h/%h", imem_addr, imem_data, expected_addr, expected_word);
                writes = writes + 1;
            end
            if (tx_wr) begin
                if (tx_full || received >= response_limit || tx_data !== responses[received])
                    $fatal(1, "Unexpected TX write: index=%0d data=%h full=%b", received, tx_data, tx_full);
                received = received + 1;
            end
        end
    end

    task expect_byte(input [7:0] value);
        begin
            responses[response_limit] = value;
            response_limit = response_limit + 1;
        end
    endtask

    // Pulse at the UART_RX output boundary; never drive the buffer empty flag.
    task arrive(input [7:0] value);
        begin
            incoming = value;
            rx_done = 1;
            sent = sent + 1;
            @(negedge clk);
            rx_done = 0;
        end
    endtask

    task spaced(input [7:0] value);
        begin
            repeat (17) @(negedge clk);
            arrive(value);
        end
    endtask

    // Return on the negedge immediately before the buffer consumes this byte.
    task read_pending;
        begin
            @(negedge clk);
            while (!rx_rd) @(negedge clk);
        end
    endtask

    task settled;
        begin
            repeat (20) @(negedge clk);
            if (reads != sent || empty_reads != 0 || !rx_empty || rx_rd)
                $fatal(1, "RX consumption mismatch: sent=%0d reads=%0d empty_reads=%0d", sent, reads, empty_reads);
            if (received != response_limit || tx_full || writes != write_limit)
                $fatal(1, "Missing response/write: TX=%0d/%0d IMEM=%0d/%0d", received, response_limit, writes, write_limit);
        end
    endtask

    task upload(input [7:0] addr, input [31:0] word, input fast);
        integer b;
        begin
            loading = 1;
            expected_addr = addr;
            expected_word = word;
            write_limit = write_limit + 1;
            expect_byte(8'hAA);
            spaced(8'h02);
            if (fast) begin
                read_pending(); arrive(addr);
                for (b = 3; b >= 0; b = b - 1) begin
                    read_pending(); arrive(word[b*8 +: 8]);
                end
            end else begin
                spaced(addr);
                for (b = 3; b >= 0; b = b - 1) spaced(word[b*8 +: 8]);
            end
            settled();
            read_addr = {56'd0, addr};
            #1;
            if (instruction !== word) $fatal(1, "IMEM readback mismatch at %h", addr);
            loading = 0;
        end
    endtask

    task command(input [7:0] opcode);
        begin expect_byte(opcode); spaced(opcode); settled(); end
    endtask

    initial begin
        #200000;
        $fatal(1, "Watchdog timeout");
    end

    initial begin
        repeat (3) @(negedge clk);
        reset = 0;
        repeat (3) @(negedge clk);
        upload(8'h14, 32'h01030405, 0);
        upload(8'h28, 32'h00020301, 1);
        upload(8'h14, 32'hDDFF0400, 1); // Re-upload same address, embedded markers.
        read_addr = 64'h28;
        #1;
        if (instruction !== 32'h00020301) $fatal(1, "Other IMEM word was corrupted");
        if (replacements != 10) $fatal(1, "Replacement branch coverage: %0d", replacements);

        // Unknown command followed by STEP on its consume edge exercises IDLE cooldown.
        before_count = enables;
        expect_byte(8'h03);
        spaced(8'hFE); read_pending(); arrive(8'h03); settled();
        if (enables - before_count != 1) $fatal(1, "STEP must enable exactly one cycle");
        before_count = resets;
        command(8'h01);
        if (resets - before_count != 2 || cpu_en) $fatal(1, "RESET semantics changed");
        command(8'h04);
        before_count = enables;
        repeat (8) @(negedge clk);
        if (!cpu_en || enables - before_count != 8) $fatal(1, "RUN did not stay enabled");
        command(8'h00);
        before_count = enables;
        repeat (8) @(negedge clk);
        if (cpu_en || enables != before_count) $fatal(1, "HALT did not stop execution");

        // Exact 337-byte dump, all bytes checked including big-endian fields/registers.
        for (n = 0; n < 337; n = n + 1) begin
            if (n == 0) expect_byte(8'hDD);
            else if (n <= 8) expect_byte(n);
            else if (n >= 41 && n <= 44) expect_byte(32'h00020301 >> ((44-n)*8));
            else if (n >= 80 && n <= 335 && (n-80)%8 == 7) expect_byte((n-80)/8);
            else if (n == 336) expect_byte(8'hFF);
            else expect_byte(0);
        end
        spaced(8'h05);
        wait (received == response_limit);
        settled();
        $display("TEST PASSED: RX bytes=%0d writes=%0d replacements=%0d; commands and 337-byte dump verified", reads, writes, replacements);
        $finish;
    end
endmodule
