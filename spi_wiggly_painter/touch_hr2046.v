`timescale 1ns / 1ps

// SPI reader for HR2046 / XPT2046 resistive touchscreen controller.
// Performs 4-sample averaging with T_IRQ lift-off spike rejection and linear
// calibration to 320x240 landscape coordinates.
module touch_hr2046 #(
    parameter integer CLK_HALF_DIV    = 50,     // 1 MHz T_CLK at 100 MHz sysclk
    parameter integer DEBOUNCE_CYCLES = 100000, // 1 ms T_IRQ debounce
    parameter integer X_MIN           = 220,
    parameter integer X_MAX           = 3850,
    parameter integer Y_MIN           = 220,
    parameter integer Y_MAX           = 3850,
    parameter integer SWAP_XY         = 0,
    parameter integer INV_X           = 0,
    parameter integer INV_Y           = 0
) (
    input  wire       clk,
    input  wire       rst,
    input  wire       flip_180,
    input  wire       t_irq,      // active-low touch interrupt from HR2046
    input  wire       t_do,       // MISO from HR2046
    output reg        t_clk,      // SPI clock (idle low, Mode 0)
    output reg        t_cs,       // active-low chip select
    output reg        t_din,      // MOSI to HR2046
    output reg        touch_down,
    output reg  [8:0] touch_x,    // 0..319
    output reg  [7:0] touch_y     // 0..239
);

    localparam [7:0] CMD_READ_X = 8'hD0; // 12-bit differential X, PENIRQ enabled
    localparam [7:0] CMD_READ_Y = 8'h90; // 12-bit differential Y, PENIRQ enabled

    localparam [2:0] S_IDLE     = 3'd0;
    localparam [2:0] S_DEBOUNCE = 3'd1;
    localparam [2:0] S_SPI_START= 3'd2;
    localparam [2:0] S_SPI_HIGH = 3'd3;
    localparam [2:0] S_SPI_LOW  = 3'd4;
    localparam [2:0] S_CALC     = 3'd5;
    localparam [2:0] S_GAP      = 3'd6;

    // 2-FF input synchronizers
    reg irq_s0, irq_s1;
    reg do_s0,  do_s1;
    always @(posedge clk) begin
        if (rst) begin
            irq_s0 <= 1'b1;
            irq_s1 <= 1'b1;
            do_s0  <= 1'b0;
            do_s1  <= 1'b0;
        end else begin
            irq_s0 <= t_irq;
            irq_s1 <= irq_s0;
            do_s0  <= t_do;
            do_s1  <= do_s0;
        end
    end
    wire irq_n = irq_s1;

    reg [2:0]  state;
    reg [19:0] wait_cnt;
    reg [15:0] div_cnt;
    reg [4:0]  bit_idx;    // 0..23
    reg [2:0]  sample_idx; // 0..7 (even=X, odd=Y -> 4 pairs)
    reg [7:0]  cmd_shift;
    reg [11:0] adc_shift;
    reg [13:0] sum_x, sum_y;

    // Calculation helpers (averaged 12-bit values)
    wire [11:0] avg_x = sum_x[13:2];
    wire [11:0] avg_y = sum_y[13:2];

    wire [11:0] raw_a = SWAP_XY ? avg_y : avg_x;
    wire [11:0] raw_b = SWAP_XY ? avg_x : avg_y;

    wire [11:0] clamped_a = (raw_a <= X_MIN) ? 12'd0 :
                            (raw_a >= X_MAX) ? (X_MAX - X_MIN) : (raw_a - X_MIN);
    wire [11:0] clamped_b = (raw_b <= Y_MIN) ? 12'd0 :
                            (raw_b >= Y_MAX) ? (Y_MAX - Y_MIN) : (raw_b - Y_MIN);

    // Linear scale [0..3630] -> [0..319] via *180 >> 11, and -> [0..239] via *135 >> 11
    wire [21:0] scaled_x_full = clamped_a * 10'd180;
    wire [21:0] scaled_y_full = clamped_b * 10'd135;
    wire [8:0]  sx_base = (scaled_x_full[21:11] > 11'd319) ? 9'd319 : scaled_x_full[19:11];
    wire [7:0]  sy_base = (scaled_y_full[21:11] > 11'd239) ? 8'd239 : scaled_y_full[18:11];

    wire [8:0]  sx_inv  = INV_X ? (9'd319 - sx_base) : sx_base;
    wire [7:0]  sy_inv  = INV_Y ? (8'd239 - sy_base) : sy_base;

    wire [8:0]  sx_final = flip_180 ? (9'd319 - sx_inv) : sx_inv;
    wire [7:0]  sy_final = flip_180 ? (8'd239 - sy_inv) : sy_inv;

    always @(posedge clk) begin
        if (rst) begin
            state      <= S_IDLE;
            t_clk      <= 1'b0;
            t_cs       <= 1'b1;
            t_din      <= 1'b0;
            touch_down <= 1'b0;
            touch_x    <= 9'd0;
            touch_y    <= 8'd0;
            wait_cnt   <= 20'd0;
            div_cnt    <= 16'd0;
            bit_idx    <= 5'd0;
            sample_idx <= 3'd0;
            cmd_shift  <= 8'd0;
            adc_shift  <= 12'd0;
            sum_x      <= 14'd0;
            sum_y      <= 14'd0;
        end else begin
            case (state)
                S_IDLE: begin
                    t_clk <= 1'b0;
                    t_cs  <= 1'b1;
                    t_din <= 1'b0;
                    if (irq_n == 1'b0) begin
                        wait_cnt <= 20'd0;
                        state    <= S_DEBOUNCE;
                    end else begin
                        touch_down <= 1'b0;
                    end
                end

                S_DEBOUNCE: begin
                    if (irq_n == 1'b1) begin
                        touch_down <= 1'b0;
                        state      <= S_IDLE;
                    end else if (wait_cnt >= DEBOUNCE_CYCLES - 1) begin
                        sample_idx <= 3'd0;
                        sum_x      <= 14'd0;
                        sum_y      <= 14'd0;
                        state      <= S_SPI_START;
                    end else begin
                        wait_cnt <= wait_cnt + 20'd1;
                    end
                end

                S_SPI_START: begin
                    t_cs      <= 1'b0;
                    t_clk     <= 1'b0;
                    bit_idx   <= 5'd0;
                    adc_shift <= 12'd0;
                    cmd_shift <= sample_idx[0] ? CMD_READ_Y : CMD_READ_X;
                    t_din     <= sample_idx[0] ? CMD_READ_Y[7] : CMD_READ_X[7];
                    div_cnt   <= 16'd0;
                    state     <= S_SPI_HIGH;
                end

                S_SPI_HIGH: begin
                    // Hold MOSI low half-period, then raise SCLK and sample MISO
                    if (div_cnt >= CLK_HALF_DIV - 1) begin
                        div_cnt <= 16'd0;
                        t_clk   <= 1'b1;
                        // Clocks 9..20 (10th..21st rising edge) carry D11..D0
                        if (bit_idx >= 5'd9 && bit_idx <= 5'd20) begin
                            adc_shift <= {adc_shift[10:0], do_s1};
                        end
                        state <= S_SPI_LOW;
                    end else begin
                        div_cnt <= div_cnt + 16'd1;
                    end
                end

                S_SPI_LOW: begin
                    // Hold SCLK high half-period, then drop SCLK and advance MOSI
                    if (div_cnt >= CLK_HALF_DIV - 1) begin
                        div_cnt <= 16'd0;
                        t_clk   <= 1'b0;
                        if (bit_idx == 5'd23) begin
                            if (sample_idx[0] == 1'b0) begin
                                sum_x <= sum_x + {2'b00, adc_shift};
                            end else begin
                                sum_y <= sum_y + {2'b00, adc_shift};
                            end

                            if (sample_idx == 3'd7) begin
                                t_cs  <= 1'b1;
                                t_din <= 1'b0;
                                state <= S_CALC;
                            end else begin
                                sample_idx <= sample_idx + 3'd1;
                                t_cs       <= 1'b1;
                                t_din      <= 1'b0;
                                state      <= S_SPI_START;
                            end
                        end else begin
                            bit_idx <= bit_idx + 5'd1;
                            if (bit_idx < 5'd7) begin
                                cmd_shift <= {cmd_shift[6:0], 1'b0};
                                t_din     <= cmd_shift[6];
                            end else begin
                                t_din <= 1'b0;
                            end
                            state <= S_SPI_HIGH;
                        end
                    end else begin
                        div_cnt <= div_cnt + 16'd1;
                    end
                end

                S_CALC: begin
                    // Reject lift-off spikes: only publish if stylus is still down
                    if (irq_n == 1'b0) begin
                        touch_x    <= sx_final;
                        touch_y    <= sy_final;
                        touch_down <= 1'b1;
                        wait_cnt   <= 20'd0;
                        state      <= S_GAP;
                    end else begin
                        touch_down <= 1'b0;
                        state      <= S_IDLE;
                    end
                end

                S_GAP: begin
                    if (irq_n == 1'b1) begin
                        touch_down <= 1'b0;
                        state      <= S_IDLE;
                    end else if (wait_cnt >= DEBOUNCE_CYCLES - 1) begin
                        sample_idx <= 3'd0;
                        sum_x      <= 14'd0;
                        sum_y      <= 14'd0;
                        state      <= S_SPI_START;
                    end else begin
                        wait_cnt <= wait_cnt + 20'd1;
                    end
                end

                default: state <= S_IDLE;
            endcase
        end
    end

endmodule
