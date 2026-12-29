`timescale 1ns / 1ps

module btn_debounce #(
    parameter integer DEBOUNCE_CYCLES = 1000000 // 10 ms at 100 MHz
) (
    input  wire clk,
    input  wire rst,
    input  wire btn_in,
    output reg  btn_level,
    output reg  btn_rise
);

    localparam integer CNT_W = (DEBOUNCE_CYCLES <= 1) ? 1 : $clog2(DEBOUNCE_CYCLES);

    reg sync_ff0;
    reg sync_ff1;
    reg [CNT_W-1:0] cnt;

    always @(posedge clk) begin
        if (rst) begin
            sync_ff0  <= 1'b0;
            sync_ff1  <= 1'b0;
            cnt       <= {CNT_W{1'b0}};
            btn_level <= 1'b0;
            btn_rise  <= 1'b0;
        end else begin
            sync_ff0 <= btn_in;
            sync_ff1 <= sync_ff0;
            btn_rise <= 1'b0;

            if (sync_ff1 == btn_level) begin
                cnt <= {CNT_W{1'b0}};
            end else begin
                if (cnt >= DEBOUNCE_CYCLES - 1) begin
                    cnt       <= {CNT_W{1'b0}};
                    btn_level <= sync_ff1;
                    if (sync_ff1) begin
                        btn_rise <= 1'b1;
                    end
                end else begin
                    cnt <= cnt + {{(CNT_W-1){1'b0}}, 1'b1};
                end
            end
        end
    end

endmodule
