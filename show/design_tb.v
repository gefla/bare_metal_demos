`timescale 1ns/1ps

// Behavioral PLL stub for simulation
module SB_PLL40_PAD #(
    parameter FEEDBACK_PATH = "SIMPLE",
    parameter [3:0] DIVR = 4'b0,
    parameter [6:0] DIVF = 7'b0,
    parameter [2:0] DIVQ = 3'b0,
    parameter [2:0] FILTER_RANGE = 3'b0,
    parameter PLLOUT_SELECT = "GENCLK"
) (
    input  wire PACKAGEPIN,
    input  wire RESETB,
    input  wire BYPASS,
    output wire PLLOUTGLOBAL
);
    assign PLLOUTGLOBAL = PACKAGEPIN;
endmodule

module design_tb;
    reg clk = 1'b0;
    always #20 clk = ~clk;

    reg btn_ok    = 1'b1;
    reg btn_up    = 1'b1;
    reg btn_down  = 1'b1;
    reg btn_left  = 1'b1;
    reg btn_right = 1'b1;

    wire usb_det;
    wire led_index, led_mid, led_pinky;
    wire led_power_on, led_di, led_ci;
    wire spi_csn_flash, spi_csn_ram;

    // Fast-scaled simulation parameters (same RTL behavior, compact runtime)
    localparam integer SIM_CLK_HZ           = 200_000; // 1 ms = 200 cycles
    localparam integer SIM_FRAME_CYCLES     = 18_000;  // enough for 4192*4=16768 SK9822 bits/frame!
    localparam integer SIM_OK_LONG_MS       = 25;
    localparam integer SIM_REPEAT_DELAY_MS  = 30;
    localparam integer SIM_REPEAT_PERIOD_MS = 16;

    top #(
        .CLK_HZ(SIM_CLK_HZ),
        .OK_LONG_PRESS_MS(SIM_OK_LONG_MS),
        .REPEAT_DELAY_MS(SIM_REPEAT_DELAY_MS),
        .REPEAT_PERIOD_MS(SIM_REPEAT_PERIOD_MS),
        .LED_POWER_WAIT(16),
        .MAX_BRI(5'd22),
        .FRAME_CYCLES(SIM_FRAME_CYCLES),
        .SCENE_FRAMES(36),
        .DEMO2_FRAMES(720),
        .TRANS_FRAMES(24),
        .HUD_BRI_FRAMES(20),
        .HUD_MODE_FRAMES(12),
        .HUD_SCENE_FRAMES(16),
        .HUD_MOOD_FRAMES(10),
        .SCROLL_DIV(1),
        .FIRE_DIV(1)
    ) dut (
        .clk(clk),
        .usb_det(usb_det),
        .btn_ok(btn_ok),
        .btn_up(btn_up),
        .btn_down(btn_down),
        .btn_left(btn_left),
        .btn_right(btn_right),
        .led_index(led_index),
        .led_mid(led_mid),
        .led_pinky(led_pinky),
        .led_power_on(led_power_on),
        .led_di(led_di),
        .led_ci(led_ci),
        .spi_csn_flash(spi_csn_flash),
        .spi_csn_ram(spi_csn_ram)
    );

    // ------------------------------------------------------------------
    // SK9822 wire-level protocol decoder
    // ------------------------------------------------------------------
    integer led_edges = 0;
    integer led_bit_pos = 0;
    integer start_zeros = 0;
    integer end_ones = 0;
    integer header_ok_cnt = 0;
    integer header_bad_cnt = 0;
    integer last_wire_bri = -1;
    integer last_nonzero_rgb = 0;
    integer frame_nonzero_rgb = 0;
    integer completed_frames = 0;
    reg [31:0] shift_word = 32'd0;

    always @(posedge led_ci) begin
        led_bit_pos = led_edges % 4192;
        led_edges   = led_edges + 1;

        if (led_bit_pos < 32) begin
            if (led_di === 1'b0) start_zeros = start_zeros + 1;
            if (led_bit_pos == 0) begin
                frame_nonzero_rgb = 0;
            end
        end else if (led_bit_pos < 4128) begin
            shift_word = {shift_word[30:0], led_di};
            if (((led_bit_pos - 32) % 32) == 31) begin
                if (shift_word[31:29] === 3'b111) begin
                    header_ok_cnt = header_ok_cnt + 1;
                    last_wire_bri = {27'd0, shift_word[28:24]};
                end else begin
                    header_bad_cnt = header_bad_cnt + 1;
                end
                if (shift_word[23:0] != 24'd0)
                    frame_nonzero_rgb = frame_nonzero_rgb + 1;
            end
        end else begin
            if (led_di === 1'b1) end_ones = end_ones + 1;
            if (led_bit_pos == 4191) begin
                last_nonzero_rgb = frame_nonzero_rgb;
                completed_frames = completed_frames + 1;
            end
        end
    end

    // Helpers
    task automatic wait_frames(input integer n);
        integer f;
        begin
            for (f = 0; f < n; f = f + 1) begin
                @(posedge dut.frame_tick);
            end
            // Allow pixel_engine to finish writing the frame (~1200 cycles)
            repeat (2200) @(posedge clk);
        end
    endtask

    task automatic wait_ms(input integer ms);
        integer c;
        begin
            for (c = 0; c < ms * (SIM_CLK_HZ / 1000); c = c + 1) @(posedge clk);
        end
    endtask

    task automatic count_fb_nonzero(output integer nz, output integer row67_nz);
        integer x, y, idx;
        begin
            nz = 0;
            row67_nz = 0;
            for (y = 0; y < 8; y = y + 1) begin
                for (x = 0; x < 16; x = x + 1) begin
                    idx = ((15 - x) << 3) | (7 - y);
                    if (dut.u_display.mem_r[idx] != 8'd0 ||
                        dut.u_display.mem_g[idx] != 8'd0 ||
                        dut.u_display.mem_b[idx] != 8'd0) begin
                        nz = nz + 1;
                        if (y >= 6) row67_nz = row67_nz + 1;
                    end
                end
            end
        end
    endtask

    // Optional frame dump for visual PNG contact sheet verification
    integer dump_fd = 0;
    reg     dump_en = 1'b0;

    task automatic dump_frame(input [255:0] label);
        integer x, y, idx;
        begin
            if (dump_en && dump_fd != 0) begin
                $fwrite(dump_fd, "FRAME %0s\n", label);
                for (y = 0; y < 8; y = y + 1) begin
                    for (x = 0; x < 16; x = x + 1) begin
                        idx = ((15 - x) << 3) | (7 - y);
                        $fwrite(dump_fd, "%02X%02X%02X%s",
                                dut.u_display.mem_r[idx],
                                dut.u_display.mem_g[idx],
                                dut.u_display.mem_b[idx],
                                (x == 15) ? "\n" : " ");
                    end
                end
            end
        end
    endtask

    integer fails = 0;
    integer nz, row67_nz;
    integer k;

    initial begin
        if ($test$plusargs("DUMP_FRAMES")) begin
            dump_en = 1'b1;
            dump_fd = $fopen("frames_dump.txt", "w");
        end else begin
            $dumpfile("design_tb.vcd");
            $dumpvars(0, design_tb);
        end

        // 1. Safe tie-offs
        repeat (4) @(posedge clk);
        if (usb_det !== 1'b0 || spi_csn_flash !== 1'b1 || spi_csn_ram !== 1'b1) begin
            $display("FAIL: tie-offs wrong (usb=%b flash=%b ram=%b)", usb_det, spi_csn_flash, spi_csn_ram);
            fails = fails + 1;
        end else begin
            $display("PASS: safe tie-offs verified (usb_det=0, flash/ram CSN=1)");
        end

        // 2. Boot defaults
        if (dut.auto_cycle !== 1'b1 || dut.active_scene !== 3'd0 ||
            dut.bri_lvl !== 3'd2 || dut.mood !== 2'd0) begin
            $display("FAIL: boot defaults wrong (auto=%b scene=%0d bri=%0d mood=%0d)",
                     dut.auto_cycle, dut.active_scene, dut.bri_lvl, dut.mood);
            fails = fails + 1;
        end else begin
            $display("PASS: boot defaults verified (auto=1, scene=0, bri=2, mood=0)");
        end

        // 3. Scroll marquee frames to capture 'YveDeLarc', '40C3', 'hack', 'planet!'
        wait_frames(18);
        dump_frame("S0_Marquee_YveDe");
        wait_frames(22);
        dump_frame("S0_Marquee_Larc");
        wait_frames(44);
        dump_frame("S0_Marquee_40C3");
        wait_frames(42);
        dump_frame("S0_Marquee_hack");
        wait_frames(44);
        dump_frame("S0_Marquee_planet");

        count_fb_nonzero(nz, row67_nz);
        if (nz > 20)
            $display("PASS: Scene 0 Marquee active pixels = %0d", nz);
        else begin
            $display("FAIL: Scene 0 Marquee too dark (nz=%0d)", nz);
            fails = fails + 1;
        end

        // Check SK9822 wire frames during Scene 0 (bri_lvl == 2 -> header bri == 1)
        if (completed_frames >= 2 && header_bad_cnt == 0 && last_wire_bri == 1 && last_nonzero_rgb > 0)
            $display("PASS: SK9822 protocol verified (frames=%0d hdr_ok=%0d bri=%0d nz_rgb=%0d)",
                     completed_frames, header_ok_cnt, last_wire_bri, last_nonzero_rgb);
        else begin
            $display("FAIL: SK9822 protocol issue (frames=%0d bad=%0d bri=%0d nz_rgb=%0d)",
                     completed_frames, header_bad_cnt, last_wire_bri, last_nonzero_rgb);
            fails = fails + 1;
        end

        // 4. Test UP/DOWN brightness buttons (must preserve auto_cycle == 1!)
        // Press UP once (2 -> 3) and verify HUD bar
        btn_up = 1'b0;
        wait_ms(12);
        btn_up = 1'b1;
        wait_frames(2);
        count_fb_nonzero(nz, row67_nz);
        dump_frame("HUD_Brightness_Lvl3");
        if (dut.bri_lvl === 3'd3 && dut.auto_cycle === 1'b1 && row67_nz >= 8)
            $display("PASS: UP raised bri_lvl 2->3, kept auto_cycle=1, HUD row67_nz=%0d", row67_nz);
        else begin
            $display("FAIL: UP test failed (bri=%0d auto=%b row67_nz=%0d)",
                     dut.bri_lvl, dut.auto_cycle, row67_nz);
            fails = fails + 1;
        end

        // Hold UP to auto-repeat all the way to clamp 7
        btn_up = 1'b0;
        wait_ms(160);
        btn_up = 1'b1;
        wait_frames(3);
        dump_frame("HUD_Brightness_Lvl7");
        if (dut.bri_lvl === 3'd7 && last_wire_bri == 22)
            $display("PASS: UP hold auto-repeat clamped at bri_lvl=7 (SK9822 wire bri=%0d)", last_wire_bri);
        else begin
            $display("FAIL: UP hold repeat failed (bri=%0d wire_bri=%0d)", dut.bri_lvl, last_wire_bri);
            fails = fails + 1;
        end

        // Hold DOWN to auto-repeat all the way down to clamp 0
        btn_down = 1'b0;
        wait_ms(220);
        btn_down = 1'b1;
        wait_frames(3);
        dump_frame("HUD_Brightness_Lvl0");
        if (dut.bri_lvl === 3'd0 && last_wire_bri == 1)
            $display("PASS: DOWN hold auto-repeat clamped at bri_lvl=0 (SK9822 wire bri=%0d)", last_wire_bri);
        else begin
            $display("FAIL: DOWN hold repeat failed (bri=%0d wire_bri=%0d)", dut.bri_lvl, last_wire_bri);
            fails = fails + 1;
        end

        // Return brightness to comfortable level 2 for scene dumps
        repeat (2) begin
            btn_up = 1'b0; wait_ms(12); btn_up = 1'b1; wait_ms(12);
        end
        // Let brightness HUD expire
        wait_frames(22);

        // 5. Verify autonomous showreel advances from Scene 0 -> Scene 1
        // We are already ~190 frames into Pass 0 (~200+ cols at SCROLL_DIV=1)
        begin : wait_auto
            integer t;
            t = 0;
            while (dut.active_scene == 3'd0 && t < 300) begin
                wait_frames(1);
                t = t + 1;
            end
        end
        if (dut.active_scene !== 3'd0)
            $display("PASS: autonomous showreel advanced Scene 0 -> Scene %0d", dut.active_scene);
        else begin
            $display("FAIL: autonomous showreel stayed on Scene 0");
            fails = fails + 1;
        end

        // Wait past the in-flight transition before testing LEFT+RIGHT chord
        wait_frames(20);

        // 6. Test LEFT+RIGHT chord jumps to Scene 0 Pass 0 & resets cleanly
        btn_left = 1'b0;
        btn_right = 1'b0;
        wait_ms(14);
        btn_left = 1'b1;
        btn_right = 1'b1;
        wait_frames(28);
        if (dut.active_scene === 3'd0 && dut.marquee_pass === 2'd0)
            $display("PASS: LEFT+RIGHT chord jumped to Scene 0 Pass 0 (YveDeLarc)");
        else begin
            $display("FAIL: LEFT+RIGHT chord failed (scene=%0d pass=%0d)",
                     dut.active_scene, dut.marquee_pass);
            fails = fails + 1;
        end

        // 7. Manually step RIGHT through Scenes 1..6 and verify every scene renders & locks auto_cycle=0
        for (k = 1; k <= 6; k = k + 1) begin
            btn_right = 1'b0;
            wait_ms(12);
            btn_right = 1'b1;
            // Wait past 24-frame glitch transition + 16-frame scene HUD
            wait_frames(30);
            count_fb_nonzero(nz, row67_nz);
            if (dut.active_scene === k[2:0] && dut.auto_cycle === 1'b0 && nz >= 16)
                $display("PASS: Scene %0d locked via RIGHT, nonzero_px=%0d", k, nz);
            else begin
                $display("FAIL: Scene %0d check failed (scene=%0d auto=%b nz=%0d)",
                         k, dut.active_scene, dut.auto_cycle, nz);
                fails = fails + 1;
            end

            case (k)
                1: begin
                    wait_frames(8);
                    dump_frame("S1_Plasma_40C3");
                end
                2: begin
                    // Act 1: Surveillance Eye
                    wait_frames(10);
                    dump_frame("S2_Act1_Eye");
                    // Act 2: Centered '40C3' logo slam (scene_frame >= 290)
                    wait_frames(280);
                    dump_frame("S2_Act2_40C3_Logo");
                    // Act 3: Fairydust Rocket (scene_frame ~540 puts rocket right in center!)
                    wait_frames(235);
                    dump_frame("S2_Act3_Rocket");
                end
                3: begin
                    wait_frames(15);
                    dump_frame("S3_Matrix_Rain");
                end
                4: begin
                    wait_frames(24);
                    dump_frame("S4_Neon_Fire");
                end
                5: begin
                    wait_frames(18);
                    dump_frame("S5_Beat_Spectrum");
                end
                6: begin
                    wait_frames(10);
                    dump_frame("S6_ModelKit_Tunnel");
                end
            endcase
        end

        // 8. Test LEFT steps backward (6 -> 5)
        btn_left = 1'b0; wait_ms(12); btn_left = 1'b1;
        wait_frames(28);
        if (dut.active_scene === 3'd5)
            $display("PASS: LEFT stepped backward Scene 6 -> 5");
        else begin
            $display("FAIL: LEFT step failed (scene=%0d)", dut.active_scene);
            fails = fails + 1;
        end

        // 9. Test OK short press toggles auto_cycle (0 -> 1)
        btn_ok = 1'b0; wait_ms(12); btn_ok = 1'b1;
        wait_frames(2);
        dump_frame("HUD_AutoPlay_Icon");
        if (dut.auto_cycle === 1'b1)
            $display("PASS: OK short press toggled auto_cycle 0 -> 1");
        else begin
            $display("FAIL: OK short press did not toggle auto_cycle (%b)", dut.auto_cycle);
            fails = fails + 1;
        end

        // 10. Test OK long press cycles mood (0 -> 1)
        btn_ok = 1'b0; wait_ms(SIM_OK_LONG_MS + 15); btn_ok = 1'b1;
        wait_frames(2);
        if (dut.mood === 2'd1 && dut.auto_cycle === 1'b1)
            $display("PASS: OK long press cycled mood 0 -> 1 without toggling auto_cycle");
        else begin
            $display("FAIL: OK long press failed (mood=%0d auto=%b)", dut.mood, dut.auto_cycle);
            fails = fails + 1;
        end

        if (dump_fd != 0) $fclose(dump_fd);

        if (fails == 0)
            $display("PASS: ALL SHOW TESTBENCH CHECKS PASSED");
        else
            $display("FAIL: %0d CHECK(S) FAILED", fails);
        $finish;
    end
endmodule
