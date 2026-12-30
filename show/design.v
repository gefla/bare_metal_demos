module top #(
    parameter integer CLK_HZ           = 24_000_000,
    parameter integer OK_LONG_PRESS_MS = 800,
    parameter integer REPEAT_DELAY_MS  = 450,
    parameter integer REPEAT_PERIOD_MS = 180,
    parameter integer LED_POWER_WAIT   = 24_000,
    parameter [4:0]   MAX_BRI          = 5'd22,
    parameter integer FRAME_CYCLES     = 400_000, // 60 Hz at 24 MHz
    parameter integer SCENE_FRAMES     = 600,     // 10 s
    parameter integer DEMO2_FRAMES     = 720,     // 12 s
    parameter integer TRANS_FRAMES     = 24,      // 0.4 s
    parameter integer HUD_BRI_FRAMES   = 60,      // 1.0 s
    parameter integer HUD_MODE_FRAMES  = 36,      // 0.6 s
    parameter integer HUD_SCENE_FRAMES = 48,      // 0.8 s
    parameter integer HUD_MOOD_FRAMES  = 24,      // 0.4 s
    parameter integer SCROLL_DIV       = 3,       // 20 px/sec
    parameter integer FIRE_DIV         = 2        // 30 Hz fire physics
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

    output wire spi_csn_flash,
    output wire spi_csn_ram
);

    // Keep USB pull-up disabled and external flash/PSRAM deselected
    assign usb_det       = 1'b0;
    assign spi_csn_flash = 1'b1;
    assign spi_csn_ram   = 1'b1;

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
    // Buttons: debounce, UP/DOWN repeat, LEFT+RIGHT chord, OK short/long
    // ------------------------------------------------------------------
    wire       ms_tick;
    wire [4:0] btn_held;
    wire [4:0] btn_rise;
    wire       any_btn_rise;
    wire       up_pulse;
    wire       down_pulse;
    wire       left_pulse;
    wire       right_pulse;
    wire       chord_lr_pulse;
    wire       ok_short_pulse;
    wire       ok_long_pulse;

    buttons #(
        .CLK_HZ(CLK_HZ),
        .OK_LONG_PRESS_MS(OK_LONG_PRESS_MS),
        .REPEAT_DELAY_MS(REPEAT_DELAY_MS),
        .REPEAT_PERIOD_MS(REPEAT_PERIOD_MS)
    ) u_buttons (
        .clk(clk24),
        .btn_ok(btn_ok),
        .btn_up(btn_up),
        .btn_down(btn_down),
        .btn_left(btn_left),
        .btn_right(btn_right),
        .ms_tick(ms_tick),
        .btn_held(btn_held),
        .btn_rise(btn_rise),
        .any_btn_rise(any_btn_rise),
        .up_pulse(up_pulse),
        .down_pulse(down_pulse),
        .left_pulse(left_pulse),
        .right_pulse(right_pulse),
        .chord_lr_pulse(chord_lr_pulse),
        .ok_short_pulse(ok_short_pulse),
        .ok_long_pulse(ok_long_pulse)
    );

    // ------------------------------------------------------------------
    // Show controller (7-scene showreel, brightness, mood, HUD timers)
    // ------------------------------------------------------------------
    wire        marquee_pass_done;
    wire [2:0]  active_scene;
    wire        auto_cycle;
    wire [2:0]  bri_lvl;
    wire [1:0]  mood;
    wire [1:0]  marquee_pass;
    wire        marquee_restart;
    wire [15:0] scene_frame;
    wire [15:0] global_frame;
    wire        fx_tick;
    wire        beat_pulse;
    wire        scene_changed_pulse;
    wire        trans_active;
    wire [4:0]  trans_cnt;
    wire [6:0]  hud_bri_timer;
    wire [6:0]  hud_mode_timer;
    wire [6:0]  hud_scene_timer;
    wire [5:0]  hud_mood_timer;

    show_ctrl #(
        .SCENE_FRAMES(SCENE_FRAMES),
        .DEMO2_FRAMES(DEMO2_FRAMES),
        .TRANS_FRAMES(TRANS_FRAMES),
        .HUD_BRI_FRAMES(HUD_BRI_FRAMES),
        .HUD_MODE_FRAMES(HUD_MODE_FRAMES),
        .HUD_SCENE_FRAMES(HUD_SCENE_FRAMES),
        .HUD_MOOD_FRAMES(HUD_MOOD_FRAMES)
    ) u_ctrl (
        .clk(clk24),
        .frame_tick(frame_tick),
        .up_pulse(up_pulse),
        .down_pulse(down_pulse),
        .left_pulse(left_pulse),
        .right_pulse(right_pulse),
        .chord_lr_pulse(chord_lr_pulse),
        .ok_short_pulse(ok_short_pulse),
        .ok_long_pulse(ok_long_pulse),
        .marquee_pass_done(marquee_pass_done),
        .active_scene(active_scene),
        .auto_cycle(auto_cycle),
        .bri_lvl(bri_lvl),
        .mood(mood),
        .marquee_pass(marquee_pass),
        .marquee_restart(marquee_restart),
        .scene_frame(scene_frame),
        .global_frame(global_frame),
        .fx_tick(fx_tick),
        .beat_pulse(beat_pulse),
        .scene_changed_pulse(scene_changed_pulse),
        .trans_active(trans_active),
        .trans_cnt(trans_cnt),
        .hud_bri_timer(hud_bri_timer),
        .hud_mode_timer(hud_mode_timer),
        .hud_scene_timer(hud_scene_timer),
        .hud_mood_timer(hud_mood_timer)
    );

    // ------------------------------------------------------------------
    // Shared EBR-backed ROM assets
    // ------------------------------------------------------------------
    wire [7:0]  sine_addr;
    wire [7:0]  sine_data;
    wire [8:0]  pal_addr;
    wire [23:0] pal_rgb;
    wire [9:0]  font_addr;
    wire [7:0]  font_data;
    wire [7:0]  text_addr;
    wire [7:0]  text_data;
    wire [7:0]  sprite_addr;
    wire [7:0]  sprite_data;

    rom_assets u_rom (
        .clk(clk24),
        .sine_addr(sine_addr),
        .sine_data(sine_data),
        .pal_addr(pal_addr),
        .pal_rgb(pal_rgb),
        .font_addr(font_addr),
        .font_data(font_data),
        .text_addr(text_addr),
        .text_data(text_data),
        .sprite_addr(sprite_addr),
        .sprite_data(sprite_data)
    );

    // ------------------------------------------------------------------
    // Visual effect engines
    // ------------------------------------------------------------------
    wire [3:0] px_x;
    wire [2:0] px_y;

    wire       marquee_px;
    wire       marquee_icon;
    wire       marq_busy;

    fx_marquee #(
        .SCROLL_DIV(SCROLL_DIV)
    ) u_marquee (
        .clk(clk24),
        .fx_tick(fx_tick),
        .active(active_scene == 3'd0),
        .pass_sel(marquee_pass),
        .restart(marquee_restart),
        .text_addr(text_addr),
        .text_data(text_data),
        .font_addr(font_addr),
        .font_data(font_data),
        .px_x(px_x),
        .px_y(px_y),
        .marquee_px(marquee_px),
        .marquee_icon(marquee_icon),
        .busy(marq_busy),
        .pass_done(marquee_pass_done)
    );

    wire [2:0] mat_val;
    wire       mat_head;
    wire       mat_anom;
    wire       mat_busy;

    fx_matrix u_matrix (
        .clk(clk24),
        .fx_tick(fx_tick),
        .px_x(px_x),
        .px_y(px_y),
        .mat_val(mat_val),
        .mat_head(mat_head),
        .mat_anom(mat_anom),
        .busy(mat_busy)
    );

    wire [5:0] fire_heat;
    wire       fire_busy;

    fx_fire #(
        .FIRE_DIV(FIRE_DIV)
    ) u_fire (
        .clk(clk24),
        .fx_tick(fx_tick),
        .global_frame(global_frame),
        .px_x(px_x),
        .px_y(px_y),
        .fire_heat(fire_heat),
        .busy(fire_busy)
    );

    wire [5:0] spec_bar_h;
    wire [5:0] spec_peak_h;
    wire       spec_busy;

    fx_spectrum u_spectrum (
        .clk(clk24),
        .fx_tick(fx_tick),
        .beat_pulse(beat_pulse),
        .global_frame(global_frame),
        .px_x(px_x),
        .spec_bar_h(spec_bar_h),
        .spec_peak_h(spec_peak_h),
        .busy(spec_busy)
    );

    // ------------------------------------------------------------------
    // Sequential 128-pixel/frame shader pipeline & HUD compositor
    // ------------------------------------------------------------------
    wire       fb_wr_en;
    wire [3:0] fb_wr_x;
    wire [2:0] fb_wr_y;
    wire [7:0] fb_wr_r, fb_wr_g, fb_wr_b;

    pixel_engine u_pixel (
        .clk(clk24),
        .fx_tick(fx_tick),
        .fx_busy(marq_busy || mat_busy || fire_busy || spec_busy),
        .active_scene(active_scene),
        .auto_cycle(auto_cycle),
        .bri_lvl(bri_lvl),
        .mood(mood),
        .scene_frame(scene_frame),
        .global_frame(global_frame),
        .trans_active(trans_active),
        .trans_cnt(trans_cnt),
        .hud_bri_timer(hud_bri_timer),
        .hud_mode_timer(hud_mode_timer),
        .hud_scene_timer(hud_scene_timer),
        .hud_mood_timer(hud_mood_timer),
        .px_x(px_x),
        .px_y(px_y),
        .marquee_px(marquee_px),
        .marquee_icon(marquee_icon),
        .mat_val(mat_val),
        .mat_head(mat_head),
        .mat_anom(mat_anom),
        .fire_heat(fire_heat),
        .spec_bar_h(spec_bar_h),
        .spec_peak_h(spec_peak_h),
        .sine_addr(sine_addr),
        .sine_data(sine_data),
        .pal_addr(pal_addr),
        .pal_rgb(pal_rgb),
        .sprite_addr(sprite_addr),
        .sprite_data(sprite_data),
        .wr_en(fb_wr_en),
        .wr_x(fb_wr_x),
        .wr_y(fb_wr_y),
        .wr_r(fb_wr_r),
        .wr_g(fb_wr_g),
        .wr_b(fb_wr_b)
    );

    // ------------------------------------------------------------------
    // SK9822 16x8 RGB LED matrix driver with 8-level brightness control
    // ------------------------------------------------------------------
    sk9822 #(
        .LED_POWER_WAIT(LED_POWER_WAIT),
        .MAX_BRI(MAX_BRI)
    ) u_display (
        .clk(clk24),
        .bri_lvl(bri_lvl),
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
    // Backside white finger LEDs (active-low, 9-bit PWM dimmed)
    //   led_index: subtle 128 BPM beat pulse (32/512 = 6.3% peak)
    //   led_mid:   breathing PWM in Auto-Cycle (<= 60/512), 8/512 locked
    //   led_pinky: 40 ms blink on button press or scene transition
    // ------------------------------------------------------------------
    localparam [8:0] LED_INDEX_PWM      = 9'd24;
    localparam [8:0] LED_PINKY_PWM      = 9'd32;
    localparam [8:0] LED_MID_LOCK_PWM   = 9'd8;
    localparam [5:0] LED_MID_BREATH_MAX = 6'd60;

    reg [8:0] pwm_cnt = 9'd0;
    reg [6:0] index_ms = 7'd0;
    reg [5:0] pinky_ms = 6'd0;
    reg [5:0] breath = 6'd0;
    reg       breath_dir = 1'b0;
    reg [3:0] breath_div = 4'd0;

    always @(posedge clk24) begin
        pwm_cnt <= pwm_cnt + 9'd1;

        if (beat_pulse)
            index_ms <= 7'd65;
        else if (ms_tick && index_ms != 7'd0)
            index_ms <= index_ms - 7'd1;

        if (any_btn_rise || scene_changed_pulse)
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

    wire index_on = (index_ms != 7'd0) && (pwm_cnt < LED_INDEX_PWM);
    wire mid_on   = auto_cycle ? (pwm_cnt < {3'd0, breath}) : (pwm_cnt < LED_MID_LOCK_PWM);
    wire pinky_on = (pinky_ms != 6'd0) && (pwm_cnt < LED_PINKY_PWM);

    assign led_index = ~index_on;
    assign led_mid   = ~mid_on;
    assign led_pinky = ~pinky_on;

endmodule
