`timescale 1ns / 1ps

// 1:1 full-canvas loader: copies picture_rom (320x240 RGB333) into canvas_bram in ~0.77 ms.
module picture_loader #(
    parameter MEM_FILE_0 = "picture_0.mem",
    parameter MEM_FILE_1 = "picture_1.mem"
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        load_trigger,
    input  wire        cancel,
    output wire        load_busy,
    output reg         load_we,
    output reg  [16:0] load_wr_addr,
    output wire [8:0]  load_wr_data
);

    localparam [16:0] LAST_ADDR = 17'd76799;

    localparam [1:0] S_IDLE  = 2'd0;
    localparam [1:0] S_LOAD  = 2'd1;
    localparam [1:0] S_DRAIN = 2'd2;

    reg [1:0]  state;
    reg [16:0] addr_cnt;

    picture_rom #(
        .MEM_FILE_0(MEM_FILE_0),
        .MEM_FILE_1(MEM_FILE_1)
    ) u_rom (
        .clk(clk),
        .rd_addr(addr_cnt),
        .rd_data(load_wr_data)
    );

    assign load_busy = (state != S_IDLE);

    // On each S_LOAD clock edge:
    //   - load_wr_addr <= addr_cnt
    //   - u_rom latches mem[addr_cnt] into load_wr_data
    // So on the next clock edge, canvas_bram writes (load_wr_addr, load_wr_data) together.
    always @(posedge clk) begin
        if (rst || cancel) begin
            state        <= S_IDLE;
            addr_cnt     <= 17'd0;
            load_we      <= 1'b0;
            load_wr_addr <= 17'd0;
        end else begin
            case (state)
                S_IDLE: begin
                    load_we  <= 1'b0;
                    addr_cnt <= 17'd0;
                    if (load_trigger) begin
                        state <= S_LOAD;
                    end
                end

                S_LOAD: begin
                    load_we      <= 1'b1;
                    load_wr_addr <= addr_cnt;
                    if (addr_cnt == LAST_ADDR) begin
                        addr_cnt <= 17'd0;
                        state    <= S_DRAIN;
                    end else begin
                        addr_cnt <= addr_cnt + 17'd1;
                    end
                end

                S_DRAIN: begin
                    // Final pixel (76,799) commits into canvas_bram on this edge
                    load_we <= 1'b0;
                    state   <= S_IDLE;
                end

                default: begin
                    load_we <= 1'b0;
                    state   <= S_IDLE;
                end
            endcase
        end
    end

endmodule
