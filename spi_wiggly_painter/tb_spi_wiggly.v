`timescale 1ns / 1ps

module tb_spi_wiggly;

    reg clk;
    reg rst;

    initial clk = 1'b0;
    always #5 clk = ~clk;

    // --- Testbench stimuli ---
    reg        sim_frame_tick;
    reg [8:0]  mouse_x;
    reg [7:0]  mouse_y;
    reg        mouse_left;
    reg        eraser_on;
    reg [2:0]  sw_r, sw_g, sw_b;
    reg [1:0]  filter_mode;
    reg [1:0]  brush_size;
    reg        wiggle_en;
    reg        bomb_trig;
    reg        kiru_trig;
    reg        load_trig;
    reg [8:0]  probe_cx;
    reg [7:0]  probe_cy;
    reg        use_probe_addr;
    reg [16:0] probe_rd_addr;

    function [2:0] prio_rgb3;
        input [2:0] s; // s[2]=Strong (MSB), s[1]=Middle, s[0]=Weak (LSB)
        begin
            if (s[2])      prio_rgb3 = 3'd7;
            else if (s[1]) prio_rgb3 = 3'd4;
            else if (s[0]) prio_rgb3 = 3'd2;
            else           prio_rgb3 = 3'd0;
        end
    endfunction

    wire [8:0] active_rgb = eraser_on ? 9'h1FF : {prio_rgb3(sw_r), prio_rgb3(sw_g), prio_rgb3(sw_b)};

    // --- Behavioral HR2046 Touch SPI slave model ---
    reg        t_irq;
    reg        t_do;
    wire       t_clk, t_cs, t_din;
    wire       touch_down;
    wire [8:0] touch_x;
    wire [7:0] touch_y;

    reg [11:0] model_raw_x;
    reg [11:0] model_raw_y;
    reg [7:0]  rx_cmd;
    reg [11:0] tx_val;
    integer    spi_edge_cnt;

    always @(posedge t_cs) begin
        spi_edge_cnt = 0;
        t_do = 1'b0;
    end

    always @(posedge t_clk) begin
        if (!t_cs) begin
            if (spi_edge_cnt < 8) begin
                rx_cmd = {rx_cmd[6:0], t_din};
            end
            spi_edge_cnt = spi_edge_cnt + 1;
        end
    end

    always @(negedge t_clk) begin
        if (!t_cs) begin
            if (spi_edge_cnt == 8) begin
                tx_val = (rx_cmd == 8'hD0) ? model_raw_x : model_raw_y;
                t_do = 1'b0; // BUSY bit (clock 9)
            end else if (spi_edge_cnt >= 9 && spi_edge_cnt <= 20) begin
                t_do = tx_val[20 - spi_edge_cnt]; // D11..D0
            end else begin
                t_do = 1'b0;
            end
        end
    end

    touch_hr2046 #(
        .CLK_HALF_DIV(6),
        .DEBOUNCE_CYCLES(4)
    ) u_touch (
        .clk(clk),
        .rst(rst),
        .flip_180(1'b0),
        .t_irq(t_irq),
        .t_do(t_do),
        .t_clk(t_clk),
        .t_cs(t_cs),
        .t_din(t_din),
        .touch_down(touch_down),
        .touch_x(touch_x),
        .touch_y(touch_y)
    );

    // --- ILI9341 LCD Driver (SIM_FAST = 1) ---
    wire [8:0]  lcd_pix_x;
    wire [7:0]  lcd_pix_y;
    wire        lcd_frame_tick, lcd_ready;
    wire        lcd_cs, lcd_rst, lcd_dc, lcd_sck, lcd_mosi, lcd_led;
    reg  [15:0] lcd_test_pix;

    ili9341_driver #(
        .SPI_HALF_DIV(1),
        .SIM_FAST(1)
    ) u_lcd (
        .clk(clk),
        .rst(rst),
        .pixel_rgb565(lcd_test_pix),
        .pix_x(lcd_pix_x),
        .pix_y(lcd_pix_y),
        .frame_tick(lcd_frame_tick),
        .lcd_ready(lcd_ready),
        .lcd_cs(lcd_cs),
        .lcd_rst(lcd_rst),
        .lcd_dc(lcd_dc),
        .lcd_sck(lcd_sck),
        .lcd_mosi(lcd_mosi),
        .lcd_led(lcd_led)
    );

    // --- Bomb Controller ---
    wire        bomb_busy, clear_active, bomb_overlay_en;
    wire [16:0] clear_addr;
    wire [15:0] bomb_overlay_rgb;

    bomb_controller #(
        .FUSE_FRAMES(2),
        .EXPLODE_FRAMES(10),
        .CLEAR_START_FRAME(5),
        .CANVAS_PIXELS(76800)
    ) u_bomb (
        .clk(clk),
        .rst(rst),
        .frame_tick(sim_frame_tick),
        .bomb_trigger(bomb_trig),
        .cx(probe_cx),
        .cy(probe_cy),
        .bomb_busy(bomb_busy),
        .clear_active(clear_active),
        .clear_addr(clear_addr),
        .bomb_overlay_en(bomb_overlay_en),
        .bomb_overlay_rgb(bomb_overlay_rgb)
    );

    // --- Picture ROM Loader ---
    wire        load_busy, load_we;
    wire [16:0] load_wr_addr;
    wire [8:0]  load_wr_data;

    picture_loader #(
        .MEM_FILE_0("../picture_0.mem"),
        .MEM_FILE_1("../picture_1.mem")
    ) u_loader (
        .clk(clk),
        .rst(rst),
        .load_trigger(load_trig),
        .cancel(bomb_trig),
        .load_busy(load_busy),
        .load_we(load_we),
        .load_wr_addr(load_wr_addr),
        .load_wr_data(load_wr_data)
    );

    // --- Wiggle Engine ---
    wire [16:0] wiggle_rd_addr;
    wire [1:0]  wiggle_frame;

    wiggle_engine u_wiggle (
        .clk(clk),
        .rst(rst),
        .frame_tick(sim_frame_tick),
        .wiggle_en(wiggle_en),
        .cx(probe_cx),
        .cy(probe_cy),
        .rd_addr(wiggle_rd_addr),
        .wiggle_frame(wiggle_frame)
    );

    // --- Kiru Mosaic Engine ---
    wire        kiru_busy, kiru_bram_rd_en, kiru_overlay_en;
    wire [16:0] kiru_bram_rd_addr;
    wire [15:0] kiru_overlay_rgb;
    wire [3:0]  kiru_level;
    wire [8:0]  bram_rd_data;

    kiru_mosaic #(
        .HOLD_INIT_FRAMES(2),
        .REVEAL_FRAMES(2),
        .SWEEP_SPEED_SCALE(16)
    ) u_kiru (
        .clk(clk),
        .rst(rst),
        .frame_tick(sim_frame_tick),
        .kiru_trigger(kiru_trig),
        .step_trigger(1'b0),
        .manual_mode(1'b0),
        .cancel(bomb_trig),
        .cx(probe_cx),
        .cy(probe_cy),
        .filter_mode(filter_mode),
        .canvas_bram_rgb(bram_rd_data),
        .kiru_busy(kiru_busy),
        .kiru_bram_rd_en(kiru_bram_rd_en),
        .kiru_bram_rd_addr(kiru_bram_rd_addr),
        .kiru_overlay_en(kiru_overlay_en),
        .kiru_overlay_rgb(kiru_overlay_rgb),
        .kiru_level_out(kiru_level)
    );

    // --- Canvas Writer & BRAM ---
    wire        writer_we;
    wire [16:0] writer_wr_addr;
    wire [8:0]  writer_wr_data;

    canvas_writer u_writer (
        .clk(clk),
        .rst(rst),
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

    wire        final_bram_we      = load_we ? 1'b1         : writer_we;
    wire [16:0] final_bram_wr_addr = load_we ? load_wr_addr : writer_wr_addr;
    wire [8:0]  final_bram_wr_data = load_we ? load_wr_data : writer_wr_data;
    wire [16:0] bram_rd_addr       = kiru_bram_rd_en ? kiru_bram_rd_addr :
                                     (use_probe_addr ? probe_rd_addr : wiggle_rd_addr);

    canvas_bram u_bram (
        .clk(clk),
        .we(final_bram_we),
        .wr_addr(final_bram_wr_addr),
        .wr_data(final_bram_wr_data),
        .rd_addr(bram_rd_addr),
        .rd_data(bram_rd_data)
    );

    // --- Color Filter test instance ---
    reg  [8:0]  flt_rgb;
    reg  [1:0]  flt_mode;
    wire [15:0] flt_out;
    color_filter u_flt (
        .rgb333(flt_rgb),
        .filter_mode(flt_mode),
        .rgb565(flt_out)
    );

    integer errors, i;
    integer seen_overlay, seen_kiru_en, seen_kiru_tint, seen_lvl15;
    reg [16:0] a0, a1, a2;
    reg [15:0] c_norm, c_retro, c_gray;
    reg [8:0]  px_cat, px_sky, px_hill;
    integer    lcd_sck_edges;

    always @(posedge lcd_sck) begin
        if (lcd_ready && !lcd_cs && lcd_dc) begin
            lcd_sck_edges = lcd_sck_edges + 1;
        end
    end

    task pulse_frame_tick;
        begin
            @(negedge clk);
            sim_frame_tick = 1'b1;
            @(negedge clk);
            sim_frame_tick = 1'b0;
            @(negedge clk);
        end
    endtask

    task read_px;
        input [8:0] x;
        input [7:0] y;
        input [8:0] exp;
        input [8*24-1:0] lbl;
        begin
            use_probe_addr = 1'b1;
            probe_rd_addr  = y * 320 + x;
            repeat (2) @(posedge clk);
            #1;
            if (bram_rd_data !== exp) begin
                $display("FAIL [%0s]: (%0d,%0d) got %03h expected %03h", lbl, x, y, bram_rd_data, exp);
                errors = errors + 1;
            end
        end
    endtask

    initial begin
        errors = 0;
        lcd_sck_edges = 0;
        rst = 1'b1;
        sim_frame_tick = 1'b0;
        mouse_x = 9'd80;
        mouse_y = 8'd60;
        mouse_left = 1'b0;
        eraser_on = 1'b0;
        sw_r = 3'b011; sw_g = 3'b111; sw_b = 3'b001; // R:Mid(4), G:Strong(7), B:Weak(2) -> 9'h13A
        filter_mode = 2'b00;
        brush_size = 2'b00;
        wiggle_en = 1'b0;
        bomb_trig = 1'b0;
        kiru_trig = 1'b0;
        load_trig = 1'b0;
        probe_cx = 9'd160;
        probe_cy = 8'd120;
        use_probe_addr = 1'b1;
        probe_rd_addr = 17'd0;
        t_irq = 1'b1;
        t_do = 1'b0;
        rx_cmd = 8'd0;
        tx_val = 12'd0;
        spi_edge_cnt = 0;
        model_raw_x = 12'd1130; // ~80 px
        model_raw_y = 12'd1130; // ~60 px
        lcd_test_pix = 16'hF800;
        flt_rgb = 9'h1C0;
        flt_mode = 2'b00;

        repeat (10) @(posedge clk);
        rst = 1'b0;

        // 1. Wait for power-on white BRAM clear (76,800 pixels -> 9'h1FF)
        wait (bomb_busy == 1'b0);
        repeat (4) @(posedge clk);
        read_px(9'd0,   8'd0,   9'h1FF, "init_0_0");
        read_px(9'd160, 8'd120, 9'h1FF, "init_mid");
        read_px(9'd319, 8'd239, 9'h1FF, "init_max");
        $display("PASS 1: Reset clear initialized 320x240 BRAM to white (1FF)");

        // 2. PS/2 Mouse drawing + priority RGB (Strong > Middle > Weak) + Bresenham stroke
        @(negedge clk);
        mouse_x = 9'd80; mouse_y = 8'd60; mouse_left = 1'b1;
        repeat (60) @(posedge clk);
        // Drag mouse to second coordinate (90, 70)
        @(negedge clk);
        mouse_x = 9'd90; mouse_y = 8'd70;
        repeat (400) @(posedge clk);
        @(negedge clk);
        mouse_left = 1'b0;
        repeat (40) @(posedge clk);

        read_px(9'd90, 8'd70, 9'h13A, "mouse_end");
        // Verify lower switches do not affect color when higher switches are up
        sw_r = 3'b010; sw_g = 3'b100; sw_b = 3'b001; #1;
        if (active_rgb !== 9'h13A) begin
            $display("FAIL [prio_override]: expected 13A, got %03h", active_rgb);
            errors = errors + 1;
        end
        sw_r = 3'b000; sw_g = 3'b000; sw_b = 3'b000; #1;
        if (active_rgb !== 9'h000) begin
            $display("FAIL [prio_off]: expected 000, got %03h", active_rgb);
            errors = errors + 1;
        end
        sw_r = 3'b011; sw_g = 3'b111; sw_b = 3'b001; #1;
        $display("PASS 2: Mouse drew priority RGB333 (13A) at (90,70)");

        // 3. Eraser override (sw[15] = 1 overrides non-zero RGB switches to 9'h1FF)
        @(negedge clk);
        eraser_on = 1'b1;
        mouse_x = 9'd90; mouse_y = 8'd70; mouse_left = 1'b1;
        repeat (60) @(posedge clk);
        @(negedge clk);
        mouse_left = 1'b0;
        repeat (20) @(posedge clk);
        read_px(9'd90, 8'd70, 9'h1FF, "eraser_override");
        eraser_on = 1'b0;
        $display("PASS 3: Eraser override (sw[15]=1) erased back to white (1FF)");

        // 4. Wiggle engine default OFF -> ON -> OFF
        probe_cx = 9'd100; probe_cy = 8'd100;
        repeat (2) @(posedge clk); #1; a0 = wiggle_rd_addr;
        if (a0 !== (8'd100 * 320 + 9'd100)) begin
            $display("FAIL: wiggle OFF modified address! got %0d", a0);
            errors = errors + 1;
        end
        @(negedge clk); wiggle_en = 1'b1;
        repeat (2) @(posedge clk); #1; a0 = wiggle_rd_addr;
        repeat (2) pulse_frame_tick;
        repeat (2) @(posedge clk); #1; a1 = wiggle_rd_addr;
        repeat (2) pulse_frame_tick;
        repeat (2) @(posedge clk); #1; a2 = wiggle_rd_addr;
        if ((a0 == a1) && (a1 == a2)) begin
            $display("FAIL: wiggle ON did not shift rd_addr across frames");
            errors = errors + 1;
        end
        @(negedge clk); wiggle_en = 1'b0;
        repeat (2) @(posedge clk); #1;
        if (wiggle_rd_addr !== (8'd100 * 320 + 9'd100)) begin
            $display("FAIL: wiggle OFF did not restore exact address");
            errors = errors + 1;
        end
        $display("PASS 4: Wiggle defaulted OFF, shifted 3 frames when ON, restored when OFF");

        // 5. Color filter check: Normal / Retro DMG / Grayscale
        flt_rgb = 9'b111_010_000; // bright orange-red
        flt_mode = 2'b00; #1; c_norm  = flt_out;
        flt_mode = 2'b01; #1; c_retro = flt_out;
        flt_mode = 2'b10; #1; c_gray  = flt_out;
        if ((c_norm == c_retro) || (c_norm == c_gray) || (c_retro == c_gray)) begin
            $display("FAIL: color filters collided (%h %h %h)", c_norm, c_retro, c_gray);
            errors = errors + 1;
        end else begin
            $display("PASS 5: Filters distinct (norm=%h retro=%h gray=%h)", c_norm, c_retro, c_gray);
        end

        // 6. Bomb animation + white BRAM clear
        probe_cx = 9'd160; probe_cy = 8'd120;
        @(negedge clk); bomb_trig = 1'b1;
        @(negedge clk); bomb_trig = 1'b0;
        seen_overlay = 0;
        for (i = 0; i < 20; i = i + 1) begin
            repeat (4) @(posedge clk); #1;
            if (bomb_overlay_en) seen_overlay = 1;
            pulse_frame_tick;
            if (i == 7) repeat (78000) @(posedge clk);
        end
        if (!seen_overlay || bomb_busy) begin
            $display("FAIL: bomb overlay/busy check failed (seen=%0d busy=%0d)", seen_overlay, bomb_busy);
            errors = errors + 1;
        end
        read_px(9'd90, 8'd70, 9'h1FF, "post_bomb_white");
        $display("PASS 6: Bomb overlay ran and cleared canvas to white (1FF)");

        // 7. Preset 320x240 Picture ROM Loader (1:1)
        @(negedge clk); load_trig = 1'b1;
        @(negedge clk); load_trig = 1'b0;
        wait (load_busy == 1'b0);
        repeat (4) @(posedge clk);
        use_probe_addr = 1'b1;
        probe_rd_addr = 8'd120 * 320 + 9'd160; repeat (2) @(posedge clk); #1; px_cat  = bram_rd_data;
        probe_rd_addr = 8'd30  * 320 + 9'd20;  repeat (2) @(posedge clk); #1; px_sky  = bram_rd_data;
        probe_rd_addr = 8'd220 * 320 + 9'd280; repeat (2) @(posedge clk); #1; px_hill = bram_rd_data;
        if ((^px_cat === 1'bx) || (^px_sky === 1'bx) || (^px_hill === 1'bx) ||
            ((px_cat === 9'h1FF) && (px_sky === 9'h1FF) && (px_hill === 9'h1FF))) begin
            $display("FAIL: picture loader wrote X or all white! (cat=%03h sky=%03h hill=%03h)", px_cat, px_sky, px_hill);
            errors = errors + 1;
        end else begin
            $display("PASS 7: Picture ROM loaded 1:1 320x240 (cat=%03h sky=%03h hill=%03h)", px_cat, px_sky, px_hill);
        end

        // 8. Kiru Mosaic 15-cut test + HR2046 touch-tap check
        @(negedge clk);
        t_irq = 1'b0;
        wait (touch_down == 1'b1);
        @(negedge clk);
        t_irq = 1'b1;
        wait (touch_down == 1'b0);

        probe_cx = 9'd160; probe_cy = 8'd120;
        @(negedge clk); kiru_trig = 1'b1;
        @(negedge clk); kiru_trig = 1'b0;
        repeat (86000) @(posedge clk); // Wait for 0.84 ms pyramid build
        seen_kiru_en = 0; seen_kiru_tint = 0; seen_lvl15 = 0;
        for (i = 0; i < 60; i = i + 1) begin
            if (kiru_busy) begin
                repeat (5) @(posedge clk); #1;
                if (kiru_overlay_en) seen_kiru_en = 1;
                if (kiru_overlay_en && (kiru_overlay_rgb != 16'hFFFF) && (kiru_overlay_rgb != 16'h1126)) begin
                    seen_kiru_tint = 1;
                end
                if (kiru_level == 4'd15) seen_lvl15 = 1;
                pulse_frame_tick;
            end
        end
        if (!seen_kiru_en || !seen_kiru_tint || !seen_lvl15 || kiru_busy) begin
            $display("FAIL: Kiru check failed (en=%0d tint=%0d lvl15=%0d busy=%0d)", seen_kiru_en, seen_kiru_tint, seen_lvl15, kiru_busy);
            errors = errors + 1;
        end
        read_px(9'd160, 8'd120, px_cat, "kiru_preserve");
        $display("PASS 8: HR2046 touch tap verified; Kiru Mosaic sliced 0->15 and preserved picture");

        // 9. ILI9341 SPI LCD init + pixel streaming sanity
        if (!lcd_ready || lcd_sck_edges < 16) begin
            $display("FAIL: ILI9341 driver not streaming (ready=%0d sck_edges=%0d)", lcd_ready, lcd_sck_edges);
            errors = errors + 1;
        end else begin
            $display("PASS 9: ILI9341 initialized and streamed %0d pixel SPI clocks", lcd_sck_edges);
        end

        if (errors == 0) begin
            $display("=== ALL TESTS PASSED ===");
        end else begin
            $display("=== TESTS FAILED WITH %0d ERROR(S) ===", errors);
        end
        $finish;
    end

endmodule
