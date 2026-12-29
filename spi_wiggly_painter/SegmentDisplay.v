`timescale 1ns / 1ps

// 4-digit multiplexed 7-segment display running on 100 MHz clk.
// Displays active brush RGB priority levels (0=Off, 1=Weak, 2=Middle, 3=Strong):
//   digit 3 (leftmost): 'E' when Eraser (sw[15]) is ON, else blank
//   digit 2: Red level   (0..3)
//   digit 1: Green level (0..3)
//   digit 0: Blue level  (0..3)
module segment_display (
    input  wire       clk,
    input  wire       rst,
    input  wire       eraser_on,
    input  wire [2:0] red_val,
    input  wire [2:0] green_val,
    input  wire [2:0] blue_val,
    output reg  [3:0] AN,
    output reg  [6:0] SEG
);

    reg [17:0] refresh_cnt;
    wire [1:0] digit_sel = refresh_cnt[17:16];

    always @(posedge clk) begin
        if (rst) begin
            refresh_cnt <= 18'd0;
        end else begin
            refresh_cnt <= refresh_cnt + 18'd1;
        end
    end

    reg [3:0] glyph;
    always @(*) begin
        case (digit_sel)
            2'd0:    begin AN = 4'b1110; glyph = {1'b0, blue_val};  end
            2'd1:    begin AN = 4'b1101; glyph = {1'b0, green_val}; end
            2'd2:    begin AN = 4'b1011; glyph = {1'b0, red_val};   end
            default: begin AN = 4'b0111; glyph = eraser_on ? 4'hE : 4'hF; end
        endcase
    end

    // Active-low 7-segment encoding: SEG[6:0] = {g, f, e, d, c, b, a}
    // Matches Basys3_Master.xdc (SEG[0]=W7/CA .. SEG[6]=U7/CG)
    always @(*) begin
        case (glyph)
            4'h0: SEG = 7'b1000000;
            4'h1: SEG = 7'b1111001;
            4'h2: SEG = 7'b0100100;
            4'h3: SEG = 7'b0110000;
            4'h4: SEG = 7'b0011001;
            4'h5: SEG = 7'b0010010;
            4'h6: SEG = 7'b0000010;
            4'h7: SEG = 7'b1111000;
            4'hE: SEG = 7'b0000110; // 'E' for Eraser
            default: SEG = 7'b1111111; // blank
        endcase
    end

endmodule
