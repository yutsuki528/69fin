`timescale 1ns / 1ps

// Power-on BRAM clear + animated Bomb fuse/explosion + white canvas clear FSM
// scaled for 320x240 landscape LCD (~10 Hz refresh). Outputs 16-bit RGB565.
// Overlay math is 3-stage pipelined (single multiply per cycle, no cascaded DSPs).
module bomb_controller #(
    parameter integer FUSE_FRAMES       = 5,
    parameter integer EXPLODE_FRAMES    = 10,
    parameter integer CLEAR_START_FRAME = 5,
    parameter integer CANVAS_PIXELS     = 76800
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        frame_tick,
    input  wire        bomb_trigger,
    input  wire [8:0]  cx,
    input  wire [7:0]  cy,
    output wire        bomb_busy,
    output reg         clear_active,
    output reg  [16:0] clear_addr,
    output reg         bomb_overlay_en,
    output reg  [15:0] bomb_overlay_rgb
);

    localparam [1:0] S_CLEAR_INIT = 2'd0;
    localparam [1:0] S_IDLE       = 2'd1;
    localparam [1:0] S_FUSE       = 2'd2;
    localparam [1:0] S_EXPLODE    = 2'd3;

    reg [1:0] state;
    reg [5:0] anim_frame;
    reg       clear_done;

    assign bomb_busy = (state != S_IDLE);

    always @(posedge clk) begin
        if (rst) begin
            state        <= S_CLEAR_INIT;
            anim_frame   <= 6'd0;
            clear_active <= 1'b1;
            clear_addr   <= 17'd0;
            clear_done   <= 1'b0;
        end else begin
            case (state)
                S_CLEAR_INIT: begin
                    clear_active <= 1'b1;
                    if (clear_addr >= CANVAS_PIXELS - 1) begin
                        clear_active <= 1'b0;
                        clear_addr   <= 17'd0;
                        state        <= S_IDLE;
                    end else begin
                        clear_addr <= clear_addr + 17'd1;
                    end
                end

                S_IDLE: begin
                    clear_active <= 1'b0;
                    clear_addr   <= 17'd0;
                    clear_done   <= 1'b0;
                    if (bomb_trigger) begin
                        anim_frame <= 6'd0;
                        state      <= S_FUSE;
                    end
                end

                S_FUSE: begin
                    clear_active <= 1'b0;
                    if (frame_tick) begin
                        if (anim_frame >= FUSE_FRAMES - 1) begin
                            anim_frame <= 6'd0;
                            clear_addr <= 17'd0;
                            clear_done <= 1'b0;
                            state      <= S_EXPLODE;
                        end else begin
                            anim_frame <= anim_frame + 6'd1;
                        end
                    end
                end

                S_EXPLODE: begin
                    if ((anim_frame >= CLEAR_START_FRAME) && !clear_done) begin
                        clear_active <= 1'b1;
                        if (clear_addr >= CANVAS_PIXELS - 1) begin
                            clear_active <= 1'b0;
                            clear_done   <= 1'b1;
                            clear_addr   <= 17'd0;
                        end else begin
                            clear_addr <= clear_addr + 17'd1;
                        end
                    end else begin
                        clear_active <= 1'b0;
                    end

                    if (frame_tick) begin
                        if ((anim_frame >= EXPLODE_FRAMES - 1) && clear_done) begin
                            anim_frame <= 6'd0;
                            state      <= S_IDLE;
                        end else if (anim_frame < EXPLODE_FRAMES - 1) begin
                            anim_frame <= anim_frame + 6'd1;
                        end
                    end
                end

                default: state <= S_IDLE;
            endcase
        end
    end

    // --- Stage 0 combinational deltas & radii (centered at 160, 120) ---
    wire signed [9:0] shake_x = anim_frame[0] ? 10'sd2 : -10'sd2;
    wire signed [9:0] shake_y = anim_frame[1] ? 10'sd1 : -10'sd1;
    wire signed [9:0] b_dx = $signed({1'b0, cx}) - (10'sd160 + shake_x);
    wire signed [9:0] b_dy = $signed({2'b00, cy}) - (10'sd120 + shake_y);

    wire [9:0] b_adx = b_dx[9] ? -b_dx : b_dx;
    wire [9:0] b_ady = b_dy[9] ? -b_dy : b_dy;

    wire signed [9:0] h_dx = b_dx + 10'sd6;
    wire signed [9:0] h_dy = b_dy + 10'sd5;
    wire [9:0] h_adx = h_dx[9] ? -h_dx : h_dx;
    wire [9:0] h_ady = h_dy[9] ? -h_dy : h_dy;

    wire signed [9:0] spark_x = 10'sd10 - $signed({4'd0, anim_frame[5:0]});
    wire signed [9:0] spark_y = -10'sd29 + $signed({5'd0, anim_frame[4:0]});
    wire signed [9:0] s_dx = b_dx - spark_x;
    wire signed [9:0] s_dy = b_dy - spark_y;
    wire [9:0] s_adx = s_dx[9] ? -s_dx : s_dx;
    wire [9:0] s_ady = s_dy[9] ? -s_dy : s_dy;

    wire [8:0] e_dx = (cx >= 9'd160) ? (cx - 9'd160) : (9'd160 - cx);
    wire [7:0] e_dy = (cy >= 8'd120) ? (cy - 8'd120) : (8'd120 - cy);
    wire [4:0] jag  = e_dx[4:0] ^ e_dy[4:0];
    wire [8:0] jag_r = {3'd0, jag, 1'b0};

    // Expanding fireball frames 0..5 (outer_r reaches 240+ > half-diagonal 200 by frame 4)
    wire [8:0] outer_r_base = ({3'd0, anim_frame} + 9'd1) * 9'd44;
    wire [8:0] outer_r      = (outer_r_base > 9'd280) ? 9'd280 : outer_r_base;
    wire [8:0] eff_outer_r  = (outer_r > jag_r) ? (outer_r - jag_r) : outer_r;
    wire [8:0] mid_r        = (outer_r > 9'd32) ? (outer_r - 9'd32) : 9'd0;
    wire [8:0] inner_r      = (outer_r > 9'd72) ? (outer_r - 9'd72) : 9'd0;

    // Receding smoke ring frames 6..9
    wire [5:0] smoke_t     = (anim_frame >= 6'd6) ? (anim_frame - 6'd5) : 6'd0;
    wire [8:0] hole_r      = {3'd0, smoke_t} * 9'd48;
    wire [8:0] smoke_out_r = hole_r + 9'd56;
    wire [8:0] eff_hole_r  = hole_r + {2'd0, jag[4:0], 2'b00};

    // --- Stage 1 registers ---
    reg [9:0] b_adx_r1, b_ady_r1;
    reg [9:0] h_adx_r1, h_ady_r1;
    reg [9:0] s_adx_r1, s_ady_r1;
    reg [8:0] e_dx_r1;
    reg [7:0] e_dy_r1;
    reg [8:0] eff_outer_r1, mid_r1, inner_r1;
    reg [8:0] eff_hole_r1, smoke_out_r1;
    reg signed [9:0] b_dx_r1, b_dy_r1;
    reg [4:0] jag_r1;
    reg [1:0] state_r1;
    reg [5:0] anim_frame_r1;

    always @(posedge clk) begin
        if (rst) begin
            b_adx_r1 <= 10'd0; b_ady_r1 <= 10'd0;
            h_adx_r1 <= 10'd0; h_ady_r1 <= 10'd0;
            s_adx_r1 <= 10'd0; s_ady_r1 <= 10'd0;
            e_dx_r1 <= 9'd0; e_dy_r1 <= 8'd0;
            eff_outer_r1 <= 9'd0; mid_r1 <= 9'd0; inner_r1 <= 9'd0;
            eff_hole_r1 <= 9'd0; smoke_out_r1 <= 9'd0;
            b_dx_r1 <= 10'sd0; b_dy_r1 <= 10'sd0;
            jag_r1 <= 5'd0; state_r1 <= S_CLEAR_INIT; anim_frame_r1 <= 6'd0;
        end else begin
            b_adx_r1 <= b_adx; b_ady_r1 <= b_ady;
            h_adx_r1 <= h_adx; h_ady_r1 <= h_ady;
            s_adx_r1 <= s_adx; s_ady_r1 <= s_ady;
            e_dx_r1 <= e_dx; e_dy_r1 <= e_dy;
            eff_outer_r1 <= eff_outer_r; mid_r1 <= mid_r; inner_r1 <= inner_r;
            eff_hole_r1 <= eff_hole_r; smoke_out_r1 <= smoke_out_r;
            b_dx_r1 <= b_dx; b_dy_r1 <= b_dy;
            jag_r1 <= jag; state_r1 <= state; anim_frame_r1 <= anim_frame;
        end
    end

    // --- Stage 2 registers: single multiply per cycle ---
    reg [19:0] b_adx_sq_r2, b_ady_sq_r2;
    reg [19:0] h_adx_sq_r2, h_ady_sq_r2;
    reg [19:0] s_adx_sq_r2, s_ady_sq_r2;
    reg [17:0] e_dx_sq_r2,  e_dy_sq_r2;
    reg [17:0] outer_r2_r2, mid_r2_r2, inner_r2_r2;
    reg [17:0] hole_r2_r2,  smoke_out_r2_r2;
    reg signed [9:0] b_dx_r2, b_dy_r2;
    reg [9:0] b_adx_r2;
    reg [4:0] jag_r2;
    reg [1:0] state_r2;
    reg [5:0] anim_frame_r2;

    always @(posedge clk) begin
        if (rst) begin
            b_adx_sq_r2 <= 20'd0; b_ady_sq_r2 <= 20'd0;
            h_adx_sq_r2 <= 20'd0; h_ady_sq_r2 <= 20'd0;
            s_adx_sq_r2 <= 20'd0; s_ady_sq_r2 <= 20'd0;
            e_dx_sq_r2 <= 18'd0; e_dy_sq_r2 <= 18'd0;
            outer_r2_r2 <= 18'd0; mid_r2_r2 <= 18'd0; inner_r2_r2 <= 18'd0;
            hole_r2_r2 <= 18'd0; smoke_out_r2_r2 <= 18'd0;
            b_dx_r2 <= 10'sd0; b_dy_r2 <= 10'sd0; b_adx_r2 <= 10'd0;
            jag_r2 <= 5'd0; state_r2 <= S_CLEAR_INIT; anim_frame_r2 <= 6'd0;
        end else begin
            b_adx_sq_r2 <= b_adx_r1 * b_adx_r1;
            b_ady_sq_r2 <= b_ady_r1 * b_ady_r1;
            h_adx_sq_r2 <= h_adx_r1 * h_adx_r1;
            h_ady_sq_r2 <= h_ady_r1 * h_ady_r1;
            s_adx_sq_r2 <= s_adx_r1 * s_adx_r1;
            s_ady_sq_r2 <= s_ady_r1 * s_ady_r1;
            e_dx_sq_r2 <= e_dx_r1 * e_dx_r1;
            e_dy_sq_r2 <= {1'b0, e_dy_r1} * {1'b0, e_dy_r1};
            outer_r2_r2 <= eff_outer_r1 * eff_outer_r1;
            mid_r2_r2 <= mid_r1 * mid_r1;
            inner_r2_r2 <= inner_r1 * inner_r1;
            hole_r2_r2 <= eff_hole_r1 * eff_hole_r1;
            smoke_out_r2_r2 <= smoke_out_r1 * smoke_out_r1;
            b_dx_r2 <= b_dx_r1; b_dy_r2 <= b_dy_r1; b_adx_r2 <= b_adx_r1;
            jag_r2 <= jag_r1; state_r2 <= state_r1; anim_frame_r2 <= anim_frame_r1;
        end
    end

    // --- Stage 3: sum registered squares and output RGB565 ---
    wire [20:0] b_dist2 = {1'b0, b_adx_sq_r2} + {1'b0, b_ady_sq_r2};
    wire [20:0] h_dist2 = {1'b0, h_adx_sq_r2} + {1'b0, h_ady_sq_r2};
    wire [20:0] s_dist2 = {1'b0, s_adx_sq_r2} + {1'b0, s_ady_sq_r2};
    wire [18:0] e_dist2 = {1'b0, e_dx_sq_r2}  + {1'b0, e_dy_sq_r2};

    always @(posedge clk) begin
        if (rst) begin
            bomb_overlay_en  <= 1'b0;
            bomb_overlay_rgb <= 16'h0000;
        end else begin
            bomb_overlay_en  <= 1'b0;
            bomb_overlay_rgb <= 16'h0000;

            if (state_r2 == S_FUSE) begin
                if (s_dist2 <= (anim_frame_r2[0] ? 21'd36 : 21'd16)) begin
                    bomb_overlay_en  <= 1'b1;
                    bomb_overlay_rgb <= anim_frame_r2[0] ? 16'hFFE4 : 16'hFB00; // Yellow / orange spark
                end else if ((b_dy_r2 >= -10'sd29) && (b_dy_r2 < -10'sd18) &&
                             (b_dx_r2 >= (-b_dy_r2 - 10'sd20)) && (b_dx_r2 <= (-b_dy_r2 - 10'sd16))) begin
                    bomb_overlay_en  <= 1'b1;
                    bomb_overlay_rgb <= 16'h9B06; // Fuse cord
                end else if ((b_adx_r2 <= 10'd6) && (b_dy_r2 >= -10'sd21) && (b_dy_r2 <= -10'sd14)) begin
                    bomb_overlay_en  <= 1'b1;
                    bomb_overlay_rgb <= 16'h632E; // Metal cap
                end else if (h_dist2 <= 21'd16) begin
                    bomb_overlay_en  <= 1'b1;
                    bomb_overlay_rgb <= 16'hFFFF; // Specular glint
                end else if (b_dist2 <= 21'd289) begin // r = 17
                    bomb_overlay_en  <= 1'b1;
                    bomb_overlay_rgb <= anim_frame_r2[0] ? 16'hC924 : 16'h1084; // Flashing dark bomb body
                end else if (b_dist2 <= 21'd361) begin // r = 19 outline
                    bomb_overlay_en  <= 1'b1;
                    bomb_overlay_rgb <= 16'hFFFF;
                end
            end else if (state_r2 == S_EXPLODE) begin
                if (anim_frame_r2 < 6'd6) begin
                    if (e_dist2 <= {1'b0, inner_r2_r2}) begin
                        bomb_overlay_en  <= 1'b1;
                        bomb_overlay_rgb <= 16'hFFFF; // White-hot core
                    end else if (e_dist2 <= {1'b0, mid_r2_r2}) begin
                        bomb_overlay_en  <= 1'b1;
                        bomb_overlay_rgb <= 16'hFF66; // Yellow blast
                    end else if (e_dist2 <= {1'b0, outer_r2_r2}) begin
                        bomb_overlay_en  <= 1'b1;
                        bomb_overlay_rgb <= jag_r2[4] ? 16'hFB02 : 16'hD102; // Orange / red ring
                    end
                end else begin
                    if ((e_dist2 >= {1'b0, hole_r2_r2}) && (e_dist2 <= {1'b0, smoke_out_r2_r2})) begin
                        bomb_overlay_en  <= 1'b1;
                        bomb_overlay_rgb <= jag_r2[3] ? 16'h9CF4 : (jag_r2[2] ? 16'h632E : 16'hEC06);
                    end else if (e_dist2 > {1'b0, smoke_out_r2_r2}) begin
                        bomb_overlay_en  <= 1'b1;
                        bomb_overlay_rgb <= 16'hFFFF;
                    end
                end
            end
        end
    end

endmodule
