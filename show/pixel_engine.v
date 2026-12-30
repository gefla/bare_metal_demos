// Time-multiplexed 128-pixel/frame shader pipeline for the 40C3 badge show.
// Shares single synchronous ports to sine_lut, palette ROM, sprite ROM, and fx_fire.
// Composites: active scene -> CRT glitch transition -> HUD overlays -> SK9822 FB.
module pixel_engine (
    input  wire        clk,
    input  wire        fx_tick,
    input  wire        fx_busy,

    // Show controller state
    input  wire [2:0]  active_scene,
    input  wire        auto_cycle,
    input  wire [2:0]  bri_lvl,
    input  wire [1:0]  mood,
    input  wire [15:0] scene_frame,
    input  wire [15:0] global_frame,
    input  wire        trans_active,
    input  wire [4:0]  trans_cnt,
    input  wire [6:0]  hud_bri_timer,
    input  wire [6:0]  hud_mode_timer,
    input  wire [6:0]  hud_scene_timer,
    input  wire [5:0]  hud_mood_timer,

    // Pixel coordinate exported to FX modules
    output reg  [3:0]  px_x = 4'd0,
    output reg  [2:0]  px_y = 3'd0,

    // FX inputs
    input  wire        marquee_px,
    input  wire        marquee_icon,
    input  wire [2:0]  mat_val,
    input  wire        mat_head,
    input  wire        mat_anom,
    input  wire [5:0]  fire_heat,
    input  wire [5:0]  spec_bar_h,
    input  wire [5:0]  spec_peak_h,

    // Shared ROM ports
    output reg  [7:0]  sine_addr = 8'd0,
    input  wire [7:0]  sine_data,
    output reg  [8:0]  pal_addr = 9'd0,
    input  wire [23:0] pal_rgb,
    output reg  [7:0]  sprite_addr = 8'd0,
    input  wire [7:0]  sprite_data,

    // SK9822 framebuffer write port
    output reg         wr_en = 1'b0,
    output reg  [3:0]  wr_x = 4'd0,
    output reg  [2:0]  wr_y = 3'd0,
    output reg  [7:0]  wr_r = 8'd0,
    output reg  [7:0]  wr_g = 8'd0,
    output reg  [7:0]  wr_b = 8'd0
);

    // Pre-gamma-corrected (gamma=2.0) official 40C3 accent constants
    localparam [23:0] C_DARK    = 24'h010101; // #031202 subtle phosphor black
    localparam [23:0] C_BLACK   = 24'h000000;
    localparam [23:0] C_MOSS    = 24'h0E1E0A; // #3B5831
    localparam [23:0] C_MOSS_DM = 24'h030802; // very dim dot-grid behind text
    localparam [23:0] C_PRIMARY = 24'h368016; // #75B54B
    localparam [23:0] C_TEAL    = 24'h017667; // #13AEA3
    localparam [23:0] C_PERI    = 24'h5B63A3; // #999FCD
    localparam [23:0] C_MAGENTA = 24'hD92261; // #EB5D9D
    localparam [23:0] C_CORAL   = 24'hD93144; // #EB6F83
    localparam [23:0] C_ORANGE  = 24'hE7490F; // #F28931
    localparam [23:0] C_AMBER   = 24'hF48518; // #FAB93E
    localparam [23:0] C_NEUTRAL = 24'hC2DDB2; // #DFEED5

    // Per-frame LFSR for CRT glitch & rocket spark jitter
    reg [15:0] gl_lfsr = 16'hA55A;
    wire [15:0] gl_lfsr_next = {1'b0, gl_lfsr[15:1]} ^ (gl_lfsr[0] ? 16'hB400 : 16'h0000);

    // Transition intensity: ramps 0..12 then 11..0 across 24 frames
    wire [4:0] trans_mag = (trans_cnt <= 5'd12) ? trans_cnt : (5'd24 - trans_cnt);
    wire       sc2_glitch = (active_scene == 3'd2) && (scene_frame >= 16'd270) && (scene_frame < 16'd290);

    // Centered coordinates (|2x - 15| in 1..15, |2y - 7| in 1..7)
    wire [4:0] x2 = {px_x, 1'b0};
    wire [3:0] y2 = {px_y, 1'b0};
    wire [4:0] dx2 = (x2 >= 5'd15) ? (x2 - 5'd15) : (5'd15 - x2);
    wire [3:0] dy2 = (y2 >= 4'd7)  ? (y2 - 4'd7)  : (4'd7  - y2);
    wire [4:0] dy2_sc = {dy2, 1'b0}; // aspect-corrected radial y (2..14)
    wire [4:0] d_cheb = (dx2 > dy2_sc) ? dx2 : dy2_sc;
    wire [5:0] d_man  = {1'b0, dx2} + {1'b0, dy2_sc};
    // Approximate radial distance = max + min/2
    wire [4:0] d_min  = (dx2 < dy2_sc) ? dx2 : dy2_sc;
    wire [5:0] d_rad  = {1'b0, d_cheb} + {2'b00, d_min[4:1]};

    // Play/Pause 5x5 glyph helper centered at x=5..9, y=1..5
    function mode_icon_px;
        input [3:0] x;
        input [2:0] y;
        input       is_auto;
        reg [3:0] lx;
        reg [2:0] ly;
        begin
            mode_icon_px = 1'b0;
            if (x >= 4'd5 && x <= 4'd9 && y >= 3'd1 && y <= 3'd5) begin
                lx = x - 4'd5;
                ly = y - 3'd1;
                if (is_auto) begin
                    // Play triangle '>'
                    case (ly)
                        3'd0: mode_icon_px = (lx == 4'd0);
                        3'd1: mode_icon_px = (lx <= 4'd1);
                        3'd2: mode_icon_px = (lx <= 4'd2);
                        3'd3: mode_icon_px = (lx <= 4'd1);
                        3'd4: mode_icon_px = (lx == 4'd0);
                        default: mode_icon_px = 1'b0;
                    endcase
                end else begin
                    // Pause bars '||'
                    mode_icon_px = (lx == 4'd0 || lx == 4'd1 || lx == 4'd3 || lx == 4'd4);
                end
            end
        end
    endfunction

    // Blend two 24-bit colors: 75% a + 25% b (zero DSPs)
    function [23:0] brighten_towards_neutral;
        input [23:0] c;
        reg [8:0] r, g, b;
        begin
            r = {1'b0, c[23:16]} + {2'b00, C_NEUTRAL[23:17]};
            g = {1'b0, c[15:8]}  + {2'b00, C_NEUTRAL[15:9]};
            b = {1'b0, c[7:0]}   + {2'b00, C_NEUTRAL[7:1]};
            brighten_towards_neutral = {
                (r > 9'd255) ? 8'd255 : r[7:0],
                (g > 9'd255) ? 8'd255 : g[7:0],
                (b > 9'd255) ? 8'd255 : b[7:0]
            };
        end
    endfunction

    function [23:0] mood_accent;
        input [1:0] m;
        begin
            case (m)
                2'd0:    mood_accent = C_PRIMARY;
                2'd1:    mood_accent = C_TEAL;
                2'd2:    mood_accent = C_MAGENTA;
                default: mood_accent = C_AMBER;
            endcase
        end
    endfunction

    localparam [3:0] ST_IDLE   = 4'd0;
    localparam [3:0] ST_WAITFX = 4'd1;
    localparam [3:0] ST_START  = 4'd2;
    localparam [3:0] ST_S0     = 4'd3;
    localparam [3:0] ST_S1     = 4'd4;
    localparam [3:0] ST_S2     = 4'd5;
    localparam [3:0] ST_S3     = 4'd6;
    localparam [3:0] ST_PAL    = 4'd7;
    localparam [3:0] ST_COMMIT = 4'd8;

    reg [3:0]  state = ST_IDLE;
    reg [3:0]  out_x = 4'd0;
    reg [2:0]  out_y = 3'd0;
    reg [9:0]  acc = 10'd0;
    reg [7:0]  s_morph = 8'd0;
    reg [7:0]  eye_sin = 8'd128;
    reg [23:0] direct_rgb = 24'd0;
    reg [23:0] sc2_rgb = 24'd0;
    reg        spec_bar_hit = 1'b0;
    reg        spec_peak_hit = 1'b0;
    reg [5:0]  spec_pal_idx = 6'd0;
    reg [5:0]  tunnel_idx = 6'd0;
    reg        marq_px_q = 1'b0;
    reg        marq_icon_q = 1'b0;
    reg [2:0]  mat_val_q = 3'd0;
    reg        mat_head_q = 1'b0;
    reg        mat_anom_q = 1'b0;
    reg [5:0]  fire_heat_q = 6'd0;
    reg [5:0]  marq_pal_idx = 6'd0;
    reg        use_direct = 1'b0;
    reg [3:0]  row_shift = 4'd0;
    reg        row_tear = 1'b0;
    reg        settled = 1'b0;

    // Rocket X position for Scene 2 Act 3 (480..719 = 240 frames -> sweeps left-to-right twice)
    wire [15:0] rocket_off = (scene_frame >= 16'd600) ? (scene_frame - 16'd600) : (scene_frame - 16'd480);
    wire signed [5:0] rocket_x = $signed({1'b0, rocket_off[6:2]}) - 6'sd12;
    wire signed [5:0] rx_rel   = $signed({2'b00, px_x}) - rocket_x;

    // Eye scan beam position (sweeps 0..15 back and forth)
    wire [3:0] scan_x = scene_frame[4] ? (4'd15 - scene_frame[3:0]) : scene_frame[3:0];
    // Eye blink every ~2.5s (period 150 frames, close for 12 frames)
    wire       eye_blink_half = (scene_frame >= 16'd110 && scene_frame < 16'd114) ||
                                (scene_frame >= 16'd118 && scene_frame < 16'd122) ||
                                (scene_frame >= 16'd230 && scene_frame < 16'd234);
    wire       eye_blink_shut = (scene_frame >= 16'd114 && scene_frame < 16'd118);

    // Spectrum row thresholds (bottom row y=7 is 0..7, top row y=0 is 56..63)
    wire [2:0] row_from_bot = 3'd7 - px_y;
    wire [5:0] row_lo = {row_from_bot, 3'b000};
    wire [5:0] row_hi = row_lo + 6'd7;

    always @(posedge clk) begin
        wr_en <= 1'b0;

        case (state)
            ST_IDLE: begin
                if (fx_tick) begin
                    settled <= 1'b0;
                    state   <= ST_WAITFX;
                end
            end

            ST_WAITFX: begin
                // Give FX modules 1 cycle after fx_tick to assert busy, then wait
                if (!settled) begin
                    settled <= 1'b1;
                    // Pre-fetch global sine values for Eye look / Tunnel morph
                    sine_addr <= global_frame[7:0];
                end else if (!fx_busy) begin
                    eye_sin <= sine_data;
                    s_morph <= sine_data;
                    out_x   <= 4'd0;
                    out_y   <= 3'd0;
                    px_x    <= 4'd0;
                    px_y    <= 3'd0;
                    gl_lfsr <= gl_lfsr_next;
                    row_shift <= (trans_active && (gl_lfsr[3:0] < trans_mag[3:0])) ?
                                 gl_lfsr[7:4] : 4'd0;
                    row_tear  <= trans_active && (gl_lfsr[11:8] < trans_mag[3:0]);
                    state     <= ST_START;
                end
            end

            ST_START: begin
                // Set effective sample coordinate (apply horizontal glitch tear during transitions)
                if (trans_active || sc2_glitch) begin
                    px_x <= out_x + (sc2_glitch ? gl_lfsr[3:0] : row_shift);
                end else begin
                    px_x <= out_x;
                end
                px_y       <= out_y;

                // Issue first ROM lookup depending on scene
                case (active_scene)
                    3'd1: begin // Plasma: sine 1 = sin(x*16 + t)
                        sine_addr <= {out_x, 4'd0} + global_frame[7:0];
                    end
                    3'd2: begin // Model Citizens micro-demo: sprite lookup
                        if (scene_frame >= 16'd270 && scene_frame < 16'd480)
                            sprite_addr <= {1'b0, out_y, out_x}; // 40C3 logo
                        else if (scene_frame >= 16'd480)
                            sprite_addr <= {1'b1, out_y, (rx_rel[3:0])}; // rocket
                    end
                    default: begin
                        sine_addr <= {out_x, 4'd0} + global_frame[7:0];
                    end
                endcase
                state <= ST_S0;
            end

            ST_S0: begin
                // Cycle 1 after px_x/px_y updated; FX synchronous reads & first sine_addr ready
                if (active_scene == 3'd1) begin
                    acc       <= {2'b00, sine_data};
                    sine_addr <= {1'b0, out_y, 4'd0} + {2'b00, out_y, 3'd0} - {global_frame[6:0], 1'b0}; // y*24 - 2*t
                end
                // Pre-issue sprite_addr using updated rx_rel/px_x
                if (active_scene == 3'd2 && scene_frame >= 16'd480) begin
                    sprite_addr <= {1'b1, out_y, rx_rel[3:0]};
                end else if (active_scene == 3'd2 && scene_frame >= 16'd270) begin
                    sprite_addr <= {1'b0, out_y, px_x};
                end
                state <= ST_S1;
            end

            ST_S1: begin
                if (active_scene == 3'd1) begin
                    acc       <= acc + {2'b00, sine_data};
                    sine_addr <= (({4'd0, px_x} + {5'd0, px_y}) << 3) +
                                 (({4'd0, px_x} + {5'd0, px_y}) << 2) + global_frame[7:0]; // (x+y)*12 + t
                end
                state <= ST_S2;
            end

            ST_S2: begin : prep_s2
                reg [2:0] eye_look;
                reg [3:0] ix;
                reg [3:0] e_dx;
                reg [2:0] e_dy;
                reg [3:0] ap_h;
                reg [5:0] sheen;
                reg [5:0] t_dist;
                reg [6:0] sp_idx;

                if (active_scene == 3'd1) begin
                    acc       <= acc + {2'b00, sine_data};
                    sine_addr <= {d_rad[3:0], 4'd0} + {2'd0, d_rad[5:0]} - {global_frame[6:0], 1'b0}; // rad*18 - 2*t
                end

                // Precompute Scene 2 pixel color in ST_S2 (breaks critical path into ST_S3)
                if (scene_frame < 16'd270) begin
                    if (dx2 <= 5'd3)       ap_h = 4'd7;
                    else if (dx2 <= 5'd7)  ap_h = 4'd5;
                    else if (dx2 <= 5'd11) ap_h = 4'd3;
                    else if (dx2 <= 5'd13) ap_h = 4'd1;
                    else                   ap_h = 4'd0;

                    if (eye_blink_shut) ap_h = 4'd0;
                    else if (eye_blink_half && ap_h > 4'd2) ap_h = ap_h - 4'd3;

                    eye_look = eye_sin[7:5];
                    ix = 4'd4 + {1'b0, eye_look};
                    e_dx = (px_x >= ix) ? (px_x - ix) : (ix - px_x);
                    e_dy = (px_y >= 3'd3) ? (px_y - 3'd3) : (3'd3 - px_y);

                    if (px_x == scan_x) begin
                        sc2_rgb <= C_ORANGE;
                    end else if (dy2 <= ap_h && ap_h != 4'd0) begin
                        if (e_dx == 4'd0 && (px_y == 3'd3 || px_y == 3'd4))
                            sc2_rgb <= (px_y == 3'd3 && px_x == ix) ? C_MAGENTA : C_DARK;
                        else if (e_dx <= 4'd2 && e_dy <= 3'd2)
                            sc2_rgb <= (e_dx == 4'd2) ? mood_accent(mood) : C_TEAL;
                        else
                            sc2_rgb <= C_NEUTRAL;
                    end else if (eye_blink_shut && px_y == 3'd3 && dx2 <= 5'd13) begin
                        sc2_rgb <= C_MAGENTA;
                    end else begin
                        sc2_rgb <= (px_x[1:0] == 2'd0 && px_y[1:0] == 2'd0) ? C_MOSS_DM : C_DARK;
                    end
                end else if (scene_frame < 16'd480) begin
                    sheen = ({2'b00, px_x} + {3'b000, px_y}) - scene_frame[5:0];
                    if (sprite_data == 8'd2)
                        sc2_rgb <= (sheen[4:1] == 4'd0) ? C_NEUTRAL : C_PRIMARY;
                    else if (sprite_data == 8'd1)
                        sc2_rgb <= (sheen[4:1] == 4'd0) ? C_NEUTRAL : mood_accent(mood);
                    else
                        sc2_rgb <= (px_x[0] ^ px_y[0]) ? C_DARK : C_BLACK;
                end else begin
                    if (rx_rel >= 6'sd0 && rx_rel < 6'sd16 && sprite_data != 8'd0) begin
                        case (sprite_data[2:0])
                            3'd1:    sc2_rgb <= C_MAGENTA;
                            3'd2:    sc2_rgb <= C_NEUTRAL;
                            3'd3:    sc2_rgb <= C_TEAL;
                            3'd4:    sc2_rgb <= C_PRIMARY;
                            3'd5:    sc2_rgb <= global_frame[1] ? C_AMBER : C_ORANGE;
                            default: sc2_rgb <= C_NEUTRAL;
                        endcase
                    end else if (rx_rel < 6'sd3 && rx_rel >= -6'sd5 &&
                                 px_y >= 3'd2 && px_y <= 3'd4) begin
                        if (rx_rel >= 6'sd1 && px_y == 3'd3)
                            sc2_rgb <= C_NEUTRAL;
                        else if (rx_rel >= -6'sd1)
                            sc2_rgb <= (gl_lfsr[0] ^ px_x[0]) ? C_AMBER : C_ORANGE;
                        else if (gl_lfsr[1] ^ px_y[0])
                            sc2_rgb <= C_MAGENTA;
                        else
                            sc2_rgb <= C_ORANGE;
                    end else begin
                        if (((px_x * 5 + px_y * 11) & 15) == 3 &&
                            (global_frame[5:2] != px_x))
                            sc2_rgb <= C_PERI;
                        else if (((px_x * 7 + px_y * 3) & 31) == 9)
                            sc2_rgb <= C_MOSS;
                        else
                            sc2_rgb <= C_DARK;
                    end
                end

                // Precompute Spectrum, Tunnel & FX registers in ST_S2
                marq_px_q    <= marquee_px;
                marq_icon_q  <= marquee_icon;
                marq_pal_idx <= ({px_x, 2'b00} + global_frame[7:2]) & 6'h3F;
                mat_val_q    <= mat_val;
                mat_head_q   <= mat_head;
                mat_anom_q   <= mat_anom;
                fire_heat_q  <= fire_heat;

                spec_peak_hit <= (spec_peak_h >= row_lo && spec_peak_h <= row_hi && spec_peak_h > 6'd4);
                spec_bar_hit  <= (spec_bar_h >= row_lo);
                sp_idx = 7'd16 + {2'b00, row_from_bot, 2'b11} + {3'b000, row_from_bot, 1'b0};
                spec_pal_idx  <= (sp_idx > 7'd63) ? 6'd63 : sp_idx[5:0];

                t_dist     = s_morph[7] ? ({1'b0, d_cheb} + (d_man >> 2)) : d_man;
                tunnel_idx <= ({t_dist[4:0], 1'b0} - global_frame[6:1]) & 6'h3F;

                state <= ST_S3;
            end

            ST_S3: begin : scene_shade
                reg [5:0]  p_idx;
                reg [2:0]  p_bank;
                reg [7:0]  s_tot;
                reg [9:0]  psum;
                reg        n_direct;
                reg [23:0] n_rgb;

                p_idx    = 6'd0;
                p_bank   = {1'b0, mood};
                n_direct = 1'b0;
                n_rgb    = C_DARK;

                case (active_scene)
                    // --------------------------------------------------
                    // Scene 0: YveDeLarc / 40C3 / hack the planet! Marquee
                    // --------------------------------------------------
                    3'd0: begin
                        if (marq_px_q) begin
                            if (marq_icon_q) begin
                                n_direct = 1'b1;
                                n_rgb    = global_frame[4] ? C_MAGENTA : C_AMBER;
                            end else begin
                                p_bank = {1'b0, mood};
                                p_idx  = (marq_pal_idx < 6'd16) ? (6'd16 + marq_pal_idx) : marq_pal_idx;
                            end
                        end else begin
                            n_direct = 1'b1;
                            n_rgb    = (px_x[1:0] == 2'd0 && px_y[0] == 1'b0) ? C_MOSS_DM : C_DARK;
                        end
                    end

                    // --------------------------------------------------
                    // Scene 1: 4-Wave 40C3 Chromatic Plasma
                    // --------------------------------------------------
                    3'd1: begin
                        psum   = acc + {2'b00, sine_data};
                        s_tot  = psum[9:2];
                        p_bank = {1'b0, mood};
                        p_idx  = s_tot[7:2];
                    end

                    // --------------------------------------------------
                    // Scene 2: "Model Citizens" Eye -> 40C3 Slam -> Fairydust Rocket
                    // --------------------------------------------------
                    3'd2: begin
                        n_direct = 1'b1;
                        n_rgb    = sc2_rgb;
                    end

                    // --------------------------------------------------
                    // Scene 3: 40C3 Phosphor Matrix Rain
                    // --------------------------------------------------
                    3'd3: begin
                        if (mat_val_q == 3'd0) begin
                            n_direct = 1'b1;
                            n_rgb    = C_DARK;
                        end else if (mat_head_q) begin
                            n_direct = 1'b1;
                            n_rgb    = mat_anom_q ? C_AMBER : C_NEUTRAL;
                        end else if (mat_anom_q) begin
                            n_direct = 1'b1;
                            n_rgb    = (mat_val_q >= 3'd5) ? C_MAGENTA :
                                       (mat_val_q >= 3'd3) ? C_CORAL : C_MOSS;
                        end else begin
                            p_bank = (mood == 2'd0 || mood == 2'd1) ? 3'd5 : {1'b1, mood};
                            p_idx  = {mat_val_q, 3'b010};
                        end
                    end

                    // --------------------------------------------------
                    // Scene 4: 40C3 Neon Cyber-Fire
                    // --------------------------------------------------
                    3'd4: begin
                        p_bank = {1'b1, mood};
                        p_idx  = fire_heat_q;
                    end

                    // --------------------------------------------------
                    // Scene 5: 16-Band 128 BPM Congress Beat Spectrum
                    // --------------------------------------------------
                    3'd5: begin
                        if (spec_peak_hit) begin
                            n_direct = 1'b1;
                            n_rgb    = C_NEUTRAL;
                        end else if (spec_bar_hit) begin
                            p_bank = {1'b1, mood};
                            p_idx  = spec_pal_idx;
                        end else begin
                            n_direct = 1'b1;
                            n_rgb    = C_DARK;
                        end
                    end

                    // --------------------------------------------------
                    // Scene 6: Geometric "Model Kit" Morphing Tunnel
                    // --------------------------------------------------
                    default: begin
                        p_bank = {1'b0, mood};
                        p_idx  = tunnel_idx;
                        if (tunnel_idx[3:2] == 2'b11) begin
                            n_direct = 1'b1;
                            n_rgb    = s_morph[6] ? C_NEUTRAL : mood_accent(mood);
                        end
                    end
                endcase

                use_direct <= n_direct;
                direct_rgb <= n_rgb;
                pal_addr   <= {p_bank, p_idx};
                state      <= ST_PAL;
            end

            ST_PAL: begin
                // pal_rgb is valid on the next cycle
                state <= ST_COMMIT;
            end

            ST_COMMIT: begin : hud_and_write
                reg [23:0] final_rgb;
                reg [2:0]  seg;
                reg        in_border;

                if (use_direct)
                    final_rgb = direct_rgb;
                else if (active_scene == 3'd0 && marquee_px)
                    final_rgb = brighten_towards_neutral(pal_rgb);
                else
                    final_rgb = pal_rgb;

                // CRT transition scanline flash / dim tear
                if (row_tear) begin
                    final_rgb = (gl_lfsr[0]) ? C_NEUTRAL : {final_rgb[23:17], 1'b0, final_rgb[15:9], 1'b0, final_rgb[7:1], 1'b0};
                end

                // HUD Overlay 1: Mood border flash
                in_border = (out_x == 4'd0 || out_x == 4'd15 || out_y == 3'd0 || out_y == 3'd7);
                if (hud_mood_timer != 6'd0 && in_border) begin
                    final_rgb = mood_accent(mood);
                end

                // HUD Overlay 2: Top-row Scene Index indicator (2 px per scene)
                if (hud_scene_timer != 7'd0 && out_y == 3'd0) begin
                    if (out_x[3:1] == active_scene)
                        final_rgb = C_NEUTRAL;
                    else
                        final_rgb = C_DARK;
                end

                // HUD Overlay 3: Mode Play/Pause centered flash
                if (hud_mode_timer != 7'd0 &&
                    out_x >= 4'd4 && out_x <= 4'd10 && out_y <= 3'd6) begin
                    if (mode_icon_px(out_x, out_y, auto_cycle))
                        final_rgb = auto_cycle ? C_PRIMARY : C_AMBER;
                    else
                        final_rgb = C_BLACK;
                end

                // HUD Overlay 4: Instant Brightness Bar HUD (rows 6..7, 8x2px segments)
                if (hud_bri_timer != 7'd0) begin
                    seg = out_x[3:1];
                    if (out_y == 3'd5) begin
                        final_rgb = C_BLACK;
                    end else if (out_y >= 3'd6) begin
                        if (seg <= bri_lvl) begin
                            if (seg <= 3'd3)      final_rgb = C_PRIMARY;
                            else if (seg <= 3'd5) final_rgb = C_AMBER;
                            else                  final_rgb = C_MAGENTA;
                        end else begin
                            final_rgb = C_DARK;
                        end
                    end
                end

                wr_en <= 1'b1;
                wr_x  <= out_x;
                wr_y  <= out_y;
                wr_r  <= final_rgb[23:16];
                wr_g  <= final_rgb[15:8];
                wr_b  <= final_rgb[7:0];

                // Advance pixel scan (x=0..15, y=0..7)
                if (out_x == 4'd15) begin
                    out_x   <= 4'd0;
                    gl_lfsr <= gl_lfsr_next;
                    row_shift <= (trans_active && (gl_lfsr_next[3:0] < trans_mag[3:0])) ?
                                 gl_lfsr_next[7:4] : 4'd0;
                    row_tear  <= trans_active && (gl_lfsr_next[11:8] < trans_mag[3:0]);
                    if (out_y == 3'd7) begin
                        out_y <= 3'd0;
                        state <= ST_IDLE;
                    end else begin
                        out_y <= out_y + 3'd1;
                        state <= ST_START;
                    end
                end else begin
                    out_x <= out_x + 4'd1;
                    state <= ST_START;
                end
            end

            default: state <= ST_IDLE;
        endcase
    end

endmodule
