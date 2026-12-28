module buttons #(
    parameter integer CLK_HZ           = 24_000_000,
    parameter integer IDLE_TIMEOUT_MS  = 30_000,
    parameter integer OK_LONG_PRESS_MS = 1_000
) (
    input  wire       clk,
    input  wire       btn_ok,
    input  wire       btn_up,
    input  wire       btn_down,
    input  wire       btn_left,
    input  wire       btn_right,
    input  wire       demo_mode,

    output reg        ms_tick = 1'b0,
    output reg  [4:0] btn_held = 5'b00000,
    output reg  [4:0] btn_rise = 5'b00000,
    output reg  [4:0] btn_fall = 5'b00000,
    output wire       any_btn_rise,
    output wire       any_btn_held,
    output reg        ok_short_pulse = 1'b0,
    output reg        ok_long_pulse = 1'b0,
    output reg        idle_timeout_pulse = 1'b0
);

    localparam integer MS_DIV = CLK_HZ / 1000;

    // 2-FF synchronizer (active-low physical inputs)
    reg [4:0] btn_meta = 5'b11111;
    reg [4:0] btn_sync = 5'b11111;

    wire [4:0] btn_raw = {btn_ok, btn_up, btn_down, btn_left, btn_right};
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
    assign any_btn_held = |btn_held;

    reg [15:0] ok_hold_ms = 16'd0;
    reg        ok_long_fired = 1'b0;
    reg        ok_suppress = 1'b0;

    reg [15:0] idle_ms = 16'd0;
    reg        idle_fired = 1'b0;

    wire [4:0] deb_all_1 = {&deb4, &deb3, &deb2, &deb1, &deb0};
    wire [4:0] deb_all_0 = {~|deb4, ~|deb3, ~|deb2, ~|deb1, ~|deb0};

    integer i;
    always @(posedge clk) begin
        btn_rise           <= 5'b00000;
        btn_fall           <= 5'b00000;
        ok_short_pulse     <= 1'b0;
        ok_long_pulse      <= 1'b0;
        idle_timeout_pulse <= 1'b0;

        if (ms_tick) begin
            deb0 <= {deb0[6:0], btn_pressed[0]};
            deb1 <= {deb1[6:0], btn_pressed[1]};
            deb2 <= {deb2[6:0], btn_pressed[2]};
            deb3 <= {deb3[6:0], btn_pressed[3]};
            deb4 <= {deb4[6:0], btn_pressed[4]};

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

        // OK press classification (short vs long press)
        if (btn_rise[4]) begin
            ok_hold_ms    <= 16'd0;
            ok_long_fired <= 1'b0;
            ok_suppress   <= demo_mode;
        end else if (btn_fall[4]) begin
            if (!ok_long_fired && !ok_suppress) begin
                ok_short_pulse <= 1'b1;
            end
            ok_hold_ms    <= 16'd0;
            ok_long_fired <= 1'b0;
            ok_suppress   <= 1'b0;
        end else if (btn_held[4] && !ok_suppress && !ok_long_fired) begin
            if (demo_mode) begin
                ok_suppress <= 1'b1;
            end else if (ms_tick) begin
                if (ok_hold_ms >= OK_LONG_PRESS_MS[15:0] - 16'd1) begin
                    ok_long_pulse <= 1'b1;
                    ok_long_fired <= 1'b1;
                end else begin
                    ok_hold_ms <= ok_hold_ms + 16'd1;
                end
            end
        end

        // Inactivity timeout tracking (only while in interactive mode)
        if (demo_mode || (|btn_held) || (|btn_rise)) begin
            idle_ms    <= 16'd0;
            idle_fired <= 1'b0;
        end else if (ms_tick && !idle_fired) begin
            if (idle_ms >= IDLE_TIMEOUT_MS[15:0] - 16'd1) begin
                idle_timeout_pulse <= 1'b1;
                idle_fired         <= 1'b1;
            end else begin
                idle_ms <= idle_ms + 16'd1;
            end
        end
    end

endmodule
