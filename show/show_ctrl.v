module show_ctrl #(
    parameter integer SCENE_FRAMES     = 600, // 10 s at 60 Hz (scenes 1,3,4,5,6)
    parameter integer DEMO2_FRAMES     = 720, // 12 s at 60 Hz (scene 2 micro-demo)
    parameter integer TRANS_FRAMES     = 24,  // 0.4 s CRT glitch transition
    parameter integer HUD_BRI_FRAMES   = 60,  // 1.0 s brightness bar overlay
    parameter integer HUD_MODE_FRAMES  = 36,  // 0.6 s play/pause flash
    parameter integer HUD_SCENE_FRAMES = 48,  // 0.8 s scene index dot
    parameter integer HUD_MOOD_FRAMES  = 24,  // 0.4 s mood border flash
    parameter integer BEAT_FRAMES      = 28   // ~128.6 BPM at 60 Hz
) (
    input  wire        clk,
    input  wire        frame_tick,

    // Button pulses
    input  wire        up_pulse,
    input  wire        down_pulse,
    input  wire        left_pulse,
    input  wire        right_pulse,
    input  wire        chord_lr_pulse,
    input  wire        ok_short_pulse,
    input  wire        ok_long_pulse,

    // From marquee engine
    input  wire        marquee_pass_done,

    // Show state
    output reg  [2:0]  active_scene = 3'd0,
    output reg         auto_cycle = 1'b1,
    output reg  [2:0]  bri_lvl = 3'd2,
    output reg  [1:0]  mood = 2'd0,
    output reg  [1:0]  marquee_pass = 2'd0,
    output reg         marquee_restart = 1'b0,
    output reg  [15:0] scene_frame = 16'd0,
    output reg  [15:0] global_frame = 16'd0,
    output reg         fx_tick = 1'b0,
    output reg         beat_pulse = 1'b0,
    output reg         scene_changed_pulse = 1'b0,

    // Transition state
    output reg         trans_active = 1'b0,
    output reg  [4:0]  trans_cnt = 5'd0,

    // HUD overlay timers (active when > 0)
    output reg  [6:0]  hud_bri_timer = 7'd0,
    output reg  [6:0]  hud_mode_timer = 7'd0,
    output reg  [6:0]  hud_scene_timer = 7'd0,
    output reg  [5:0]  hud_mood_timer = 6'd0
);

    localparam [2:0] NUM_SCENES = 3'd7;
    localparam [2:0] LAST_SCENE = 3'd6;
    localparam [4:0] TRANS_MID  = TRANS_FRAMES[4:0] >> 1;

    reg [2:0] target_scene = 3'd0;
    reg [5:0] beat_cnt = 6'd0;
    reg       pending_marq_restart = 1'b0;
    reg       marq_done_pend = 1'b0;

    function [2:0] next_scene_of;
        input [2:0] s;
        begin
            next_scene_of = (s == LAST_SCENE) ? 3'd0 : (s + 3'd1);
        end
    endfunction

    function [2:0] prev_scene_of;
        input [2:0] s;
        begin
            prev_scene_of = (s == 3'd0) ? LAST_SCENE : (s - 3'd1);
        end
    endfunction

    function [1:0] next_pass_of;
        input [1:0] p;
        begin
            next_pass_of = (p == 2'd2) ? 2'd0 : (p + 2'd1);
        end
    endfunction

    wire [15:0] scene_limit = (active_scene == 3'd2) ? DEMO2_FRAMES[15:0] : SCENE_FRAMES[15:0];

    always @(posedge clk) begin
        fx_tick             <= 1'b0;
        marquee_restart     <= 1'b0;
        beat_pulse          <= 1'b0;
        scene_changed_pulse <= 1'b0;

        // Latch 1-cycle marquee_pass_done pulse (arrives several cycles after fx_tick)
        if (marquee_pass_done) begin
            marq_done_pend <= 1'b1;
        end

        // --------------------------------------------------------------
        // Instant button controls (low-latency UX)
        // --------------------------------------------------------------
        if (up_pulse) begin
            if (bri_lvl != 3'd7) bri_lvl <= bri_lvl + 3'd1;
            hud_bri_timer <= HUD_BRI_FRAMES[6:0];
        end
        if (down_pulse) begin
            if (bri_lvl != 3'd0) bri_lvl <= bri_lvl - 3'd1;
            hud_bri_timer <= HUD_BRI_FRAMES[6:0];
        end

        if (ok_short_pulse) begin
            auto_cycle     <= ~auto_cycle;
            hud_mode_timer <= HUD_MODE_FRAMES[6:0];
        end

        if (ok_long_pulse) begin
            mood           <= mood + 2'd1;
            hud_mood_timer <= HUD_MOOD_FRAMES[5:0];
        end

        if (chord_lr_pulse) begin
            // Instant YveDeLarc shoutout on Scene 0 Pass 0
            marquee_pass         <= 2'd0;
            pending_marq_restart <= 1'b1;
            marq_done_pend       <= 1'b0;
            target_scene         <= 3'd0;
            trans_active         <= 1'b1;
            trans_cnt            <= 5'd0;
            hud_scene_timer      <= HUD_SCENE_FRAMES[6:0];
            scene_changed_pulse  <= 1'b1;
        end else if (right_pulse) begin
            auto_cycle          <= 1'b0;
            marq_done_pend      <= 1'b0;
            target_scene        <= next_scene_of(trans_active ? target_scene : active_scene);
            hud_scene_timer     <= HUD_SCENE_FRAMES[6:0];
            trans_active        <= 1'b1;
            trans_cnt           <= 5'd0;
            scene_changed_pulse <= 1'b1;
        end else if (left_pulse) begin
            auto_cycle          <= 1'b0;
            marq_done_pend      <= 1'b0;
            target_scene        <= prev_scene_of(trans_active ? target_scene : active_scene);
            hud_scene_timer     <= HUD_SCENE_FRAMES[6:0];
            trans_active        <= 1'b1;
            trans_cnt           <= 5'd0;
            scene_changed_pulse <= 1'b1;
        end

        // --------------------------------------------------------------
        // Frame-rate show progression (60 Hz)
        // --------------------------------------------------------------
        if (frame_tick) begin
            fx_tick      <= 1'b1;
            global_frame <= global_frame + 16'd1;

            // 128 BPM beat generator
            if (beat_cnt >= BEAT_FRAMES[5:0] - 6'd1) begin
                beat_cnt   <= 6'd0;
                beat_pulse <= 1'b1;
            end else begin
                beat_cnt <= beat_cnt + 6'd1;
            end

            // HUD timer decay
            if (hud_bri_timer != 7'd0)   hud_bri_timer   <= hud_bri_timer - 7'd1;
            if (hud_mode_timer != 7'd0)  hud_mode_timer  <= hud_mode_timer - 7'd1;
            if (hud_scene_timer != 7'd0) hud_scene_timer <= hud_scene_timer - 7'd1;
            if (hud_mood_timer != 6'd0)  hud_mood_timer  <= hud_mood_timer - 6'd1;

            // CRT glitch transition progression
            if (trans_active) begin
                if (trans_cnt == TRANS_MID) begin
                    active_scene <= target_scene;
                    scene_frame  <= 16'd0;
                    if (target_scene == 3'd0) begin
                        marquee_restart      <= 1'b1;
                        pending_marq_restart <= 1'b0;
                    end
                    trans_cnt <= trans_cnt + 5'd1;
                end else if (trans_cnt >= TRANS_FRAMES[4:0] - 5'd1) begin
                    trans_active <= 1'b0;
                    trans_cnt    <= 5'd0;
                end else begin
                    trans_cnt <= trans_cnt + 5'd1;
                end
            end else begin
                scene_frame <= scene_frame + 16'd1;

                if (active_scene == 3'd0) begin
                    if (marq_done_pend || marquee_pass_done) begin
                        marq_done_pend <= 1'b0;
                        marquee_pass   <= next_pass_of(marquee_pass);
                        if (auto_cycle) begin
                            target_scene        <= 3'd1;
                            trans_active        <= 1'b1;
                            trans_cnt           <= 5'd0;
                            scene_changed_pulse <= 1'b1;
                        end else begin
                            marquee_restart <= 1'b1;
                        end
                    end
                end else if (auto_cycle && scene_frame >= scene_limit - 16'd1) begin
                    target_scene        <= next_scene_of(active_scene);
                    trans_active        <= 1'b1;
                    trans_cnt           <= 5'd0;
                    scene_changed_pulse <= 1'b1;
                end
            end
        end
    end

endmodule
