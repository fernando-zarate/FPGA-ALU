`timescale 1ns / 1ps

module PIPELINE #(
    parameter DATA_WIDTH  = 64,
    parameter INSTR_WIDTH = 32,
    parameter ADDR_WIDTH  = 64,
    parameter DMEM_BYTES  = 1024
)(
    // Reloj y Control Global provenientes de la DEBUG_UNIT
    input  wire                   clk,
    input  wire                   reset,
    input  wire                   clk_en,           // Control de paso a paso o continuo

    // Interfaz de Carga de Memoria de Instrucciones (desde DEBUG_UNIT)
    input  wire                   imem_we,          // Habilitador de escritura
    input  wire [ADDR_WIDTH-1:0]  imem_addr,        // Dirección en IMEM
    input  wire [INSTR_WIDTH-1:0] imem_data,        // Código de instrucción enviada

    // Interfaz de Lectura de Registros (para DUMP de DEBUG_UNIT)
    input  wire [4:0]            debug_reg_addr,   // Dirección de registro a consultar
    output wire [DATA_WIDTH-1:0]  debug_reg_data,   // Valor del registro consultado
    input  wire                   debug_reg_we,
    input  wire [4:0]             debug_write_addr,
    input  wire [DATA_WIDTH-1:0]   debug_write_data,

    // Estado Interno Exportado hacia DEBUG_UNIT para DUMP
    output wire [ADDR_WIDTH-1:0]  o_pc_if,          // PC en etapa IF
    output wire [ADDR_WIDTH-1:0]  o_pc_id,          // PC en etapa ID
    output wire [ADDR_WIDTH-1:0]  o_pc_ex,          // PC en etapa EX
    output wire [ADDR_WIDTH-1:0]  o_pc_mem,         // PC en etapa MEM
    output wire [ADDR_WIDTH-1:0]  o_pc_wb,          // PC en etapa WB
    output wire [INSTR_WIDTH-1:0] o_instr_id,       // Instrucción en ID
    output wire [DATA_WIDTH-1:0]  o_rdata1_ex,      // Operando A en EX
    output wire [DATA_WIDTH-1:0]  o_rdata2_ex,      // Operando B en EX
    output wire [4:0]            o_rd_ex,          // rd en EX
    output wire [DATA_WIDTH-1:0]  o_alu_res_mem,    // Resultado en MEM
    output wire [4:0]            o_rd_mem,         // rd en MEM
    output wire [DATA_WIDTH-1:0]  o_alu_res_wb,     // Resultado en WB
    output wire [4:0]            o_rd_wb,          // rd en WB
    output wire                  o_halted,        // HALT accepted and all slots empty
    output wire                  o_draining,
    output wire [615:0]          o_telemetry,
    input  wire [9:0]            debug_mem_addr,
    output wire [7:0]            debug_mem_data
);

    // --- Cables Internos de Interconexión ---
    wire [ADDR_WIDTH-1:0]  pc_curr, pc_next;
    wire [ADDR_WIDTH-1:0]  target_ex, target_mem;
    wire                  redirect_ex, misaligned_ex;
    wire                  beq_id, bne_id, jal_id, jalr_id;
    wire                  beq_ex, bne_ex, jal_ex, jalr_ex;
    wire [INSTR_WIDTH-1:0] instr_if;
    wire [INSTR_WIDTH-1:0] instr_id;
    wire [DATA_WIDTH-1:0]  rdata1_id, rdata2_id;
    wire [DATA_WIDTH-1:0]  rdata1_ex, rdata2_ex;
    wire [DATA_WIDTH-1:0]  operand1_ex, operand2_ex;
    wire [1:0]            forward_a, forward_b;
    wire [4:0]            rd_ex;
    wire [DATA_WIDTH-1:0]  alu_res_ex;
    wire                  zero_ex, zero_mem;
    wire [DATA_WIDTH-1:0]  alu_res_mem;
    wire [4:0]            rd_mem;
    wire [DATA_WIDTH-1:0]  alu_res_wb;
    wire [4:0]            rd_wb;
    wire [ADDR_WIDTH-1:0]  pc_id, pc_ex, pc_mem, pc_wb;
    wire [1:0]            alu_op_id, alu_op_ex;
    wire [2:0]            alu_func_id, alu_func_ex;
    wire                  legal_id, valid_id, valid_ex, valid_mem, valid_wb;
    wire                  upper_id, uses_rs1_id, uses_rs2_id, uses_rs1_ex, uses_rs2_ex;
    wire [4:0]            rs1_ex, rs2_ex;
    wire                  alu_src_id, alu_src_ex;
    wire                  reg_write_id, reg_write_ex, reg_write_mem, reg_write_wb;
    wire                  mem_to_reg_id, mem_to_reg_ex, mem_to_reg_mem, mem_to_reg_wb;
    wire                  mem_write_id, mem_write_ex, mem_write_mem;
    wire [2:0]            mem_func_ex, mem_func_mem;
    wire [31:0]           store_data_mem;
    wire [DATA_WIDTH-1:0] load_data_mem, load_data_wb;
    wire [DATA_WIDTH-1:0]  immediate_id, immediate_ex, write_data_wb;
    wire [DATA_WIDTH-1:0]  alu_operand_a, alu_operand_b;

    // Unused fields read x0. LUI thus adds its immediate to zero, and no
    // immediate bits can match a pending nonzero destination.
    wire [4:0] rs1_id = uses_rs1_id ? instr_id[19:15] : 5'd0;
    wire [4:0] rs2_id = uses_rs2_id ? instr_id[24:20] : 5'd0;
    wire writes_mem = valid_mem && reg_write_mem && rd_mem != 0;
    wire writes_wb  = valid_wb  && reg_write_wb  && rd_wb  != 0;
    wire stall_id, halt_id;
    reg stop_requested;

    // HALT is consumed in ID. An older redirect squashes it; otherwise the
    // accepting edge clears IF/ID and returns the debugger PC to the HALT.
    wire fetch_en = clk_en && !stop_requested && (redirect_ex || !stall_id);
    wire accept_halt = fetch_en && valid_id && halt_id && !redirect_ex;
    wire decode_valid = valid_id && legal_id && !halt_id && !redirect_ex;
    always @(posedge clk or posedge reset) begin
        if (reset)
            stop_requested <= 1'b0;
        else if (accept_halt)
            stop_requested <= 1'b1;
    end

    // Only registered state feeds completion. Older slots keep advancing on
    // RUN/STEP until the last retirement, with no extra step to signal HALT.
    assign o_halted = stop_requested && !(valid_id || valid_ex || valid_mem || valid_wb);
    assign o_draining = stop_requested && !o_halted;
    wire advance = clk_en && !o_halted;

    // WB and ID/EX sample on the same edge, before the bank update is visible.
    wire bypass_a = writes_wb && rd_wb == rs1_id;
    wire bypass_b = writes_wb && rd_wb == rs2_id;
    wire [DATA_WIDTH-1:0] operand1_id = bypass_a ? write_data_wb : rdata1_id;
    wire [DATA_WIDTH-1:0] operand2_id = bypass_b ? write_data_wb : rdata2_id;
    assign write_data_wb = mem_to_reg_wb ? load_data_wb : alu_res_wb;

    // Conexión de puertos de monitoreo para DEBUG_UNIT
    assign o_pc_if       = pc_curr;
    assign o_pc_id       = pc_id;
    assign o_pc_ex       = pc_ex;
    assign o_pc_mem      = pc_mem;
    assign o_pc_wb       = pc_wb;
    assign o_instr_id    = instr_id;
    assign o_rdata1_ex   = rdata1_ex;
    assign o_rdata2_ex   = rdata2_ex;
    assign o_rd_ex       = rd_ex;
    assign o_alu_res_mem = alu_res_mem;
    assign o_rd_mem      = rd_mem;
    assign o_alu_res_wb  = alu_res_wb;
    assign o_rd_wb       = rd_wb;

    // -------------------------------------------------------------
    // ETAPA 1: IF
    // -------------------------------------------------------------
    PC #(ADDR_WIDTH) u_pc (
        .clk(clk), .reset(reset), .clk_en(fetch_en),
        .pc_in(redirect_ex ? target_ex : (accept_halt ? pc_id : pc_next)), .pc_out(pc_curr)
    );

    ADDER_PC #(ADDR_WIDTH) u_adder_pc (
        .pc_in(pc_curr), .pc_out(pc_next)
    );

    INSTRUCTION_MEMORY #(ADDR_WIDTH, INSTR_WIDTH) u_imem (
        .clk(clk),
        .read_addr(pc_curr), .instruction(instr_if),
        .we(imem_we), .write_addr(imem_addr), .write_data(imem_data)
    );

    IF_ID #(INSTR_WIDTH, ADDR_WIDTH) u_reg_if_id (
        .clk(clk), .reset(reset), .clk_en(fetch_en),
        .valid_in(!redirect_ex && !accept_halt), .valid_out(valid_id),
        .instr_in(instr_if), .pc_in(pc_curr),
        .instr_out(instr_id), .pc_out(pc_id)
    );

    // -------------------------------------------------------------
    // ETAPA 2: ID
    // -------------------------------------------------------------
    CONTROL_UNIT u_control (
        .instruction(instr_id), .ALUOp(alu_op_id), .RegWrite(reg_write_id),
        .ALUSrc(alu_src_id), .MemtoReg(mem_to_reg_id), .MemWrite(mem_write_id),
        .beq(beq_id), .bne(bne_id), .jal(jal_id), .jalr(jalr_id),
        .alu_func(alu_func_id), .upper(upper_id), .legal(legal_id),
        .uses_rs1(uses_rs1_id), .uses_rs2(uses_rs2_id), .halt(halt_id)
    );

    IMM_GEN #(DATA_WIDTH) u_imm_gen (
        .instruction(instr_id), .upper(upper_id), .store(mem_write_id),
        .branch(beq_id || bne_id), .jal(jal_id), .immediate(immediate_id)
    );

    HAZARD_DETECTION_UNIT u_hazard (
        .consumer_valid(decode_valid), .rs1_id(rs1_id), .rs2_id(rs2_id),
        .load_ex(valid_ex && reg_write_ex && mem_to_reg_ex), .rd_ex(rd_ex),
        .stall(stall_id)
    );

    REGISTER #(DATA_WIDTH) u_regfile (
        .clk            (clk),
        .reset          (reset),
        .reg_write      (writes_wb && advance),
        .read_reg1      (rs1_id),
        .read_reg2      (rs2_id),
        .write_reg      (rd_wb),              // rd que regresa desde WB
        .write_data     (write_data_wb),      // Selected WB result
        .debug_we       (debug_reg_we && !clk_en && !stop_requested),
        .debug_write_addr(debug_write_addr),
        .debug_write_data(debug_write_data),
        .read_data1     (rdata1_id),
        .read_data2     (rdata2_id),
        .debug_reg_addr (debug_reg_addr),
        .debug_reg_data (debug_reg_data)
    );

    ID_EX #(DATA_WIDTH, ADDR_WIDTH) u_reg_id_ex (
        .clk(clk), .reset(reset), .clk_en(advance),
        .valid_in(decode_valid && !stall_id), .valid_out(valid_ex),
        .beq_in(beq_id), .bne_in(bne_id), .jal_in(jal_id), .jalr_in(jalr_id),
        .beq_out(beq_ex), .bne_out(bne_ex), .jal_out(jal_ex), .jalr_out(jalr_ex),
        .rs1_in(rs1_id), .rs1_out(rs1_ex), .rs2_in(rs2_id), .rs2_out(rs2_ex),
        .uses_rs1_in(uses_rs1_id), .uses_rs1_out(uses_rs1_ex),
        .uses_rs2_in(uses_rs2_id), .uses_rs2_out(uses_rs2_ex),
        .alu_func_in(alu_func_id), .alu_func_out(alu_func_ex),
        .read_data1_in(operand1_id), .read_data2_in(operand2_id),
        .rd_in(reg_write_id ? instr_id[11:7] : 5'd0), .pc_in(pc_id),
        .read_data1_out(rdata1_ex), .read_data2_out(rdata2_ex),
        .rd_out(rd_ex), .pc_out(pc_ex),
        .immediate_in(immediate_id), .immediate_out(immediate_ex),
        .alu_op_in(alu_op_id), .alu_op_out(alu_op_ex),
        .alu_src_in(alu_src_id), .alu_src_out(alu_src_ex),
        .reg_write_in(reg_write_id), .reg_write_out(reg_write_ex),
        .mem_write_in(mem_write_id), .mem_write_out(mem_write_ex),
        .mem_func_in(instr_id[14:12]), .mem_func_out(mem_func_ex),
        .mem_to_reg_in(mem_to_reg_id), .mem_to_reg_out(mem_to_reg_ex)
    );

    // -------------------------------------------------------------
    // ETAPA 3: EX
    // -------------------------------------------------------------
    FORWARDING_UNIT #(DATA_WIDTH) u_forwarding (
        .valid_ex(valid_ex), .uses_rs1_ex(uses_rs1_ex), .uses_rs2_ex(uses_rs2_ex),
        .rs1_ex(rs1_ex), .rs2_ex(rs2_ex), .rdata1_ex(rdata1_ex), .rdata2_ex(rdata2_ex),
        .writes_mem(writes_mem), .mem_to_reg_mem(mem_to_reg_mem),
        .rd_mem(rd_mem), .alu_res_mem(alu_res_mem),
        .writes_wb(writes_wb), .rd_wb(rd_wb), .write_data_wb(write_data_wb),
        .forward_a(forward_a), .forward_b(forward_b),
        .operand1_ex(operand1_ex), .operand2_ex(operand2_ex)
    );

    BRANCH_UNIT #(DATA_WIDTH, ADDR_WIDTH) u_branch (
        .valid(valid_ex), .beq(beq_ex), .bne(bne_ex), .jal(jal_ex), .jalr(jalr_ex),
        .pc(pc_ex), .rs1_data(operand1_ex), .rs2_data(operand2_ex), .immediate(immediate_ex),
        .target(target_ex), .redirect(redirect_ex), .misaligned(misaligned_ex)
    );

    // Use the ordinary ALU result path for links, including WB-to-ID bypass.
    wire jump_ex = jal_ex || jalr_ex;
    assign alu_operand_a = jump_ex ? pc_ex : operand1_ex;
    assign alu_operand_b = jump_ex ? 64'd4 : (alu_src_ex ? immediate_ex : operand2_ex);

    ALU #(DATA_WIDTH) u_alu (
        .a(alu_operand_a), .b(alu_operand_b), .alu_op(alu_op_ex), .alu_func(alu_func_ex),
        .alu_result(alu_res_ex), .zero(zero_ex)
    );

    EX_MEM #(DATA_WIDTH, ADDR_WIDTH) u_reg_ex_mem (
        .clk(clk), .reset(reset), .clk_en(advance),
        .valid_in(valid_ex && !misaligned_ex), .valid_out(valid_mem),
        .zero_in(zero_ex), .alu_result_in(alu_res_ex),
        .rd_in(misaligned_ex ? 5'd0 : rd_ex), .pc_in(pc_ex),
        .zero_out(zero_mem), .alu_result_out(alu_res_mem),
        .rd_out(rd_mem), .pc_out(pc_mem),
        .reg_write_in(reg_write_ex && !misaligned_ex), .reg_write_out(reg_write_mem),
        .mem_write_in(mem_write_ex), .mem_write_out(mem_write_mem),
        .mem_func_in(mem_func_ex), .mem_func_out(mem_func_mem),
        .store_data_in(operand2_ex[31:0]), .store_data_out(store_data_mem),
        .target_in(target_ex), .target_out(target_mem),
        .mem_to_reg_in(mem_to_reg_ex), .mem_to_reg_out(mem_to_reg_mem)
    );

    // -------------------------------------------------------------
    // ETAPA 4: MEM
    // -------------------------------------------------------------
    DATA_MEMORY #(.DATA_WIDTH(DATA_WIDTH), .BYTES(DMEM_BYTES)) u_dmem (
        .clk(clk), .write_en(advance && valid_mem && mem_write_mem && !reset),
        .address(alu_res_mem), .funct3(mem_func_mem),
        .write_data(store_data_mem), .read_data(load_data_mem),
        .debug_addr(debug_mem_addr), .debug_data(debug_mem_data)
    );

    MEM_WB #(DATA_WIDTH, ADDR_WIDTH) u_reg_mem_wb (
        .clk(clk), .reset(reset), .clk_en(advance),
        .valid_in(valid_mem), .valid_out(valid_wb),
        .alu_result_in(alu_res_mem), .rd_in(rd_mem), .pc_in(pc_mem),
        .alu_result_out(alu_res_wb), .rd_out(rd_wb), .pc_out(pc_wb),
        .reg_write_in(reg_write_mem), .reg_write_out(reg_write_wb),
        .load_data_in(load_data_mem), .load_data_out(load_data_wb),
        .mem_to_reg_in(mem_to_reg_mem), .mem_to_reg_out(mem_to_reg_wb)
    );

    // Count enabled edges, not wall time or operands. WB -> ID only counts
    // when the consumer will actually enter EX (not stalled or squashed).
    wire wb_id_a = decode_valid && !stall_id && bypass_a;
    wire wb_id_b = decode_valid && !stall_id && bypass_b;
    reg [31:0] cycles, stalls, flushes, forwards;
    always @(posedge clk or posedge reset) begin
        if (reset) begin
            cycles <= 0;
            stalls <= 0;
            flushes <= 0;
            forwards <= 0;
        end else if (advance) begin
            cycles <= cycles + 1'b1;
            if (stall_id) stalls <= stalls + 1'b1;
            if (redirect_ex) flushes <= flushes + 1'b1;
            if (forward_a != 0 || forward_b != 0 || wb_id_a || wb_id_b)
                forwards <= forwards + 1'b1;
        end
    end

    // CMD 08 v1, bytes 3..79 in wire order (MSB first). IF is a fetch
    // candidate until HALT acceptance. A redirect flushes both younger slots.
    // Controls describe the pending edge; qualify stage data with valid bits.
    assign o_telemetry = {
        3'b0, valid_wb, valid_mem, valid_ex, valid_id, !stop_requested, // 3
        5'b0, misaligned_ex, redirect_ex, stall_id,                   // 4
        2'b0, wb_id_b, wb_id_a, forward_b, forward_a,                 // 5
        uses_rs2_ex, uses_rs1_ex, alu_src_ex, alu_func_ex, alu_op_ex, // 6
        zero_mem, jalr_ex, jal_ex, bne_ex, beq_ex, mem_write_ex, mem_to_reg_ex, reg_write_ex,
        5'b0, mem_func_ex,                                           // 8
        2'b0, mem_func_mem, mem_write_mem, mem_to_reg_mem, reg_write_mem,
        5'b0, writes_wb, mem_to_reg_wb, reg_write_wb,                 // 10
        3'b0, rs1_ex, 3'b0, rs2_ex,                                  // 11..12
        4'b0, uses_rs2_id, uses_rs1_id, halt_id, legal_id,            // 13
        2'b0, alu_src_id, alu_func_id, alu_op_id,                     // 14
        upper_id, jalr_id, jal_id, bne_id, beq_id, mem_write_id, mem_to_reg_id, reg_write_id,
        cycles, stalls, flushes, forwards,                            // 16..31
        target_mem, operand1_ex, operand2_ex, load_data_mem, write_data_wb, // 32..71
        store_data_mem, instr_if                                     // 72..79
    };
endmodule
