`timescale 1ns / 1ps

// Simple Dual-Port Block RAM storing 11 binary-heap mipmap levels (L0..L10)
// for the 320x240 Kiru Mosaic animation: 2,048 x 9-bit = 1 BRAM tile.
//   L=0:  1x1   (addr 1)
//   L=1:  2x1   (addr 2..3)
//   L=2:  2x2   (addr 4..7)
//   ...
//   L=9:  32x16 (addr 512..1023)
//   L=10: 64x16 (addr 1024..2047, each cell = 5x15 canvas pixels, zero padding!)
module kiru_mipmap_bram (
    input  wire        clk,
    input  wire        we,
    input  wire [10:0] wr_addr,
    input  wire [8:0]  wr_data,
    input  wire [10:0] rd_addr,
    output reg  [8:0]  rd_data
);

    (* ram_style = "block" *) reg [8:0] mem [0:2047];

    always @(posedge clk) begin
        if (we) begin
            mem[wr_addr] <= wr_data;
        end
    end

    always @(posedge clk) begin
        rd_data <= mem[rd_addr];
    end

endmodule
