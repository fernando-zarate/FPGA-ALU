`timescale 1ns / 1ps

// Little-endian distributed RAM. BYTES is a power of two, at least four.
// Configuration initializes the banks; CPU reset only cancels pending writes.
module DATA_MEMORY #(
    parameter DATA_WIDTH = 64,
    parameter integer BYTES = 1024
)(
    input  wire                  clk,
    input  wire                  write_en,
    input  wire [DATA_WIDTH-1:0] address,
    input  wire [2:0]            funct3,
    input  wire [31:0]           write_data,
    output reg  [DATA_WIDTH-1:0] read_data,
    input  wire [9:0]            debug_addr,
    output wire [7:0]            debug_data
);
    localparam ROWS = BYTES / 4;
    localparam ROW_BITS = ROWS > 1 ? $clog2(ROWS) : 1;
    wire [2:0] byte_count = 3'd1 << funct3[1:0];
    // The ALU already wraps at XLEN. Check the full result before indexing.
    // Subtracting from capacity avoids overflow at the top of the address space.
    wire [DATA_WIDTH-1:0] last_start = BYTES - byte_count;
    wire in_range = byte_count != 0 && address <= last_start;
    wire [1:0] start_lane = address[1:0];
    wire [ROW_BITS-1:0] row = address[ROW_BITS+1:2];
    wire [ROW_BITS-1:0] next_row = row + 1'b1;
    wire [31:0] bank_read;

    // Independent byte probe for the debugger's 1 KiB window. Never change
    // the CPU's address or load result, even when paused on a pending store.
    wire [ROW_BITS-1:0] debug_row = debug_addr >> 2;
    wire [31:0] debug_word;
    assign debug_data = debug_addr < BYTES ? debug_word[debug_addr[1:0]*8 +: 8] : 8'b0;

    // Each bank has two asynchronous reads and one synchronous write. Lanes
    // before start_lane belong to the next row on an unaligned transfer.
    genvar lane;
    generate
        for (lane = 0; lane < 4; lane = lane + 1) begin : banks
            localparam [1:0] LANE = lane;
            wire [1:0] offset = LANE - start_lane;
            wire [ROW_BITS-1:0] index = ROWS == 1 ? 0 :
                (LANE < start_lane ? next_row : row);
            reg [7:0] bytes [0:ROWS-1];
            integer i;
            initial begin
                for (i = 0; i < ROWS; i = i + 1) bytes[i] = 8'b0;
            end
            always @(posedge clk) begin
                if (write_en && in_range && offset < byte_count)
                    bytes[index] <= write_data[offset*8 +: 8];
            end
            assign bank_read[lane*8 +: 8] = bytes[index];
            assign debug_word[lane*8 +: 8] = bytes[debug_row];
        end
    endgenerate

    // Rotate the addressed byte to the low end before extending the load.
    wire [63:0] repeated = {bank_read, bank_read};
    wire [31:0] word = repeated[start_lane*8 +: 32];
    always @(*) begin
        read_data = {DATA_WIDTH{1'b0}};
        if (in_range) begin
            case (funct3)
                3'b000: read_data = {{(DATA_WIDTH-8){word[7]}}, word[7:0]};
                3'b001: read_data = {{(DATA_WIDTH-16){word[15]}}, word[15:0]};
                3'b010: read_data = {{(DATA_WIDTH-32){word[31]}}, word};
                3'b100: read_data = {{(DATA_WIDTH-8){1'b0}}, word[7:0]};
                3'b101: read_data = {{(DATA_WIDTH-16){1'b0}}, word[15:0]};
                default: read_data = {DATA_WIDTH{1'b0}};
            endcase
        end
    end
endmodule
