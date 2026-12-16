`timescale 1ns / 1ps

// ============================================================================
// MÓDULO DEBUG_UNIT
// Máquina de Estados Finita (FSM) que actúa como puente de comunicación
// e inspección entre la PC (vía UART) y el procesador PIPELINE.
// ============================================================================

module DEBUG_UNIT #(
    parameter NB_DATA     = 8,
    parameter ADDR_WIDTH  = 64,
    parameter DATA_WIDTH  = 64,
    parameter INSTR_WIDTH = 32
)(
    // --- Interfaz con INTF_RX (Entrada desde la PC) ---
    input  wire [NB_DATA-1:0]     i_rx_data,        // Byte recibido por UART
    input  wire                   i_rx_empty,       // Flag de buffer vacío
    output reg                    o_rx_rd,          // Confirma lectura de byte

    // --- Interfaz con INTF_TX (Salida hacia la PC) ---
    input  wire                   i_tx_full,        // Flag de buffer lleno
    output reg  [NB_DATA-1:0]     o_tx_data,        // Byte a transmitir por UART
    output reg                    o_tx_wr,          // Habilita transmisión

    // --- Reloj y Reset de la FPGA ---
    input  wire                   i_clock,          // Reloj principal (100 MHz)
    input  wire                   i_reset,          // Reset por pulsador de placa

    // --- Control de Ejecución sobre el PIPELINE ---
    output reg                    o_pipeline_reset, // Reset de la CPU
    output wire                   o_pipeline_clk_en,// Habilitador de reloj CPU

    // --- Interfaz de Carga de Memoria IMEM ---
    output reg                    o_imem_we,        // Habilita escritura en IMEM
    output reg  [ADDR_WIDTH-1:0]  o_imem_addr,      // Dirección en IMEM
    output reg  [INSTR_WIDTH-1:0] o_imem_data,      // Instrucción a escribir

    // Escritura inicial del banco, independiente de la ISA
    output reg                    o_debug_reg_we,
    output reg  [4:0]             o_debug_write_addr,
    output reg  [DATA_WIDTH-1:0]  o_debug_write_data,

    // --- Entradas de Inspección desde el PIPELINE (Para DUMP) ---
    input  wire [ADDR_WIDTH-1:0]  i_pc_if,          // PC en etapa IF
    input  wire [ADDR_WIDTH-1:0]  i_pc_id,          // PC en etapa ID
    input  wire [ADDR_WIDTH-1:0]  i_pc_ex,          // PC en etapa EX
    input  wire [ADDR_WIDTH-1:0]  i_pc_mem,         // PC en etapa MEM
    input  wire [ADDR_WIDTH-1:0]  i_pc_wb,          // PC en etapa WB
    input  wire [INSTR_WIDTH-1:0] i_instr_id,       // Instrucción en ID
    input  wire [DATA_WIDTH-1:0]  i_rdata1_ex,      // Operando A en EX
    input  wire [DATA_WIDTH-1:0]  i_rdata2_ex,      // Operando B en EX
    input  wire [4:0]            i_rd_ex,          // rd en EX
    input  wire [DATA_WIDTH-1:0]  i_alu_res_mem,    // Resultado en MEM
    input  wire [4:0]            i_rd_mem,         // rd en MEM
    input  wire [DATA_WIDTH-1:0]  i_alu_res_wb,     // Resultado en WB
    input  wire [4:0]            i_rd_wb,          // rd en WB

    // --- Interfaz de Consulta de Registros ---
    output reg  [4:0]            o_debug_reg_addr, // Índice de registro (0-31)
    input  wire [DATA_WIDTH-1:0]  i_debug_reg_data, // Valor del registro
    input  wire                   i_pipeline_halted,
    input  wire                   i_pipeline_draining,
    input  wire [615:0]           i_telemetry,
    output wire [9:0]             o_debug_mem_addr,
    input  wire [7:0]             i_debug_mem_data
);

    // Opcodes de Comandos UART (1 Byte)
    localparam [7:0] CMD_HALT       = 8'h00; // Pausa la ejecución continua
    localparam [7:0] CMD_RESET      = 8'h01; // Reinicia el procesador
    localparam [7:0] CMD_WRITE_IMEM = 8'h02; // Escribe una instrucción en IMEM
    localparam [7:0] CMD_STEP       = 8'h03; // Ejecuta 1 ciclo de reloj (Step)
    localparam [7:0] CMD_RUN        = 8'h04; // Ejecuta en modo continuo
    localparam [7:0] CMD_DUMP_STATE = 8'h05; // Transmite el estado completo a la PC
    localparam [7:0] CMD_INIT_REG   = 8'h06; // Índice + valor64 big-endian
    localparam [7:0] CMD_STATUS     = 8'h07;
    localparam [7:0] CMD_TELEMETRY  = 8'h08;
    localparam [7:0] NACK_REG_INDEX = 8'hE1;
    localparam [7:0] NACK_INIT_LOCK = 8'hE2;

    // Estados de la FSM
    localparam [4:0] STATE_IDLE         = 5'd0;
    localparam [4:0] STATE_WMEM_ADDR    = 5'd1;
    localparam [4:0] STATE_WMEM_B3      = 5'd2;
    localparam [4:0] STATE_WMEM_B2      = 5'd3;
    localparam [4:0] STATE_WMEM_B1      = 5'd4;
    localparam [4:0] STATE_WMEM_B0      = 5'd5;
    localparam [4:0] STATE_WMEM_WRITE   = 5'd6;
    localparam [4:0] STATE_RESET_PULSE  = 5'd7;
    localparam [4:0] STATE_STEP_PULSE   = 5'd8;
    localparam [4:0] STATE_DUMP_SETUP   = 5'd9;
    localparam [4:0] STATE_DUMP_SEND    = 5'd10;
    localparam [4:0] STATE_DUMP_NEXT    = 5'd11;
    localparam [4:0] STATE_SEND_ACK     = 5'd12;
    localparam [4:0] STATE_WREG_ADDR    = 5'd13;
    localparam [4:0] STATE_WREG_DATA    = 5'd14;
    localparam [4:0] STATE_WREG_WRITE   = 5'd15;
    localparam [4:0] STATE_WREG_COMMIT  = 5'd16;

    reg [4:0] state;

    // Registros auxiliares para el armado de datos
    reg [7:0]             wmem_addr_reg;
    reg [INSTR_WIDTH-1:0] wmem_data_reg;
    reg [7:0]             ack_code;
    reg [7:0]             wreg_index;
    reg [DATA_WIDTH-1:0]   wreg_value;
    reg [2:0]             wreg_byte;
    reg                   initial_window;

    // Contadores de DUMP
    reg [10:0] dump_idx;
    reg [7:0] query;
    reg [7:0] sampled_status;
    reg [7:0] byte_to_send;
    reg [615:0] telemetry_snapshot;
    reg       run_mode;

    // CMD_HALT is a resumable pause. Program HALT inhibits execution as soon
    // as the pipeline empties; STEP and RUN still follow their normal ACK paths.
    assign o_pipeline_clk_en = !i_pipeline_halted && (run_mode || state == STATE_STEP_PULSE);
    wire [7:0] status = {5'b0, i_pipeline_halted, i_pipeline_draining, o_pipeline_clk_en};
    wire [10:0] last_idx = query == CMD_STATUS ? 11'd3 :
                           query == CMD_TELEMETRY ? 11'd1104 : 11'd336;
    assign o_debug_mem_addr = dump_idx - 11'd80;

    // INTF_RX consume o_rx_rd en el flanco siguiente: no releer el byte anterior.
    // En ese flanco puede guardar un byte nuevo, disponible tras esta espera.
    wire rx_available = !i_rx_empty && !o_rx_rd;

    // Cálculos para la extracción en ráfaga del Banco de Registros (32 reg x 8 bytes)
    wire [4:0] reg_num  = (dump_idx - 9'd80) >> 3;
    wire [2:0] byte_pos = (dump_idx - 9'd80) & 3'b111;

    // Multiplexor de armado de la trama DUMP enviada por UART
    always @(*) begin
        byte_to_send = 8'h00;
        // Queries have no leading ACK. 07 samples RUN at command acceptance;
        // 08 pauses first, then reads the resulting stable state until FF.
        if (query == CMD_STATUS || query == CMD_TELEMETRY) begin
            if (dump_idx == 0)
                byte_to_send = query == CMD_STATUS ? 8'hD7 : 8'hD8;
            else if (dump_idx == 1)
                byte_to_send = 8'h01; // version
            else if (dump_idx == 2)
                byte_to_send = query == CMD_STATUS ? sampled_status : status;
            else if (dump_idx == last_idx)
                byte_to_send = 8'hFF;
            else if (dump_idx < 80)
                // Registered snapshot: the telemetry bus is a long combinational
                // chain (forwarded operands + branch target adder) that would
                // otherwise sit on the critical path to o_tx_data. Captured on
                // the 08 command, which auto-pauses the CPU (state is stable).
                byte_to_send = telemetry_snapshot[(79 - dump_idx[6:0])*8 +: 8];
            else
                byte_to_send = i_debug_mem_data;
        end
        else if (dump_idx == 9'd0) begin
            byte_to_send = 8'hDD; // Header de inicio de DUMP
        end
        // Envío del PC IF (8 bytes)
        else if (dump_idx >= 9'd1 && dump_idx <= 9'd8) begin
            byte_to_send = i_pc_if[(8 - (dump_idx - 9'd1))*8 - 1 -: 8];
        end
        // Envío del PC ID (8 bytes)
        else if (dump_idx >= 9'd9 && dump_idx <= 9'd16) begin
            byte_to_send = i_pc_id[(8 - (dump_idx - 9'd9))*8 - 1 -: 8];
        end
        // Envío del PC EX (8 bytes)
        else if (dump_idx >= 9'd17 && dump_idx <= 9'd24) begin
            byte_to_send = i_pc_ex[(8 - (dump_idx - 9'd17))*8 - 1 -: 8];
        end
        // Envío del PC MEM (8 bytes)
        else if (dump_idx >= 9'd25 && dump_idx <= 9'd32) begin
            byte_to_send = i_pc_mem[(8 - (dump_idx - 9'd25))*8 - 1 -: 8];
        end
        // Envío del PC WB (8 bytes)
        else if (dump_idx >= 9'd33 && dump_idx <= 9'd40) begin
            byte_to_send = i_pc_wb[(8 - (dump_idx - 9'd33))*8 - 1 -: 8];
        end
        // Envío de la Instrucción en ID (4 bytes)
        else if (dump_idx >= 9'd41 && dump_idx <= 9'd44) begin
            byte_to_send = i_instr_id[(4 - (dump_idx - 9'd41))*8 - 1 -: 8];
        end
        // Envío del Operando A en EX (8 bytes)
        else if (dump_idx >= 9'd45 && dump_idx <= 9'd52) begin
            byte_to_send = i_rdata1_ex[(8 - (dump_idx - 9'd45))*8 - 1 -: 8];
        end
        // Envío del Operando B en EX (8 bytes)
        else if (dump_idx >= 9'd53 && dump_idx <= 9'd60) begin
            byte_to_send = i_rdata2_ex[(8 - (dump_idx - 9'd53))*8 - 1 -: 8];
        end
        // Envío de rd en EX (1 byte)
        else if (dump_idx == 9'd61) begin
            byte_to_send = {3'b000, i_rd_ex};
        end
        // Envío del Resultado ALU en MEM (8 bytes)
        else if (dump_idx >= 9'd62 && dump_idx <= 9'd69) begin
            byte_to_send = i_alu_res_mem[(8 - (dump_idx - 9'd62))*8 - 1 -: 8];
        end
        // Envío de rd en MEM (1 byte)
        else if (dump_idx == 9'd70) begin
            byte_to_send = {3'b000, i_rd_mem};
        end
        // Envío del Resultado ALU en WB (8 bytes)
        else if (dump_idx >= 9'd71 && dump_idx <= 9'd78) begin
            byte_to_send = i_alu_res_wb[(8 - (dump_idx - 9'd71))*8 - 1 -: 8];
        end
        // Envío de rd en WB (1 byte)
        else if (dump_idx == 9'd79) begin
            byte_to_send = {3'b000, i_rd_wb};
        end
        // Envío secuencial de los 32 Registros (256 bytes)
        else if (dump_idx >= 9'd80 && dump_idx <= 9'd335) begin
            byte_to_send = i_debug_reg_data[(8 - byte_pos)*8 - 1 -: 8];
        end
        else if (dump_idx == 9'd336) begin
            byte_to_send = 8'hFF; // Footer de final de DUMP
        end
    end

    // Máquina de Estados
    always @(posedge i_clock) begin
        if (i_reset) begin
            state             <= STATE_IDLE;
            o_rx_rd           <= 1'b0;
            o_tx_wr           <= 1'b0;
            o_tx_data         <= 8'h00;
            o_pipeline_reset  <= 1'b1;
            o_imem_we         <= 1'b0;
            o_imem_addr       <= {ADDR_WIDTH{1'b0}};
            o_imem_data       <= {INSTR_WIDTH{1'b0}};
            o_debug_reg_addr  <= 5'b0;
            o_debug_reg_we    <= 1'b0;
            o_debug_write_addr <= 5'b0;
            o_debug_write_data <= {DATA_WIDTH{1'b0}};
            wreg_index        <= 8'b0;
            wreg_value        <= {DATA_WIDTH{1'b0}};
            wreg_byte         <= 3'b0;
            initial_window    <= 1'b1;
            wmem_addr_reg     <= 8'h00;
            wmem_data_reg     <= {INSTR_WIDTH{1'b0}};
            ack_code          <= 8'h00;
            dump_idx          <= 11'd0;
            query             <= CMD_DUMP_STATE;
            sampled_status    <= 8'b0;
            telemetry_snapshot <= {616{1'b0}};
            run_mode          <= 1'b0;
        end else begin
            o_rx_rd          <= 1'b0;
            o_tx_wr          <= 1'b0;
            o_imem_we        <= 1'b0;
            o_debug_reg_we   <= 1'b0;
            o_pipeline_reset <= 1'b0;

            if (i_pipeline_halted)
                run_mode <= 1'b0;

            case (state)
                STATE_IDLE: begin
                    if (rx_available) begin
                        o_rx_rd <= 1'b1;
                        case (i_rx_data)
                            CMD_HALT: begin
                                run_mode          <= 1'b0;
                                ack_code          <= CMD_HALT;
                                state             <= STATE_SEND_ACK;
                            end
                            CMD_RESET: begin
                                initial_window    <= 1'b1;
                                run_mode          <= 1'b0;
                                o_pipeline_reset  <= 1'b1;
                                ack_code          <= CMD_RESET;
                                state             <= STATE_RESET_PULSE;
                            end
                            CMD_WRITE_IMEM: begin
                                run_mode          <= 1'b0;
                                state             <= STATE_WMEM_ADDR;
                            end
                            CMD_STEP: begin
                                initial_window    <= 1'b0;
                                run_mode          <= 1'b0;
                                ack_code          <= CMD_STEP;
                                state             <= STATE_STEP_PULSE;
                            end
                            CMD_RUN: begin
                                initial_window    <= 1'b0;
                                run_mode          <= !i_pipeline_halted;
                                ack_code          <= CMD_RUN;
                                state             <= STATE_SEND_ACK;
                            end
                            CMD_DUMP_STATE, CMD_STATUS, CMD_TELEMETRY: begin
                                if (i_rx_data == CMD_TELEMETRY) run_mode <= 1'b0;
                                sampled_status   <= status;
                                query            <= i_rx_data;
                                dump_idx         <= 11'd0;
                                o_debug_reg_addr <= 5'b0;
                                state            <= STATE_DUMP_SETUP;
                            end
                            CMD_INIT_REG: begin
                                // No pausar ni resetear: consumir toda la trama incluso si se rechaza.
                                state <= STATE_WREG_ADDR;
                            end
                            default: state <= STATE_IDLE;
                        endcase
                    end
                end

                // Recepción de dirección y los 4 bytes de la instrucción
                STATE_WMEM_ADDR: begin
                    if (rx_available) begin
                        o_rx_rd       <= 1'b1;
                        wmem_addr_reg <= i_rx_data;
                        state         <= STATE_WMEM_B3;
                    end
                end

                STATE_WMEM_B3: begin
                    if (rx_available) begin
                        o_rx_rd               <= 1'b1;
                        wmem_data_reg[31:24] <= i_rx_data;
                        state                 <= STATE_WMEM_B2;
                    end
                end

                STATE_WMEM_B2: begin
                    if (rx_available) begin
                        o_rx_rd               <= 1'b1;
                        wmem_data_reg[23:16] <= i_rx_data;
                        state                 <= STATE_WMEM_B1;
                    end
                end

                STATE_WMEM_B1: begin
                    if (rx_available) begin
                        o_rx_rd              <= 1'b1;
                        wmem_data_reg[15:8] <= i_rx_data;
                        state                <= STATE_WMEM_B0;
                    end
                end

                STATE_WMEM_B0: begin
                    if (rx_available) begin
                        o_rx_rd             <= 1'b1;
                        wmem_data_reg[7:0]  <= i_rx_data;
                        state               <= STATE_WMEM_WRITE;
                    end
                end

                STATE_WMEM_WRITE: begin
                    o_imem_we   <= 1'b1;
                    o_imem_addr <= { {(ADDR_WIDTH-8){1'b0}}, wmem_addr_reg };
                    o_imem_data <= wmem_data_reg;
                    ack_code    <= 8'hAA; // Confirmación de grabación exitosa
                    state       <= STATE_SEND_ACK;
                end

                STATE_WREG_ADDR: begin
                    if (rx_available) begin
                        o_rx_rd    <= 1'b1;
                        wreg_index <= i_rx_data; // Validar los 8 bits antes de reducir a 5.
                        wreg_byte  <= 3'd0;
                        state      <= STATE_WREG_DATA;
                    end
                end

                STATE_WREG_DATA: begin
                    if (rx_available) begin
                        o_rx_rd    <= 1'b1;
                        wreg_value <= {wreg_value[DATA_WIDTH-9:0], i_rx_data};
                        wreg_byte  <= wreg_byte + 1'b1;
                        if (wreg_byte == 3'd7) state <= STATE_WREG_WRITE;
                    end
                end

                STATE_WREG_WRITE: begin
                    state <= STATE_SEND_ACK;
                    if (wreg_index == 8'd0 || wreg_index > 8'd31) begin
                        ack_code <= NACK_REG_INDEX;
                    end else if (!initial_window || run_mode || o_pipeline_clk_en) begin
                        ack_code <= NACK_INIT_LOCK;
                    end else begin
                        o_debug_reg_we     <= 1'b1;
                        o_debug_write_addr <= wreg_index[4:0];
                        o_debug_write_data <= wreg_value;
                        ack_code           <= CMD_INIT_REG;
                        state              <= STATE_WREG_COMMIT;
                    end
                end

                // El banco consume we en este flanco; ACK se emite después del commit.
                STATE_WREG_COMMIT: state <= STATE_SEND_ACK;

                STATE_RESET_PULSE: begin
                    o_pipeline_reset <= 1'b1;
                    state            <= STATE_SEND_ACK;
                end

                STATE_STEP_PULSE: state <= STATE_SEND_ACK;

                STATE_DUMP_SETUP: begin
                    if (query == CMD_DUMP_STATE && dump_idx >= 9'd80 && dump_idx <= 9'd335) begin
                        o_debug_reg_addr <= reg_num;
                    end else if (query == CMD_TELEMETRY && dump_idx == 0) begin
                        // 08 cleared run_mode on the previous edge, so the CPU is
                        // now frozen and the combinational telemetry bus is stable.
                        // Capture it once to break the pipeline -> telemetry ->
                        // byte-mux -> o_tx_data critical path.
                        telemetry_snapshot <= i_telemetry;
                    end
                    state <= STATE_DUMP_SEND;
                end

                STATE_DUMP_SEND: begin
                    if (!i_tx_full) begin
                        o_tx_data <= byte_to_send;
                        o_tx_wr   <= 1'b1;
                        state     <= STATE_DUMP_NEXT;
                    end
                end

                STATE_DUMP_NEXT: begin
                    if (dump_idx == last_idx) begin
                        state <= STATE_IDLE;
                    end else begin
                        dump_idx <= dump_idx + 1'b1;
                        state    <= STATE_DUMP_SETUP;
                    end
                end

                STATE_SEND_ACK: begin
                    if (!i_tx_full) begin
                        o_tx_data <= ack_code;
                        o_tx_wr   <= 1'b1;
                        state     <= STATE_IDLE;
                    end
                end

                default: state <= STATE_IDLE;
            endcase
        end
    end

endmodule

// DUMP: es el proceso de extraer y transmitir de manera masiva todo el estado 
// interno del hardware hacia un sistema externo (en nuestro caso desde UART hacia la PC).
