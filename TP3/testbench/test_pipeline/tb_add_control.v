`timescale 1ns / 1ps

module tb_add_control;
    reg clk = 0;
    always #5 clk = ~clk;
    reg reset = 1, clk_en = 0, stage_en = 0;
    reg [31:0] instruction = 0;
    wire [1:0] alu_op;
    wire reg_write, alu_src, mem_to_reg;
    reg [4:0] controls_in = 0;
    wire [4:0] controls_ex;
    wire [1:0] controls_mem, controls_wb;
    wire valid_ex, valid_mem, valid_wb;
    reg [63:0] imem_addr = 0;
    reg [31:0] imem_data = 0;
    reg imem_we = 0;
    reg [4:0] debug_reg_addr = 0;
    wire [63:0] debug_reg_data;
    reg [4:0] expected_ex = 0;
    reg [1:0] expected_mem = 0, expected_wb = 0;
    integer i, writes = 0;

    CONTROL_UNIT decoder (.instruction(instruction), .ALUOp(alu_op),
        .RegWrite(reg_write), .ALUSrc(alu_src), .MemtoReg(mem_to_reg));
    ID_EX id_ex (.clk(clk), .reset(reset), .clk_en(stage_en),
        .valid_in(1'b1), .valid_out(valid_ex), .alu_func_in(3'b0),
        .beq_in(1'b0), .bne_in(1'b0), .jal_in(1'b0), .jalr_in(1'b0),
        .mem_write_in(1'b0), .mem_func_in(3'b0),
        .rs1_in(5'd0), .rs2_in(5'd0), .uses_rs1_in(1'b0), .uses_rs2_in(1'b0),
        .read_data1_in(64'd0), .read_data2_in(64'd0), .rd_in(5'd0), .pc_in(64'd0),
        .immediate_in(64'd0), .alu_op_in(controls_in[4:3]),
        .alu_src_in(controls_in[2]), .reg_write_in(controls_in[1]),
        .mem_to_reg_in(controls_in[0]), .alu_op_out(controls_ex[4:3]),
        .alu_src_out(controls_ex[2]), .reg_write_out(controls_ex[1]),
        .mem_to_reg_out(controls_ex[0]));
    EX_MEM ex_mem (.clk(clk), .reset(reset), .clk_en(stage_en),
        .valid_in(valid_ex), .valid_out(valid_mem),
        .mem_write_in(1'b0), .mem_func_in(3'b0), .store_data_in(32'b0),
        .zero_in(1'b0), .alu_result_in(64'd0), .rd_in(5'd0), .pc_in(64'd0),
        .target_in(64'd0),
        .reg_write_in(controls_ex[1]), .mem_to_reg_in(controls_ex[0]),
        .reg_write_out(controls_mem[1]), .mem_to_reg_out(controls_mem[0]));
    MEM_WB mem_wb (.clk(clk), .reset(reset), .clk_en(stage_en),
        .valid_in(valid_mem), .valid_out(valid_wb), .load_data_in(64'b0),
        .alu_result_in(64'd0), .rd_in(5'd0), .pc_in(64'd0),
        .reg_write_in(controls_mem[1]), .mem_to_reg_in(controls_mem[0]),
        .reg_write_out(controls_wb[1]), .mem_to_reg_out(controls_wb[0]));
    PIPELINE dut (.clk(clk), .reset(reset), .clk_en(clk_en),
        .debug_mem_addr(10'b0),
        .imem_we(imem_we), .imem_addr(imem_addr), .imem_data(imem_data),
        .debug_reg_we(1'b0), .debug_write_addr(5'd0), .debug_write_data(64'd0),
        .debug_reg_addr(debug_reg_addr), .debug_reg_data(debug_reg_data));

    // Check control latency on every edge, including disabled cycles and reset.
    always @(posedge clk) begin
        if (reset) begin
            expected_ex = 0;
            expected_mem = 0;
            expected_wb = 0;
        end else if (stage_en) begin
            expected_wb = expected_mem;
            expected_mem = expected_ex[1:0];
            expected_ex = controls_in;
        end
        if (!reset && dut.u_regfile.reg_write) begin
            writes = writes + 1;
            if (dut.rd_wb !== 5'd3 && dut.rd_wb !== 5'd7)
                $fatal(1, "Unsupported instruction enabled writeback: rd=%d", dut.rd_wb);
        end
        #1;
        if ({controls_ex, controls_mem, controls_wb} !==
            {expected_ex, expected_mem, expected_wb})
            $fatal(1, "Control register latency/enable/reset mismatch");
    end

    task decode;
        input [31:0] instr;
        input [4:0] expected;
        begin
            instruction = instr;
            #1;
            if ({alu_op, reg_write, alu_src, mem_to_reg} !== expected)
                $fatal(1, "Decode failed for %h", instr);
        end
    endtask
    task tick;
        begin @(posedge clk); #2; end
    endtask
    task check_register;
        input [4:0] addr;
        input [63:0] expected;
        begin
            debug_reg_addr = addr;
            #1;
            if (debug_reg_data !== expected)
                $fatal(1, "x%0d = %h, expected %h", addr, debug_reg_data, expected);
        end
    endtask

    initial begin
        #2;
        decode(32'h002081b3, 5'b10100); // ADD x3,x1,x2
        decode(32'h00000033, 5'b10100); // ADD x0,x0,x0 is valid, x0 stays zero
        decode(32'h40208233, 5'b11100); // SUB
        decode(32'h0020c2b3, 5'b10100); // XOR
        decode(32'h02208233, 5'b00000); // MUL
        decode(32'h0020823b, 5'b00000); // ADDW, not ADD
        decode(32'h00108213, 5'b10110); // ADDI
        decode(32'h43f0d213, 5'b11110); // SRAI x4,x1,63
        decode(32'h80000237, 5'b10110); // LUI
        decode(32'h4020c2b3, 5'b00000); // Reserved R funct7/funct3
        decode(32'h40209313, 5'b00000); // Reserved SLLI funct6
        decode(32'h8020d313, 5'b00000); // Reserved right shift funct6
        decode(32'h00003083, 5'b00000); // LD
        decode(32'h00103023, 5'b00000); // SD
        decode(32'h00000000, 5'b00000); // Reset bubble
        decode(32'h00000013, 5'b10110); // NOP (ADDI x0,x0,0)
        decode(32'hxxxxxxxx, 5'b00000); // Uninitialized IMEM must not write
        // Exercise all control bits independently of the decoder.
        @(negedge clk); reset = 0; stage_en = 1; controls_in = 5'b10111;
        tick;
        @(negedge clk); controls_in = 5'b01010;
        tick;
        @(negedge clk); stage_en = 0; controls_in = 0;
        repeat (3) tick;
        @(negedge clk); stage_en = 1;
        repeat (4) tick;
        @(negedge clk); controls_in = 5'b11111;
        repeat (3) tick;
        @(negedge clk); stage_en = 0;
        #1 reset = 1; #1;
        if ({controls_ex, controls_mem, controls_wb, valid_ex, valid_mem, valid_wb} !== 12'b0)
            $fatal(1, "Asynchronous reset failed while disabled");
        tick;
        @(negedge clk); reset = 0;

        // Initialize all instruction slots through the loader interface.
        for (i = 0; i < 64; i = i + 1) begin
            imem_we = 1; imem_addr = i * 4; imem_data = 0;
            case (i)
                0: imem_data = 32'h002081b3; // ADD x3,x1,x2 => 40
                1: imem_data = 32'h02208233; // MUL x4,x1,x2 must not write
                2: imem_data = 32'h4020c2b3; // Reserved R targeting x5
                3: imem_data = 32'h40209313; // Reserved SLLI targeting x6
                4: imem_data = 32'h008483b3; // Independent ADD x7,x9,x8 => 0 (wrap)
                5: imem_data = 32'h00208033; // ADD x0,x1,x2 must preserve x0
                6: imem_data = 32'h00003503; // LD x10,0(x0) must not write
            endcase
            tick;
            @(negedge clk);
        end
        imem_we = 0;
        dut.u_regfile.registers[1] = 15;
        dut.u_regfile.registers[2] = 25;
        dut.u_regfile.registers[4] = 104;
        dut.u_regfile.registers[5] = 105;
        dut.u_regfile.registers[6] = 106;
        dut.u_regfile.registers[8] = 64'hffffffffffffffff;
        dut.u_regfile.registers[9] = 1;
        dut.u_regfile.registers[10] = 110;
        clk_en = 1;
        tick; // IF/ID
        if (dut.reg_write_id !== 1 || dut.reg_write_ex !== 0)
            $fatal(1, "Decode/bubble timing failed");
        tick; // ID/EX
        if (dut.alu_op_ex !== 2'b10 || dut.alu_res_ex !== 40)
            $fatal(1, "EX ADD operation failed");
        tick; // EX/MEM
        tick; // MEM/WB, not yet written to register bank
        check_register(3, 0);
        @(negedge clk); clk_en = 0;
        repeat (3) tick;
        check_register(3, 0);
        if (dut.reg_write_wb !== 1 || writes !== 0)
            $fatal(1, "Stall changed WB controls or committed a write");
        @(negedge clk); clk_en = 1;
        tick;
        check_register(3, 40);
        repeat (8) tick;
        check_register(0, 0);
        check_register(4, 104);
        check_register(5, 105);
        check_register(6, 106);
        check_register(7, 0);
        check_register(10, 110);
        if (writes !== 2) $fatal(1, "Expected only two nonzero ADD writes, got %0d", writes);
        @(negedge clk); clk_en = 0; reset = 1;
        #1;
        if ({dut.reg_write_ex, dut.reg_write_mem, dut.reg_write_wb} !== 3'b0)
            $fatal(1, "Reset left a pending write");
        tick;
        @(negedge clk); reset = 0;
        repeat (2) tick;
        check_register(3, 0);
        // Isolate mux selection from decoding.
        force dut.rdata1_ex = 64'd15;
        force dut.rdata2_ex = 64'd25;
        force dut.immediate_ex = 64'd9;
        force dut.alu_op_ex = 2'b10;
        force dut.alu_func_ex = 3'b000;
        force dut.alu_src_ex = 1'b0;
        #1;
        if (dut.alu_res_ex !== 40) $fatal(1, "Register operand mux failed");
        force dut.alu_src_ex = 1'b1;
        #1;
        if (dut.alu_res_ex !== 24) $fatal(1, "Immediate operand mux failed");
        force dut.alu_op_ex = 2'b00;
        #1;
        if (dut.alu_res_ex !== 0 || dut.zero_ex !== 1)
            $fatal(1, "Inactive ALU control ignored");
        force dut.alu_res_wb = 64'd40;
        force dut.valid_wb = 1'b1;
        force dut.reg_write_wb = 1'b1;
        force dut.rd_wb = 5'd1;
        force dut.rs1_id = 5'd1;
        force dut.rdata1_id = 64'd7;
        force dut.valid_ex = 1'b1;
        force dut.rs1_ex = 5'd1;
        force dut.uses_rs1_ex = 1'b1;
        force dut.mem_to_reg_wb = 1'b0;
        #1;
        if (dut.u_regfile.write_data !== 40 || dut.operand1_id !== 40 || dut.operand1_ex !== 40)
            $fatal(1, "ALU WB mux or bypass failed");
        force dut.mem_to_reg_wb = 1'b1;
        force dut.load_data_wb = 64'd73;
        #1;
        if (dut.u_regfile.write_data !== 73 || dut.operand1_id !== 73 || dut.operand1_ex !== 73)
            $fatal(1, "WB mux select ignored by register bank or bypass");
        // A younger address is not data, and the older WB value is stale.
        force dut.valid_mem = 1'b1;
        force dut.reg_write_mem = 1'b1;
        force dut.rd_mem = 5'd1;
        force dut.alu_res_mem = 64'd99;
        force dut.mem_to_reg_mem = 1'b1;
        #1;
        if (dut.operand1_ex !== 15) $fatal(1, "Forwarded address or stale WB data");
        force dut.mem_to_reg_mem = 1'b0;
        force dut.valid_mem = 1'b0;
        #1;
        if (dut.operand1_ex !== 73) $fatal(1, "Invalid MEM masked WB");
        force dut.valid_mem = 1'b1;
        force dut.reg_write_mem = 1'b0;
        #1;
        if (dut.operand1_ex !== 73) $fatal(1, "Non-writing MEM masked WB");
        force dut.uses_rs1_ex = 1'b0;
        #1;
        if (dut.operand1_ex !== 15) $fatal(1, "Forwarded to unused source");
        force dut.uses_rs1_ex = 1'b1;
        force dut.valid_wb = 1'b0;
        #1;
        if (dut.operand1_id !== 7 || dut.operand1_ex !== 15) $fatal(1, "Invalid WB bypassed");
        release dut.mem_to_reg_mem;
        release dut.alu_res_mem;
        release dut.rd_mem;
        release dut.reg_write_mem;
        release dut.valid_mem;
        release dut.uses_rs1_ex;
        release dut.rs1_ex;
        release dut.valid_ex;
        release dut.rdata1_id;
        release dut.rs1_id;
        release dut.rd_wb;
        release dut.reg_write_wb;
        release dut.valid_wb;
        release dut.rdata1_ex;
        release dut.rdata2_ex;
        release dut.immediate_ex;
        release dut.alu_op_ex;
        release dut.alu_func_ex;
        release dut.alu_src_ex;
        release dut.alu_res_wb;
        release dut.load_data_wb;
        release dut.mem_to_reg_wb;
        $display("PASS: ADD decode, control latency/stall/reset, and pipeline writeback");
        $finish;
    end
endmodule
