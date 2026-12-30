// Cellular demoscene neon cyber-fire (16x9 single-port EBR heat buffer).
// Top-down update (y=0..7 reading y+1, y+2) avoids double buffering.
module fx_fire #(
    parameter integer FIRE_DIV = 2 // 30 Hz organic flame physics
) (
    input  wire        clk,
    input  wire        fx_tick,
    input  wire [15:0] global_frame,

    // Read interface (valid when !busy; 1-cycle synchronous)
    input  wire [3:0]  px_x,
    input  wire [2:0]  px_y,
    output reg  [5:0]  fire_heat = 6'd0,

    output reg         busy = 1'b0
);

    // 16 x 9 = 144 cells of 6-bit heat (0..63), padded to 256 for clean addressing
    reg [5:0] heat_mem [0:255];

    integer init_i;
    initial begin
        for (init_i = 0; init_i < 256; init_i = init_i + 1) begin
            heat_mem[init_i] = (init_i >= 128 && init_i < 144) ? 6'd58 : 6'd0;
        end
    end

    reg [15:0] lfsr = 16'hC340;
    wire lfsr_fb = lfsr[0];
    wire [15:0] lfsr_next = {1'b0, lfsr[15:1]} ^ (lfsr_fb ? 16'hB400 : 16'h0000);

    reg [7:0]  rd_addr = 8'd0;
    reg [5:0]  rd_data = 6'd0;
    reg        we = 1'b0;
    reg [7:0]  wr_addr = 8'd0;
    reg [5:0]  wr_data = 6'd0;

    always @(posedge clk) begin
        if (we) heat_mem[wr_addr] <= wr_data;
        rd_data <= heat_mem[busy ? rd_addr : {1'b0, px_y, px_x}];
    end

    always @(posedge clk) begin
        if (!busy) fire_heat <= rd_data;
    end

    localparam [2:0] ST_IDLE  = 3'd0;
    localparam [2:0] ST_SEED  = 3'd1;
    localparam [2:0] ST_RD0   = 3'd2;
    localparam [2:0] ST_RD1   = 3'd3;
    localparam [2:0] ST_RD2   = 3'd4;
    localparam [2:0] ST_RD3   = 3'd5;
    localparam [2:0] ST_WRITE = 3'd6;

    reg [2:0] state = ST_IDLE;
    reg [1:0] div_cnt = 2'd0;
    reg [3:0] ux = 4'd0;
    reg [2:0] uy = 3'd0;
    reg [5:0] h0 = 6'd0, h1 = 6'd0, h2 = 6'd0;
    reg [1:0] wind = 2'd0;

    wire [3:0] uy_p1 = {1'b0, uy} + 4'd1;
    wire [3:0] uy_p2 = ({1'b0, uy} >= 4'd7) ? 4'd8 : ({1'b0, uy} + 4'd2);
    wire [3:0] ux_l  = ux - 4'd1;
    wire [3:0] ux_r  = ux + 4'd1;
    wire [3:0] ux_w  = ux + {2'd0, wind[0] ? 2'b11 : 2'b01};

    always @(posedge clk) begin
        we <= 1'b0;
        case (state)
            ST_IDLE: begin
                busy <= 1'b0;
                if (fx_tick) begin
                    if (div_cnt + 2'd1 >= FIRE_DIV[1:0]) begin
                        div_cnt <= 2'd0;
                        busy    <= 1'b1;
                        ux      <= 4'd0;
                        wind    <= global_frame[6:5];
                        state   <= ST_SEED;
                    end else begin
                        div_cnt <= div_cnt + 2'd1;
                    end
                end
            end

            ST_SEED: begin
                // Seed row y=8 with lively ember bed (with occasional cooler dips)
                lfsr    <= lfsr_next;
                we      <= 1'b1;
                wr_addr <= {4'd8, ux};
                if (lfsr[3:0] == 4'd0)
                    wr_data <= 6'd22 + {2'd0, lfsr[7:4]};
                else
                    wr_data <= 6'd42 + {2'd0, lfsr[7:4]}; // 42..57, clamped nicely
                if (lfsr[8]) wr_data <= 6'd63;
                if (ux == 4'd15) begin
                    ux      <= 4'd0;
                    uy      <= 3'd0;
                    rd_addr <= {4'd1, 4'd0};
                    state   <= ST_RD0;
                end else begin
                    ux <= ux + 4'd1;
                end
            end

            ST_RD0: begin
                // Issued (ux, uy+1), issue (ux_l, uy+1)
                rd_addr <= {uy_p1, ux_l};
                state   <= ST_RD1;
            end

            ST_RD1: begin
                h0      <= rd_data; // (ux, uy+1)
                rd_addr <= {uy_p1, ux_r};
                state   <= ST_RD2;
            end

            ST_RD2: begin
                h1      <= rd_data; // (ux_l, uy+1)
                rd_addr <= {uy_p2, wind[1] ? ux_w : ux};
                state   <= ST_RD3;
            end

            ST_RD3: begin
                h2    <= rd_data; // (ux_r, uy+1)
                state <= ST_WRITE;
            end

            ST_WRITE: begin : calc_blk
                reg [7:0] sum;
                reg [5:0] avg;
                reg [4:0] cool;
                lfsr <= lfsr_next;
                sum  = {2'b00, h0} + {2'b00, h1} + {2'b00, h2} + {2'b00, rd_data};
                avg  = sum[7:2];
                // Slightly cooler outer edges so lively flames peak in the center
                cool = 5'd2 + {2'b00, lfsr[2:0]} + (lfsr[5] ? 5'd3 : 5'd0);
                if (ux == 4'd0 || ux == 4'd15) cool = cool + 5'd3;
                we      <= 1'b1;
                wr_addr <= {1'b0, uy, ux};
                wr_data <= ({1'b0, avg} > {2'b00, cool}) ? (avg - {1'b0, cool}) : 6'd0;

                if (ux == 4'd15) begin
                    ux <= 4'd0;
                    if (uy == 3'd7) begin
                        busy  <= 1'b0;
                        state <= ST_IDLE;
                    end else begin
                        uy      <= uy + 3'd1;
                        rd_addr <= {{1'b0, uy} + 4'd2, 4'd0};
                        state   <= ST_RD0;
                    end
                end else begin
                    ux      <= ux + 4'd1;
                    rd_addr <= {uy_p1, ux + 4'd1};
                    state   <= ST_RD0;
                end
            end

            default: state <= ST_IDLE;
        endcase
    end

endmodule
