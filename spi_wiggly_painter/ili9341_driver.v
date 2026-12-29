`timescale 1ns / 1ps

// ILI9341 320x240 Landscape SPI LCD driver (RGB565, SPI Mode 0).
// Holds each (pix_x, pix_y) steady for 4 clk cycles before latching pixel_rgb565,
// matching the 3-stage render pipeline in top.v.
module ili9341_driver #(
    parameter integer SPI_HALF_DIV = 4,     // 12.5 MHz SCK at 100 MHz sysclk
    parameter integer SIM_FAST     = 0,     // 1 = shorten power-on/sleep delays for simulation
    parameter [7:0]   MADCTL_VAL   = 8'h28  // Landscape 320x240, BGR order
) (
    input  wire        clk,
    input  wire        rst,
    input  wire [15:0] pixel_rgb565,
    output reg  [8:0]  pix_x,        // 0..319
    output reg  [7:0]  pix_y,        // 0..239
    output reg         frame_tick,   // 1-cycle pulse at end of each full frame
    output reg         lcd_ready,
    output reg         lcd_cs,
    output reg         lcd_rst,
    output reg         lcd_dc,
    output reg         lcd_sck,
    output reg         lcd_mosi,
    output wire        lcd_led
);

    assign lcd_led = 1'b1;

    localparam integer WAIT_20MS  = SIM_FAST ? 8 : 2000000;
    localparam integer WAIT_120MS = SIM_FAST ? 8 : 12000000;

    localparam [2:0] S_HW_RST_LOW  = 3'd0;
    localparam [2:0] S_HW_RST_HIGH = 3'd1;
    localparam [2:0] S_INIT_ROM    = 3'd2;
    localparam [2:0] S_DELAY       = 3'd3;
    localparam [2:0] S_FRAME_HDR   = 3'd4;
    localparam [2:0] S_PIX_SETTLE  = 3'd5;
    localparam [2:0] S_SPI_SHIFT   = 3'd6;

    // Compact Init ROM entry: {is_cmd, is_delay120ms, byte[7:0]}
    // When is_delay120ms == 1 (and is_cmd == 1), wait 120 ms after sending the byte.
    localparam integer INIT_LEN = 49;
    function [9:0] init_rom;
        input [5:0] idx;
        begin
            case (idx)
                6'd0:  init_rom = {1'b1, 1'b1, 8'h01}; // SWRESET + 120ms
                6'd1:  init_rom = {1'b1, 1'b0, 8'hCF};
                6'd2:  init_rom = {1'b0, 1'b0, 8'h00};
                6'd3:  init_rom = {1'b0, 1'b0, 8'hC1};
                6'd4:  init_rom = {1'b0, 1'b0, 8'h30};
                6'd5:  init_rom = {1'b1, 1'b0, 8'hED};
                6'd6:  init_rom = {1'b0, 1'b0, 8'h64};
                6'd7:  init_rom = {1'b0, 1'b0, 8'h03};
                6'd8:  init_rom = {1'b0, 1'b0, 8'h12};
                6'd9:  init_rom = {1'b0, 1'b0, 8'h81};
                6'd10: init_rom = {1'b1, 1'b0, 8'hE8};
                6'd11: init_rom = {1'b0, 1'b0, 8'h85};
                6'd12: init_rom = {1'b0, 1'b0, 8'h00};
                6'd13: init_rom = {1'b0, 1'b0, 8'h78};
                6'd14: init_rom = {1'b1, 1'b0, 8'hCB};
                6'd15: init_rom = {1'b0, 1'b0, 8'h39};
                6'd16: init_rom = {1'b0, 1'b0, 8'h2C};
                6'd17: init_rom = {1'b0, 1'b0, 8'h00};
                6'd18: init_rom = {1'b0, 1'b0, 8'h34};
                6'd19: init_rom = {1'b0, 1'b0, 8'h02};
                6'd20: init_rom = {1'b1, 1'b0, 8'hF7};
                6'd21: init_rom = {1'b0, 1'b0, 8'h20};
                6'd22: init_rom = {1'b1, 1'b0, 8'hEA};
                6'd23: init_rom = {1'b0, 1'b0, 8'h00};
                6'd24: init_rom = {1'b0, 1'b0, 8'h00};
                6'd25: init_rom = {1'b1, 1'b0, 8'hC0}; // Power control 1
                6'd26: init_rom = {1'b0, 1'b0, 8'h23};
                6'd27: init_rom = {1'b1, 1'b0, 8'hC1}; // Power control 2
                6'd28: init_rom = {1'b0, 1'b0, 8'h10};
                6'd29: init_rom = {1'b1, 1'b0, 8'hC5}; // VCOM 1
                6'd30: init_rom = {1'b0, 1'b0, 8'h3E};
                6'd31: init_rom = {1'b0, 1'b0, 8'h28};
                6'd32: init_rom = {1'b1, 1'b0, 8'hC7}; // VCOM 2
                6'd33: init_rom = {1'b0, 1'b0, 8'h86};
                6'd34: init_rom = {1'b1, 1'b0, 8'h36}; // MADCTL
                6'd35: init_rom = {1'b0, 1'b0, MADCTL_VAL};
                6'd36: init_rom = {1'b1, 1'b0, 8'h3A}; // COLMOD (16-bit RGB565)
                6'd37: init_rom = {1'b0, 1'b0, 8'h55};
                6'd38: init_rom = {1'b1, 1'b0, 8'hB1}; // Frame rate
                6'd39: init_rom = {1'b0, 1'b0, 8'h00};
                6'd40: init_rom = {1'b0, 1'b0, 8'h18};
                6'd41: init_rom = {1'b1, 1'b0, 8'hB6}; // Display function
                6'd42: init_rom = {1'b0, 1'b0, 8'h08};
                6'd43: init_rom = {1'b0, 1'b0, 8'h82};
                6'd44: init_rom = {1'b0, 1'b0, 8'h27};
                6'd45: init_rom = {1'b1, 1'b0, 8'hF2}; // 3Gamma disable
                6'd46: init_rom = {1'b0, 1'b0, 8'h00};
                6'd47: init_rom = {1'b1, 1'b1, 8'h11}; // SLPOUT + 120ms
                6'd48: init_rom = {1'b1, 1'b1, 8'h29}; // DISPON + 120ms
                default: init_rom = 10'd0;
            endcase
        end
    endfunction

    // Frame address window header: CASET (0..319), PASET (0..239), RAMWR
    localparam integer HDR_LEN = 11;
    function [8:0] hdr_rom; // {is_cmd, byte[7:0]}
        input [3:0] idx;
        begin
            case (idx)
                4'd0:  hdr_rom = {1'b1, 8'h2A}; // CASET
                4'd1:  hdr_rom = {1'b0, 8'h00};
                4'd2:  hdr_rom = {1'b0, 8'h00};
                4'd3:  hdr_rom = {1'b0, 8'h01};
                4'd4:  hdr_rom = {1'b0, 8'h3F}; // 319
                4'd5:  hdr_rom = {1'b1, 8'h2B}; // PASET
                4'd6:  hdr_rom = {1'b0, 8'h00};
                4'd7:  hdr_rom = {1'b0, 8'h00};
                4'd8:  hdr_rom = {1'b0, 8'h00};
                4'd9:  hdr_rom = {1'b0, 8'hEF}; // 239
                4'd10: hdr_rom = {1'b1, 8'h2C}; // RAMWR
                default: hdr_rom = 9'd0;
            endcase
        end
    endfunction

    reg [2:0]  state;
    reg [2:0]  ret_state;
    reg [23:0] delay_cnt;
    reg [23:0] delay_target;
    reg [5:0]  init_idx;
    reg [3:0]  hdr_idx;
    reg [2:0]  settle_cnt;

    // SPI byte/halfword shifter
    reg [15:0] shift_reg;
    reg [4:0]  bits_left;   // 8 for cmd/data, 16 for pixel
    reg [7:0]  div_cnt;
    reg        sck_phase;   // 0 = drive low half, 1 = hold high half

    wire [9:0] cur_init = init_rom(init_idx);
    wire [8:0] cur_hdr  = hdr_rom(hdr_idx);

    always @(posedge clk) begin
        if (rst) begin
            state        <= S_HW_RST_LOW;
            ret_state    <= S_INIT_ROM;
            delay_cnt    <= 24'd0;
            delay_target <= WAIT_20MS;
            init_idx     <= 6'd0;
            hdr_idx      <= 4'd0;
            settle_cnt   <= 3'd0;
            pix_x        <= 9'd0;
            pix_y        <= 8'd0;
            frame_tick   <= 1'b0;
            lcd_ready    <= 1'b0;
            lcd_cs       <= 1'b1;
            lcd_rst      <= 1'b0;
            lcd_dc       <= 1'b1;
            lcd_sck      <= 1'b0;
            lcd_mosi     <= 1'b0;
            shift_reg    <= 16'd0;
            bits_left    <= 5'd0;
            div_cnt      <= 8'd0;
            sck_phase    <= 1'b0;
        end else begin
            frame_tick <= 1'b0;

            case (state)
                S_HW_RST_LOW: begin
                    lcd_rst <= 1'b0;
                    lcd_cs  <= 1'b1;
                    lcd_sck <= 1'b0;
                    if (delay_cnt >= WAIT_20MS - 1) begin
                        delay_cnt <= 24'd0;
                        lcd_rst   <= 1'b1;
                        state     <= S_HW_RST_HIGH;
                    end else begin
                        delay_cnt <= delay_cnt + 24'd1;
                    end
                end

                S_HW_RST_HIGH: begin
                    if (delay_cnt >= WAIT_120MS - 1) begin
                        delay_cnt <= 24'd0;
                        init_idx  <= 6'd0;
                        state     <= S_INIT_ROM;
                    end else begin
                        delay_cnt <= delay_cnt + 24'd1;
                    end
                end

                S_INIT_ROM: begin
                    if (init_idx >= INIT_LEN) begin
                        lcd_ready <= 1'b1;
                        hdr_idx   <= 4'd0;
                        state     <= S_FRAME_HDR;
                    end else begin
                        lcd_cs    <= 1'b0;
                        lcd_dc    <= ~cur_init[9]; // 1 = data, 0 = cmd
                        lcd_sck   <= 1'b0;
                        shift_reg <= {cur_init[7:0], 8'h00};
                        lcd_mosi  <= cur_init[7];
                        bits_left <= 5'd8;
                        div_cnt   <= 8'd0;
                        sck_phase <= 1'b0;
                        init_idx  <= init_idx + 6'd1;
                        if (cur_init[8]) begin
                            delay_target <= WAIT_120MS;
                            delay_cnt    <= 24'd0;
                            ret_state    <= S_DELAY;
                        end else begin
                            ret_state <= S_INIT_ROM;
                        end
                        state <= S_SPI_SHIFT;
                    end
                end

                S_DELAY: begin
                    lcd_cs  <= 1'b1;
                    lcd_sck <= 1'b0;
                    if (delay_cnt >= delay_target - 1) begin
                        delay_cnt <= 24'd0;
                        state     <= S_INIT_ROM;
                    end else begin
                        delay_cnt <= delay_cnt + 24'd1;
                    end
                end

                S_FRAME_HDR: begin
                    if (hdr_idx >= HDR_LEN) begin
                        pix_x      <= 9'd0;
                        pix_y      <= 8'd0;
                        settle_cnt <= 3'd0;
                        state      <= S_PIX_SETTLE;
                    end else begin
                        lcd_cs    <= 1'b0;
                        lcd_dc    <= ~cur_hdr[8];
                        lcd_sck   <= 1'b0;
                        shift_reg <= {cur_hdr[7:0], 8'h00};
                        lcd_mosi  <= cur_hdr[7];
                        bits_left <= 5'd8;
                        div_cnt   <= 8'd0;
                        sck_phase <= 1'b0;
                        hdr_idx   <= hdr_idx + 4'd1;
                        ret_state <= S_FRAME_HDR;
                        state     <= S_SPI_SHIFT;
                    end
                end

                S_PIX_SETTLE: begin
                    // Allow 6 cycles for 4-stage Kiru / wiggle+bram+filter pipelines to settle
                    if (settle_cnt == 3'd5) begin
                        settle_cnt <= 3'd0;
                        lcd_cs     <= 1'b0;
                        lcd_dc     <= 1'b1;
                        lcd_sck    <= 1'b0;
                        shift_reg  <= pixel_rgb565;
                        lcd_mosi   <= pixel_rgb565[15];
                        bits_left  <= 5'd16;
                        div_cnt    <= 8'd0;
                        sck_phase  <= 1'b0;
                        ret_state  <= S_PIX_SETTLE;
                        state      <= S_SPI_SHIFT;
                    end else begin
                        settle_cnt <= settle_cnt + 3'd1;
                    end
                end

                S_SPI_SHIFT: begin
                    if (div_cnt >= SPI_HALF_DIV - 1) begin
                        div_cnt <= 8'd0;
                        if (!sck_phase) begin
                            // Rising edge: ILI9341 samples MOSI
                            lcd_sck   <= 1'b1;
                            sck_phase <= 1'b1;
                        end else begin
                            // Falling edge: shift next bit
                            lcd_sck   <= 1'b0;
                            sck_phase <= 1'b0;
                            if (bits_left == 5'd1) begin
                                if (ret_state == S_PIX_SETTLE) begin
                                    if (pix_x == 9'd319) begin
                                        pix_x <= 9'd0;
                                        if (pix_y == 8'd239) begin
                                            pix_y      <= 8'd0;
                                            frame_tick <= 1'b1;
                                            lcd_cs     <= 1'b1;
                                            hdr_idx    <= 4'd0;
                                            state      <= S_FRAME_HDR;
                                        end else begin
                                            pix_y <= pix_y + 8'd1;
                                            state <= S_PIX_SETTLE;
                                        end
                                    end else begin
                                        pix_x <= pix_x + 9'd1;
                                        state <= S_PIX_SETTLE;
                                    end
                                end else begin
                                    state <= ret_state;
                                end
                            end else begin
                                bits_left <= bits_left - 5'd1;
                                shift_reg <= {shift_reg[14:0], 1'b0};
                                lcd_mosi  <= shift_reg[14];
                            end
                        end
                    end else begin
                        div_cnt <= div_cnt + 8'd1;
                    end
                end

                default: state <= S_HW_RST_LOW;
            endcase
        end
    end

endmodule
