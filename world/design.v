module top #(
    parameter integer WORLD_H           = 512,
    parameter integer CLK_HZ            = 24_000_000,
    parameter integer IDLE_TIMEOUT_MS   = 30_000,
    parameter integer OK_LONG_PRESS_MS  = 1_000,
    parameter integer INIT_WAIT_CYCLES  = 4800,
    parameter integer RESET_WAIT_CYCLES = 480,
    parameter integer LED_POWER_WAIT    = 24_000,
    parameter integer FRAME_CYCLES      = 400_000 // 60 Hz at 24 MHz
) (
    input  wire clk,
    output wire usb_det,

    input  wire btn_ok,
    input  wire btn_up,
    input  wire btn_down,
    input  wire btn_left,
    input  wire btn_right,

    output wire led_index,
    output wire led_mid,
    output wire led_pinky,

    output wire led_power_on,
    output wire led_di,
    output wire led_ci,

    inout  wire spi_mosi,
    inout  wire spi_miso,
    output wire spi_clk,
    output wire spi_csn_flash,
    inout  wire spi_wp,
    inout  wire spi_hold,
    output wire spi_csn_ram
);

    // Keep USB pull-up disabled and Flash deselected
    assign usb_det       = 1'b0;
    assign spi_csn_flash = 1'b1;

    // ------------------------------------------------------------------
    // PLL: 12 MHz crystal -> exact 24.000 MHz system clock
    // ------------------------------------------------------------------
    wire clk24;
    SB_PLL40_PAD #(
        .FEEDBACK_PATH("SIMPLE"),
        .DIVR(4'b0000),
        .DIVF(7'b0111111),
        .DIVQ(3'b101),
        .FILTER_RANGE(3'b001),
        .PLLOUT_SELECT("GENCLK")
    ) pll (
        .PACKAGEPIN(clk),
        .PLLOUTGLOBAL(clk24),
        .RESETB(1'b1),
        .BYPASS(1'b0)
    );

    // ------------------------------------------------------------------
    // 60 Hz frame tick
    // ------------------------------------------------------------------
    reg [19:0] frame_cnt = 20'd0;
    reg        frame_tick = 1'b0;
    always @(posedge clk24) begin
        if (frame_cnt >= FRAME_CYCLES[19:0] - 20'd1) begin
            frame_cnt  <= 20'd0;
            frame_tick <= 1'b1;
        end else begin
            frame_cnt  <= frame_cnt + 20'd1;
            frame_tick <= 1'b0;
        end
    end

    // ------------------------------------------------------------------
    // Bidirectional QPI pad drivers (SB_IO)
    // ------------------------------------------------------------------
    wire [3:0] sio_out;
    wire [3:0] sio_oe;
    wire [3:0] sio_in;

    SB_IO #(.PIN_TYPE(6'b1010_01), .PULLUP(1'b0)) io_sio0 (
        .PACKAGE_PIN(spi_mosi), .OUTPUT_ENABLE(sio_oe[0]), .D_OUT_0(sio_out[0]), .D_IN_0(sio_in[0])
    );
    SB_IO #(.PIN_TYPE(6'b1010_01), .PULLUP(1'b0)) io_sio1 (
        .PACKAGE_PIN(spi_miso), .OUTPUT_ENABLE(sio_oe[1]), .D_OUT_0(sio_out[1]), .D_IN_0(sio_in[1])
    );
    SB_IO #(.PIN_TYPE(6'b1010_01), .PULLUP(1'b0)) io_sio2 (
        .PACKAGE_PIN(spi_wp),   .OUTPUT_ENABLE(sio_oe[2]), .D_OUT_0(sio_out[2]), .D_IN_0(sio_in[2])
    );
    SB_IO #(.PIN_TYPE(6'b1010_01), .PULLUP(1'b0)) io_sio3 (
        .PACKAGE_PIN(spi_hold), .OUTPUT_ENABLE(sio_oe[3]), .D_OUT_0(sio_out[3]), .D_IN_0(sio_in[3])
    );

    // ------------------------------------------------------------------
    // Buttons + idle timeout + OK long-press detector
    // ------------------------------------------------------------------
    wire       ms_tick;
    wire [4:0] btn_held;
    wire [4:0] btn_rise;
    wire [4:0] btn_fall;
    wire       any_btn_rise;
    wire       any_btn_held;
    wire       ok_short_pulse;
    wire       ok_long_pulse;
    wire       idle_timeout_pulse;
    wire       demo_mode;

    buttons #(
        .CLK_HZ(CLK_HZ),
        .IDLE_TIMEOUT_MS(IDLE_TIMEOUT_MS),
        .OK_LONG_PRESS_MS(OK_LONG_PRESS_MS)
    ) u_buttons (
        .clk(clk24),
        .btn_ok(btn_ok),
        .btn_up(btn_up),
        .btn_down(btn_down),
        .btn_left(btn_left),
        .btn_right(btn_right),
        .demo_mode(demo_mode),
        .ms_tick(ms_tick),
        .btn_held(btn_held),
        .btn_rise(btn_rise),
        .btn_fall(btn_fall),
        .any_btn_rise(any_btn_rise),
        .any_btn_held(any_btn_held),
        .ok_short_pulse(ok_short_pulse),
        .ok_long_pulse(ok_long_pulse),
        .idle_timeout_pulse(idle_timeout_pulse)
    );

    // ------------------------------------------------------------------
    // PSRAM QPI controller + 2-port arbiter (renderer has priority)
    // ------------------------------------------------------------------
    wire        ca_ps_req;
    wire        ca_ps_wr;
    wire [23:0] ca_ps_addr;
    wire [4:0]  ca_ps_len;
    wire [7:0]  ca_ps_wdata;
    reg         ca_ps_ack = 1'b0;

    wire        ren_ps_req;
    wire [23:0] ren_ps_addr;
    wire [4:0]  ren_ps_len;
    reg         ren_ps_ack = 1'b0;

    reg         ps_req = 1'b0;
    reg         ps_wr = 1'b0;
    reg  [23:0] ps_addr = 24'd0;
    reg  [4:0]  ps_len = 5'd16;
    wire        ps_wreq;
    wire [7:0]  ps_rdata;
    wire        ps_rvalid;
    wire        ps_ready;
    wire        ps_busy;
    wire        ps_done;
    wire        ps_activity;

    reg         arb_active = 1'b0;
    reg         arb_owner_ren = 1'b0; // 1 = renderer, 0 = ca_engine

    always @(posedge clk24) begin
        ps_req     <= 1'b0;
        ca_ps_ack  <= 1'b0;
        ren_ps_ack <= 1'b0;

        if (!arb_active) begin
            if (ps_ready && !ps_busy) begin
                if (ren_ps_req) begin
                    arb_active    <= 1'b1;
                    arb_owner_ren <= 1'b1;
                    ps_req        <= 1'b1;
                    ps_wr         <= 1'b0;
                    ps_addr       <= ren_ps_addr;
                    ps_len        <= ren_ps_len;
                    ren_ps_ack    <= 1'b1;
                end else if (ca_ps_req) begin
                    arb_active    <= 1'b1;
                    arb_owner_ren <= 1'b0;
                    ps_req        <= 1'b1;
                    ps_wr         <= ca_ps_wr;
                    ps_addr       <= ca_ps_addr;
                    ps_len        <= ca_ps_len;
                    ca_ps_ack     <= 1'b1;
                end
            end
        end else if (ps_done) begin
            arb_active <= 1'b0;
        end
    end

    psram_qpi #(
        .INIT_WAIT_CYCLES(INIT_WAIT_CYCLES),
        .RESET_WAIT_CYCLES(RESET_WAIT_CYCLES)
    ) u_psram (
        .clk(clk24),
        .req(ps_req),
        .wr(ps_wr),
        .addr(ps_addr),
        .len(ps_len),
        .wdata(ca_ps_wdata),
        .wreq(ps_wreq),
        .rdata(ps_rdata),
        .rvalid(ps_rvalid),
        .ready(ps_ready),
        .busy(ps_busy),
        .done(ps_done),
        .activity(ps_activity),
        .spi_clk(spi_clk),
        .spi_csn(spi_csn_ram),
        .sio_out(sio_out),
        .sio_oe(sio_oe),
        .sio_in(sio_in)
    );

    // ------------------------------------------------------------------
    // Double-buffered SPRAM mipmap (4 x SB_SPRAM256KA)
    // ------------------------------------------------------------------
    wire        active_buf;
    wire        ca_sel_hi;
    wire        ca_we;
    wire [14:0] ca_addr;
    wire [7:0]  ca_wdata;
    wire [7:0]  ca_rdata;
    wire        ren_sel_hi;
    wire [14:0] ren_addr;
    wire [7:0]  ren_rdata;

    spram_mipmap u_spram (
        .clk(clk24),
        .active_buf(active_buf),
        .ca_sel_hi(ca_sel_hi),
        .ca_we(ca_we),
        .ca_addr(ca_addr),
        .ca_wdata(ca_wdata),
        .ca_rdata(ca_rdata),
        .ren_sel_hi(ren_sel_hi),
        .ren_addr(ren_addr),
        .ren_rdata(ren_rdata)
    );

    // ------------------------------------------------------------------
    // Camera controller + Badge Demo choreography
    // ------------------------------------------------------------------
    wire [13:0] cam_x;
    wire [12:0] cam_y;
    wire [9:0]  cam_zoom;
    wire [1:0]  palette;
    wire        manual_seed_req;
    wire [9:0]  manual_seed_x;
    wire [8:0]  manual_seed_y;
    wire        hot_valid;
    wire [9:0]  hot_x;
    wire [8:0]  hot_y;
    wire [9:0]  alt_hot_x;
    wire [8:0]  alt_hot_y;
    wire        gen_done;
    wire        view_active;

    camera_ctrl #(
        .WORLD_H(WORLD_H)
    ) u_camera (
        .clk(clk24),
        .frame_tick(frame_tick),
        .btn_held(btn_held),
        .btn_rise(btn_rise),
        .any_btn_rise(any_btn_rise),
        .ok_short_pulse(ok_short_pulse),
        .ok_long_pulse(ok_long_pulse),
        .idle_timeout_pulse(idle_timeout_pulse),
        .gen_done(gen_done),
        .view_active(view_active),
        .hot_valid(hot_valid),
        .hot_x(hot_x),
        .hot_y(hot_y),
        .alt_hot_x(alt_hot_x),
        .alt_hot_y(alt_hot_y),
        .cam_x(cam_x),
        .cam_y(cam_y),
        .cam_zoom(cam_zoom),
        .palette(palette),
        .demo_mode(demo_mode),
        .manual_seed_req(manual_seed_req),
        .manual_seed_x(manual_seed_x),
        .manual_seed_y(manual_seed_y)
    );

    // ------------------------------------------------------------------
    // 1024x512 Conway's Life CA Engine (streaming PSRAM + SPRAM mipmaps)
    // ------------------------------------------------------------------
    wire ca_seeded;
    wire ren_busy;

    ca_engine #(
        .WORLD_H(WORLD_H)
    ) u_ca (
        .clk(clk24),
        .psram_ready(ps_ready),
        .ren_busy(ren_busy),
        .manual_seed_req(manual_seed_req),
        .manual_seed_x(manual_seed_x),
        .manual_seed_y(manual_seed_y),
        .cam_cell_x(cam_x[13:4]),
        .cam_cell_y(cam_y[12:4]),
        .ps_req(ca_ps_req),
        .ps_wr(ca_ps_wr),
        .ps_addr(ca_ps_addr),
        .ps_len(ca_ps_len),
        .ps_wdata(ca_ps_wdata),
        .ps_ack(ca_ps_ack),
        .ps_wreq(ps_wreq && arb_active && !arb_owner_ren),
        .ps_rdata(ps_rdata),
        .ps_rvalid(ps_rvalid && arb_active && !arb_owner_ren),
        .ps_done(ps_done && arb_active && !arb_owner_ren),
        .ca_sel_hi(ca_sel_hi),
        .ca_we(ca_we),
        .ca_addr(ca_addr),
        .ca_wdata(ca_wdata),
        .ca_rdata(ca_rdata),
        .active_buf(active_buf),
        .seeded(ca_seeded),
        .gen_done(gen_done),
        .hot_valid(hot_valid),
        .hot_x(hot_x),
        .hot_y(hot_y),
        .alt_hot_x(alt_hot_x),
        .alt_hot_y(alt_hot_y),
        .view_active(view_active)
    );

    // ------------------------------------------------------------------
    // Trilinear mipmap viewport renderer + 2-EBR patch cache
    // ------------------------------------------------------------------
    wire       fb_wr_en;
    wire [3:0] fb_wr_x;
    wire [2:0] fb_wr_y;
    wire [7:0] fb_wr_r, fb_wr_g, fb_wr_b;

    renderer #(
        .WORLD_H(WORLD_H)
    ) u_renderer (
        .clk(clk24),
        .frame_tick(frame_tick),
        .seeded(ca_seeded),
        .active_buf(active_buf),
        .cam_x(cam_x),
        .cam_y(cam_y),
        .cam_zoom(cam_zoom),
        .palette(palette),
        .ps_req(ren_ps_req),
        .ps_addr(ren_ps_addr),
        .ps_len(ren_ps_len),
        .ps_ack(ren_ps_ack),
        .ps_rdata(ps_rdata),
        .ps_rvalid(ps_rvalid && arb_active && arb_owner_ren),
        .ps_done(ps_done && arb_active && arb_owner_ren),
        .ren_sel_hi(ren_sel_hi),
        .ren_addr(ren_addr),
        .ren_rdata(ren_rdata),
        .wr_en(fb_wr_en),
        .wr_x(fb_wr_x),
        .wr_y(fb_wr_y),
        .wr_r(fb_wr_r),
        .wr_g(fb_wr_g),
        .wr_b(fb_wr_b),
        .busy(ren_busy)
    );

    // ------------------------------------------------------------------
    // SK9822 16x8 RGB LED matrix driver (with 1-bit HDR brightness)
    // ------------------------------------------------------------------
    sk9822 #(
        .LED_POWER_WAIT(LED_POWER_WAIT)
    ) u_display (
        .clk(clk24),
        .wr_en(fb_wr_en),
        .wr_x(fb_wr_x),
        .wr_y(fb_wr_y),
        .wr_r(fb_wr_r),
        .wr_g(fb_wr_g),
        .wr_b(fb_wr_b),
        .led_power_on(led_power_on),
        .led_di(led_di),
        .led_ci(led_ci)
    );

    // ------------------------------------------------------------------
    // Backside white finger LEDs (active-low telemetry, 9-bit PWM dimmed)
    //   led_index: stretched PSRAM activity glow (16/512 = 3.1% duty)
    //   led_mid:   breathing PWM in demo mode (<= 60/512 = 11.7%),
    //              8/512 (1.6%) idle otherwise
    //   led_pinky: 40 ms blink on gen swap or button press (32/512 = 6.3%)
    // ------------------------------------------------------------------
    localparam [8:0] LED_INDEX_PWM      = 9'd16;
    localparam [8:0] LED_PINKY_PWM      = 9'd32;
    localparam [8:0] LED_MID_IDLE_PWM   = 9'd8;
    localparam [5:0] LED_MID_BREATH_MAX = 6'd60;

    reg [15:0] ps_stretch = 16'd0;
    reg [5:0]  pinky_ms = 6'd0;
    reg [8:0]  pwm_cnt = 9'd0;
    reg [5:0]  breath = 6'd0;
    reg        breath_dir = 1'b0;
    reg [3:0]  breath_div = 4'd0;

    always @(posedge clk24) begin
        pwm_cnt <= pwm_cnt + 9'd1;

        if (ps_activity)
            ps_stretch <= 16'hFFFF;
        else if (ps_stretch != 16'd0)
            ps_stretch <= ps_stretch - 16'd1;

        if (gen_done || any_btn_rise)
            pinky_ms <= 6'd40;
        else if (ms_tick && pinky_ms != 6'd0)
            pinky_ms <= pinky_ms - 6'd1;

        if (ms_tick) begin
            if (breath_div == 4'd15) begin
                breath_div <= 4'd0;
                if (!breath_dir) begin
                    if (breath == LED_MID_BREATH_MAX) breath_dir <= 1'b1;
                    else breath <= breath + 6'd1;
                end else begin
                    if (breath == 6'd0) breath_dir <= 1'b0;
                    else breath <= breath - 6'd1;
                end
            end else begin
                breath_div <= breath_div + 4'd1;
            end
        end
    end

    wire index_on = (ps_stretch != 16'd0) && (pwm_cnt < LED_INDEX_PWM);
    wire mid_on   = demo_mode ? (pwm_cnt < {3'd0, breath}) : (pwm_cnt < LED_MID_IDLE_PWM);
    wire pinky_on = (pinky_ms != 6'd0) && (pwm_cnt < LED_PINKY_PWM);

    assign led_index = ~index_on;
    assign led_mid   = ~mid_on;
    assign led_pinky = ~pinky_on;

endmodule
