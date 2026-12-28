module sk9822 #(
    parameter integer LED_POWER_WAIT = 24_000 // 1 ms at 24 MHz
) (
    input  wire       clk,

    // Framebuffer write port
    input  wire       wr_en,
    input  wire [3:0] wr_x,
    input  wire [2:0] wr_y,
    input  wire [7:0] wr_r,
    input  wire [7:0] wr_g,
    input  wire [7:0] wr_b,

    // Physical matrix pins
    output reg        led_power_on = 1'b1,
    output reg        led_di = 1'b0,
    output reg        led_ci = 1'b0
);

    // 16 x 8 RGB framebuffer (128 pixels)
    // Coordinate mapping verified from ws05-ws07:
    //   chain_idx = {(15 - x), (7 - y)}
    reg [7:0] mem_r [0:127];
    reg [7:0] mem_g [0:127];
    reg [7:0] mem_b [0:127];

    integer init_i;
    initial begin
        for (init_i = 0; init_i < 128; init_i = init_i + 1) begin
            mem_r[init_i] = 8'd0;
            mem_g[init_i] = 8'd0;
            mem_b[init_i] = 8'd0;
        end
    end

    wire [6:0] wr_addr = {4'd15 - wr_x, 3'd7 - wr_y};

    always @(posedge clk) begin
        if (wr_en) begin
            mem_r[wr_addr] <= wr_r;
            mem_g[wr_addr] <= wr_g;
            mem_b[wr_addr] <= wr_b;
        end
    end

    // 32 start bits + 128*32 LED bits + 64 end bits = 4192 bits
    localparam [12:0] TOTAL_BITS = 13'd4192;

    reg [15:0] power_wait = 16'd0;
    reg        started = 1'b0;
    reg [1:0]  clk_div = 2'd0;    // clk24 / 4 = 6 MHz led_ci
    reg [12:0] bit_count = 13'd0;

    wire [12:0] prefetch_wide = (bit_count - 13'd31) >> 5;
    wire [6:0]  rd_idx = prefetch_wide[6:0];

    reg [7:0] rd_r = 8'd0;
    reg [7:0] rd_g = 8'd0;
    reg [7:0] rd_b = 8'd0;

    always @(posedge clk) begin
        rd_r <= mem_r[rd_idx];
        rd_g <= mem_g[rd_idx];
        rd_b <= mem_b[rd_idx];
    end

    // Fixed minimum SK9822 brightness (5'd1) + 50% RGB attenuation (~25% peak)
    // for comfortable indoor viewing without a diffuser.
    wire [4:0] hdr_bri = 5'd1;
    wire [7:0] hdr_r   = {1'b0, rd_r[7:1]};
    wire [7:0] hdr_g   = {1'b0, rd_g[7:1]};
    wire [7:0] hdr_b   = {1'b0, rd_b[7:1]};

    wire [31:0] pixel_frame_next = {3'b111, hdr_bri, hdr_b, hdr_g, hdr_r};
    reg  [31:0] pixel_frame = 32'hE1000000;

    always @(posedge clk) begin
        led_power_on <= 1'b1;
        if (!started) begin
            led_ci <= 1'b0;
            led_di <= 1'b0;
            if (power_wait >= LED_POWER_WAIT[15:0] - 16'd1) begin
                started   <= 1'b1;
                bit_count <= 13'd0;
                clk_div   <= 2'd0;
            end else begin
                power_wait <= power_wait + 16'd1;
            end
        end else begin
            clk_div <= clk_div + 2'd1;
            if (clk_div == 2'd1) begin
                // Rising edge: LED samples led_di
                led_ci    <= 1'b1;
                bit_count <= bit_count + 13'd1;
            end else if (clk_div == 2'd3) begin
                // Falling edge: update led_di for next bit
                led_ci <= 1'b0;
                if (bit_count == TOTAL_BITS) begin
                    bit_count <= 13'd0;
                    led_di    <= 1'b0;
                end else if (bit_count < 13'd32) begin
                    led_di <= 1'b0;
                end else if (bit_count < 13'd4128) begin
                    led_di <= pixel_frame[31 - bit_count[4:0]];
                end else begin
                    led_di <= 1'b1;
                end
            end else if (clk_div == 2'd0 &&
                         bit_count >= 13'd31 &&
                         bit_count < 13'd4127 &&
                         bit_count[4:0] == 5'd31) begin
                pixel_frame <= pixel_frame_next;
            end
        end
    end

endmodule
