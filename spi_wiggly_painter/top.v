`timescale 1ns / 1ps

module top (
    input  wire        clk,        // 100 MHz Basys 3 clock
    input  wire        rst,        // btnD (U17): Reset & clear canvas
    input  wire        btnC,       // Bomb animation & clear canvas
    input  wire        btnU,       // Kiru Mosaic trigger (and manual step when sw[14]=1)
    input  wire        btnL,       // Toggle Wiggle ON/OFF (default OFF)
    input  wire        btnR,       // Load built-in 320x240 picture (1:1)
    input  wire [15:0] sw,         // [8:6]=R prio, [5:3]=G prio, [2:0]=B prio (Strong>Middle>Weak),
                                   // [9]=touch 180 flip, [11:10]=filter, [13:12]=brush,
                                   // [14]=Kiru manual, [15]=Eraser
    output wire [15:0] led,
    output wire [3:0]  AN,
    output wire [6:0]  SEG,
    // Pmod JA: ILI9341 320x240 Landscape SPI LCD
    output wire        lcd_cs,
    output wire        lcd_rst,
    output wire        lcd_dc,
    output wire        lcd_mosi,
    output wire        lcd_sck,
    output wire        lcd_led,
    // Pmod JB: HR2046 Resistive Touch SPI (used for tap-to-slice Kiru Mosaic)
    output wire        t_clk,
    output wire        t_cs,
    output wire        t_din,
    input  wire        t_do,
    input  wire        t_irq,
    // USB HID (PS/2 Mouse for drawing & cursor)
    inout  wire        ps2_clk,
    inout  wire        ps2_data
);

    // Pre-declare cross-module control wires so elaboration has zero ordering warnings
    wire bomb_busy;
    wire kiru_busy;
    wire load_busy;
    wire kiru_bram_rd_en;
    wire [16:0] kiru_bram_rd_addr;
    wire [8:0]  canvas_rgb333;

    // --- Debounced push buttons ---
    wire rst_level;
    wire btnC_rise, btnU_rise, btnL_rise, btnR_rise;

    btn_debounce u_deb_rst  (.clk(clk), .rst(1'b0),      .btn_in(rst),  .btn_level(rst_level), .btn_rise());
    btn_debounce u_deb_btnC (.clk(clk), .rst(rst_level), .btn_in(btnC), .btn_level(), .btn_rise(btnC_rise));
    btn_debounce u_deb_btnU (.clk(clk), .rst(rst_level), .btn_in(btnU), .btn_level(), .btn_rise(btnU_rise));
    btn_debounce u_deb_btnL (.clk(clk), .rst(rst_level), .btn_in(btnL), .btn_level(), .btn_rise(btnL_rise));
    btn_debounce u_deb_btnR (.clk(clk), .rst(rst_level), .btn_in(btnR), .btn_level(), .btn_rise(btnR_rise));

    // --- Switch controls: priority RGB (Strong > Middle > Weak) + non-overridable Eraser ---
    function [2:0] prio_rgb3;
        input [2:0] s; // s[2]=Strong (MSB), s[1]=Middle, s[0]=Weak (LSB)
        begin
            if (s[2])      prio_rgb3 = 3'd7;
            else if (s[1]) prio_rgb3 = 3'd4;
            else if (s[0]) prio_rgb3 = 3'd2;
            else           prio_rgb3 = 3'd0;
        end
    endfunction

    function [2:0] prio_lvl;
        input [2:0] s;
        begin
            if (s[2])      prio_lvl = 3'd3;
            else if (s[1]) prio_lvl = 3'd2;
            else if (s[0]) prio_lvl = 3'd1;
            else           prio_lvl = 3'd0;
        end
    endfunction

    wire       eraser_on   = sw[15];
    wire [2:0] sw_r        = sw[8:6];
    wire [2:0] sw_g        = sw[5:3];
    wire [2:0] sw_b        = sw[2:0];
    wire [2:0] prio_r      = prio_rgb3(sw_r);
    wire [2:0] prio_g      = prio_rgb3(sw_g);
    wire [2:0] prio_b      = prio_rgb3(sw_b);
    wire [2:0] disp_r      = prio_lvl(sw_r);
    wire [2:0] disp_g      = prio_lvl(sw_g);
    wire [2:0] disp_b      = prio_lvl(sw_b);
    wire [8:0] active_rgb  = eraser_on ? 9'h1FF : {prio_r, prio_g, prio_b};
    wire [1:0] filter_mode = sw[11:10];
    wire [1:0] brush_size  = sw[13:12];
    wire       kiru_manual = sw[14];
    wire       touch_flip  = sw[9];

    // --- Wiggle toggle (default OFF!) ---
    reg wiggle_en;
    always @(posedge clk) begin
        if (rst_level) begin
            wiggle_en <= 1'b0;
        end else if (btnL_rise) begin
            wiggle_en <= ~wiggle_en;
        end
    end

    // --- USB HID (PS/2 Mouse, 640x480 space -> divide by 2 for 320x240 precision) ---
    reg [2:0]  mouse_cfg_step = 3'd0;
    reg [11:0] mouse_val;
    reg        mouse_setx, mouse_sety, mouse_setmax_x, mouse_setmax_y;

    always @(posedge clk) begin
        mouse_val      <= 12'd0;
        mouse_setx     <= 1'b0;
        mouse_sety     <= 1'b0;
        mouse_setmax_x <= 1'b0;
        mouse_setmax_y <= 1'b0;

        if (rst_level) begin
            mouse_cfg_step <= 3'd0;
        end else begin
            case (mouse_cfg_step)
                3'd0: begin mouse_val <= 12'd639; mouse_setmax_x <= 1'b1; mouse_cfg_step <= 3'd1; end
                3'd1: begin mouse_val <= 12'd479; mouse_setmax_y <= 1'b1; mouse_cfg_step <= 3'd2; end
                3'd2: begin mouse_val <= 12'd320; mouse_setx     <= 1'b1; mouse_cfg_step <= 3'd3; end
                3'd3: begin mouse_val <= 12'd240; mouse_sety     <= 1'b1; mouse_cfg_step <= 3'd4; end
                default: mouse_cfg_step <= 3'd4;
            endcase
        end
    end

    wire [11:0] mouse_raw_x;
    wire [11:0] mouse_raw_y;
    wire [3:0]  mouse_zpos;
    wire        mouse_left;
    wire        mouse_middle;
    wire        mouse_right;
    wire        mouse_new_event;

    MouseCtl #(
        .SYSCLK_FREQUENCY_HZ(100000000),
        .CHECK_PERIOD_MS(500),
        .TIMEOUT_PERIOD_MS(100)
    ) u_mouse (
        .clk(clk),
        .rst(1'b0),
        .xpos(mouse_raw_x),
        .ypos(mouse_raw_y),
        .zpos(mouse_zpos),
        .left(mouse_left),
        .middle(mouse_middle),
        .right(mouse_right),
        .new_event(mouse_new_event),
        .value(mouse_val),
        .setx(mouse_setx),
        .sety(mouse_sety),
        .setmax_x(mouse_setmax_x),
        .setmax_y(mouse_setmax_y),
        .ps2_clk(ps2_clk),
        .ps2_data(ps2_data)
    );

    // Divide 640x480 by 2 -> 320x240 for smooth, precise cursor control
    wire [8:0] mouse_x = (mouse_raw_x[11:1] > 11'd319) ? 9'd319 : mouse_raw_x[9:1];
    wire [7:0] mouse_y = (mouse_raw_y[11:1] > 11'd239) ? 8'd239 : mouse_raw_y[8:1];

    // --- HR2046 SPI Touchscreen (kept for tap-to-slice Kiru Mosaic) ---
    wire       touch_down;
    wire [8:0] touch_x;
    wire [7:0] touch_y;

    touch_hr2046 u_touch (
        .clk(clk),
        .rst(rst_level),
        .flip_180(touch_flip),
        .t_irq(t_irq),
        .t_do(t_do),
        .t_clk(t_clk),
        .t_cs(t_cs),
        .t_din(t_din),
        .touch_down(touch_down),
        .touch_x(touch_x),
        .touch_y(touch_y)
    );

    reg touch_down_d;
    always @(posedge clk) begin
        if (rst_level) touch_down_d <= 1'b0;
        else           touch_down_d <= touch_down;
    end
    wire touch_tap_rise = touch_down && !touch_down_d;

    // --- ILI9341 320x240 Landscape SPI LCD Driver ---
    wire [8:0]  pix_x;
    wire [7:0]  pix_y;
    wire        frame_tick;
    wire        lcd_ready;
    wire [15:0] final_pixel_rgb565;

    ili9341_driver #(
        .SPI_HALF_DIV(4),
        .SIM_FAST(0),
        .MADCTL_VAL(8'h28)
    ) u_lcd (
        .clk(clk),
        .rst(rst_level),
        .pixel_rgb565(final_pixel_rgb565),
        .pix_x(pix_x),
        .pix_y(pix_y),
        .frame_tick(frame_tick),
        .lcd_ready(lcd_ready),
        .lcd_cs(lcd_cs),
        .lcd_rst(lcd_rst),
        .lcd_dc(lcd_dc),
        .lcd_sck(lcd_sck),
        .lcd_mosi(lcd_mosi),
        .lcd_led(lcd_led)
    );

    // --- Bomb & Clear FSM ---
    wire        clear_active;
    wire [16:0] clear_addr;
    wire        bomb_overlay_en;
    wire [15:0] bomb_overlay_rgb;

    bomb_controller u_bomb (
        .clk(clk),
        .rst(rst_level),
        .frame_tick(frame_tick),
        .bomb_trigger(btnC_rise),
        .cx(pix_x),
        .cy(pix_y),
        .bomb_busy(bomb_busy),
        .clear_active(clear_active),
        .clear_addr(clear_addr),
        .bomb_overlay_en(bomb_overlay_en),
        .bomb_overlay_rgb(bomb_overlay_rgb)
    );

    // --- Preset 320x240 Picture ROM Loader (1:1) ---
    wire        load_we;
    wire [16:0] load_wr_addr;
    wire [8:0]  load_wr_data;
    wire        load_trig = btnR_rise && !bomb_busy && !kiru_busy && !load_busy;

    picture_loader #(
        .MEM_FILE_0("picture_0.mem"),
        .MEM_FILE_1("picture_1.mem")
    ) u_pic_loader (
        .clk(clk),
        .rst(rst_level),
        .load_trigger(load_trig),
        .cancel(btnC_rise),
        .load_busy(load_busy),
        .load_we(load_we),
        .load_wr_addr(load_wr_addr),
        .load_wr_data(load_wr_data)
    );

    // --- Wiggle read-address warper ---
    wire [16:0] wiggle_rd_addr;
    wire [1:0]  wiggle_frame;

    wiggle_engine u_wiggle (
        .clk(clk),
        .rst(rst_level),
        .frame_tick(frame_tick),
        .wiggle_en(wiggle_en),
        .cx(pix_x),
        .cy(pix_y),
        .rd_addr(wiggle_rd_addr),
        .wiggle_frame(wiggle_frame)
    );

    // --- Kiru Mosaic animation engine ---
    wire        kiru_overlay_en;
    wire [15:0] kiru_overlay_rgb;
    wire [3:0]  kiru_level;
    wire        kiru_trig      = btnU_rise && !bomb_busy && !kiru_busy && !load_busy;
    wire        kiru_step_trig = btnU_rise || touch_tap_rise;

    kiru_mosaic u_kiru (
        .clk(clk),
        .rst(rst_level),
        .frame_tick(frame_tick),
        .kiru_trigger(kiru_trig),
        .step_trigger(kiru_step_trig),
        .manual_mode(kiru_manual),
        .cancel(btnC_rise),
        .cx(pix_x),
        .cy(pix_y),
        .filter_mode(filter_mode),
        .canvas_bram_rgb(canvas_rgb333),
        .kiru_busy(kiru_busy),
        .kiru_bram_rd_en(kiru_bram_rd_en),
        .kiru_bram_rd_addr(kiru_bram_rd_addr),
        .kiru_overlay_en(kiru_overlay_en),
        .kiru_overlay_rgb(kiru_overlay_rgb),
        .kiru_level_out(kiru_level)
    );

    // --- Mouse drawing writer (Left-click & drag) ---
    wire        writer_we;
    wire [16:0] writer_wr_addr;
    wire [8:0]  writer_wr_data;

    canvas_writer u_writer (
        .clk(clk),
        .rst(rst_level),
        .touch_x(mouse_x),
        .touch_y(mouse_y),
        .touch_down(mouse_left),
        .brush_rgb(active_rgb),
        .brush_size(brush_size),
        .clear_active(clear_active),
        .clear_addr(clear_addr),
        .draw_disable(bomb_busy || kiru_busy || load_busy),
        .bram_we(writer_we),
        .bram_wr_addr(writer_wr_addr),
        .bram_wr_data(writer_wr_data)
    );

    // --- 320 x 240 x 9-bit Dual-Port BRAM Framebuffer ---
    wire        final_bram_we      = load_we ? 1'b1         : writer_we;
    wire [16:0] final_bram_wr_addr = load_we ? load_wr_addr : writer_wr_addr;
    wire [8:0]  final_bram_wr_data = load_we ? load_wr_data : writer_wr_data;
    wire [16:0] bram_rd_addr       = kiru_bram_rd_en ? kiru_bram_rd_addr : wiggle_rd_addr;

    canvas_bram u_bram (
        .clk(clk),
        .we(final_bram_we),
        .wr_addr(final_bram_wr_addr),
        .wr_data(final_bram_wr_data),
        .rd_addr(bram_rd_addr),
        .rd_data(canvas_rgb333)
    );

    // --- Color filter (Normal / Retro DMG / Grayscale), registered to close 100 MHz timing ---
    wire [15:0] canvas_rgb565;
    reg  [15:0] canvas_rgb565_r;

    color_filter u_filter (
        .rgb333(canvas_rgb333),
        .filter_mode(filter_mode),
        .rgb565(canvas_rgb565)
    );

    always @(posedge clk) begin
        if (rst_level) begin
            canvas_rgb565_r <= 16'hFFFF;
        end else begin
            canvas_rgb565_r <= canvas_rgb565;
        end
    end

    // --- Lightweight 320x240 crosshair cursor overlay (1-cycle registered) ---
    wire [8:0]  cursor_adx = (pix_x >= mouse_x) ? (pix_x - mouse_x) : (mouse_x - pix_x);
    wire [7:0]  cursor_ady = (pix_y >= mouse_y) ? (pix_y - mouse_y) : (mouse_y - pix_y);
    wire [15:0] cursor_center_rgb = eraser_on ? 16'h4208 :
        {active_rgb[8:6], active_rgb[8:7], active_rgb[5:3], active_rgb[5:3], active_rgb[2:0], active_rgb[2:1]};

    reg        cursor_overlay_en;
    reg [15:0] cursor_overlay_rgb;

    always @(posedge clk) begin
        if (rst_level) begin
            cursor_overlay_en  <= 1'b0;
            cursor_overlay_rgb <= 16'h0000;
        end else if ((cursor_adx == 9'd0) && (cursor_ady == 8'd0)) begin
            cursor_overlay_en  <= 1'b1;
            cursor_overlay_rgb <= cursor_center_rgb;
        end else if (((cursor_adx == 9'd0) && (cursor_ady >= 8'd2) && (cursor_ady <= 8'd5)) ||
                     ((cursor_ady == 8'd0) && (cursor_adx >= 9'd2) && (cursor_adx <= 9'd5))) begin
            cursor_overlay_en  <= 1'b1;
            cursor_overlay_rgb <= 16'h0000;
        end else if (((cursor_adx == 9'd1) && (cursor_ady >= 8'd2) && (cursor_ady <= 8'd5)) ||
                     ((cursor_ady == 8'd1) && (cursor_adx >= 9'd2) && (cursor_adx <= 9'd5)) ||
                     ((cursor_adx == 9'd0) && (cursor_ady == 8'd6)) ||
                     ((cursor_ady == 8'd0) && (cursor_adx == 9'd6))) begin
            cursor_overlay_en  <= 1'b1;
            cursor_overlay_rgb <= 16'hFFFF;
        end else begin
            cursor_overlay_en  <= 1'b0;
        end
    end

    // --- Final LCD pixel mux (Bomb > Kiru > Mouse Cursor > Filtered Canvas) ---
    assign final_pixel_rgb565 = bomb_overlay_en   ? bomb_overlay_rgb   :
                                kiru_overlay_en   ? kiru_overlay_rgb   :
                                cursor_overlay_en ? cursor_overlay_rgb :
                                                    canvas_rgb565_r;

    // --- 7-segment display (shows active brush RGB priority levels 0..3 or E for Eraser) ---
    segment_display u_seg (
        .clk(clk),
        .rst(rst_level),
        .eraser_on(eraser_on),
        .red_val(disp_r),
        .green_val(disp_g),
        .blue_val(disp_b),
        .AN(AN),
        .SEG(SEG)
    );

    // --- Status LEDs ---
    assign led = {
        eraser_on,
        bomb_busy,
        kiru_busy,
        load_busy,
        wiggle_en,
        (mouse_left || touch_down),
        lcd_ready,
        active_rgb
    };

endmodule
