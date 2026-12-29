`timescale 1ns / 1ps

// Power-on BRAM clear + WigglyPaint-style cartoon Bomb animation + white canvas clear FSM
// scaled for 320x240 landscape LCD (~10 Hz refresh). Outputs 16-bit RGB565.
//   Phase 1 (S_FUSE):    Hand-drawn wiggly bomb with sticker outline & +/-x starburst spark.
//   Phase 2 (S_EXPLODE): 8-point comic-book starburst with bold ink outlines (frames 0..5),
//                        followed by a staggered Ben-Day halftone polka-dot wipe (frames 6..11).
// Overlay math is 3-stage pipelined (single multiply per cycle, no cascaded DSPs, 0 BRAM).
module bomb_controller #(
    parameter integer FUSE_FRAMES       = 7,
    parameter integer EXPLODE_FRAMES    = 12,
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

    // 8-entry signed wiggle LUT [-2..+2] for WigglyPaint hand-drawn wobble
    function signed [3:0] wiggle_ofs;
        input [2:0] k;
        begin
            case (k)
                3'd0:    wiggle_ofs =  4'sd0;
                3'd1:    wiggle_ofs =  4'sd1;
                3'd2:    wiggle_ofs =  4'sd2;
                3'd3:    wiggle_ofs =  4'sd1;
                3'd4:    wiggle_ofs =  4'sd0;
                3'd5:    wiggle_ofs = -4'sd1;
                3'd6:    wiggle_ofs = -4'sd2;
                default: wiggle_ofs = -4'sd1;
            endcase
        end
    endfunction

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

    // --- Stage 0 combinational deltas, wiggle & starburst radii (centered at 160, 120) ---
    wire signed [9:0] shake_x = anim_frame[0] ? 10'sd2 : -10'sd2;
    wire signed [9:0] shake_y = anim_frame[1] ? 10'sd2 : -10'sd1;
    wire signed [3:0] w_x     = wiggle_ofs(cy[4:2] + anim_frame[2:0]);
    wire signed [3:0] w_y     = wiggle_ofs(cx[4:2] + anim_frame[2:0] + 3'd3);

    wire signed [9:0] b_dx = $signed({1'b0, cx}) - (10'sd160 + shake_x) + $signed({{6{w_x[3]}}, w_x});
    wire signed [9:0] b_dy = $signed({2'b00, cy}) - (10'sd124 + shake_y) + $signed({{6{w_y[3]}}, w_y});

    wire [9:0] b_adx = b_dx[9] ? -b_dx : b_dx;
    wire [9:0] b_ady = b_dy[9] ? -b_dy : b_dy;

    // Cartoon specular glint offset (upper-left of bomb)
    wire signed [9:0] h_dx = b_dx + 10'sd8;
    wire signed [9:0] h_dy = b_dy + 10'sd8;
    wire [9:0] h_adx = h_dx[9] ? -h_dx : h_dx;
    wire [9:0] h_ady = h_dy[9] ? -h_dy : h_dy;

    // Dynamic bomb body radius grows slightly right before detonation (23..26 px)
    wire [5:0] bomb_r     = 6'd23 + {4'd0, anim_frame[2:1]};
    wire [5:0] bomb_ink_r = bomb_r + 6'd3; // Thick comic ink outline
    wire [5:0] bomb_wht_r = bomb_r + 6'd6; // Crisp white sticker border

    // Animated spark traveling down the fuse cord
    wire signed [9:0] spark_x = 10'sd14 - $signed({4'd0, anim_frame[5:0]});
    wire signed [9:0] spark_y_raw = -10'sd36 + $signed({4'd0, anim_frame[5:0]});
    wire signed [9:0] spark_y = (spark_y_raw > -10'sd24) ? -10'sd24 : spark_y_raw;
    wire signed [9:0] s_dx = b_dx - spark_x;
    wire signed [9:0] s_dy = b_dy - spark_y;
    wire [9:0] s_adx = s_dx[9] ? -s_dx : s_dx;
    wire [9:0] s_ady = s_dy[9] ? -s_dy : s_dy;

    // 8-point comic starburst wave (multiplier-free from min/max distance)
    wire [8:0] e_dx  = (cx >= 9'd160) ? (cx - 9'd160) : (9'd160 - cx);
    wire [7:0] e_dy  = (cy >= 8'd120) ? (cy - 8'd120) : (8'd120 - cy);
    wire [8:0] e_dy9 = {1'b0, e_dy};
    wire [8:0] min_d = (e_dx < e_dy9) ? e_dx : e_dy9;
    wire [8:0] max_d = (e_dx >= e_dy9) ? e_dx : e_dy9;
    wire [8:0] oct_wave  = ({min_d[7:0], 1'b0} > max_d) ? (max_d - min_d) : min_d;
    wire [8:0] spike_mod = anim_frame[0] ? {2'd0, oct_wave[8:2]} : {1'b0, oct_wave[8:1]};

    // Expanding comic starburst frames 0..5 (reaches past half-diagonal 200 by frame 4)
    wire [8:0] outer_r_base = ({3'd0, anim_frame} + 9'd1) * 9'd48;
    wire [8:0] outer_r      = (outer_r_base > 9'd300) ? 9'd300 : outer_r_base;
    wire [8:0] eff_outer_r  = (outer_r > spike_mod) ? (outer_r - spike_mod) : 9'd16;
    wire [8:0] ink_outer_r  = (eff_outer_r > 9'd5)  ? (eff_outer_r - 9'd5)  : 9'd0;
    wire [8:0] mid_r        = (eff_outer_r > 9'd36) ? (eff_outer_r - 9'd36) : 9'd0;
    wire [8:0] inner_r      = (eff_outer_r > 9'd76) ? (eff_outer_r - 9'd76) : 9'd0;

    // Playful staggered Ben-Day halftone polka-dot wipe (frames 6..11)
    wire [5:0] smoke_t     = (anim_frame >= 6'd6) ? (anim_frame - 6'd5) : 6'd0;
    wire [8:0] hole_r      = {3'd0, smoke_t} * 9'd38;
    wire [8:0] eff_hole_r  = hole_r + {3'd0, oct_wave[7:2]};
    wire [8:0] smoke_out_r = eff_hole_r + 9'd64;

    wire [3:0] hx         = cx[3:0] + (cy[4] ? 4'd8 : 4'd0);
    wire [3:0] hy         = cy[3:0];
    wire [3:0] dhx        = (hx >= 4'd8) ? (hx - 4'd8) : (4'd8 - hx);
    wire [3:0] dhy        = (hy >= 4'd8) ? (hy - 4'd8) : (4'd8 - hy);
    wire [4:0] ht_d       = {1'b0, dhx} + {1'b0, dhy};
    wire [1:0] ht_col_sel = cx[5:4] ^ cy[5:4];

    // --- Stage 1 registers ---
    reg [9:0] b_adx_r1, b_ady_r1;
    reg [9:0] h_adx_r1, h_ady_r1;
    reg [9:0] s_adx_r1, s_ady_r1;
    reg [5:0] bomb_r1, bomb_ink_r1, bomb_wht_r1;
    reg [8:0] e_dx_r1;
    reg [7:0] e_dy_r1;
    reg [8:0] eff_outer_r1, ink_outer_r1, mid_r1, inner_r1;
    reg [8:0] eff_hole_r1, smoke_out_r1;
    reg signed [9:0] b_dx_r1, b_dy_r1;
    reg [4:0] ht_d_r1;
    reg [1:0] ht_col_sel_r1;
    reg [1:0] state_r1;
    reg [5:0] anim_frame_r1;

    always @(posedge clk) begin
        if (rst) begin
            b_adx_r1 <= 10'd0; b_ady_r1 <= 10'd0;
            h_adx_r1 <= 10'd0; h_ady_r1 <= 10'd0;
            s_adx_r1 <= 10'd0; s_ady_r1 <= 10'd0;
            bomb_r1 <= 6'd23; bomb_ink_r1 <= 6'd26; bomb_wht_r1 <= 6'd29;
            e_dx_r1 <= 9'd0; e_dy_r1 <= 8'd0;
            eff_outer_r1 <= 9'd0; ink_outer_r1 <= 9'd0; mid_r1 <= 9'd0; inner_r1 <= 9'd0;
            eff_hole_r1 <= 9'd0; smoke_out_r1 <= 9'd0;
            b_dx_r1 <= 10'sd0; b_dy_r1 <= 10'sd0;
            ht_d_r1 <= 5'd0; ht_col_sel_r1 <= 2'd0;
            state_r1 <= S_CLEAR_INIT; anim_frame_r1 <= 6'd0;
        end else begin
            b_adx_r1 <= b_adx; b_ady_r1 <= b_ady;
            h_adx_r1 <= h_adx; h_ady_r1 <= h_ady;
            s_adx_r1 <= s_adx; s_ady_r1 <= s_ady;
            bomb_r1 <= bomb_r; bomb_ink_r1 <= bomb_ink_r; bomb_wht_r1 <= bomb_wht_r;
            e_dx_r1 <= e_dx; e_dy_r1 <= e_dy;
            eff_outer_r1 <= eff_outer_r; ink_outer_r1 <= ink_outer_r;
            mid_r1 <= mid_r; inner_r1 <= inner_r;
            eff_hole_r1 <= eff_hole_r; smoke_out_r1 <= smoke_out_r;
            b_dx_r1 <= b_dx; b_dy_r1 <= b_dy;
            ht_d_r1 <= ht_d; ht_col_sel_r1 <= ht_col_sel;
            state_r1 <= state; anim_frame_r1 <= anim_frame;
        end
    end

    // --- Stage 2 registers: single multiply per cycle ---
    reg [19:0] b_adx_sq_r2, b_ady_sq_r2;
    reg [19:0] h_adx_sq_r2, h_ady_sq_r2;
    reg [11:0] bomb_r_sq_r2, bomb_ink_sq_r2, bomb_wht_sq_r2;
    reg [17:0] e_dx_sq_r2,  e_dy_sq_r2;
    reg [17:0] outer_r2_r2, ink_outer_r2_r2, mid_r2_r2, inner_r2_r2;
    reg [17:0] hole_r2_r2,  smoke_out_r2_r2;
    reg signed [9:0] b_dx_r2, b_dy_r2;
    reg [9:0] b_adx_r2, s_adx_r2, s_ady_r2;
    reg [4:0] ht_d_r2;
    reg [1:0] ht_col_sel_r2;
    reg [1:0] state_r2;
    reg [5:0] anim_frame_r2;

    always @(posedge clk) begin
        if (rst) begin
            b_adx_sq_r2 <= 20'd0; b_ady_sq_r2 <= 20'd0;
            h_adx_sq_r2 <= 20'd0; h_ady_sq_r2 <= 20'd0;
            bomb_r_sq_r2 <= 12'd0; bomb_ink_sq_r2 <= 12'd0; bomb_wht_sq_r2 <= 12'd0;
            e_dx_sq_r2 <= 18'd0; e_dy_sq_r2 <= 18'd0;
            outer_r2_r2 <= 18'd0; ink_outer_r2_r2 <= 18'd0;
            mid_r2_r2 <= 18'd0; inner_r2_r2 <= 18'd0;
            hole_r2_r2 <= 18'd0; smoke_out_r2_r2 <= 18'd0;
            b_dx_r2 <= 10'sd0; b_dy_r2 <= 10'sd0; b_adx_r2 <= 10'd0;
            s_adx_r2 <= 10'd0; s_ady_r2 <= 10'd0;
            ht_d_r2 <= 5'd0; ht_col_sel_r2 <= 2'd0;
            state_r2 <= S_CLEAR_INIT; anim_frame_r2 <= 6'd0;
        end else begin
            b_adx_sq_r2     <= b_adx_r1 * b_adx_r1;
            b_ady_sq_r2     <= b_ady_r1 * b_ady_r1;
            h_adx_sq_r2     <= h_adx_r1 * h_adx_r1;
            h_ady_sq_r2     <= h_ady_r1 * h_ady_r1;
            bomb_r_sq_r2    <= bomb_r1 * bomb_r1;
            bomb_ink_sq_r2  <= bomb_ink_r1 * bomb_ink_r1;
            bomb_wht_sq_r2  <= bomb_wht_r1 * bomb_wht_r1;
            e_dx_sq_r2      <= e_dx_r1 * e_dx_r1;
            e_dy_sq_r2      <= {1'b0, e_dy_r1} * {1'b0, e_dy_r1};
            outer_r2_r2     <= eff_outer_r1 * eff_outer_r1;
            ink_outer_r2_r2 <= ink_outer_r1 * ink_outer_r1;
            mid_r2_r2       <= mid_r1 * mid_r1;
            inner_r2_r2     <= inner_r1 * inner_r1;
            hole_r2_r2      <= eff_hole_r1 * eff_hole_r1;
            smoke_out_r2_r2 <= smoke_out_r1 * smoke_out_r1;
            b_dx_r2 <= b_dx_r1; b_dy_r2 <= b_dy_r1; b_adx_r2 <= b_adx_r1;
            s_adx_r2 <= s_adx_r1; s_ady_r2 <= s_ady_r1;
            ht_d_r2 <= ht_d_r1; ht_col_sel_r2 <= ht_col_sel_r1;
            state_r2 <= state_r1; anim_frame_r2 <= anim_frame_r1;
        end
    end

    // --- Stage 3: sum registered squares and output WigglyPaint RGB565 ---
    wire [20:0] b_dist2 = {1'b0, b_adx_sq_r2} + {1'b0, b_ady_sq_r2};
    wire [20:0] h_dist2 = {1'b0, h_adx_sq_r2} + {1'b0, h_ady_sq_r2};
    wire [18:0] e_dist2 = {1'b0, e_dx_sq_r2}  + {1'b0, e_dy_sq_r2};

    // Alternating + / x 4-point cartoon starburst spark
    wire spark_core = (s_adx_r2 <= 10'd2) && (s_ady_r2 <= 10'd2);
    wire spark_plus = ((s_adx_r2 <= 10'd1) && (s_ady_r2 <= 10'd9)) ||
                      ((s_ady_r2 <= 10'd1) && (s_adx_r2 <= 10'd9));
    wire spark_diag = ((s_adx_r2 >= s_ady_r2 ? s_adx_r2 - s_ady_r2 : s_ady_r2 - s_adx_r2) <= 10'd1) &&
                      (s_adx_r2 <= 10'd7) && (s_ady_r2 <= 10'd7);
    wire spark_ray  = anim_frame_r2[0] ? spark_diag : spark_plus;

    // Halftone polka-dot color palette (WigglyPaint pop-art accents)
    wire [15:0] ht_dot_color = (ht_col_sel_r2 == 2'd0) ? 16'hF8B2 : // Hot coral-pink
                               (ht_col_sel_r2 == 2'd1) ? 16'h5F7F : // Sky cyan
                               (ht_col_sel_r2 == 2'd2) ? 16'hFFE4 : // Sunny yellow
                                                         16'h1084;  // Ink black

    wire fuse_urgent = (anim_frame_r2 >= FUSE_FRAMES - 2) && anim_frame_r2[0];

    always @(posedge clk) begin
        if (rst) begin
            bomb_overlay_en  <= 1'b0;
            bomb_overlay_rgb <= 16'h0000;
        end else begin
            bomb_overlay_en  <= 1'b0;
            bomb_overlay_rgb <= 16'h0000;

            if (state_r2 == S_FUSE) begin
                if (spark_core) begin
                    bomb_overlay_en  <= 1'b1;
                    bomb_overlay_rgb <= 16'hFFE4; // Bright lemon core
                end else if (spark_ray) begin
                    bomb_overlay_en  <= 1'b1;
                    bomb_overlay_rgb <= anim_frame_r2[0] ? 16'hF8B2 : 16'hFC60; // Pink / tangerine rays
                end else if ((b_dy_r2 >= -10'sd36) && (b_dy_r2 < -10'sd23) &&
                             (b_dx_r2 >= (-b_dy_r2 - 10'sd25)) && (b_dx_r2 <= (-b_dy_r2 - 10'sd21))) begin
                    bomb_overlay_en  <= 1'b1;
                    bomb_overlay_rgb <= 16'hFD8A; // Warm tan fuse cord
                end else if ((b_dy_r2 >= -10'sd37) && (b_dy_r2 < -10'sd22) &&
                             (b_dx_r2 >= (-b_dy_r2 - 10'sd27)) && (b_dx_r2 <= (-b_dy_r2 - 10'sd19))) begin
                    bomb_overlay_en  <= 1'b1;
                    bomb_overlay_rgb <= 16'h1084; // Comic ink fuse outline
                end else if ((b_adx_r2 <= 10'd7) && (b_dy_r2 >= -10'sd27) && (b_dy_r2 <= -10'sd20)) begin
                    bomb_overlay_en  <= 1'b1;
                    bomb_overlay_rgb <= 16'h4A69; // Chunky slate cap
                end else if ((b_adx_r2 <= 10'd9) && (b_dy_r2 >= -10'sd29) && (b_dy_r2 <= -10'sd18)) begin
                    bomb_overlay_en  <= 1'b1;
                    bomb_overlay_rgb <= 16'h0000; // Cap ink outline
                end else if (h_dist2 <= 21'd25) begin
                    bomb_overlay_en  <= 1'b1;
                    bomb_overlay_rgb <= 16'hFFFF; // Cute white specular glint
                end else if (b_dist2 <= {9'd0, bomb_r_sq_r2}) begin
                    bomb_overlay_en  <= 1'b1;
                    bomb_overlay_rgb <= fuse_urgent ? 16'hF8B2 : 16'h2128; // Indigo-charcoal / urgent pink flash
                end else if (b_dist2 <= {9'd0, bomb_ink_sq_r2}) begin
                    bomb_overlay_en  <= 1'b1;
                    bomb_overlay_rgb <= 16'h0000; // Bold comic ink outline
                end else if (b_dist2 <= {9'd0, bomb_wht_sq_r2}) begin
                    bomb_overlay_en  <= 1'b1;
                    bomb_overlay_rgb <= 16'hFFFF; // Crisp white sticker border
                end
            end else if (state_r2 == S_EXPLODE) begin
                if (anim_frame_r2 < 6'd6) begin
                    // 8-point comic starburst with bold jet-black outline
                    if (e_dist2 <= {1'b0, inner_r2_r2}) begin
                        bomb_overlay_en  <= 1'b1;
                        bomb_overlay_rgb <= 16'hFFFF; // White core
                    end else if (e_dist2 <= {1'b0, mid_r2_r2}) begin
                        bomb_overlay_en  <= 1'b1;
                        bomb_overlay_rgb <= 16'hFFE4; // Sunny yellow
                    end else if (e_dist2 <= {1'b0, ink_outer_r2_r2}) begin
                        bomb_overlay_en  <= 1'b1;
                        bomb_overlay_rgb <= anim_frame_r2[0] ? 16'hFC60 : 16'hF8B2; // Tangerine / hot pink
                    end else if (e_dist2 <= {1'b0, outer_r2_r2}) begin
                        bomb_overlay_en  <= 1'b1;
                        bomb_overlay_rgb <= 16'h0000; // Bold comic ink outline
                    end
                end else begin
                    // Staggered Ben-Day halftone polka-dot wipe to fresh white canvas
                    if ((e_dist2 >= {1'b0, hole_r2_r2}) && (e_dist2 <= {1'b0, smoke_out_r2_r2})) begin
                        bomb_overlay_en  <= 1'b1;
                        bomb_overlay_rgb <= (ht_d_r2 <= 5'd5) ? ht_dot_color : 16'hFFFF;
                    end else if (e_dist2 > {1'b0, smoke_out_r2_r2}) begin
                        bomb_overlay_en  <= 1'b1;
                        bomb_overlay_rgb <= 16'hFFFF;
                    end
                end
            end
        end
    end

endmodule
