module buttons #(
    parameter integer CLK_HZ           = 24_000_000,
    parameter integer OK_LONG_PRESS_MS = 800,
    parameter integer REPEAT_DELAY_MS  = 450,
    parameter integer REPEAT_PERIOD_MS = 180
) (
    input  wire       clk,
    input  wire       btn_ok,
    input  wire       btn_up,
    input  wire       btn_down,
    input  wire       btn_left,
    input  wire       btn_right,

    output reg        ms_tick = 1'b0,
    output reg  [4:0] btn_held = 5'b00000, // {ok, up, down, left, right}
    output reg  [4:0] btn_rise = 5'b00000,
    output wire       any_btn_rise,

    output reg        up_pulse = 1'b0,
    output reg        down_pulse = 1'b0,
    output reg        left_pulse = 1'b0,
    output reg        right_pulse = 1'b0,
    output reg        chord_lr_pulse = 1'b0,
    output reg        ok_short_pulse = 1'b0,
    output reg        ok_long_pulse = 1'b0
);

    localparam integer MS_DIV = CLK_HZ / 1000;

    // 2-FF synchronizer (active-low physical inputs)
    reg [4:0] btn_meta = 5'b11111;
    reg [4:0] btn_sync = 5'b11111;

    wire [4:0] btn_raw     = {btn_ok, btn_up, btn_down, btn_left, btn_right};
    wire [4:0] btn_pressed = ~btn_sync;

    always @(posedge clk) begin
        btn_meta <= btn_raw;
        btn_sync <= btn_meta;
    end

    // 1 ms tick generator
    reg [15:0] ms_count = 16'd0;
    always @(posedge clk) begin
        if (ms_count == MS_DIV[15:0] - 16'd1) begin
            ms_count <= 16'd0;
            ms_tick  <= 1'b1;
        end else begin
            ms_count <= ms_count + 16'd1;
            ms_tick  <= 1'b0;
        end
    end

    // 8-sample shift-register debounce per button (~8 ms)
    reg [7:0] deb0 = 8'd0;
    reg [7:0] deb1 = 8'd0;
    reg [7:0] deb2 = 8'd0;
    reg [7:0] deb3 = 8'd0;
    reg [7:0] deb4 = 8'd0;

    assign any_btn_rise = |btn_rise;

    wire [4:0] deb_all_1 = {&deb4, &deb3, &deb2, &deb1, &deb0};
    wire [4:0] deb_all_0 = {~|deb4, ~|deb3, ~|deb2, ~|deb1, ~|deb0};

    reg [4:0]  btn_fall = 5'b00000;
    reg [15:0] ok_hold_ms = 16'd0;
    reg        ok_long_fired = 1'b0;

    reg [15:0] up_rep_ms = 16'd0;
    reg        up_repeating = 1'b0;
    reg [15:0] dn_rep_ms = 16'd0;
    reg        dn_repeating = 1'b0;

    reg        chord_lr_fired = 1'b0;
    reg        left_pending = 1'b0;
    reg        right_pending = 1'b0;

    integer i;
    always @(posedge clk) begin
        btn_rise       <= 5'b00000;
        btn_fall       <= 5'b00000;
        up_pulse       <= 1'b0;
        down_pulse     <= 1'b0;
        left_pulse     <= 1'b0;
        right_pulse    <= 1'b0;
        chord_lr_pulse <= 1'b0;
        ok_short_pulse <= 1'b0;
        ok_long_pulse  <= 1'b0;

        if (ms_tick) begin
            deb0 <= {deb0[6:0], btn_pressed[0]}; // right
            deb1 <= {deb1[6:0], btn_pressed[1]}; // left
            deb2 <= {deb2[6:0], btn_pressed[2]}; // down
            deb3 <= {deb3[6:0], btn_pressed[3]}; // up
            deb4 <= {deb4[6:0], btn_pressed[4]}; // ok

            for (i = 0; i < 5; i = i + 1) begin
                if (deb_all_1[i]) begin
                    if (!btn_held[i]) begin
                        btn_held[i] <= 1'b1;
                        btn_rise[i] <= 1'b1;
                    end
                end else if (deb_all_0[i]) begin
                    if (btn_held[i]) begin
                        btn_held[i] <= 1'b0;
                        btn_fall[i] <= 1'b1;
                    end
                end
            end
        end

        // UP: fire immediately on press + auto-repeat while held
        if (btn_rise[3]) begin
            up_pulse     <= 1'b1;
            up_rep_ms    <= 16'd0;
            up_repeating <= 1'b0;
        end else if (btn_held[3] && ms_tick) begin
            if (!up_repeating) begin
                if (up_rep_ms >= REPEAT_DELAY_MS[15:0] - 16'd1) begin
                    up_pulse     <= 1'b1;
                    up_rep_ms    <= 16'd0;
                    up_repeating <= 1'b1;
                end else begin
                    up_rep_ms <= up_rep_ms + 16'd1;
                end
            end else begin
                if (up_rep_ms >= REPEAT_PERIOD_MS[15:0] - 16'd1) begin
                    up_pulse  <= 1'b1;
                    up_rep_ms <= 16'd0;
                end else begin
                    up_rep_ms <= up_rep_ms + 16'd1;
                end
            end
        end else if (!btn_held[3]) begin
            up_rep_ms    <= 16'd0;
            up_repeating <= 1'b0;
        end

        // DOWN: fire immediately on press + auto-repeat while held
        if (btn_rise[2]) begin
            down_pulse   <= 1'b1;
            dn_rep_ms    <= 16'd0;
            dn_repeating <= 1'b0;
        end else if (btn_held[2] && ms_tick) begin
            if (!dn_repeating) begin
                if (dn_rep_ms >= REPEAT_DELAY_MS[15:0] - 16'd1) begin
                    down_pulse   <= 1'b1;
                    dn_rep_ms    <= 16'd0;
                    dn_repeating <= 1'b1;
                end else begin
                    dn_rep_ms <= dn_rep_ms + 16'd1;
                end
            end else begin
                if (dn_rep_ms >= REPEAT_PERIOD_MS[15:0] - 16'd1) begin
                    down_pulse <= 1'b1;
                    dn_rep_ms  <= 16'd0;
                end else begin
                    dn_rep_ms <= dn_rep_ms + 16'd1;
                end
            end
        end else if (!btn_held[2]) begin
            dn_rep_ms    <= 16'd0;
            dn_repeating <= 1'b0;
        end

        // LEFT / RIGHT single press & LEFT+RIGHT chord detection
        if (btn_held[1] && btn_held[0]) begin
            if (!chord_lr_fired) begin
                chord_lr_pulse <= 1'b1;
                chord_lr_fired <= 1'b1;
            end
            left_pending  <= 1'b0;
            right_pending <= 1'b0;
        end else begin
            if (!btn_held[1] && !btn_held[0]) begin
                chord_lr_fired <= 1'b0;
            end

            if (btn_rise[1]) begin
                left_pending <= 1'b1;
            end else if (btn_fall[1]) begin
                if (left_pending && !chord_lr_fired) left_pulse <= 1'b1;
                left_pending <= 1'b0;
            end

            if (btn_rise[0]) begin
                right_pending <= 1'b1;
            end else if (btn_fall[0]) begin
                if (right_pending && !chord_lr_fired) right_pulse <= 1'b1;
                right_pending <= 1'b0;
            end
        end

        // OK press classification (short vs long press)
        if (btn_rise[4]) begin
            ok_hold_ms    <= 16'd0;
            ok_long_fired <= 1'b0;
        end else if (btn_fall[4]) begin
            if (!ok_long_fired) begin
                ok_short_pulse <= 1'b1;
            end
            ok_hold_ms    <= 16'd0;
            ok_long_fired <= 1'b0;
        end else if (btn_held[4] && !ok_long_fired && ms_tick) begin
            if (ok_hold_ms >= OK_LONG_PRESS_MS[15:0] - 16'd1) begin
                ok_long_pulse <= 1'b1;
                ok_long_fired <= 1'b1;
            end else begin
                ok_hold_ms <= ok_hold_ms + 16'd1;
            end
        end
    end

endmodule
