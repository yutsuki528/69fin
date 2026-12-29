`timescale 1ns / 1ps

// Converts 9-bit RGB333 to 16-bit RGB565 with real-time display filter:
//   2'b00: Normal full-color RGB333 -> RGB565
//   2'b01: Retro Game Boy DMG 4-shade green
//   2'b10 / 2'b11: Grayscale
module color_filter (
    input  wire [8:0]  rgb333,
    input  wire [1:0]  filter_mode,
    output reg  [15:0] rgb565
);

    wire [2:0] r3 = rgb333[8:6];
    wire [2:0] g3 = rgb333[5:3];
    wire [2:0] b3 = rgb333[2:0];

    // Perceived luminance sum: r + 2*g + b (range 0..28)
    wire [4:0] y_sum = {2'b00, r3} + {1'b0, g3, 1'b0} + {2'b00, b3};
    wire [2:0] y3    = y_sum[4:2]; // 0..7

    // Classic Game Boy DMG 4-shade green ramp (RGB565)
    wire [15:0] dmg_rgb565 = (y3 >= 3'd6) ? 16'hE7F8 : // Lightest lime-white
                             (y3 >= 3'd4) ? 16'h8E0D : // Light olive green
                             (y3 >= 3'd2) ? 16'h336A : // Dark green
                                            16'h09A4;  // Deepest forest

    // Grayscale 5-bit channel (map 0..28 -> 0..31)
    wire [4:0] gray5 = (y_sum >= 5'd28) ? 5'd31 : (y_sum + {2'b00, y_sum[4:2]});
    wire [15:0] gray_rgb565 = {gray5, gray5, gray5[4], gray5};

    // Normal RGB333 -> RGB565 with MSB replication
    wire [15:0] norm_rgb565 = {r3, r3[2:1], g3, g3, b3, b3[2:1]};

    always @(*) begin
        case (filter_mode)
            2'b00:   rgb565 = norm_rgb565;
            2'b01:   rgb565 = dmg_rgb565;
            default: rgb565 = gray_rgb565;
        endcase
    end

endmodule
