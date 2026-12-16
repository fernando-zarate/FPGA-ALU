`timescale 1ns / 1ps

// ============================================================================
// TESTBENCH UNITARIO: PIPELINE.v
// Prueba ADD y el forwarding de operaciones consecutivas sin burbujas.
// ============================================================================

module tb_pipeline;

    parameter DATA_WIDTH  = 64;
    parameter INSTR_WIDTH = 32;
    parameter ADDR_WIDTH  = 64;

    // Entradas del UUT
    reg                  clk;
    reg                  reset;
    reg                  clk_en;
    reg                  imem_we;
    reg [ADDR_WIDTH-1:0] imem_addr;
    reg [INSTR_WIDTH-1:0]imem_data;
    reg [4:0]            debug_reg_addr;

    // Salidas del UUT
    wire [DATA_WIDTH-1:0] debug_reg_data;
    wire [ADDR_WIDTH-1:0] pc_if, pc_id, pc_ex, pc_mem, pc_wb;
    wire [INSTR_WIDTH-1:0]instr_id;
    wire [DATA_WIDTH-1:0] rdata1_ex, rdata2_ex;
    wire [4:0]            rd_ex;
    wire [DATA_WIDTH-1:0] alu_res_mem;
    wire [4:0]            rd_mem;
    wire [DATA_WIDTH-1:0] alu_res_wb;
    wire [4:0]            rd_wb;

    // Instancia del procesador PIPELINE
    PIPELINE #(
        .DATA_WIDTH(DATA_WIDTH),
        .INSTR_WIDTH(INSTR_WIDTH),
        .ADDR_WIDTH(ADDR_WIDTH)
    ) uut ( //UUT = Unit Under Test
        .clk(clk),
        .reset(reset),
        .clk_en(clk_en),
        .imem_we(imem_we),
        .imem_addr(imem_addr),
        .imem_data(imem_data),
        .debug_reg_addr(debug_reg_addr),
        .debug_mem_addr(10'b0),
        .debug_reg_data(debug_reg_data),
        .debug_reg_we(1'b0),
        .debug_write_addr(5'd0),
        .debug_write_data(64'd0),
        .o_pc_if(pc_if),
        .o_pc_id(pc_id),
        .o_pc_ex(pc_ex),
        .o_pc_mem(pc_mem),
        .o_pc_wb(pc_wb),
        .o_instr_id(instr_id),
        .o_rdata1_ex(rdata1_ex),
        .o_rdata2_ex(rdata2_ex),
        .o_rd_ex(rd_ex),
        .o_alu_res_mem(alu_res_mem),
        .o_rd_mem(rd_mem),
        .o_alu_res_wb(alu_res_wb),
        .o_rd_wb(rd_wb)
    );

    // Generación de Reloj (100 MHz -> Periodo = 10ns)
    always #5 clk = ~clk;

    task load_word;
        input [31:0] word;
        begin
            imem_data = word;
            @(negedge clk);
            imem_addr = imem_addr + 4;
        end
    endtask

    // Verificar WB antes del flanco y el banco de registros después.
    task check_next;
        input [4:0] rd;
        input [63:0] expected;
        begin
            if (uut.valid_wb !== 1'b1 || rd_wb !== rd || alu_res_wb !== expected)
                $fatal(1, "WB: x%0d=%h, esperado x%0d=%h", rd_wb, alu_res_wb, rd, expected);
            debug_reg_addr = rd;
            @(negedge clk);
            if (debug_reg_data !== expected)
                $fatal(1, "Banco: x%0d=%h, esperado %h", rd, debug_reg_data, expected);
        end
    endtask

    initial begin
        // 1. Inicialización de señales
        clk            = 0;
        reset          = 1;
        clk_en         = 0;
        imem_we        = 0;
        imem_addr      = 0;
        imem_data      = 0;
        debug_reg_addr = 0;

        repeat (2) @(negedge clk);
        reset = 0;

        // 2. Carga de Instrucciones en IMEM
        // Instrucción: ADD x3, x1, x2  (opcode R-type = 0x33, funct3=0, funct7=0, rs1=1, rs2=2, rd=3)
        // Binario: 0000000_00010_00001_000_00011_0110011 -> Hex: 32'h002081B3
        imem_we   = 1;
        imem_addr = 64'h0;
        load_word(32'h002081B3); // ADD  x3,x1,x2
        load_word(32'h00318233); // ADD  x4,x3,x3: ambos desde MEM
        load_word(32'h404182B3); // SUB  x5,x3,x4: WB y MEM
        load_word(32'h40428333); // SUB  x6,x5,x4: MEM y WB
        load_word(32'h00130313); // ADDI x6,x6,1
        load_word(32'h006303B3); // ADD  x7,x6,x6: MEM tiene prioridad sobre WB
        load_word(32'h021083B3); // MUL  x7,x1,x1: inválida, no desplaza al productor de WB
        load_word(32'h00038433); // ADD  x8,x7,x0
        load_word(32'h007384B3); // ADD  x9,x7,x7: bypass WB a ID
        repeat (55) load_word(32'd0);
        imem_we   = 0;

        // 3. Pre-cargar valores en los registros x1 y x2 para verificar la suma
        uut.u_regfile.registers[1] = 64'd15; // x1 = 15
        uut.u_regfile.registers[2] = 64'd25; // x2 = 25

        $display("=== INICIO SIMULACION PIPELINE ===");
        $display("Valores iniciales: x1 = %d, x2 = %d", uut.u_regfile.registers[1], uut.u_regfile.registers[2]);

        // 4. Avance del Pipeline ciclo a ciclo
        clk_en = 1;

        // Ciclo 1: observar el PC antes del primer flanco de avance.
        $display("[Ciclo 1 - IF]  PC=%d", pc_if);

        // Ciclo 2: Decode
        #10;
        $display("[Ciclo 2 - ID]  PC=%d | Instr_ID=0x%h", pc_id, instr_id);

        // Ciclo 3: Execute
        #10;
        $display("[Ciclo 3 - EX]  PC=%d | OpA=%d, OpB=%d, rd_ex=%d", pc_ex, rdata1_ex, rdata2_ex, rd_ex);

        // Ciclo 4: Memory
        #10;
        $display("[Ciclo 4 - MEM] PC=%d | ALU_Res=%d, rd_mem=%d", pc_mem, alu_res_mem, rd_mem);
        if (rd_ex !== 4 || rdata1_ex !== 0 || rdata2_ex !== 0)
            $fatal(1, "El DUMP debe mostrar los operandos originales de ID/EX");

        // Ciclo 5: Write-Back
        #10;
        $display("[Ciclo 5 - WB]  PC=%d | ALU_Res=%d, rd_wb=%d", pc_wb, alu_res_wb, rd_wb);

        // El quinto flanco habilitado completa la escritura en x3.
        #10;

        // 5. Verificación de resultado
        debug_reg_addr = 5'd3; // Consultar x3
        #1;
        $display("=== RESULTADO FINAL ===");
        $display("Registro x3 = %d (Esperado: 40)", debug_reg_data);

        if (debug_reg_data === 64'd40) begin
            $display(">>> TEST PASSED: La instruccion ADD funciono correctamente en el pipeline! <<<");
        end else begin
            $fatal(1, ">>> TEST FAILED: Resultado incorrecto en x3 <<<");
        end

        check_next(4, 80);
        check_next(5, -64'd40);
        check_next(6, -64'd120);
        check_next(6, -64'd119);
        check_next(7, -64'd238);
        if (uut.valid_wb !== 0 || uut.u_regfile.reg_write !== 0)
            $fatal(1, "MUL no debe escribir");
        @(negedge clk);
        check_next(8, -64'd238);
        check_next(9, -64'd476);
        clk_en = 0;
        if (pc_if !== 13*4) $fatal(1, "Se esperaban 9 instrucciones en 13 ciclos");
        $display(">>> TEST PASSED: forwarding y bypass sin detenciones <<<");
        $finish;
    end

endmodule
