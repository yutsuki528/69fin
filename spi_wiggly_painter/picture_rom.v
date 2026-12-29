`timescale 1ns / 1ps

// Read-only banked Block RAM storing one built-in 320 x 240 x 9-bit RGB333 picture
// (76,800 pixels = 65,536 in bank 0 + 11,264 in bank 1).
module picture_rom #(
    parameter MEM_FILE_0 = "picture_0.mem",
    parameter MEM_FILE_1 = "picture_1.mem"
) (
    input  wire        clk,
    input  wire [16:0] rd_addr,
    output wire [8:0]  rd_data
);

    (* rom_style = "block" *) reg [8:0] mem0 [0:65535]; // 16 RAMB36E1 exact
    (* rom_style = "block" *) reg [8:0] mem1 [0:11263]; // 3-4 RAMB36E1

    initial begin
        $readmemh(MEM_FILE_0, mem0);
        $readmemh(MEM_FILE_1, mem1);
    end

    reg [8:0] dout0, dout1;
    reg       rd_hi_d;
    reg       rd_oob_d;

    wire [13:0] addr1 = (rd_addr[15:0] < 16'd11264) ? rd_addr[13:0] : 14'd0;

    always @(posedge clk) begin
        dout0    <= mem0[rd_addr[15:0]];
        dout1    <= mem1[addr1];
        rd_hi_d  <= rd_addr[16];
        rd_oob_d <= (rd_addr >= 17'd76800);
    end

    assign rd_data = rd_oob_d ? 9'h1FF : (rd_hi_d ? dout1 : dout0);

endmodule
