`timescale 1ns / 1ps

module tb_control_flow;
    reg clk = 0, reset = 1, clk_en = 0, imem_we = 0;
    always #5 clk = ~clk;
    reg [63:0] imem_addr;
    reg [31:0] imem_data, image [0:63];
    reg [4:0] debug_addr;
    wire [63:0] debug_data;
    PIPELINE dut (
        .debug_mem_addr(10'b0),
        .clk(clk), .reset(reset), .clk_en(clk_en),
        .imem_we(imem_we), .imem_addr(imem_addr), .imem_data(imem_data),
        .debug_reg_we(1'b0), .debug_write_addr(5'd0), .debug_write_data(64'd0),
        .debug_reg_addr(debug_addr), .debug_reg_data(debug_data)
    );

    function [31:0] branch;
        input [2:0] f;
        input [4:0] a, b;
        input [12:0] offset;
        branch = {offset[12],offset[10:5],b,a,f,offset[4:1],offset[11],7'h63};
    endfunction
    function [31:0] jal;
        input [4:0] rd;
        input [20:0] offset;
        jal = {offset[20],offset[10:1],offset[11],offset[19:12],rd,7'h6f};
    endfunction
    function [31:0] jalr;
        input [4:0] rd, base;
        input [11:0] offset;
        jalr = {offset,base,3'b000,rd,7'h67};
    endfunction
    function [31:0] addi;
        input [4:0] rd, base;
        input [11:0] imm;
        addi = {imm,base,3'b000,rd,7'h13};
    endfunction
    function [31:0] lw;
        input [4:0] rd;
        input [11:0] offset;
        lw = {offset,5'd0,3'b010,rd,7'h03};
    endfunction

    integer redirects = 0, stalls = 0, stores = 0, i;
    always @(posedge clk) if (!reset) begin
        if (dut.u_regfile.reg_write && (!clk_en || dut.rd_wb == 0 || dut.rd_wb == 31))
            $fatal(1, "Unexpected register write x%0d at %h", dut.rd_wb, dut.pc_wb);
        if (dut.u_dmem.write_en) begin
            if (!clk_en || (dut.pc_mem != 56 && dut.pc_mem != 164))
                $fatal(1, "Unexpected store at %h", dut.pc_mem);
            stores = stores + 1;
        end
        if ((dut.beq_ex || dut.bne_ex) && (dut.rd_ex != 0 || dut.reg_write_ex || dut.mem_write_ex))
            $fatal(1, "Branch has side effects");
    end

    task tick;
        begin @(posedge clk); #2; end
    endtask
    task clear_image;
        begin
            for (i = 0; i < 64; i = i + 1) image[i] = 0;
        end
    endtask
    task check_reg;
        input [4:0] rd;
        input [63:0] value;
        begin
            debug_addr = rd;
            #1;
            if (debug_data !== value) $fatal(1, "x%0d=%h, expected %h", rd, debug_data, value);
        end
    endtask
    task next_ex;
        input [63:0] pc;
        begin
            tick;
            if (dut.valid_ex !== 1 || dut.pc_ex !== pc)
                $fatal(1, "EX expected PC=%h, got %h valid=%b", pc, dut.pc_ex, dut.valid_ex);
        end
    endtask
    task start;
        begin
            reset = 1;
            clk_en = 0;
            imem_we = 1;
            for (i = 0; i < 64; i = i + 1) begin
                imem_addr = i*4;
                imem_data = image[i];
                tick;
            end
            imem_we = 0;
            reset = 0;
            clk_en = 1;
            tick;
            next_ex(0);
        end
    endtask
    task drain;
        begin
            repeat (3) tick;
            clk_en = 0;
        end
    endtask

    // Called with the redirecting instruction in EX. Check both empty slots
    // and require the target to reach EX on exactly the third enabled edge.
    task redirect_to;
        input [63:0] dest;
        reg [63:0] origin;
        begin
            origin = dut.pc_ex;
            if (dut.redirect_ex !== 1 || dut.target_ex !== dest)
                $fatal(1, "Expected redirect %h -> %h, got %h", origin, dest, dut.target_ex);
            tick;
            if (dut.pc_curr !== dest || {dut.valid_id,dut.valid_ex,dut.valid_mem} !== 3'b001 ||
                dut.pc_mem !== origin || dut.o_instr_id !== 0 || dut.o_rd_ex !== 0)
                $fatal(1, "Incorrect flush at %h", origin);
            tick;
            if ({dut.valid_id,dut.valid_ex,dut.valid_mem,dut.valid_wb} !== 4'b1001 ||
                dut.pc_id !== dest || dut.pc_wb !== origin)
                $fatal(1, "Incorrect refill at %h", dest);
            next_ex(dest);
            if (dut.valid_wb !== 0 || dut.valid_mem !== 0)
                $fatal(1, "Wrong-path instruction reached MEM or WB");
            redirects = redirects + 1;
        end
    endtask
    task after_load;
        input [63:0] pc;
        begin
            if (dut.stall_id !== 1 || dut.pc_id !== pc) $fatal(1, "Missing stall at %h", pc);
            tick;
            if (dut.valid_ex !== 0 || dut.stall_id !== 0 || dut.pc_id !== pc || dut.pc_curr !== pc+4)
                $fatal(1, "Expected a single bubble before %h", pc);
            next_ex(pc);
            stalls = stalls + 1;
        end
    endtask

    initial begin
        clear_image;
        image[0]  = addi(1,0,1);
        image[1]  = 32'h02009113;            // SLLI x2,x1,32
        image[2]  = branch(0,2,0,12);        // BEQ untaken: high bits differ
        image[3]  = branch(1,2,0,12);        // BNE taken with WB operand
        image[4]  = addi(31,0,1);
        image[5]  = 32'h00102223;            // wrong-path SW x1,4(x0)
        image[6]  = addi(3,0,3);
        image[7]  = addi(3,3,-1);
        image[8]  = branch(1,3,0,-4);        // two backward redirects, then fall through
        image[9]  = addi(4,0,1);
        image[10] = addi(5,0,1);
        image[11] = branch(0,4,5,12);        // WB and MEM operands
        image[12] = jal(31,0);               // wrong-path redirect
        image[13] = addi(31,0,2);
        image[14] = 32'h00102023;            // older SW x1,0(x0) must commit
        image[15] = jal(6,12);
        image[16] = 32'h00002023;            // wrong-path SW x0,0(x0)
        image[17] = jal(31,0);
        image[18] = addi(7,6,3);             // link via WB-to-ID
        image[19] = lw(8,0);
        image[20] = branch(0,8,1,12);
        image[21] = addi(31,0,3);
        image[22] = jal(31,0);
        image[23] = lw(9,0);
        image[24] = branch(1,0,9,12);
        image[25] = 32'h00002023;
        image[26] = jal(31,0);
        image[27] = lw(10,0);
        image[28] = branch(1,10,1,12);       // one load stall, no flush
        image[29] = lw(12,0);
        image[30] = jal(0,12);               // immediate aliases x12, no stall
        image[31] = jal(31,0);
        image[32] = addi(31,0,4);
        image[33] = lw(11,4);
        image[34] = addi(13,0,157);
        image[35] = jalr(13,13,-1);          // forwarded odd base, rd=rs1
        image[36] = addi(31,0,5);
        image[37] = jal(31,0);
        image[39] = addi(14,13,5);
        image[40] = addi(15,0,189);
        image[41] = 32'h00f02423;            // SW x15,8(x0)
        image[42] = lw(16,8);
        image[43] = jalr(17,16,0);           // 189 -> 188
        image[44] = jal(31,0);
        image[45] = addi(31,0,6);
        image[47] = addi(18,17,1);
        image[48] = addi(19,0,216);
        image[49] = lw(5,0);
        image[50] = jalr(20,19,5);           // immediate aliases x5; 221 -> 220
        image[55] = addi(21,20,1);

        start;
        next_ex(4); next_ex(8); next_ex(12);
        redirect_to(24);
        next_ex(28); next_ex(32);
        repeat (2) begin redirect_to(28); next_ex(32); end
        next_ex(36); next_ex(40); next_ex(44);
        redirect_to(56);
        next_ex(60);
        clk_en = 0;
        repeat (3) begin
            tick;
            if (dut.redirect_ex !== 1 || dut.pc_curr !== 68 || dut.pc_id !== 64 ||
                dut.pc_ex !== 60 || dut.pc_mem !== 56 || dut.valid_id !== 1 || stores != 0)
                $fatal(1, "Paused redirect advanced or flushed early");
        end
        clk_en = 1;
        redirect_to(72);
        if (stores != 1) $fatal(1, "Older store lost or duplicated");
        next_ex(76); after_load(80); redirect_to(92);
        after_load(96); redirect_to(108);
        after_load(112); next_ex(116); next_ex(120); redirect_to(132);
        next_ex(136); next_ex(140); redirect_to(156);
        next_ex(160); next_ex(164); next_ex(168); after_load(172); redirect_to(188);
        next_ex(192); next_ex(196); next_ex(200); redirect_to(220);
        drain;
        if (stores != 2) $fatal(1, "Unexpected store count");
        check_reg(0,0); check_reg(3,0); check_reg(6,64); check_reg(7,67);
        check_reg(8,1); check_reg(11,0); check_reg(13,144); check_reg(14,149);
        check_reg(17,176); check_reg(18,177); check_reg(20,204); check_reg(21,205);
        check_reg(31,0);

        // IMEM aliases every 256 bytes. Compare full PCs and links, not just indices.
        clear_image;
        image[0]  = jal(1,21'h5a814);
        image[1]  = addi(5,5,8);             // return address
        image[2]  = jal(0,120);
        image[5]  = addi(2,1,1);
        image[6]  = jal(3,-21'h6b7ec);
        image[11] = addi(4,3,1);
        image[12] = branch(0,0,0,13'h814);
        image[17] = branch(1,1,0,-13'h6ec);
        image[22] = jal(7,16);
        image[26] = addi(8,7,1);
        image[27] = jalr(0,1,0);             // return without link
        image[32] = addi(6,0,9);
        start;
        redirect_to(64'h5a814); next_ex(64'h5a818);
        redirect_to(-64'h10fd4); next_ex(-64'h10fd0);
        redirect_to(-64'h107bc); redirect_to(-64'h10ea8);
        redirect_to(-64'h10e98); next_ex(-64'h10e94);
        redirect_to(4); next_ex(8); redirect_to(128);
        drain;
        check_reg(1,4); check_reg(2,5); check_reg(3,64'h5a81c); check_reg(4,64'h5a81d);
        check_reg(5,8); check_reg(6,9); check_reg(7,-64'h10ea4); check_reg(8,-64'h10ea3);

        clear_image;
        image[0] = addi(1,0,7);
        image[1] = jal(1,10);                // target 14
        image[2] = jalr(1,1,-4);             // target 3 -> 2, still misaligned
        image[3] = branch(0,1,1,6);
        image[4] = branch(1,1,0,2);
        image[5] = branch(1,1,1,2);          // untaken, alignment irrelevant
        for (i = 2; i <= 7; i = i+1) image[4+i] = branch(i,1,0,12);
        for (i = 1; i <= 7; i = i+1) image[11+i] = jalr(31,1,1) | (i << 12);
        image[19] = addi(2,1,1);
        start;
        for (i = 1; i <= 5; i = i+1) begin
            next_ex(i*4);
            if (dut.redirect_ex !== 0 || dut.misaligned_ex !== (i != 5))
                $fatal(1, "Alignment policy at PC %0d", i*4);
            if (i > 1 && dut.valid_mem !== 0) $fatal(1, "Misaligned transfer survived EX");
        end
        repeat (13) begin
            tick;
            if (dut.valid_ex !== 0 || dut.redirect_ex !== 0)
                $fatal(1, "Unsupported control encoding issued");
        end
        next_ex(76);
        drain;
        check_reg(1,7); check_reg(2,8);

        clear_image;
        image[0] = jal(1,16);
        start;
        clk_en = 0;
        reset = 1;
        #1;
        if (dut.pc_curr !== 0 || dut.redirect_ex !== 0 ||
            {dut.valid_id,dut.valid_ex,dut.valid_mem,dut.valid_wb} !== 0)
            $fatal(1, "Reset did not cancel pending redirect");
        reset = 0;
        tick;
        check_reg(1,0);
        $display("TEST PASSED: %0d EX redirects, %0d load-use stalls, flush, links, alignment and reset", redirects, stalls);
        $finish;
    end
endmodule
