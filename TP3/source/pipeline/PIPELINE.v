`timescale 1ns / 1ps

module PIPELINE #(
    parameter DATA_WIDTH  = 64,
    parameter INSTR_WIDTH = 32,
    parameter ADDR_WIDTH  = 64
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
    input  wire [4:0]             debug_reg_addr,   // Dirección de registro a consultar
    output wire [DATA_WIDTH-1:0]  debug_reg_data,   // Valor del registro consultado
    input  wire                   debug_reg_we,
    input  wire [4:0]             debug_write_addr,
    input  wire [DATA_WIDTH-1:0]  debug_write_data,

    // Estado Interno Exportado hacia DEBUG_UNIT para DUMP
    output wire [ADDR_WIDTH-1:0]  o_pc_if,          // PC en etapa IF
    output wire [ADDR_WIDTH-1:0]  o_pc_id,          // PC en etapa ID
    output wire [ADDR_WIDTH-1:0]  o_pc_ex,          // PC en etapa EX
    output wire [ADDR_WIDTH-1:0]  o_pc_mem,         // PC en etapa MEM
    output wire [ADDR_WIDTH-1:0]  o_pc_wb,          // PC en etapa WB
    output wire [INSTR_WIDTH-1:0] o_instr_id,       // Instrucción en ID
    output wire [DATA_WIDTH-1:0]  o_rdata1_ex,      // Operando A en EX
    output wire [DATA_WIDTH-1:0]  o_rdata2_ex,      // Operando B en EX
    output wire [4:0]             o_rd_ex,          // rd en EX
    output wire [DATA_WIDTH-1:0]  o_alu_res_mem,    // Resultado en MEM
    output wire [4:0]             o_rd_mem,         // rd en MEM
    output wire [DATA_WIDTH-1:0]  o_alu_res_wb,     // Resultado en WB
    output wire [4:0]             o_rd_wb           // rd en WB
);

    // --- Cables Internos de Interconexión ---
    wire [ADDR_WIDTH-1:0]  pc_curr, pc_next;
    wire [INSTR_WIDTH-1:0] instr_if, instr_id;
    wire [DATA_WIDTH-1:0]  rdata1_id, rdata2_id;
    wire [DATA_WIDTH-1:0]  rdata1_ex, rdata2_ex;
    wire [4:0]             rd_ex, rd_mem, rd_wb;
    wire [DATA_WIDTH-1:0]  alu_res_ex, alu_res_mem, alu_res_wb;
    wire                   zero_ex, zero_mem;
    wire [ADDR_WIDTH-1:0]  pc_id, pc_ex, pc_mem, pc_wb;
    wire [3:0]             alu_op_id, alu_op_ex;
    wire                   alu_src_id, alu_src_ex;
    wire                   reg_write_id, reg_write_ex, reg_write_mem, reg_write_wb;
    wire                   mem_to_reg_id, mem_to_reg_ex, mem_to_reg_mem, mem_to_reg_wb;
    wire                   mem_read_id, mem_read_ex, mem_read_mem;
    wire                   mem_write_id, mem_write_ex, mem_write_mem;
    wire [2:0]             mem_op_id, mem_op_ex, mem_op_mem;
    wire [1:0]             imm_sel_id;
    wire [DATA_WIDTH-1:0]  immediate_id, immediate_ex, alu_operand_b;
    wire [DATA_WIDTH-1:0]  mem_write_data_mem, mem_read_data_mem, mem_read_data_wb, write_data_wb;

    // Generación de inmediato según formato: 00=Tipo I, 01=Tipo U (LUI), 10=Tipo S (Store)
    assign immediate_id = (imm_sel_id == 2'b01) ? {{(DATA_WIDTH-32){instr_id[31]}}, instr_id[31:12], 12'b0} :
                          (imm_sel_id == 2'b10) ? {{(DATA_WIDTH-12){instr_id[31]}}, instr_id[31:25], instr_id[11:7]} :
                                                  {{(DATA_WIDTH-12){instr_id[31]}}, instr_id[31:20]};

    assign alu_operand_b = alu_src_ex ? immediate_ex : rdata2_ex;

    // Multiplexor de Write-Back: selecciona dato de memoria (Load) o resultado ALU
    assign write_data_wb = mem_to_reg_wb ? mem_read_data_wb : alu_res_wb;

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
        .clk(clk), .reset(reset), .clk_en(clk_en), .pc_in(pc_next), .pc_out(pc_curr)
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
        .clk(clk), .reset(reset), .clk_en(clk_en),
        .instr_in(instr_if), .pc_in(pc_curr),
        .instr_out(instr_id), .pc_out(pc_id)
    );

    // -------------------------------------------------------------
    // ETAPA 2: ID
    // -------------------------------------------------------------
    CONTROL_UNIT u_control (
        .instruction(instr_id), .ALUOp(alu_op_id), .RegWrite(reg_write_id),
        .ALUSrc(alu_src_id), .MemtoReg(mem_to_reg_id), .ImmSel(imm_sel_id),
        .MemRead(mem_read_id), .MemWrite(mem_write_id), .MemOp(mem_op_id)
    );

    REGISTER #(DATA_WIDTH) u_regfile (
        .clk             (clk),
        .reset           (reset),
        .reg_write       (reg_write_wb && clk_en), // Commit solo en ciclos habilitados
        .read_reg1       (instr_id[19:15]),        // Extrae rs1
        .read_reg2       (instr_id[24:20]),        // Extrae rs2
        .write_reg       (rd_wb),                  // rd que regresa desde WB
        .write_data      (write_data_wb),          // Dato seleccionado en WB
        .debug_we        (debug_reg_we && !clk_en),// Depuración solo con CPU pausada
        .debug_write_addr(debug_write_addr),
        .debug_write_data(debug_write_data),
        .read_data1      (rdata1_id),
        .read_data2      (rdata2_id),
        .debug_reg_addr  (debug_reg_addr),
        .debug_reg_data  (debug_reg_data)
    );

    ID_EX #(DATA_WIDTH, ADDR_WIDTH) u_reg_id_ex (
        .clk(clk), .reset(reset), .clk_en(clk_en),
        .read_data1_in(rdata1_id), .read_data2_in(rdata2_id),
        .rd_in(instr_id[11:7]), .pc_in(pc_id),
        .read_data1_out(rdata1_ex), .read_data2_out(rdata2_ex),
        .rd_out(rd_ex), .pc_out(pc_ex),
        .immediate_in(immediate_id), .immediate_out(immediate_ex),
        .alu_op_in(alu_op_id), .alu_op_out(alu_op_ex),
        .alu_src_in(alu_src_id), .alu_src_out(alu_src_ex),
        .reg_write_in(reg_write_id), .reg_write_out(reg_write_ex),
        .mem_to_reg_in(mem_to_reg_id), .mem_to_reg_out(mem_to_reg_ex),
        .mem_read_in(mem_read_id), .mem_read_out(mem_read_ex),
        .mem_write_in(mem_write_id), .mem_write_out(mem_write_ex),
        .mem_op_in(mem_op_id), .mem_op_out(mem_op_ex)
    );

    // -------------------------------------------------------------
    // ETAPA 3: EX
    // -------------------------------------------------------------
    ALU #(DATA_WIDTH) u_alu (
        .a(rdata1_ex), .b(alu_operand_b), .alu_op(alu_op_ex),
        .alu_result(alu_res_ex), .zero(zero_ex)
    );

    EX_MEM #(DATA_WIDTH, ADDR_WIDTH) u_reg_ex_mem (
        .clk(clk), .reset(reset), .clk_en(clk_en),
        .zero_in(zero_ex), .alu_result_in(alu_res_ex),
        .write_data_in(rdata2_ex), .write_data_out(mem_write_data_mem),
        .rd_in(rd_ex), .pc_in(pc_ex),
        .zero_out(zero_mem), .alu_result_out(alu_res_mem),
        .rd_out(rd_mem), .pc_out(pc_mem),
        .reg_write_in(reg_write_ex), .reg_write_out(reg_write_mem),
        .mem_to_reg_in(mem_to_reg_ex), .mem_to_reg_out(mem_to_reg_mem),
        .mem_read_in(mem_read_ex), .mem_read_out(mem_read_mem),
        .mem_write_in(mem_write_ex), .mem_write_out(mem_write_mem),
        .mem_op_in(mem_op_ex), .mem_op_out(mem_op_mem)
    );

    // -------------------------------------------------------------
    // ETAPA 4: MEM (Memoria de Datos)
    // -------------------------------------------------------------
    DATA_MEMORY #(ADDR_WIDTH, DATA_WIDTH, 256) u_dmem (
        .clk(clk), .reset(reset), .clk_en(clk_en),
        .mem_read(mem_read_mem), .mem_write(mem_write_mem), .mem_op(mem_op_mem),
        .addr(alu_res_mem), .write_data(mem_write_data_mem),
        .read_data(mem_read_data_mem)
    );

    // -------------------------------------------------------------
    // ETAPA 5: WB
    // -------------------------------------------------------------
    MEM_WB #(DATA_WIDTH, ADDR_WIDTH) u_reg_mem_wb (
        .clk(clk), .reset(reset), .clk_en(clk_en),
        .alu_result_in(alu_res_mem), .mem_data_in(mem_read_data_mem),
        .rd_in(rd_mem), .pc_in(pc_mem),
        .alu_result_out(alu_res_wb), .mem_data_out(mem_read_data_wb),
        .rd_out(rd_wb), .pc_out(pc_wb),
        .reg_write_in(reg_write_mem), .reg_write_out(reg_write_wb),
        .mem_to_reg_in(mem_to_reg_mem), .mem_to_reg_out(mem_to_reg_wb)
    );

endmodule
