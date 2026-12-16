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
    integer received = 0, sent = 0, reads = 0;
    integer base, n;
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
    task upload(input [7:0] addr, input [31:0] word);
        integer j; begin
            spaced(8'h02); replace_byte(addr);
            for (j = 3; j >= 0; j = j - 1) replace_byte(word[j*8 +: 8]);
            settled();
            if (response[received-1] !== 8'hAA) $fatal(1, "IMEM ACK"); end
    endtask

    initial begin
        reset = 1;
        repeat (3) @(negedge clk);
        reset = 0;

        // Program loaded but not run: DMEM still zero-initialized.
        upload(8'd0, 32'h112230b7); // LUI x1,0x11223
        upload(8'd4, 32'h34408093); // ADDI x1,x1,0x344
        upload(8'd8, 32'h00102423); // SW x1,8(x0)
        upload(8'd12, 32'h0000000b); // HALT

        // 07 STATUS while paused: D7 01 <flags> FF, running and halted clear.
        base = received; spaced(8'h07);
        wait (received >= base + 4);
        if (received != base + 4 || response[base] !== 8'hD7 || response[base+1] !== 8'h01 ||
            response[base+3] !== 8'hFF)
            $fatal(1, "STATUS frame wrong: %h %h %h %h", response[base], response[base+1],
                   response[base+2], response[base+3]);
        if (response[base+2][0] !== 0) $fatal(1, "STATUS running bit before RUN");
        if (response[base+2][2] !== 0) $fatal(1, "STATUS halted bit before RUN");

        // 08 TELEMETRY while paused: D8 01 flags + 77 telemetry + 1024 DMEM + FF = 1105.
        base = received; spaced(8'h08);
        wait (received >= base + 1105);
        if (response[base] !== 8'hD8 || response[base+1] !== 8'h01 || response[base+1104] !== 8'hFF)
            $fatal(1, "TELEMETRY frame markers wrong len=%0d", received - base);
        if (received != base + 1105)
            $fatal(1, "TELEMETRY frame length %0d != 1105", received - base);
        // DMEM all zero: the program was never executed.
        for (n = 0; n < 1024; n = n + 1)
            if (response[base + 80 + n] !== 8'h00)
                $fatal(1, "DMEM byte %0d nonzero before run: %h", n, response[base+80+n]);

        // 05 legacy dump still exactly 337 bytes with DD/FF markers.
        base = received; spaced(8'h05);
        wait (received >= base + 337);
        if (response[base] !== 8'hDD || response[base+336] !== 8'hFF)
            $fatal(1, "Legacy dump changed");
        if (received != base + 337)
            $fatal(1, "Legacy dump length %0d != 337", received - base);

        $display("TEST PASSED: STATUS/TELEMETRY framing, 1024-byte DMEM probe, legacy dump intact");
        $finish;
    end
endmodule
