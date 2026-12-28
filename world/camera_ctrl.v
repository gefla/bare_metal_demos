module camera_ctrl #(
    parameter integer WORLD_H = 512
) (
    input  wire        clk,
    input  wire        frame_tick,

    // Button events
    input  wire [4:0]  btn_held,      // {ok, up, down, left, right}
    input  wire [4:0]  btn_rise,
    input  wire        any_btn_rise,
    input  wire        ok_short_pulse,
    input  wire        ok_long_pulse,
    input  wire        idle_timeout_pulse,

    // Live hotspot & viewport telemetry from ca_engine
    input  wire        gen_done,
    input  wire        view_active,
    input  wire        hot_valid,
    input  wire [9:0]  hot_x,
    input  wire [8:0]  hot_y,
    input  wire [9:0]  alt_hot_x,
    input  wire [8:0]  alt_hot_y,

    // Camera state (fixed-point)
    output reg  [13:0] cam_x = 14'h2000, // Q10.4 (512.0)
    output reg  [12:0] cam_y = (WORLD_H < 512) ? 13'h0080 : 13'h1000, // Q9.4 (8.0 or 256.0)
    output reg  [9:0]  cam_zoom = 10'd0, // Q3.7 (0=1x .. 768=64x)
    output reg  [1:0]  palette = 2'd0,
    output reg         demo_mode = 1'b1,

    // Manual seed drop request
    output reg         manual_seed_req = 1'b0,
    output reg  [9:0]  manual_seed_x = 10'd512,
    output reg  [8:0]  manual_seed_y = (WORLD_H < 512) ? 9'd8 : 9'd256
);

    // Clean 3-state Badge Demo FSM:
    //   DEMO_WATCH : crisp stationary 1x view on an active Life region
    //   DEMO_ARC   : parabolic zoom-out -> peak -> zoom-in + S-curve pan hop
    //   DEMO_LAND  : smooth zoom-in landing when entering demo mode while zoomed out
    localparam [1:0]
        DEMO_WATCH = 2'd0,
        DEMO_ARC   = 2'd1,
        DEMO_LAND  = 2'd2;

    localparam [9:0] WATCH_FRAMES     = 10'd660; // ~11 s at 60 Hz
    localparam [9:0] WATCH_MIN_FRAMES = 10'd180; // ~3 s minimum before early quiet hop

    reg [1:0]  demo_state = DEMO_WATCH;
    reg [9:0]  demo_timer = 10'd0;
    reg [2:0]  quiet_gens = 3'd0;
    reg [1:0]  demo_hop_cnt = 2'd0;

    // Hop endpoints & signed shortest-path toroidal deltas
    reg [13:0] start_x  = 14'h2000;
    reg [12:0] start_y  = (WORLD_H < 512) ? 13'h0080 : 13'h1000;
    reg [13:0] target_x = 14'h2000;
    reg [12:0] target_y = (WORLD_H < 512) ? 13'h0080 : 13'h1000;
    reg signed [13:0] hop_dx = 14'sd0;
    reg signed [12:0] hop_dy = 13'sd0;

    // Interactive zoom target
    reg [9:0]  target_zoom = 10'd0;
    reg [2:0]  target_zoom_idx = 3'd0;

    // Parabolic arc parameter u in 0..256 (advances on 3 of 4 frame_ticks -> ~5.7 s hop)
    reg [8:0]  arc_u = 9'd0;
    reg [1:0]  arc_div = 2'd0;
    reg [2:0]  arc_pipe = 3'd0; // 0=idle, 1=d^2, 2=e^2+zoom, 3=pan_x, 4=pan_y

    // Single shared signed 14x10 multiplier (1 DSP total for zoom + S-curve + pan!)
    reg [7:0]         d_par = 8'd128;
    reg [7:0]         e_val = 8'd0;
    reg               s_hi_q = 1'b0;
    reg [14:0]        d_sq_q = 15'd16384;
    reg [8:0]         pan_s_q = 9'd0;
    reg signed [13:0] mul_a = 14'sd0;
    reg signed [9:0]  mul_b = 10'sd0;
    wire signed [23:0] mul_p = mul_a * mul_b;

    // LFSR fallback target generator
    reg [15:0] lfsr = 16'h5A3C;
    always @(posedge clk) begin
        lfsr <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};
    end

    // Chord edge detection (UP+DOWN = palette, LEFT+RIGHT = seed drop)
    wire chord_ud = btn_held[3] && btn_held[2];
    wire chord_lr = btn_held[1] && btn_held[0];
    reg  chord_ud_prev = 1'b0;
    reg  chord_lr_prev = 1'b0;

    // Current integer zoom octave (0..6)
    wire [2:0]  zoom_level = (cam_zoom[9:7] > 3'd6) ? 3'd6 : cam_zoom[9:7];
    wire [13:0] pan_vel_x  = 14'd2 << zoom_level;
    wire [12:0] pan_vel_y  = 13'd2 << zoom_level;

    // Compact quadrant-based target selection: pick alt_hot whenever hot is nearby
    wire [13:0] cur_snap_x = {cam_x[13:4], 4'd0};
    wire [12:0] cur_snap_y = {cam_y[12:4], 4'd0};
    wire        hot_far    = (hot_x[9:6] != cur_snap_x[13:10]) || (hot_y[8:6] != cur_snap_y[12:10]);
    wire        pick_alt   = !hot_far;

    wire [13:0] chosen_tx = hot_valid ? (pick_alt ? {alt_hot_x, 4'd0} : {hot_x, 4'd0})
                                      : {lfsr[9:0], 4'd0};
    wire [12:0] chosen_ty = hot_valid ? (pick_alt ? {alt_hot_y, 4'd0} : {hot_y, 4'd0})
                                      : ((WORLD_H < 512) ? 13'h0080 : {lfsr[15:7], 4'd0});

    // Parabolic zoom & S-curve ease combinational helpers
    wire [14:0] p_inv = (d_sq_q >= 15'd16384) ? 15'd0 : (15'd16384 - d_sq_q);
    wire [16:0] p_mul3 = {1'b0, p_inv, 1'b0} + {2'b00, p_inv};
    wire [10:0] p_mul3_hi = p_mul3[16:6];
    wire [9:0]  arc_zoom_next = (p_mul3_hi > 11'd768) ? 10'd768 : p_mul3_hi[9:0];
    wire [8:0]  s_curve = s_hi_q ? (9'd256 - {1'b0, mul_p[14:7]}) : {1'b0, mul_p[14:7]};
    wire [8:0]  e_sub   = 9'd256 - arc_u;

    // Landing steering step toward target
    wire signed [13:0] land_dx = $signed(target_x) - $signed(cam_x);
    wire signed [12:0] land_dy = $signed(target_y) - $signed(cam_y);
    wire signed [13:0] land_step_x = land_dx >>> 5;
    wire signed [12:0] land_step_y = land_dy >>> 5;

    always @(posedge clk) begin
        manual_seed_req <= 1'b0;
        chord_ud_prev   <= chord_ud;
        chord_lr_prev   <= chord_lr;

        // Track consecutive quiet generations while watching at 1x
        if (demo_mode && demo_state == DEMO_WATCH && gen_done) begin
            if (!view_active) begin
                if (quiet_gens < 3'd7) quiet_gens <= quiet_gens + 3'd1;
            end else begin
                quiet_gens <= 3'd0;
            end
        end

        // ---------------- Mode transitions ----------------
        if (demo_mode) begin
            if (any_btn_rise) begin
                demo_mode <= 1'b0;
                arc_pipe  <= 3'd0;
                // Snap target_zoom to nearest clean octave
                if (cam_zoom >= 10'd704) begin
                    target_zoom     <= 10'd768;
                    target_zoom_idx <= 3'd6;
                end else begin
                    target_zoom     <= (cam_zoom + 10'd64) & 10'h380;
                    target_zoom_idx <= cam_zoom[9:7] + {2'b00, cam_zoom[6]};
                end
            end
        end else begin
            if (idle_timeout_pulse || ok_long_pulse) begin
                demo_mode  <= 1'b1;
                demo_timer <= 10'd0;
                quiet_gens <= 3'd0;
                arc_pipe   <= 3'd0;
                if (cam_zoom == 10'd0) begin
                    cam_x[3:0] <= 4'd0;
                    cam_y[3:0] <= 4'd0;
                    demo_state <= DEMO_WATCH;
                end else begin
                    target_x   <= hot_valid ? {hot_x, 4'd0} : cur_snap_x;
                    target_y   <= hot_valid ? {hot_y, 4'd0} : cur_snap_y;
                    demo_state <= DEMO_LAND;
                end
            end else begin
                // Interactive OK short press cycles zoom octaves 0..6 -> 0
                if (ok_short_pulse) begin
                    if (target_zoom_idx >= 3'd6) begin
                        target_zoom_idx <= 3'd0;
                        target_zoom     <= 10'd0;
                    end else begin
                        target_zoom_idx <= target_zoom_idx + 3'd1;
                        target_zoom     <= ({7'd0, target_zoom_idx} + 10'd1) << 7;
                    end
                end

                // Chords
                if (chord_ud && !chord_ud_prev) begin
                    palette <= palette + 2'd1;
                end
                if (chord_lr && !chord_lr_prev) begin
                    manual_seed_req <= 1'b1;
                    manual_seed_x   <= cam_x[13:4];
                    manual_seed_y   <= cam_y[12:4];
                end

                // Responsive single-cell nudge on initial D-pad tap at 1x zoom
                if (zoom_level == 3'd0 && !chord_ud && !chord_lr) begin
                    if (btn_rise[0]) cam_x <= cam_x + 14'd16; // right
                    if (btn_rise[1]) cam_x <= cam_x - 14'd16; // left
                    if (btn_rise[2]) cam_y <= cam_y + 13'd16; // down
                    if (btn_rise[3]) cam_y <= cam_y - 13'd16; // up
                end
            end
        end

        // ---------------- Shared sequential multiplier pipeline for DEMO_ARC ----------------
        if (demo_mode && demo_state == DEMO_ARC && arc_pipe != 3'd0) begin
            case (arc_pipe)
                3'd1: begin
                    // mul_p holds d_par * d_par; load e_val * e_val
                    d_sq_q   <= mul_p[14:0];
                    mul_a    <= {6'd0, e_val};
                    mul_b    <= {2'd0, e_val};
                    arc_pipe <= 3'd2;
                end
                3'd2: begin
                    // mul_p holds e_val * e_val; compute zoom & s_curve; load hop_dx * s
                    cam_zoom <= arc_zoom_next;
                    pan_s_q  <= s_curve;
                    mul_a    <= hop_dx;
                    mul_b    <= $signed({1'b0, s_curve});
                    arc_pipe <= 3'd3;
                end
                3'd3: begin
                    // mul_p holds hop_dx * s; load hop_dy * s
                    cam_x    <= start_x + mul_p[21:8];
                    mul_a    <= {hop_dy[12], hop_dy};
                    mul_b    <= $signed({1'b0, pan_s_q});
                    arc_pipe <= 3'd4;
                end
                default: begin
                    // mul_p holds hop_dy * s
                    cam_y    <= start_y + mul_p[20:8];
                    arc_pipe <= 3'd0;
                end
            endcase
        end

        // ---------------- 60 Hz camera update ----------------
        if (frame_tick) begin
            if (!demo_mode) begin
                // Smooth zoom glide (+/-8 per frame -> ~0.27 s per octave)
                if (cam_zoom < target_zoom) begin
                    if (target_zoom - cam_zoom <= 10'd8)
                        cam_zoom <= target_zoom;
                    else
                        cam_zoom <= cam_zoom + 10'd8;
                end else if (cam_zoom > target_zoom) begin
                    if (cam_zoom - target_zoom <= 10'd8)
                        cam_zoom <= target_zoom;
                    else
                        cam_zoom <= cam_zoom - 10'd8;
                end

                // Smooth panning (when not pressing opposing chords)
                if (!chord_lr) begin
                    if (btn_held[0]) cam_x <= cam_x + pan_vel_x; // right
                    if (btn_held[1]) cam_x <= cam_x - pan_vel_x; // left
                end
                if (!chord_ud) begin
                    if (btn_held[2]) cam_y <= cam_y + pan_vel_y; // down
                    if (btn_held[3]) cam_y <= cam_y - pan_vel_y; // up
                end
            end else begin
                case (demo_state)
                    DEMO_WATCH: begin
                        cam_zoom   <= 10'd0;
                        cam_x[3:0] <= 4'd0;
                        cam_y[3:0] <= 4'd0;

                        if (demo_timer >= WATCH_FRAMES ||
                            (demo_timer >= WATCH_MIN_FRAMES && quiet_gens >= 3'd3)) begin
                            demo_timer <= 10'd0;
                            quiet_gens <= 3'd0;
                            start_x    <= cur_snap_x;
                            start_y    <= cur_snap_y;
                            target_x   <= chosen_tx;
                            target_y   <= chosen_ty;
                            hop_dx     <= $signed(chosen_tx) - $signed(cur_snap_x);
                            hop_dy     <= $signed(chosen_ty) - $signed(cur_snap_y);
                            arc_u      <= 9'd0;
                            arc_div    <= 2'd0;
                            arc_pipe   <= 3'd0;
                            demo_state <= DEMO_ARC;
                        end else begin
                            demo_timer <= demo_timer + 10'd1;
                        end
                    end

                    DEMO_ARC: begin
                        if (arc_u >= 9'd256) begin
                            // Land crisply on exact integer cell coordinates at 1x zoom
                            cam_x      <= target_x;
                            cam_y      <= target_y;
                            cam_zoom   <= 10'd0;
                            demo_timer <= 10'd0;
                            quiet_gens <= 3'd0;
                            arc_pipe   <= 3'd0;
                            if (demo_hop_cnt >= 2'd2) begin
                                demo_hop_cnt <= 2'd0;
                                palette      <= palette + 2'd1;
                            end else begin
                                demo_hop_cnt <= demo_hop_cnt + 2'd1;
                            end
                            demo_state <= DEMO_WATCH;
                        end else begin
                            // Stage 0: load d_par * d_par into shared multiplier
                            d_par    <= (arc_u < 9'd128) ? (8'd128 - arc_u[7:0])
                                                         : (arc_u[7:0] - 8'd128);
                            e_val    <= (arc_u < 9'd128) ? arc_u[7:0] : e_sub[7:0];
                            s_hi_q   <= (arc_u >= 9'd128);
                            mul_a    <= {6'd0, (arc_u < 9'd128) ? (8'd128 - arc_u[7:0]) : (arc_u[7:0] - 8'd128)};
                            mul_b    <= {2'd0, (arc_u < 9'd128) ? (8'd128 - arc_u[7:0]) : (arc_u[7:0] - 8'd128)};
                            arc_pipe <= 3'd1;

                            // Advance u on 3 out of every 4 frames (~5.7 s total arc)
                            arc_div <= arc_div + 2'd1;
                            if (arc_div != 2'd3) begin
                                arc_u <= arc_u + 9'd1;
                            end
                        end
                    end

                    DEMO_LAND: begin
                        cam_x <= cam_x + land_step_x;
                        cam_y <= cam_y + land_step_y;
                        if (cam_zoom > 10'd6) begin
                            cam_zoom <= cam_zoom - 10'd6;
                        end else begin
                            cam_zoom   <= 10'd0;
                            cam_x[3:0] <= 4'd0;
                            cam_y[3:0] <= 4'd0;
                            demo_timer <= 10'd0;
                            quiet_gens <= 3'd0;
                            demo_state <= DEMO_WATCH;
                        end
                    end

                    default: demo_state <= DEMO_WATCH;
                endcase
            end
        end
    end

endmodule
