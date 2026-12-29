`timescale 1ns / 1ps

// Kiru Mosaic ("切るたび見えるモザイク") engine for 320x240 RGB333 canvas.
// Builds an 11-level ink-preserving mipmap pyramid (1x1 .. 64x16 = 5x15 px blocks,
// zero padding) in ~0.84 ms, then slices through 15 progressive cuts up to 320x240
// with 3D block bevels, dark cut seams, animated knife blade, and reveal flash.
// Outputs 16-bit RGB565 through color_filter. 3-stage pipeline at 100 MHz.
module kiru_mosaic #(
    parameter integer HOLD_INIT_FRAMES  = 4,
    parameter integer REVEAL_FRAMES     = 5,
    parameter integer SWEEP_SPEED_SCALE = 1
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        frame_tick,
    input  wire        kiru_trigger,
    input  wire        step_trigger,
    input  wire        manual_mode,
    input  wire        cancel,
    input  wire [8:0]  cx,
    input  wire [7:0]  cy,
    input  wire [1:0]  filter_mode,
    input  wire [8:0]  canvas_bram_rgb,
    output wire        kiru_busy,
    output wire        kiru_bram_rd_en,
    output wire [16:0] kiru_bram_rd_addr,
    output reg         kiru_overlay_en,
    output reg  [15:0] kiru_overlay_rgb,
    output wire [3:0]  kiru_level_out
);

    localparam [8:0] PAPER_RGB = 9'h1FF;

    localparam [2:0] S_IDLE      = 3'd0;
    localparam [2:0] S_BUILD_L10 = 3'd1;
    localparam [2:0] S_BUILD_UP  = 3'd2;
    localparam [2:0] S_HOLD_INIT = 3'd3;
    localparam [2:0] S_SWEEP     = 3'd4;
    localparam [2:0] S_HOLD_STEP = 3'd5;
    localparam [2:0] S_REVEAL    = 3'd6;

    reg [2:0] state;
    reg [3:0] cur_level;  // 0..15
    reg [5:0] anim_cnt;
    reg [9:0] sweep_pos;  // 0..320

    // Pass 1: 64x16 cells, each 5x15 = 75 pixels (zero padding!)
    reg [5:0]  b_cell_x;  // 0..63
    reg [3:0]  b_cell_y;  // 0..15
    reg [2:0]  b_sx;      // 0..4
    reg [3:0]  b_sy;      // 0..14
    reg [6:0]  sub_step;  // 0..77
    reg [16:0] build_rd_addr;
    reg [9:0]  sum_r, sum_g, sum_b; // max 75 * 7 = 525
    reg [6:0]  ink_cnt;
    reg [8:0]  last_ink_rgb;

    // Pass 2: build levels 9 down to 0
    reg [3:0]  b_lvl;     // 9..0
    reg [9:0]  b_idx;     // 0 .. (1 << b_lvl) - 1
    reg [1:0]  u_step;    // 0..3
    reg [8:0]  c0_rgb;

    // Mipmap BRAM
    reg         mip_we;
    reg  [10:0] mip_wr_addr;
    reg  [8:0]  mip_wr_data;
    reg  [10:0] mip_rd_addr_build;
    wire [8:0]  mip_rd_data;

    reg [10:0] mip_disp_addr_r1;
    reg [16:0] quant_canvas_addr_r1;

    wire [10:0] mip_rd_addr_mux = (state == S_BUILD_UP) ? mip_rd_addr_build : mip_disp_addr_r1;

    kiru_mipmap_bram u_mip (
        .clk(clk),
        .we(mip_we),
        .wr_addr(mip_wr_addr),
        .wr_data(mip_wr_data),
        .rd_addr(mip_rd_addr_mux),
        .rd_data(mip_rd_data)
    );

    assign kiru_busy         = (state != S_IDLE);
    assign kiru_level_out    = cur_level;
    assign kiru_bram_rd_en   = (state == S_BUILD_L10) || ((state != S_IDLE) && (state != S_BUILD_UP));
    assign kiru_bram_rd_addr = (state == S_BUILD_L10) ? build_rd_addr : quant_canvas_addr_r1;

    // Exact division by 75 using * 110 >> 13 (exact for all sums 75*k, k=0..7)
    wire [16:0] avg_r_full = sum_r * 7'd110;
    wire [16:0] avg_g_full = sum_g * 7'd110;
    wire [16:0] avg_b_full = sum_b * 7'd110;
    wire [2:0] avg_r = (avg_r_full[16:13] > 4'd7) ? 3'd7 : avg_r_full[15:13];
    wire [2:0] avg_g = (avg_g_full[16:13] > 4'd7) ? 3'd7 : avg_g_full[15:13];
    wire [2:0] avg_b = (avg_b_full[16:13] > 4'd7) ? 3'd7 : avg_b_full[15:13];

    wire [3:0] blend_r = {1'b0, avg_r} + {1'b0, last_ink_rgb[8:6]};
    wire [3:0] blend_g = {1'b0, avg_g} + {1'b0, last_ink_rgb[5:3]};
    wire [3:0] blend_b = {1'b0, avg_b} + {1'b0, last_ink_rgb[2:0]};

    wire [8:0] l10_block_rgb =
        (ink_cnt == 7'd0)  ? PAPER_RGB :
        (ink_cnt >= 7'd38) ? {avg_r, avg_g, avg_b} :
                             {blend_r[3:1], blend_g[3:1], blend_b[3:1]};

    // Pass 1 pixel coordinate inside 320x240
    wire [8:0] p1_x = {b_cell_x, 2'b00} + {3'd0, b_cell_x} + {6'd0, b_sx}; // b_cell_x * 5 + b_sx
    wire [7:0] p1_y = ({b_cell_y, 4'b0000} - {4'd0, b_cell_y}) + {4'd0, b_sy}; // b_cell_y * 15 + b_sy
    wire [16:0] p1_addr = {1'b0, p1_y, 8'd0} + {3'd0, p1_y, 6'd0} + {8'd0, p1_x};

    // Pass 2 parent / child addressing (note: b_lvl == 9 splits X from 32x16 -> 64x16!)
    wire [10:0] p_base = (11'd1 << b_lvl);
    wire [10:0] p_addr = p_base + {1'b0, b_idx};
    wire [9:0]  b_idx_last = (10'd1 << b_lvl) - 10'd1;

    reg [10:0] c0_addr, c1_addr;
    always @(*) begin
        if ((b_lvl == 4'd9) || !b_lvl[0]) begin
            // Split X: 0,2,4,6,8,9
            c0_addr = {p_addr[9:0], 1'b0};
            c1_addr = {p_addr[9:0], 1'b1};
        end else begin
            // Split Y: 1,3,5,7
            case (b_lvl)
                4'd1: begin c0_addr = 11'd4   + {9'd0, 1'b0, b_idx[0]};                c1_addr = 11'd4   + {9'd0, 1'b1, b_idx[0]};                end
                4'd3: begin c0_addr = 11'd16  + {7'd0, b_idx[2], 1'b0, b_idx[1:0]};    c1_addr = 11'd16  + {7'd0, b_idx[2], 1'b1, b_idx[1:0]};    end
                4'd5: begin c0_addr = 11'd64  + {5'd0, b_idx[4:3], 1'b0, b_idx[2:0]};  c1_addr = 11'd64  + {5'd0, b_idx[4:3], 1'b1, b_idx[2:0]};  end
                default: begin c0_addr = 11'd256 + {3'd0, b_idx[6:4], 1'b0, b_idx[3:0]}; c1_addr = 11'd256 + {3'd0, b_idx[6:4], 1'b1, b_idx[3:0]}; end
            endcase
        end
    end

    // Pass 2 parent channel averages (combinational, avoids unused local regs)
    wire [3:0] up_sr = {1'b0, c0_rgb[8:6]} + {1'b0, mip_rd_data[8:6]};
    wire [3:0] up_sg = {1'b0, c0_rgb[5:3]} + {1'b0, mip_rd_data[5:3]};
    wire [3:0] up_sb = {1'b0, c0_rgb[2:0]} + {1'b0, mip_rd_data[2:0]};

    // Sweep / cut schedule (L0..L15: 15 progressive cuts)
    // Cut 10 splits X (32x16 -> 64x16); cuts 11..15 are H,V,H,V,H
    wire [3:0] next_level      = cur_level + 4'd1;
    wire       cut_is_vertical = (next_level == 4'd10) ? 1'b1 :
                                 (next_level <  4'd10) ? next_level[0] : ~next_level[0];
    wire [9:0] sweep_limit     = cut_is_vertical ? 10'd240 : 10'd320;

    reg [9:0] base_sweep_step;
    always @(*) begin
        if      (cur_level < 4'd4)  base_sweep_step = 10'd40;
        else if (cur_level < 4'd8)  base_sweep_step = 10'd56;
        else if (cur_level < 4'd12) base_sweep_step = 10'd80;
        else                        base_sweep_step = 10'd120;
    end
    wire [15:0] sweep_step_full = {6'd0, base_sweep_step} * SWEEP_SPEED_SCALE;
    wire [9:0]  sweep_step      = (sweep_step_full > 16'd320) ? 10'd320 : sweep_step_full[9:0];

    wire [5:0] hold_frames = (SWEEP_SPEED_SCALE > 1) ? 6'd1 :
                             (cur_level <= 4'd4)     ? 6'd2 : 6'd1;

    // --- Main FSM ---
    always @(posedge clk) begin
        if (rst || cancel) begin
            state             <= S_IDLE;
            cur_level         <= 4'd0;
            anim_cnt          <= 6'd0;
            sweep_pos         <= 10'd0;
            b_cell_x          <= 6'd0;
            b_cell_y          <= 4'd0;
            b_sx              <= 3'd0;
            b_sy              <= 4'd0;
            sub_step          <= 7'd0;
            build_rd_addr     <= 17'd0;
            sum_r             <= 10'd0;
            sum_g             <= 10'd0;
            sum_b             <= 10'd0;
            ink_cnt           <= 7'd0;
            last_ink_rgb      <= 9'd0;
            b_lvl             <= 4'd9;
            b_idx             <= 10'd0;
            u_step            <= 2'd0;
            c0_rgb            <= 9'd0;
            mip_we            <= 1'b0;
            mip_wr_addr       <= 11'd0;
            mip_wr_data       <= 9'd0;
            mip_rd_addr_build <= 11'd0;
        end else begin
            mip_we <= 1'b0;

            case (state)
                S_IDLE: begin
                    cur_level <= 4'd0;
                    anim_cnt  <= 6'd0;
                    sweep_pos <= 10'd0;
                    if (kiru_trigger) begin
                        b_cell_x      <= 6'd0;
                        b_cell_y      <= 4'd0;
                        b_sx          <= 3'd0;
                        b_sy          <= 4'd0;
                        sub_step      <= 7'd0;
                        build_rd_addr <= 17'd0;
                        sum_r         <= 10'd0;
                        sum_g         <= 10'd0;
                        sum_b         <= 10'd0;
                        ink_cnt       <= 7'd0;
                        last_ink_rgb  <= 9'd0;
                        state         <= S_BUILD_L10;
                    end
                end

                S_BUILD_L10: begin
                    // Issue 75 read addresses (sub_step = 0..74)
                    if (sub_step < 7'd75) begin
                        build_rd_addr <= p1_addr;
                        if (b_sx == 3'd4) begin
                            b_sx <= 3'd0;
                            if (b_sy == 4'd14) begin
                                b_sy <= 4'd0;
                            end else begin
                                b_sy <= b_sy + 4'd1;
                            end
                        end else begin
                            b_sx <= b_sx + 3'd1;
                        end
                    end

                    // Accumulate returned RGB333 pixels (2-cycle latency)
                    if (sub_step >= 7'd2 && sub_step <= 7'd76) begin
                        sum_r <= sum_r + {7'd0, canvas_bram_rgb[8:6]};
                        sum_g <= sum_g + {7'd0, canvas_bram_rgb[5:3]};
                        sum_b <= sum_b + {7'd0, canvas_bram_rgb[2:0]};
                        if (canvas_bram_rgb != PAPER_RGB) begin
                            ink_cnt      <= ink_cnt + 7'd1;
                            last_ink_rgb <= canvas_bram_rgb;
                        end
                    end

                    if (sub_step == 7'd77) begin
                        mip_we       <= 1'b1;
                        mip_wr_addr  <= {1'b1, b_cell_y, b_cell_x}; // 1024 + by*64 + bx
                        mip_wr_data  <= l10_block_rgb;
                        sub_step     <= 7'd0;
                        b_sx         <= 3'd0;
                        b_sy         <= 4'd0;
                        sum_r        <= 10'd0;
                        sum_g        <= 10'd0;
                        sum_b        <= 10'd0;
                        ink_cnt      <= 7'd0;
                        last_ink_rgb <= 9'd0;

                        if (b_cell_x == 6'd63) begin
                            b_cell_x <= 6'd0;
                            if (b_cell_y == 4'd15) begin
                                b_cell_y <= 4'd0;
                                b_lvl    <= 4'd9;
                                b_idx    <= 10'd0;
                                u_step   <= 2'd0;
                                state    <= S_BUILD_UP;
                            end else begin
                                b_cell_y <= b_cell_y + 4'd1;
                            end
                        end else begin
                            b_cell_x <= b_cell_x + 6'd1;
                        end
                    end else begin
                        sub_step <= sub_step + 7'd1;
                    end
                end

                S_BUILD_UP: begin
                    case (u_step)
                        2'd0: begin
                            mip_rd_addr_build <= c0_addr;
                            u_step <= 2'd1;
                        end
                        2'd1: begin
                            mip_rd_addr_build <= c1_addr;
                            u_step <= 2'd2;
                        end
                        2'd2: begin
                            c0_rgb <= mip_rd_data;
                            u_step <= 2'd3;
                        end
                        2'd3: begin
                            mip_we      <= 1'b1;
                            mip_wr_addr <= p_addr;
                            mip_wr_data <= {up_sr[3:1], up_sg[3:1], up_sb[3:1]};
                            u_step      <= 2'd0;

                            if (b_idx >= b_idx_last) begin
                                b_idx <= 10'd0;
                                if (b_lvl == 4'd0) begin
                                    cur_level <= 4'd0;
                                    anim_cnt  <= 6'd0;
                                    sweep_pos <= 10'd0;
                                    state     <= S_HOLD_INIT;
                                end else begin
                                    b_lvl <= b_lvl - 4'd1;
                                end
                            end else begin
                                b_idx <= b_idx + 10'd1;
                            end
                        end
                    endcase
                end

                S_HOLD_INIT: begin
                    if (manual_mode) begin
                        if (step_trigger) begin
                            sweep_pos <= 10'd0;
                            state     <= S_SWEEP;
                        end
                    end else if (frame_tick) begin
                        if (anim_cnt >= HOLD_INIT_FRAMES - 1) begin
                            anim_cnt  <= 6'd0;
                            sweep_pos <= 10'd0;
                            state     <= S_SWEEP;
                        end else begin
                            anim_cnt <= anim_cnt + 6'd1;
                        end
                    end
                end

                S_SWEEP: begin
                    if (frame_tick) begin
                        if ({1'b0, sweep_pos} + {1'b0, sweep_step} >= {1'b0, sweep_limit}) begin
                            cur_level <= next_level;
                            sweep_pos <= 10'd0;
                            anim_cnt  <= 6'd0;
                            if (next_level == 4'd15) begin
                                state <= S_REVEAL;
                            end else begin
                                state <= S_HOLD_STEP;
                            end
                        end else begin
                            sweep_pos <= sweep_pos + sweep_step;
                        end
                    end
                end

                S_HOLD_STEP: begin
                    if (manual_mode) begin
                        if (step_trigger) begin
                            sweep_pos <= 10'd0;
                            state     <= S_SWEEP;
                        end
                    end else if (frame_tick) begin
                        if (anim_cnt >= hold_frames - 1) begin
                            anim_cnt  <= 6'd0;
                            sweep_pos <= 10'd0;
                            state     <= S_SWEEP;
                        end else begin
                            anim_cnt <= anim_cnt + 6'd1;
                        end
                    end
                end

                S_REVEAL: begin
                    if (frame_tick) begin
                        if (anim_cnt >= REVEAL_FRAMES - 1) begin
                            anim_cnt <= 6'd0;
                            state    <= S_IDLE;
                        end else begin
                            anim_cnt <= anim_cnt + 6'd1;
                        end
                    end
                end

                default: state <= S_IDLE;
            endcase
        end
    end

    // --- Stage 0 combinational display decoding ---
    wire is_building = (state == S_BUILD_L10) || (state == S_BUILD_UP);
    wire is_display  = (state == S_HOLD_INIT) || (state == S_SWEEP) ||
                       (state == S_HOLD_STEP) || (state == S_REVEAL);
    wire in_sweep    = (state == S_SWEEP);
    wire already_cut = in_sweep && (cut_is_vertical ? ({2'b00, cy} < sweep_pos)
                                                    : ({1'b0, cx}  < sweep_pos));
    wire [3:0] disp_lvl = already_cut ? next_level : cur_level;
    wire       use_mip  = (disp_lvl <= 4'd10);

    // Exact cell indices for 320x240: col64 = cx/5, row16 = cy/15, row48 = cy/5
    wire [17:0] col64_full = cx * 9'd410;
    wire [15:0] row16_full = cy * 8'd137;
    wire [16:0] row48_full = cy * 9'd410;
    wire [5:0]  col64 = col64_full[16:11]; // 0..63
    wire [3:0]  row16 = row16_full[14:11]; // 0..15
    wire [5:0]  row48 = row48_full[16:11]; // 0..47

    // Binary-heap mipmap address for L0..L10
    reg [10:0] mip_disp_addr;
    always @(*) begin
        case (disp_lvl)
            4'd0:  mip_disp_addr = 11'd1;
            4'd1:  mip_disp_addr = 11'd2    + {10'd0, col64[5]};
            4'd2:  mip_disp_addr = 11'd4    + {9'd0,  row16[3], col64[5]};
            4'd3:  mip_disp_addr = 11'd8    + {8'd0,  row16[3], col64[5:4]};
            4'd4:  mip_disp_addr = 11'd16   + {7'd0,  row16[3:2], col64[5:4]};
            4'd5:  mip_disp_addr = 11'd32   + {6'd0,  row16[3:2], col64[5:3]};
            4'd6:  mip_disp_addr = 11'd64   + {5'd0,  row16[3:1], col64[5:3]};
            4'd7:  mip_disp_addr = 11'd128  + {4'd0,  row16[3:1], col64[5:2]};
            4'd8:  mip_disp_addr = 11'd256  + {3'd0,  row16[3:0], col64[5:2]};
            4'd9:  mip_disp_addr = 11'd512  + {2'd0,  row16[3:0], col64[5:1]};
            default: mip_disp_addr = 11'd1024 + {1'b0, row16[3:0], col64[5:0]};
        endcase
    end

    // Quantized canvas_bram address for L11..L15
    wire [8:0] col64_x5 = {col64, 2'b00} + {3'd0, col64};
    wire [7:0] row48_x5 = {row48[5:0], 2'b00} + {2'd0, row48[5:0]};

    reg [8:0] qx;
    reg [7:0] qy;
    always @(*) begin
        case (disp_lvl)
            4'd11:   begin qx = col64_x5;            qy = row48_x5;            end // 5x5
            4'd12:   begin qx = {cx[8:1], 1'b0};     qy = {cy[7:2], 2'b00};    end // 2x4
            4'd13:   begin qx = {cx[8:1], 1'b0};     qy = {cy[7:1], 1'b0};     end // 2x2
            4'd14:   begin qx = cx;                  qy = {cy[7:1], 1'b0};     end // 1x2
            default: begin qx = cx;                  qy = cy;                  end // 1x1 full
        endcase
    end
    wire [16:0] quant_canvas_addr = {1'b0, qy, 8'd0} + {3'd0, qy, 6'd0} + {8'd0, qx};

    // Simple 3D bevel & seam flags for L0..L10 using local cell remainders
    wire [2:0] lx5  = cx - col64_x5; // 0..4 inside 5px cell
    wire [3:0] ly15 = cy - ({row16, 4'b0000} - {4'd0, row16}); // 0..14 inside 15px cell

    wire [8:0] block_left_edge_x =
        (disp_lvl == 4'd0) ? (cx == 9'd0) :
        (disp_lvl <= 4'd2) ? (col64[4:0] == 5'd0 && lx5 == 3'd0) :
        (disp_lvl <= 4'd4) ? (col64[3:0] == 4'd0 && lx5 == 3'd0) :
        (disp_lvl <= 4'd6) ? (col64[2:0] == 3'd0 && lx5 == 3'd0) :
        (disp_lvl <= 4'd8) ? (col64[1:0] == 2'd0 && lx5 == 3'd0) :
        (disp_lvl == 4'd9) ? (col64[0]   == 1'b0 && lx5 == 3'd0) :
                             (lx5 == 3'd0);

    wire block_top_edge_y =
        (disp_lvl <= 4'd1) ? (cy == 8'd0) :
        (disp_lvl <= 4'd3) ? (row16[2:0] == 3'd0 && ly15 == 4'd0) :
        (disp_lvl <= 4'd5) ? (row16[1:0] == 2'd0 && ly15 == 4'd0) :
        (disp_lvl <= 4'd7) ? (row16[0]   == 1'b0 && ly15 == 4'd0) :
                             (ly15 == 4'd0);

    wire seam_dark    = (disp_lvl <= 4'd9) && (block_left_edge_x[0] || block_top_edge_y);
    wire bevel_bright = (disp_lvl <= 4'd10) && !seam_dark && (lx5 == 3'd1 || ly15 == 4'd1);
    wire bevel_dark   = (disp_lvl <= 4'd10) && !seam_dark && !bevel_bright && (lx5 == 3'd4 || ly15 == 4'd14);

    // Animated knife blade sweep bar
    wire [9:0] sweep_coord = cut_is_vertical ? {2'b00, cy} : {1'b0, cx};
    wire knife_bar     = in_sweep && (sweep_coord + 10'd2 >= sweep_pos) && (sweep_coord <= sweep_pos + 10'd2);
    wire knife_spark   = in_sweep && (sweep_coord == sweep_pos) && (cut_is_vertical ? (lx5 == 3'd0) : (ly15 == 4'd0));
    wire reveal_flash  = (state == S_REVEAL) && (anim_cnt < 6'd2);

    // --- Stage 1 registers ---
    reg use_mip_r1;
    reg bevel_bright_r1, bevel_dark_r1, seam_dark_r1;
    reg knife_spark_r1, knife_bar_r1, reveal_flash_r1;
    reg building_r1, active_r1;
    reg [1:0] filter_mode_r1;

    always @(posedge clk) begin
        if (rst) begin
            mip_disp_addr_r1     <= 11'd0;
            quant_canvas_addr_r1 <= 17'd0;
            use_mip_r1           <= 1'b0;
            bevel_bright_r1      <= 1'b0;
            bevel_dark_r1        <= 1'b0;
            seam_dark_r1         <= 1'b0;
            knife_spark_r1       <= 1'b0;
            knife_bar_r1         <= 1'b0;
            reveal_flash_r1      <= 1'b0;
            building_r1          <= 1'b0;
            active_r1            <= 1'b0;
            filter_mode_r1       <= 2'b00;
        end else begin
            mip_disp_addr_r1     <= mip_disp_addr;
            quant_canvas_addr_r1 <= quant_canvas_addr;
            use_mip_r1           <= use_mip;
            bevel_bright_r1      <= bevel_bright;
            bevel_dark_r1        <= bevel_dark;
            seam_dark_r1         <= seam_dark;
            knife_spark_r1       <= knife_spark;
            knife_bar_r1         <= knife_bar;
            reveal_flash_r1      <= reveal_flash;
            building_r1          <= is_building;
            active_r1            <= is_building || is_display;
            filter_mode_r1       <= filter_mode;
        end
    end

    // --- Stage 2 registers (aligned with synchronous BRAM read data) ---
    reg use_mip_r2;
    reg bevel_bright_r2, bevel_dark_r2, seam_dark_r2;
    reg knife_spark_r2, knife_bar_r2, reveal_flash_r2;
    reg building_r2, active_r2;
    reg [1:0] filter_mode_r2;

    always @(posedge clk) begin
        if (rst) begin
            use_mip_r2 <= 1'b0;
            bevel_bright_r2 <= 1'b0; bevel_dark_r2 <= 1'b0; seam_dark_r2 <= 1'b0;
            knife_spark_r2 <= 1'b0; knife_bar_r2 <= 1'b0; reveal_flash_r2 <= 1'b0;
            building_r2 <= 1'b0; active_r2 <= 1'b0; filter_mode_r2 <= 2'b00;
        end else begin
            use_mip_r2 <= use_mip_r1;
            bevel_bright_r2 <= bevel_bright_r1; bevel_dark_r2 <= bevel_dark_r1; seam_dark_r2 <= seam_dark_r1;
            knife_spark_r2 <= knife_spark_r1; knife_bar_r2 <= knife_bar_r1; reveal_flash_r2 <= reveal_flash_r1;
            building_r2 <= building_r1; active_r2 <= active_r1; filter_mode_r2 <= filter_mode_r1;
        end
    end

    // --- Stage 3: shade in RGB333, run color_filter, register RGB565 ---
    wire [8:0] base_rgb = use_mip_r2 ? mip_rd_data : canvas_bram_rgb;

    wire [2:0] br = (base_rgb[8:6] == 3'd7) ? 3'd7 : (base_rgb[8:6] + 3'd1);
    wire [2:0] bg = (base_rgb[5:3] == 3'd7) ? 3'd7 : (base_rgb[5:3] + 3'd1);
    wire [2:0] bb = (base_rgb[2:0] == 3'd7) ? 3'd7 : (base_rgb[2:0] + 3'd1);

    wire [2:0] dr = (base_rgb[8:6] == 3'd0) ? 3'd0 : (base_rgb[8:6] - 3'd1);
    wire [2:0] dg = (base_rgb[5:3] == 3'd0) ? 3'd0 : (base_rgb[5:3] - 3'd1);
    wire [2:0] db = (base_rgb[2:0] == 3'd0) ? 3'd0 : (base_rgb[2:0] - 3'd1);

    wire [2:0] fr = (base_rgb[8:6] > 3'd4) ? 3'd7 : (base_rgb[8:6] + 3'd3);
    wire [2:0] fg = (base_rgb[5:3] > 3'd4) ? 3'd7 : (base_rgb[5:3] + 3'd3);
    wire [2:0] fb = (base_rgb[2:0] > 3'd4) ? 3'd7 : (base_rgb[2:0] + 3'd3);

    wire [8:0] shaded_rgb333 =
        reveal_flash_r2 ? {fr, fg, fb} :
        bevel_bright_r2 ? {br, bg, bb} :
        bevel_dark_r2   ? {dr, dg, db} : base_rgb;

    // --- Stage 3 registers: break 19:1 BRAM mux -> shade -> color_filter path ---
    reg [8:0] shaded_rgb333_r3;
    reg       active_r3, building_r3, knife_spark_r3, knife_bar_r3, seam_dark_r3;
    reg [1:0] filter_mode_r3;

    always @(posedge clk) begin
        if (rst) begin
            shaded_rgb333_r3 <= 9'd0;
            active_r3        <= 1'b0;
            building_r3      <= 1'b0;
            knife_spark_r3   <= 1'b0;
            knife_bar_r3     <= 1'b0;
            seam_dark_r3     <= 1'b0;
            filter_mode_r3   <= 2'b00;
        end else begin
            shaded_rgb333_r3 <= shaded_rgb333;
            active_r3        <= active_r2;
            building_r3      <= building_r2;
            knife_spark_r3   <= knife_spark_r2;
            knife_bar_r3     <= knife_bar_r2;
            seam_dark_r3     <= seam_dark_r2;
            filter_mode_r3   <= filter_mode_r2;
        end
    end

    // --- Stage 4: color_filter + register final RGB565 overlay output ---
    wire [15:0] shaded_rgb565;
    color_filter u_kiru_filter (
        .rgb333(shaded_rgb333_r3),
        .filter_mode(filter_mode_r3),
        .rgb565(shaded_rgb565)
    );

    always @(posedge clk) begin
        if (rst) begin
            kiru_overlay_en  <= 1'b0;
            kiru_overlay_rgb <= 16'h0000;
        end else begin
            kiru_overlay_en <= active_r3;

            if (!active_r3) begin
                kiru_overlay_rgb <= 16'h0000;
            end else if (building_r3) begin
                kiru_overlay_rgb <= 16'h1126; // Dark slate during 0.84 ms build
            end else if (knife_spark_r3) begin
                kiru_overlay_rgb <= 16'hFFFF; // Bright spark
            end else if (knife_bar_r3) begin
                kiru_overlay_rgb <= 16'h9F5F; // Cyan-white knife glint
            end else if (seam_dark_r3) begin
                kiru_overlay_rgb <= 16'h2104; // Dark cut seam
            end else begin
                kiru_overlay_rgb <= shaded_rgb565;
            end
        end
    end

endmodule
