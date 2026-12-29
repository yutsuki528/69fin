`timescale 1ns / 1ps

// 3-frame spatially varying WigglyPaint read-address warper for 320x240 canvas.
// 2-stage registered pipeline matching the 4-cycle LCD pixel window:
//   Stage 1: register coordinates and wave displacement
//   Stage 2: clamp to [0..319] x [0..239] and register rd_addr = wy*320 + wx
module wiggle_engine (
    input  wire        clk,
    input  wire        rst,
    input  wire        frame_tick,
    input  wire        wiggle_en,     // 0 = off (default), 1 = +/-2px 3-frame wiggle
    input  wire [8:0]  cx,            // 0..319
    input  wire [7:0]  cy,            // 0..239
    output reg  [16:0] rd_addr,
    output reg  [1:0]  wiggle_frame   // 0, 1, 2
);

    reg frame_div;

    always @(posedge clk) begin
        if (rst || !wiggle_en) begin
            frame_div    <= 1'b0;
            wiggle_frame <= 2'd0;
        end else if (frame_tick) begin
            if (frame_div) begin
                frame_div <= 1'b0;
                if (wiggle_frame == 2'd2) begin
                    wiggle_frame <= 2'd0;
                end else begin
                    wiggle_frame <= wiggle_frame + 2'd1;
                end
            end else begin
                frame_div <= 1'b1;
            end
        end
    end

    function signed [3:0] sin16;
        input [3:0] idx;
        begin
            case (idx)
                4'd0:  sin16 =  4'sd0;
                4'd1:  sin16 =  4'sd1;
                4'd2:  sin16 =  4'sd1;
                4'd3:  sin16 =  4'sd2;
                4'd4:  sin16 =  4'sd2;
                4'd5:  sin16 =  4'sd2;
                4'd6:  sin16 =  4'sd1;
                4'd7:  sin16 =  4'sd1;
                4'd8:  sin16 =  4'sd0;
                4'd9:  sin16 = -4'sd1;
                4'd10: sin16 = -4'sd1;
                4'd11: sin16 = -4'sd2;
                4'd12: sin16 = -4'sd2;
                4'd13: sin16 = -4'sd2;
                4'd14: sin16 = -4'sd1;
                4'd15: sin16 = -4'sd1;
            endcase
        end
    endfunction

    wire [3:0] phase_x = (wiggle_frame == 2'd0) ? 4'd0 :
                         (wiggle_frame == 2'd1) ? 4'd5 : 4'd11;
    wire [3:0] phase_y = (wiggle_frame == 2'd0) ? 4'd3 :
                         (wiggle_frame == 2'd1) ? 4'd8 : 4'd13;

    wire [3:0] idx_x = cy[6:3] + {1'b0, cx[8:6]} + phase_x;
    wire [3:0] idx_y = cx[6:3] - {1'b0, cy[7:5]} + phase_y;

    wire signed [3:0] dx = wiggle_en ? sin16(idx_x) : 4'sd0;
    wire signed [3:0] dy = wiggle_en ? sin16(idx_y) : 4'sd0;

    // Stage 1: register coordinates and displacement
    reg [8:0]        cx_r1;
    reg [7:0]        cy_r1;
    reg signed [3:0] dx_r1, dy_r1;

    always @(posedge clk) begin
        if (rst) begin
            cx_r1 <= 9'd0;
            cy_r1 <= 8'd0;
            dx_r1 <= 4'sd0;
            dy_r1 <= 4'sd0;
        end else begin
            cx_r1 <= cx;
            cy_r1 <= cy;
            dx_r1 <= dx;
            dy_r1 <= dy;
        end
    end

    // Stage 2: clamp and register rd_addr = wy * 320 + wx
    wire signed [10:0] wx_raw = $signed({2'b00, cx_r1}) + $signed({{7{dx_r1[3]}}, dx_r1});
    wire signed [10:0] wy_raw = $signed({3'b000, cy_r1}) + $signed({{7{dy_r1[3]}}, dy_r1});

    wire [8:0] wx_clamped = (wx_raw < 11'sd0)   ? 9'd0   :
                            (wx_raw > 11'sd319) ? 9'd319 : wx_raw[8:0];
    wire [7:0] wy_clamped = (wy_raw < 11'sd0)   ? 8'd0   :
                            (wy_raw > 11'sd239) ? 8'd239 : wy_raw[7:0];

    wire [16:0] rd_addr_next = {1'b0, wy_clamped, 8'd0} + {3'd0, wy_clamped, 6'd0} + {8'd0, wx_clamped};

    always @(posedge clk) begin
        if (rst) begin
            rd_addr <= 17'd0;
        end else begin
            rd_addr <= rd_addr_next;
        end
    end

endmodule
