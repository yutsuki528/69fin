`timescale 1ns / 1ps

// Simple Dual-Port Block RAM for 320 x 240 x 9-bit RGB333 canvas (76,800 pixels).
// Explicitly banked into 19 x (4,096 x 9-bit) sub-arrays so Vivado maps each
// bank to exactly 1 native RAMB36E1 tile (19 tiles exact, zero cascades!).
module canvas_bram (
    input  wire        clk,
    // Port A: synchronous write (drawing / clear / picture load)
    input  wire        we,
    input  wire [16:0] wr_addr,
    input  wire [8:0]  wr_data,
    // Port B: synchronous read (1-cycle latency, matching original interface)
    input  wire [16:0] rd_addr,
    output wire [8:0]  rd_data
);

    wire [4:0]  wr_bank = wr_addr[16:12];
    wire [11:0] wr_off  = wr_addr[11:0];
    wire [4:0]  rd_bank = rd_addr[16:12];
    wire [11:0] rd_off  = rd_addr[11:0];

    wire [8:0] bank_dout [0:18];
    reg  [4:0] rd_bank_d;

    genvar g;
    generate
        for (g = 0; g < 19; g = g + 1) begin : gen_bank
            (* ram_style = "block" *) reg [8:0] mem [0:4095];
            reg [8:0] dout_r;

            always @(posedge clk) begin
                if (we && (wr_bank == g[4:0])) begin
                    mem[wr_off] <= wr_data;
                end
            end

            always @(posedge clk) begin
                dout_r <= mem[rd_off];
            end

            assign bank_dout[g] = dout_r;
        end
    endgenerate

    always @(posedge clk) begin
        rd_bank_d <= rd_bank;
    end

    assign rd_data = (rd_bank_d < 5'd19) ? bank_dout[rd_bank_d] : 9'h1FF;

endmodule
