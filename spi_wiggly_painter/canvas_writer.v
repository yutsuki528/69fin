`timescale 1ns / 1ps

// Touch drawing engine with Bresenham line interpolation, rounded brush stamper,
// and clear mux for canvas_bram (320 x 240 x 9-bit RGB333). Background = 9'h1FF (white).
module canvas_writer (
    input  wire        clk,
    input  wire        rst,
    input  wire [8:0]  touch_x,      // 0..319
    input  wire [7:0]  touch_y,      // 0..239
    input  wire        touch_down,
    input  wire [8:0]  brush_rgb,    // 9-bit RGB333 (or 9'h1FF when eraser active)
    input  wire [1:0]  brush_size,   // 0: r=1 (3x3), 1: r=2 (5x5), 2/3: r=4 (9x9)
    input  wire        clear_active,
    input  wire [16:0] clear_addr,
    input  wire        draw_disable,
    output reg         bram_we,
    output reg  [16:0] bram_wr_addr,
    output reg  [8:0]  bram_wr_data
);

    localparam [8:0] PAPER_RGB = 9'h1FF;

    localparam [1:0] S_IDLE  = 2'd0;
    localparam [1:0] S_STAMP = 2'd1;
    localparam [1:0] S_STEP  = 2'd2;

    reg [1:0] state;
    reg       stroke_active;
    reg [8:0] ink;
    reg signed [4:0] radius;

    reg signed [10:0] prev_x, prev_y;
    reg signed [10:0] cur_x, cur_y;
    reg signed [10:0] target_x, target_y;

    reg signed [11:0] b_dx;   // >= 0
    reg signed [11:0] b_dy;   // <= 0
    reg signed [11:0] b_err;
    reg signed [1:0]  b_sx;   // -1 or +1
    reg signed [1:0]  b_sy;   // -1 or +1

    reg signed [4:0] ox, oy;

    wire signed [10:0] tx = $signed({2'b00, touch_x});
    wire signed [10:0] ty = $signed({3'b000, touch_y});

    wire signed [4:0] sel_radius = (brush_size == 2'd0) ? 5'sd1 :
                                   (brush_size == 2'd1) ? 5'sd2 : 5'sd4;

    wire signed [11:0] diff_x     = $signed({tx[10], tx}) - $signed({prev_x[10], prev_x});
    wire signed [11:0] diff_y     = $signed({ty[10], ty}) - $signed({prev_y[10], prev_y});
    wire signed [11:0] abs_dx     = diff_x[11] ? -diff_x : diff_x;
    wire signed [11:0] neg_abs_dy = diff_y[11] ? diff_y : -diff_y; // <= 0
    wire signed [1:0]  setup_sx   = (prev_x < tx) ? 2'sd1 : -2'sd1;
    wire signed [1:0]  setup_sy   = (prev_y < ty) ? 2'sd1 : -2'sd1;

    wire signed [11:0] px = $signed({cur_x[10], cur_x}) + $signed({{7{ox[4]}}, ox});
    wire signed [11:0] py = $signed({cur_y[10], cur_y}) + $signed({{7{oy[4]}}, oy});
    wire px_in_bounds = (px >= 12'sd0) && (px < 12'sd320) &&
                        (py >= 12'sd0) && (py < 12'sd240);

    // y * 320 + x = (y << 8) + (y << 6) + x (zero multipliers!)
    wire [7:0]  py_u = py[7:0];
    wire [16:0] stamp_addr = {1'b0, py_u, 8'd0} + {3'd0, py_u, 6'd0} + {8'd0, px[8:0]};

    wire [4:0] abs_ox = ox[4] ? (~ox + 5'd1) : ox;
    wire [4:0] abs_oy = oy[4] ? (~oy + 5'd1) : oy;
    wire [7:0] ox2_oy2 = (abs_ox * abs_ox) + (abs_oy * abs_oy);
    wire in_brush_mask = (radius == 5'sd1) ? 1'b1 :
                         (radius == 5'sd2) ? !((abs_ox == 5'd2) && (abs_oy == 5'd2)) :
                                             (ox2_oy2 <= 8'd18);

    wire signed [12:0] e2 = $signed({b_err, 1'b0});
    wire step_x = (e2 >= $signed({b_dy[11], b_dy}));
    wire step_y = (e2 <= $signed({b_dx[11], b_dx}));
    wire signed [11:0] next_err = b_err + (step_x ? b_dy : 12'sd0) + (step_y ? b_dx : 12'sd0);

    always @(posedge clk) begin
        if (rst) begin
            state         <= S_IDLE;
            stroke_active <= 1'b0;
            ink           <= 9'h000;
            radius        <= 5'sd1;
            prev_x        <= 11'sd0;
            prev_y        <= 11'sd0;
            cur_x         <= 11'sd0;
            cur_y         <= 11'sd0;
            target_x      <= 11'sd0;
            target_y      <= 11'sd0;
            b_dx          <= 12'sd0;
            b_dy          <= 12'sd0;
            b_err         <= 12'sd0;
            b_sx          <= 2'sd1;
            b_sy          <= 2'sd1;
            ox            <= 5'sd0;
            oy            <= 5'sd0;
            bram_we       <= 1'b0;
            bram_wr_addr  <= 17'd0;
            bram_wr_data  <= PAPER_RGB;
        end else if (clear_active) begin
            // Clear takes absolute priority over drawing (writes white paper)
            state         <= S_IDLE;
            stroke_active <= 1'b0;
            bram_we       <= 1'b1;
            bram_wr_addr  <= clear_addr;
            bram_wr_data  <= PAPER_RGB;
        end else begin
            bram_we <= 1'b0;

            case (state)
                S_IDLE: begin
                    if (!draw_disable && touch_down) begin
                        ink    <= brush_rgb;
                        radius <= sel_radius;
                        ox     <= -sel_radius;
                        oy     <= -sel_radius;

                        if (!stroke_active) begin
                            cur_x         <= tx;
                            cur_y         <= ty;
                            target_x      <= tx;
                            target_y      <= ty;
                            prev_x        <= tx;
                            prev_y        <= ty;
                            stroke_active <= 1'b1;
                            b_dx          <= 12'sd0;
                            b_dy          <= 12'sd0;
                            b_err         <= 12'sd0;
                            state         <= S_STAMP;
                        end else if ((tx != prev_x) || (ty != prev_y)) begin
                            cur_x    <= prev_x;
                            cur_y    <= prev_y;
                            target_x <= tx;
                            target_y <= ty;
                            prev_x   <= tx;
                            prev_y   <= ty;
                            b_dx     <= abs_dx;
                            b_dy     <= neg_abs_dy;
                            b_err    <= abs_dx + neg_abs_dy;
                            b_sx     <= setup_sx;
                            b_sy     <= setup_sy;
                            state    <= S_STAMP;
                        end
                    end else begin
                        stroke_active <= 1'b0;
                    end
                end

                S_STAMP: begin
                    if (px_in_bounds && in_brush_mask) begin
                        bram_we      <= 1'b1;
                        bram_wr_addr <= stamp_addr;
                        bram_wr_data <= ink;
                    end

                    if (ox < radius) begin
                        ox <= ox + 5'sd1;
                    end else if (oy < radius) begin
                        ox <= -radius;
                        oy <= oy + 5'sd1;
                    end else begin
                        state <= S_STEP;
                    end
                end

                S_STEP: begin
                    if ((cur_x == target_x) && (cur_y == target_y)) begin
                        state <= S_IDLE;
                    end else begin
                        b_err <= next_err;
                        if (step_x) cur_x <= cur_x + $signed({{9{b_sx[1]}}, b_sx});
                        if (step_y) cur_y <= cur_y + $signed({{9{b_sy[1]}}, b_sy});
                        ox    <= -radius;
                        oy    <= -radius;
                        state <= S_STAMP;
                    end
                end

                default: state <= S_IDLE;
            endcase
        end
    end

endmodule
