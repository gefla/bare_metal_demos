`timescale 1ns/1ps

// ------------------------------------------------------------------
// Behavioral iCE40UP5K primitives for simulation
// ------------------------------------------------------------------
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

module SB_IO #(
    parameter [5:0] PIN_TYPE = 6'b000000,
    parameter [0:0] PULLUP = 1'b0
) (
    inout  wire PACKAGE_PIN,
    input  wire OUTPUT_ENABLE,
    input  wire D_OUT_0,
    output wire D_IN_0
);
    assign PACKAGE_PIN = OUTPUT_ENABLE ? D_OUT_0 : 1'bz;
    assign D_IN_0      = PACKAGE_PIN;
endmodule

module SB_SPRAM256KA (
    input  wire [13:0] ADDRESS,
    input  wire [15:0] DATAIN,
    input  wire [3:0]  MASKWREN,
    input  wire        WREN,
    input  wire        CHIPSELECT,
    input  wire        CLOCK,
    input  wire        STANDBY,
    input  wire        SLEEP,
    input  wire        POWEROFF,
    output reg  [15:0] DATAOUT = 16'd0
);
    reg [15:0] mem [0:16383];
    integer i;
    initial begin
        for (i = 0; i < 16384; i = i + 1) mem[i] = 16'd0;
    end

    always @(posedge CLOCK) begin
        if (POWEROFF && CHIPSELECT && !STANDBY && !SLEEP) begin
            if (WREN) begin
                if (MASKWREN[0]) mem[ADDRESS][3:0]   <= DATAIN[3:0];
                if (MASKWREN[1]) mem[ADDRESS][7:4]   <= DATAIN[7:4];
                if (MASKWREN[2]) mem[ADDRESS][11:8]  <= DATAIN[11:8];
                if (MASKWREN[3]) mem[ADDRESS][15:12] <= DATAIN[15:12];
            end
            DATAOUT <= mem[ADDRESS];
        end
    end
endmodule

// ------------------------------------------------------------------
// Strict behavioral LY68L6400 8MB QPI PSRAM model
//   - Verifies init sequence: 0xF5 (QPI) -> 0x66 (SPI) -> 0x99 (SPI) -> 0x35 (SPI)
//   - Enforces max 16-byte bursts and no 1 KB page boundary crossing
//   - Launches read data on negedge spi_clk after 6 wait cycles
// ------------------------------------------------------------------
module ly68l6400_model (
    input  wire       csn,
    input  wire       sck,
    inout  wire [3:0] sio
);
    localparam integer MEM_SIZE = 524288; // 512 KB covers both 1024x512 buffers
    reg [7:0] mem [0:MEM_SIZE-1];

    integer init_k;
    initial begin
        for (init_k = 0; init_k < MEM_SIZE; init_k = init_k + 1) mem[init_k] = 8'd0;
    end

    reg        qpi_mode = 1'b0;
    reg [3:0]  init_step = 4'd0; // 0:expect F5, 1:expect 66, 2:expect 99, 3:expect 35, 4:ready
    reg        got_f5 = 1'b0;
    reg        got_66 = 1'b0;
    reg        got_99 = 1'b0;
    reg        got_35 = 1'b0;
    integer    proto_errors = 0;
    integer    wr_bursts = 0;
    integer    rd_bursts = 0;
    integer    wr_bytes = 0;
    integer    rd_bytes = 0;

    reg [3:0]  sio_drv = 4'd0;
    reg        sio_oe  = 1'b0;
    assign sio = sio_oe ? sio_drv : 4'bzzzz;

    reg [7:0]  cmd = 8'd0;
    reg [23:0] addr = 24'd0;
    reg [23:0] start_addr = 24'd0;
    reg [7:0]  data_byte = 8'd0;
    integer    cnt = 0;
    integer    burst_bytes = 0;
    reg [2:0]  phase = 3'd0; // 0:cmd, 1:addr, 2:wdata, 3:rwait, 4:rdata
    reg        nibble_lo = 1'b0;
    reg [7:0]  spi_shift = 8'd0;

    // Reset transaction state on CS edges
    always @(negedge csn) begin
        cnt         <= 0;
        burst_bytes <= 0;
        phase       <= 3'd0;
        nibble_lo   <= 1'b0;
        sio_oe      <= 1'b0;
        cmd         <= 8'd0;
        addr        <= 24'd0;
        spi_shift   <= 8'd0;
    end

    always @(posedge csn) begin
        sio_oe <= 1'b0;
        if (!qpi_mode) begin
            if (cnt == 2 && cmd == 8'hF5 && init_step == 4'd0) begin
                got_f5    <= 1'b1;
                init_step <= 4'd1;
            end else if (cnt == 8 && spi_shift == 8'h66 && init_step == 4'd1) begin
                got_66    <= 1'b1;
                init_step <= 4'd2;
            end else if (cnt == 8 && spi_shift == 8'h99 && init_step == 4'd2) begin
                got_99    <= 1'b1;
                init_step <= 4'd3;
            end else if (cnt == 8 && spi_shift == 8'h35 && init_step == 4'd3) begin
                got_35    <= 1'b1;
                qpi_mode  <= 1'b1;
                init_step <= 4'd4;
            end else if (cnt != 0) begin
                $display("PSRAM ERROR: unexpected init cmd in step %0d (cnt=%0d cmd=0x%02h spi=0x%02h)",
                         init_step, cnt, cmd, spi_shift);
                proto_errors = proto_errors + 1;
            end
        end else begin
            if (phase == 3'd2) begin
                wr_bursts = wr_bursts + 1;
                wr_bytes  = wr_bytes + burst_bytes;
                if (burst_bytes > 16) begin
                    $display("PSRAM ERROR: write burst len %0d > 16 at 0x%06h", burst_bytes, start_addr);
                    proto_errors = proto_errors + 1;
                end
                if ({22'd0, start_addr[9:0]} + burst_bytes > 1024) begin
                    $display("PSRAM ERROR: write burst crosses 1KB page: start=0x%06h len=%0d", start_addr, burst_bytes);
                    proto_errors = proto_errors + 1;
                end
            end else if (phase == 3'd4) begin
                rd_bursts = rd_bursts + 1;
                rd_bytes  = rd_bytes + burst_bytes;
                if (burst_bytes > 16) begin
                    $display("PSRAM ERROR: read burst len %0d > 16 at 0x%06h", burst_bytes, start_addr);
                    proto_errors = proto_errors + 1;
                end
                if ({22'd0, start_addr[9:0]} + burst_bytes > 1024) begin
                    $display("PSRAM ERROR: read burst crosses 1KB page: start=0x%06h len=%0d", start_addr, burst_bytes);
                    proto_errors = proto_errors + 1;
                end
            end
        end
    end

    // Sample commands, addresses, and write data on posedge SCK
    always @(posedge sck) begin
        if (!csn) begin
            if (!qpi_mode) begin
                if (init_step == 4'd0) begin
                    cmd <= {cmd[3:0], sio};
                    cnt <= cnt + 1;
                end else begin
                    spi_shift <= {spi_shift[6:0], sio[0]};
                    cnt       <= cnt + 1;
                end
            end else begin
                case (phase)
                    3'd0: begin // 2-nibble QPI cmd
                        if (cnt == 0) begin
                            cmd[7:4] <= sio;
                            cnt      <= 1;
                        end else begin
                            cmd[3:0] <= sio;
                            cnt      <= 0;
                            phase    <= 3'd1;
                            if ({cmd[7:4], sio} != 8'h38 && {cmd[7:4], sio} != 8'hEB) begin
                                $display("PSRAM ERROR: unknown QPI cmd 0x%02h", {cmd[7:4], sio});
                                proto_errors = proto_errors + 1;
                            end
                        end
                    end

                    3'd1: begin // 6-nibble 24-bit address
                        addr <= {addr[19:0], sio};
                        if (cnt == 5) begin
                            start_addr <= {addr[19:0], sio};
                            cnt        <= 0;
                            nibble_lo  <= 1'b0;
                            if (cmd == 8'h38)
                                phase <= 3'd2;
                            else
                                phase <= 3'd3;
                        end else begin
                            cnt <= cnt + 1;
                        end
                    end

                    3'd2: begin // QPI write data
                        if (!nibble_lo) begin
                            data_byte[7:4] <= sio;
                            nibble_lo      <= 1'b1;
                        end else begin
                            if (addr < MEM_SIZE)
                                mem[addr] <= {data_byte[7:4], sio};
                            addr        <= addr + 24'd1;
                            burst_bytes <= burst_bytes + 1;
                            nibble_lo   <= 1'b0;
                        end
                    end

                    3'd3: begin // 6 wait cycles for 0xEB
                        if (cnt == 5) begin
                            cnt       <= 0;
                            nibble_lo <= 1'b0;
                            phase     <= 3'd4;
                        end else begin
                            cnt <= cnt + 1;
                        end
                    end

                    3'd4: begin
                        // Read data is driven on negedge sck
                    end
                endcase
            end
        end
    end

    // Drive read data on negedge sck starting at falling edge of 6th wait cycle
    always @(negedge sck) begin
        if (!csn && qpi_mode && phase == 3'd4) begin
            sio_oe <= 1'b1;
            if (!nibble_lo) begin
                sio_drv   <= (addr < MEM_SIZE) ? mem[addr][7:4] : 4'h0;
                nibble_lo <= 1'b1;
            end else begin
                sio_drv     <= (addr < MEM_SIZE) ? mem[addr][3:0] : 4'h0;
                addr        <= addr + 24'd1;
                burst_bytes <= burst_bytes + 1;
                nibble_lo   <= 1'b0;
            end
        end else begin
            sio_oe <= 1'b0;
        end
    end

endmodule

// ------------------------------------------------------------------
// Top-level self-checking testbench
// ------------------------------------------------------------------
module design_tb;
    reg clk = 1'b0;
    always #20 clk = ~clk; // ~25 MHz sim clock

    reg btn_ok    = 1'b1;
    reg btn_up    = 1'b1;
    reg btn_down  = 1'b1;
    reg btn_left  = 1'b1;
    reg btn_right = 1'b1;

    wire usb_det;
    wire led_index, led_mid, led_pinky;
    wire led_power_on, led_di, led_ci;
    wire spi_clk, spi_csn_flash, spi_csn_ram;
    wire spi_mosi, spi_miso, spi_wp, spi_hold;

    top #(
        .WORLD_H(16),
        .CLK_HZ(240_000),         // 1 ms = 240 cycles
        .IDLE_TIMEOUT_MS(45),     // 45 ms sim timeout
        .OK_LONG_PRESS_MS(20),    // 20 ms sim long press
        .INIT_WAIT_CYCLES(16),
        .RESET_WAIT_CYCLES(8),
        .LED_POWER_WAIT(16),
        .FRAME_CYCLES(4000)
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
        .spi_mosi(spi_mosi),
        .spi_miso(spi_miso),
        .spi_clk(spi_clk),
        .spi_csn_flash(spi_csn_flash),
        .spi_wp(spi_wp),
        .spi_hold(spi_hold),
        .spi_csn_ram(spi_csn_ram)
    );

    ly68l6400_model psram (
        .csn(spi_csn_ram),
        .sck(spi_clk),
        .sio({spi_hold, spi_wp, spi_miso, spi_mosi})
    );

    // SK9822 serial output monitor (tracks latest complete 4192-bit frame too)
    integer led_edges = 0;
    integer led_nonzero_bits = 0;
    integer led_frame_nonzero = 0;
    integer led_bit_pos = 0;
    integer led_start_zeros = 0;
    reg     in_start = 1'b1;
    always @(posedge led_ci) begin
        led_edges = led_edges + 1;
        if (in_start) begin
            if (led_di == 1'b0)
                led_start_zeros = led_start_zeros + 1;
            else
                in_start = 1'b0;
        end
        led_bit_pos = (led_edges - 1) % 4192;
        if (led_bit_pos == 0) begin
            if (led_frame_nonzero > 0) led_nonzero_bits = led_frame_nonzero;
            led_frame_nonzero = 0;
        end
        if (led_bit_pos >= 32 && led_bit_pos < 4128 && led_di == 1'b1) begin
            // Ignore the 3 leading 1s + 5 brightness bits of every 32-bit LED frame
            if (((led_bit_pos - 32) % 32) >= 8)
                led_frame_nonzero = led_frame_nonzero + 1;
        end
    end

    // Track gen_done events & active_buf toggles
    integer gen_done_count = 0;
    reg     prev_active_buf = 1'b0;
    integer buf_swaps = 0;
    always @(posedge clk) begin
        if (dut.gen_done) gen_done_count = gen_done_count + 1;
        if (dut.active_buf != prev_active_buf) begin
            buf_swaps = buf_swaps + 1;
            prev_active_buf <= dut.active_buf;
        end
    end

    // Helpers to press/release buttons (> 8 ms debounce = 12 ms * 240 cycles = 2880 cycles)
    task automatic wait_ms(input integer ms);
        integer c;
        begin
            for (c = 0; c < ms * 240; c = c + 1) @(posedge clk);
        end
    endtask

    integer fails = 0;
    integer k;
    integer psram_nonzero_buf0 = 0;
    integer psram_nonzero_buf1 = 0;
    integer spram_l2_nonzero = 0;
    integer spram_l6_nonzero = 0;
    reg [13:0] cam_x_before;
    reg [9:0]  tzoom_before;
    integer timeout;
    integer index_low = 0;
    integer mid_demo_low = 0;
    integer mid_idle_low = 0;
    integer pinky_low = 0;

    initial begin
        $dumpfile("design_tb.vcd");
        $dumpvars(0, design_tb);

        // Sanity tie-offs
        if (usb_det !== 1'b0) begin
            $display("FAIL: usb_det should be 0");
            fails = fails + 1;
        end
        if (spi_csn_flash !== 1'b1) begin
            $display("FAIL: spi_csn_flash should be 1");
            fails = fails + 1;
        end

        // Verify boot starts in demo_mode == 1 at 1x full detail (cam_zoom == 0)
        wait_ms(2);
        if (dut.demo_mode !== 1'b1 || dut.cam_zoom !== 10'd0) begin
            $display("FAIL: expected boot in demo_mode == 1 at cam_zoom == 0 (demo=%b zoom=%0d)",
                     dut.demo_mode, dut.cam_zoom);
            fails = fails + 1;
        end else begin
            $display("PASS: boots in demo_mode == 1 at 1x full detail (cam_zoom == 0)");
        end

        // Wait for PSRAM init + boot seed + 2 full CA generations (gen_done_count >= 3)
        timeout = 0;
        while (gen_done_count < 3 && timeout < 2_500_000) begin
            @(posedge clk);
            timeout = timeout + 1;
        end

        if (psram.qpi_mode && psram.got_f5 && psram.got_66 && psram.got_99 && psram.got_35)
            $display("PASS: PSRAM init sequence F5->66->99->35 verified");
        else begin
            $display("FAIL: PSRAM init sequence incomplete (f5=%b 66=%b 99=%b 35=%b qpi=%b)",
                     psram.got_f5, psram.got_66, psram.got_99, psram.got_35, psram.qpi_mode);
            fails = fails + 1;
        end

        if (psram.proto_errors == 0)
            $display("PASS: PSRAM protocol errors = 0 (wr_bursts=%0d rd_bursts=%0d)",
                     psram.wr_bursts, psram.rd_bursts);
        else begin
            $display("FAIL: PSRAM protocol errors = %0d", psram.proto_errors);
            fails = fails + 1;
        end

        if (gen_done_count >= 3 && buf_swaps >= 3)
            $display("PASS: CA seeded + >=2 generations completed (gen_done=%0d swaps=%0d)",
                     gen_done_count, buf_swaps);
        else begin
            $display("FAIL: CA did not finish enough generations (gen_done=%0d swaps=%0d timeout=%0d)",
                     gen_done_count, buf_swaps, timeout);
            fails = fails + 1;
        end

        // Check non-zero cells in both PSRAM buffers
        for (k = 0; k < 16 * 512; k = k + 1) begin
            if (psram.mem[k] != 8'd0) psram_nonzero_buf0 = psram_nonzero_buf0 + 1;
            if (psram.mem[24'h040000 + k] != 8'd0) psram_nonzero_buf1 = psram_nonzero_buf1 + 1;
        end
        if (psram_nonzero_buf0 > 0 && psram_nonzero_buf1 > 0)
            $display("PASS: PSRAM both buffers populated (buf0=%0d buf1=%0d nonzero bytes)",
                     psram_nonzero_buf0, psram_nonzero_buf1);
        else begin
            $display("FAIL: PSRAM buffers empty (buf0=%0d buf1=%0d)",
                     psram_nonzero_buf0, psram_nonzero_buf1);
            fails = fails + 1;
        end

        // Check non-zero mipmap data in SPRAM active bank (L2 and L6)
        for (k = 0; k < 512; k = k + 1) begin
            if (dut.active_buf) begin
                if (dut.u_spram.spram_l2_b.mem[k] != 16'd0) spram_l2_nonzero = spram_l2_nonzero + 1;
            end else begin
                if (dut.u_spram.spram_l2_a.mem[k] != 16'd0) spram_l2_nonzero = spram_l2_nonzero + 1;
            end
        end
        for (k = 0; k < 64; k = k + 1) begin
            if (dut.active_buf) begin
                if (dut.u_spram.spram_hi_b.mem[14'h1500 + k] != 16'd0) spram_l6_nonzero = spram_l6_nonzero + 1;
            end else begin
                if (dut.u_spram.spram_hi_a.mem[14'h1500 + k] != 16'd0) spram_l6_nonzero = spram_l6_nonzero + 1;
            end
        end
        if (spram_l2_nonzero > 0 && spram_l6_nonzero > 0)
            $display("PASS: SPRAM mipmaps populated (L2=%0d L6=%0d nonzero words)",
                     spram_l2_nonzero, spram_l6_nonzero);
        else begin
            $display("FAIL: SPRAM mipmaps empty (L2=%0d L6=%0d)",
                     spram_l2_nonzero, spram_l6_nonzero);
            fails = fails + 1;
        end

        // Let a couple of display frames render and shift out
        repeat (5) wait_ms(18);
        if (led_edges >= 4192 && led_start_zeros >= 32 && led_nonzero_bits > 0)
            $display("PASS: SK9822 frames valid (edges=%0d start_zeros=%0d nonzero_rgb_bits=%0d)",
                     led_edges, led_start_zeros, led_nonzero_bits);
        else begin
            $display("FAIL: SK9822 frame check failed (edges=%0d start_zeros=%0d nonzero_rgb_bits=%0d)",
                     led_edges, led_start_zeros, led_nonzero_bits);
            fails = fails + 1;
        end

        // Check backside indicator LED PWM duty cycles in demo mode (512-cycle window)
        timeout = 0;
        while (dut.ps_stretch < 16'd512 && timeout < 100_000) begin
            @(negedge clk);
            timeout = timeout + 1;
        end
        if (dut.ps_stretch < 16'd512) begin
            $display("FAIL: ps_stretch never reached >= 512 for PWM check (ps_stretch=%0d)",
                     dut.ps_stretch);
            fails = fails + 1;
        end else begin
            index_low    = 0;
            mid_demo_low = 0;
            for (k = 0; k < 512; k = k + 1) begin
                @(negedge clk);
                if (led_index === 1'b0) index_low    = index_low + 1;
                if (led_mid   === 1'b0) mid_demo_low = mid_demo_low + 1;
            end
            if (index_low == 16 && mid_demo_low > 0 && mid_demo_low <= 60)
                $display("PASS: indicator LED demo PWM verified (index=%0d/512 mid_demo=%0d/512)",
                         index_low, mid_demo_low);
            else begin
                $display("FAIL: indicator LED demo PWM out of range (index=%0d/512 mid_demo=%0d/512)",
                         index_low, mid_demo_low);
                fails = fails + 1;
            end
        end

        // Test 1: Press btn_right -> exits demo_mode and pans cam_x
        cam_x_before = dut.cam_x;
        btn_right = 1'b0;
        wait_ms(22);
        btn_right = 1'b1;
        wait_ms(12);
        if (dut.demo_mode === 1'b0 && dut.cam_x != cam_x_before)
            $display("PASS: btn_right exits demo_mode and pans cam_x (0x%04h -> 0x%04h)",
                     cam_x_before, dut.cam_x);
        else begin
            $display("FAIL: btn_right test (demo_mode=%b cam_x 0x%04h->0x%04h)",
                     dut.demo_mode, cam_x_before, dut.cam_x);
            fails = fails + 1;
        end

        // Check backside indicator LED PWM duty cycles in interactive mode (pinky blink active)
        mid_idle_low = 0;
        pinky_low    = 0;
        for (k = 0; k < 512; k = k + 1) begin
            @(negedge clk);
            if (led_mid   === 1'b0) mid_idle_low = mid_idle_low + 1;
            if (led_pinky === 1'b0) pinky_low    = pinky_low + 1;
        end
        if (mid_idle_low == 8 && pinky_low == 32)
            $display("PASS: indicator LED idle/blink PWM verified (mid_idle=%0d/512 pinky=%0d/512)",
                     mid_idle_low, pinky_low);
        else begin
            $display("FAIL: indicator LED idle/blink PWM unexpected (mid_idle=%0d/512 pinky=%0d/512)",
                     mid_idle_low, pinky_low);
            fails = fails + 1;
        end

        // Test 2: Short press btn_ok (< OK_LONG_PRESS_MS=20) cycles target_zoom (0 -> 128) without entering demo_mode
        tzoom_before = dut.u_camera.target_zoom;
        btn_ok = 1'b0;
        wait_ms(12); // debounced hold ~12 ms (< 20 ms long-press)
        btn_ok = 1'b1;
        wait_ms(12);
        if (dut.demo_mode === 1'b0 && tzoom_before == 10'd0 && dut.u_camera.target_zoom == 10'd128)
            $display("PASS: short btn_ok cycles target_zoom (%0d -> %0d) in interactive mode",
                     tzoom_before, dut.u_camera.target_zoom);
        else begin
            $display("FAIL: short btn_ok test (demo_mode=%b tzoom %0d->%0d)",
                     dut.demo_mode, tzoom_before, dut.u_camera.target_zoom);
            fails = fails + 1;
        end

        // Test 3: Wait > IDLE_TIMEOUT_MS (45 ms) with no buttons -> auto-enters demo_mode
        wait_ms(52);
        if (dut.demo_mode === 1'b1)
            $display("PASS: inactivity timeout automatically enters demo_mode");
        else begin
            $display("FAIL: inactivity timeout did not enter demo_mode");
            fails = fails + 1;
        end

        // Test 4: Press btn_left to exit demo_mode, then hold btn_ok > OK_LONG_PRESS_MS to re-enter
        btn_left = 1'b0;
        wait_ms(14);
        btn_left = 1'b1;
        wait_ms(14);
        if (dut.demo_mode !== 1'b0) begin
            $display("FAIL: btn_left did not exit demo_mode");
            fails = fails + 1;
        end

        btn_ok = 1'b0;
        wait_ms(32); // debounced hold ~32 ms (> 20 ms long-press)
        btn_ok = 1'b1;
        wait_ms(14);
        if (dut.demo_mode === 1'b1)
            $display("PASS: long btn_ok (>1s scaled) enters demo_mode immediately");
        else begin
            $display("FAIL: long btn_ok did not enter demo_mode");
            fails = fails + 1;
        end

        if (fails == 0) begin
            $display("PASS: ALL MEGA-WORLD TESTBENCH CHECKS PASSED");
        end else begin
            $display("FAIL: %0d CHECK(S) FAILED", fails);
        end
        $finish;
    end
endmodule
