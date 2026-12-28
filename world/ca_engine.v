module ca_engine #(
    parameter integer WORLD_H = 512 // Full world is 1024x512; override for fast sim
) (
    input  wire        clk,
    input  wire        psram_ready,
    input  wire        ren_busy,

    // Manual seed drop from camera_ctrl
    input  wire        manual_seed_req,
    input  wire [9:0]  manual_seed_x,
    input  wire [8:0]  manual_seed_y,

    // Current camera center (used by auto-gardener to seed away from viewport)
    input  wire [9:0]  cam_cell_x,
    input  wire [8:0]  cam_cell_y,

    // PSRAM arbiter interface (16-byte bursts, 512-byte row stride)
    output reg         ps_req = 1'b0,
    output reg         ps_wr = 1'b0,
    output reg  [23:0] ps_addr = 24'd0,
    output wire [4:0]  ps_len,
    output reg  [7:0]  ps_wdata = 8'd0,
    input  wire        ps_ack,
    input  wire        ps_wreq,
    input  wire [7:0]  ps_rdata,
    input  wire        ps_rvalid,
    input  wire        ps_done,

    // SPRAM mipmap write/read port (accesses !active_buf)
    output reg         ca_sel_hi = 1'b0,
    output reg         ca_we = 1'b0,
    output reg  [14:0] ca_addr = 15'd0,
    output reg  [7:0]  ca_wdata = 8'd0,
    input  wire [7:0]  ca_rdata,

    // Status & telemetry
    output reg         active_buf = 1'b0,
    output reg         seeded = 1'b0,
    output reg         gen_done = 1'b0,
    output reg         hot_valid = 1'b0,
    output reg  [9:0]  hot_x = 10'd512,
    output reg  [8:0]  hot_y = 9'd256,
    output reg  [9:0]  alt_hot_x = 10'd256,
    output reg  [8:0]  alt_hot_y = 9'd128,
    output reg         view_active = 1'b1
);

    assign ps_len = 5'd16; // Always 16-byte bursts (512 bytes/row = 32 bursts)

    // ------------------------------------------------------------------
    // Internal EBR buffers (6 x 512x8 EBRs total)
    // ------------------------------------------------------------------
    reg [7:0] row_buf0 [0:511];
    reg [7:0] row_buf1 [0:511];
    reg [7:0] row_buf2 [0:511];
    reg [7:0] row0_buf [0:511];
    reg [7:0] out_buf  [0:511];
    reg [7:0] l2_accum [0:255];

    reg [8:0] rb_raddr = 9'd0;
    reg [7:0] rb0_q = 8'd0, rb1_q = 8'd0, rb2_q = 8'd0, rb00_q = 8'd0;
    reg [8:0] out_raddr = 9'd0;
    reg [7:0] out_rq = 8'd0;
    reg [7:0] l2_raddr = 8'd0;
    reg [7:0] l2_rq = 8'd0;

    // Write controls for row buffers (from PSRAM read stream)
    reg       rb_we = 1'b0;
    reg [1:0] rb_target = 2'd0; // 0=buf0, 1=buf1, 2=buf2, 3=buf1+row0
    reg [8:0] rb_waddr = 9'd0;
    reg [7:0] rb_wdata = 8'd0;

    // Write controls for out_buf
    reg       out_we = 1'b0;
    reg [8:0] out_waddr = 9'd0;
    reg [7:0] out_wdata = 8'd0;

    // Write controls for l2_accum
    reg       l2_we = 1'b0;
    reg [7:0] l2_waddr = 8'd0;
    reg [7:0] l2_wdata = 8'd0;

    always @(posedge clk) begin
        rb0_q  <= row_buf0[rb_raddr];
        rb1_q  <= row_buf1[rb_raddr];
        rb2_q  <= row_buf2[rb_raddr];
        rb00_q <= row0_buf[rb_raddr];
        out_rq <= out_buf[out_raddr];
        l2_rq  <= l2_accum[l2_raddr];

        if (rb_we) begin
            case (rb_target)
                2'd0: row_buf0[rb_waddr] <= rb_wdata;
                2'd1: row_buf1[rb_waddr] <= rb_wdata;
                2'd2: row_buf2[rb_waddr] <= rb_wdata;
                2'd3: begin
                    row_buf1[rb_waddr] <= rb_wdata;
                    row0_buf[rb_waddr] <= rb_wdata;
                end
            endcase
        end

        if (out_we) out_buf[out_waddr] <= out_wdata;
        if (l2_we)  l2_accum[l2_waddr] <= l2_wdata;
    end

    // Rotating row buffer indices
    reg [1:0] p_prev = 2'd0;
    reg [1:0] p_curr = 2'd1;
    reg [1:0] p_next = 2'd2;
    reg       next_is_row0 = 1'b0;

    function [7:0] pick_buf;
        input [1:0] idx;
        input [7:0] d0, d1, d2;
        begin
            case (idx)
                2'd0:    pick_buf = d0;
                2'd1:    pick_buf = d1;
                default: pick_buf = d2;
            endcase
        end
    endfunction

    wire [7:0] d_prev = pick_buf(p_prev, rb0_q, rb1_q, rb2_q);
    wire [7:0] d_curr = pick_buf(p_curr, rb0_q, rb1_q, rb2_q);
    wire [7:0] d_next = next_is_row0 ? rb00_q : pick_buf(p_next, rb0_q, rb1_q, rb2_q);

    // ------------------------------------------------------------------
    // Cell heat & Conway B3/S23 helpers
    // ------------------------------------------------------------------
    function [3:0] cell_heat;
        input [3:0] c;
        begin
            if (c[3]) begin
                case (c[2:0])
                    3'd0:    cell_heat = 4'd15; // newborn
                    3'd1:    cell_heat = 4'd13;
                    3'd2:    cell_heat = 4'd11;
                    3'd3:    cell_heat = 4'd9;
                    default: cell_heat = 4'd7;  // mature
                endcase
            end else begin
                case (c[2:0])
                    3'd7:    cell_heat = 4'd6;  // fresh death trail
                    3'd6:    cell_heat = 4'd4;
                    3'd5:    cell_heat = 4'd3;
                    3'd4:    cell_heat = 4'd2;
                    3'd3:    cell_heat = 4'd1;
                    default: cell_heat = 4'd0;
                endcase
            end
        end
    endfunction

    function [3:0] life_step;
        input [3:0] curr;
        input [3:0] nb;
        reg next_alive;
        begin
            next_alive = (nb == 4'd3) || (curr[3] && nb == 4'd2);
            if (next_alive) begin
                if (!curr[3])
                    life_step = 4'b1_000;
                else if (curr[2:0] < 3'd7)
                    life_step = {1'b1, curr[2:0] + 3'd1};
                else
                    life_step = 4'b1_111;
            end else begin
                if (curr[3])
                    life_step = 4'b0_111;
                else if (curr[2:0] > 3'd0)
                    life_step = {1'b0, curr[2:0] - 3'd1};
                else
                    life_step = 4'b0_000;
            end
        end
    endfunction

    // ------------------------------------------------------------------
    // Procedural galaxy seed & 4-way symmetric starburst stamp
    // ------------------------------------------------------------------
    // Returns 1 if macro-sector (sx, sy) hosts an initial colony.
    function sector_has_colony;
        input [3:0] sx;
        input [2:0] sy;
        reg [6:0] h;
        begin
            if (WORLD_H < 512) begin
                sector_has_colony = (sy == 3'd0) && (sx[1:0] == 2'b01 || sx == 4'd8);
            end else begin
                h = {sx, sy} ^ ({sy, sx[3:0]} + 7'h29);
                sector_has_colony = (h[2:0] == 3'd0) || (h[3:0] == 4'd5) ||
                                    (sx == 4'd8 && sy == 3'd4) ||
                                    (sx == 4'd4 && sy == 3'd2) ||
                                    (sx == 4'd12 && sy == 3'd5) ||
                                    (sx == 4'd3 && sy == 3'd6) ||
                                    (sx == 4'd13 && sy == 3'd1);
            end
        end
    endfunction

    // Symmetric 16x16 starburst pattern bit for local coords (lx, ly) in 0..15
    function starburst_bit;
        input [3:0] lx;
        input [3:0] ly;
        input [7:0] seed;
        reg [2:0] fx;
        reg [2:0] fy;
        reg [7:0] mix;
        reg [3:0] r;
        begin
            // Fold to 8x8 quadrant for 4-way symmetry
            fx  = lx[3] ? (3'd7 - lx[2:0]) : lx[2:0];
            fy  = ly[3] ? (3'd7 - ly[2:0]) : ly[2:0];
            r   = {1'b0, fx} + {1'b0, fy};
            mix = {fx, fy, 2'b01} ^ seed ^ ({fy, fx, 2'b10} + 8'h5B);
            starburst_bit = (r >= 4'd2 && r <= 4'd10) &&
                            ((mix[1:0] == 2'b01) || (fx == fy && r >= 4'd3 && r <= 4'd8) ||
                             (mix[4:2] == 3'b101 && r <= 4'd7));
        end
    endfunction

    // Compute initial alive bit at world cell (wx, wy) during boot seeding
    function init_cell_alive;
        input [9:0] wx;
        input [8:0] wy;
        reg [3:0] sx;
        reg [2:0] sy;
        reg [5:0] lx;
        reg [5:0] ly;
        reg [7:0] s_seed;
        reg [5:0] off_x;
        reg [5:0] off_y;
        reg [5:0] dx1, dy1;
        reg       c1, c2;
        begin
            sx = wx[9:6];
            sy = wy[8:6];
            lx = wx[5:0];
            ly = wy[5:0];
            s_seed = {sx, sy, 1'b1} ^ 8'hA5;
            off_x = 6'd16 + {2'b00, s_seed[3:0]};
            off_y = (WORLD_H < 512) ? 6'd0 : (6'd16 + {2'b00, s_seed[7:4]});
            c1 = 1'b0;
            c2 = 1'b0;
            if (sector_has_colony(sx, sy)) begin
                if (lx >= off_x && lx < off_x + 6'd16 && ly >= off_y && ly < off_y + 6'd16) begin
                    dx1 = lx - off_x;
                    dy1 = ly - off_y;
                    c1  = starburst_bit(dx1[3:0], dy1[3:0], s_seed);
                end
                // Secondary offset cluster inside the same colony sector for richer density
                if (WORLD_H >= 512 && lx >= 6'd24 && lx < 6'd40 && ly >= 6'd24 && ly < 6'd40) begin
                    dx1 = lx - 6'd24;
                    dy1 = ly - 6'd24;
                    c2  = starburst_bit(dx1[3:0], dy1[3:0], s_seed ^ 8'h3C);
                end
            end
            init_cell_alive = c1 | c2;
        end
    endfunction

    // Iconic Game of Life boot cluster at viewport center:
    //   R-pentomino at (0,0), glider approaching from (-5,-2), blinker at (+5,0).
    localparam [9:0] BOOT_CX = 10'd512;
    localparam [8:0] BOOT_CY = (WORLD_H < 512) ? 9'd8 : 9'd256;

    function boot_in_icon_box;
        input [9:0] wx;
        input [8:0] wy;
        begin
            boot_in_icon_box = (wx >= BOOT_CX - 10'd8) && (wx < BOOT_CX + 10'd8) &&
                               (wy >= BOOT_CY - 9'd4)  && (wy < BOOT_CY + 9'd4);
        end
    endfunction

    function boot_icon_alive;
        input [9:0] wx;
        input [8:0] wy;
        reg signed [4:0] dx;
        reg signed [4:0] dy;
        reg rpent, glider, blinker;
        begin
            dx = $signed(wx[4:0] - BOOT_CX[4:0]);
            dy = $signed(wy[4:0] - BOOT_CY[4:0]);
            rpent = (dx == 5'sd0  && dy == -5'sd1) ||
                    (dx == 5'sd1  && dy == -5'sd1) ||
                    (dx == -5'sd1 && dy ==  5'sd0) ||
                    (dx == 5'sd0  && dy ==  5'sd0) ||
                    (dx == 5'sd0  && dy ==  5'sd1);
            glider = (dx == -5'sd5 && dy == -5'sd2) ||
                     (dx == -5'sd4 && dy == -5'sd1) ||
                     (dx == -5'sd6 && dy ==  5'sd0) ||
                     (dx == -5'sd5 && dy ==  5'sd0) ||
                     (dx == -5'sd4 && dy ==  5'sd0);
            blinker = (dx == 5'sd5 && dy == -5'sd1) ||
                      (dx == 5'sd5 && dy ==  5'sd0) ||
                      (dx == 5'sd5 && dy ==  5'sd1);
            boot_icon_alive = boot_in_icon_box(wx, wy) && (rpent || glider || blinker);
        end
    endfunction

    // ------------------------------------------------------------------
    // LFSR for auto-gardener and hotspot tie-breaking
    // ------------------------------------------------------------------
    reg [15:0] lfsr = 16'hB4E7;
    always @(posedge clk) begin
        lfsr <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};
    end

    // Pending seed stamp (manual or auto-gardener)
    reg       pend_manual_seed = 1'b0;
    reg [9:0] pend_manual_x = 10'd0;
    reg [8:0] pend_manual_y = 9'd0;

    reg       gen_seed_active = 1'b0;
    reg [9:0] gen_seed_x = 10'd0;
    reg [8:0] gen_seed_y = 9'd0;
    reg [7:0] gen_seed_pat = 8'h5A;

    reg [5:0] gen_count = 6'd0;

    // ------------------------------------------------------------------
    // Exact 16x8 viewport birth tracking (1 EBR: 64 cols x 8-bit count per 8-row strip)
    // ------------------------------------------------------------------
    reg [7:0]  strip_births [0:63];
    reg [5:0]  bb_raddr = 6'd0;
    reg [7:0]  bb_rq = 8'd0;
    reg        bb_we = 1'b0;
    reg [5:0]  bb_waddr = 6'd0;
    reg [7:0]  bb_wdata = 8'd0;
    reg [3:0]  chunk_births = 4'd0;
    reg [5:0]  view_births = 6'd0;
    reg [15:0] total_births = 16'd0;
    reg [5:0]  scan_sx = 6'd0;
    reg        scan_phase = 1'b0;
    reg [1:0]  born_sum_q = 2'd0;

    always @(posedge clk) begin
        bb_rq <= strip_births[bb_raddr];
        if (bb_we) strip_births[bb_waddr] <= bb_wdata;
    end

    reg       best_hot_valid = 1'b0;
    reg [7:0] best_score = 8'd0;
    reg [9:0] best_hot_x = 10'd512;
    reg [8:0] best_hot_y = 9'd256;
    reg       best_alt_valid = 1'b0;
    reg [9:0] best_alt_x = 10'd256;
    reg [8:0] best_alt_y = 9'd128;

    // ------------------------------------------------------------------
    // FSM states
    // ------------------------------------------------------------------
    localparam [4:0]
        S_WAIT_PSRAM   = 5'd0,
        S_SEED_ROW     = 5'd1,
        S_SEED_WR_INIT = 5'd2,
        S_PS_REQ       = 5'd3,
        S_PS_WAIT      = 5'd4,
        S_L2_FLUSH     = 5'd5,
        S_L2_CLEAR     = 5'd6,
        S_DS_START     = 5'd7,
        S_DS_RD_WAIT   = 5'd8,
        S_DS_WRITE     = 5'd9,
        S_SWAP_WAIT    = 5'd10,
        S_GEN_START    = 5'd11,
        S_PRE_FETCH    = 5'd12,
        S_COMP_PRE     = 5'd13,
        S_COMP_LOOP    = 5'd14,
        S_BAND_SCAN    = 5'd15,
        S_ROW_WR_INIT  = 5'd16,
        S_NEXT_ROW     = 5'd17;

    reg [4:0] state = S_WAIT_PSRAM;
    reg [4:0] ps_after_state = S_WAIT_PSRAM;

    reg       boot_phase = 1'b1;
    reg [8:0] row_y = 9'd0;
    reg [8:0] bx = 9'd0;
    reg [5:0] burst_idx = 6'd0; // 0..31 (32 x 16 bytes = 512 bytes)
    reg [4:0] byte_in_burst = 5'd0;
    reg       ps_wreq_d = 1'b0;

    // Compute pipeline regs
    reg [1:0] pre_step = 2'd0;
    reg [1:0] comp_phase = 2'd0;
    reg       sb_bit_q = 1'b0;
    reg       sb_hit_q = 1'b0;
    reg       boot_icon_q = 1'b0;
    reg       boot_box_q = 1'b0;
    reg [7:0] l_p = 8'd0, l_c = 8'd0, l_n = 8'd0;
    reg [7:0] m_p = 8'd0, m_c = 8'd0, m_n = 8'd0;
    reg [7:0] r_p = 8'd0, r_c = 8'd0, r_n = 8'd0;
    reg [7:0] wrap0_p = 8'd0, wrap0_c = 8'd0, wrap0_n = 8'd0;
    reg [4:0] l2_pair_even = 5'd0;
    reg [7:0] l2_flush_idx = 8'd0;
    reg [14:0] l2_clr_addr = 15'd0;

    // Preload step (0=WORLD_H-1 -> buf0, 1=0 -> buf1+row0, 2=1 -> buf2)
    reg [1:0] preload_step = 2'd0;

    // Downsampler regs
    reg [1:0] ds_lvl = 2'd0; // 0:L2->L3, 1:L3->L4, 2:L4->L5, 3:L5->L6
    reg [7:0] ds_x = 8'd0;
    reg [6:0] ds_y = 7'd0;
    reg [1:0] ds_sub = 2'd0; // 0..3 source pixel read
    reg       ds_rd_phase = 1'b0;
    reg [9:0] ds_sum = 10'd0;

    // Combinational neighbor counts for current byte bx (even=x, odd=x+1)
    wire [3:0] p_l_odd  = l_p[7:4];
    wire [3:0] p_m_even = m_p[3:0];
    wire [3:0] p_m_odd  = m_p[7:4];
    wire [3:0] p_r_even = r_p[3:0];

    wire [3:0] c_l_odd  = l_c[7:4];
    wire [3:0] c_m_even = m_c[3:0];
    wire [3:0] c_m_odd  = m_c[7:4];
    wire [3:0] c_r_even = r_c[3:0];

    wire [3:0] n_l_odd  = l_n[7:4];
    wire [3:0] n_m_even = m_n[3:0];
    wire [3:0] n_m_odd  = m_n[7:4];
    wire [3:0] n_r_even = r_n[3:0];

    wire [3:0] nb_even =
        {3'd0, p_l_odd[3]} + {3'd0, p_m_even[3]} + {3'd0, p_m_odd[3]} +
        {3'd0, c_l_odd[3]} +                       {3'd0, c_m_odd[3]} +
        {3'd0, n_l_odd[3]} + {3'd0, n_m_even[3]} + {3'd0, n_m_odd[3]};

    wire [3:0] nb_odd =
        {3'd0, p_m_even[3]} + {3'd0, p_m_odd[3]} + {3'd0, p_r_even[3]} +
        {3'd0, c_m_even[3]} +                      {3'd0, c_r_even[3]} +
        {3'd0, n_m_even[3]} + {3'd0, n_m_odd[3]} + {3'd0, n_r_even[3]};

    wire [3:0] next_even_ca = life_step(c_m_even, nb_even);
    wire [3:0] next_odd_ca  = life_step(c_m_odd,  nb_odd);

    // Seed stamp check for current row & bytes (even=2*bx, odd=2*bx+1)
    wire [8:0] seed_dy_raw = (row_y >= gen_seed_y) ? (row_y - gen_seed_y)
                                                   : (row_y + WORLD_H[8:0] - gen_seed_y);
    wire       seed_row_hit = gen_seed_active && (seed_dy_raw < 9'd16);
    wire [9:0] wx_even = {bx, 1'b0};
    wire [9:0] wx_odd  = {bx, 1'b1};
    wire [9:0] seed_dx_even = wx_even - gen_seed_x;
    wire [9:0] seed_dx_odd  = wx_odd  - gen_seed_x;
    wire       stamp_hit_even = seed_row_hit && (seed_dx_even < 10'd16);
    wire       stamp_hit_odd  = seed_row_hit && (seed_dx_odd < 10'd16);

    // Single shared starburst evaluator (registered into sb_bit_q/sb_hit_q on phases 0 & 2)
    wire       is_odd_cell = comp_phase[1];
    wire [3:0] boot_sx = bx[8:5];
    wire [2:0] boot_sy = row_y[8:6];
    wire [5:0] boot_lx = {bx[4:0], is_odd_cell};
    wire [5:0] boot_ly = row_y[5:0];
    wire [7:0] boot_seed = {boot_sx, boot_sy, 1'b1} ^ 8'hA5;
    wire [5:0] boot_off_x = 6'd16 + {2'b00, boot_seed[3:0]};
    wire [5:0] boot_off_y = (WORLD_H < 512) ? 6'd0 : (6'd16 + {2'b00, boot_seed[7:4]});
    wire       boot_in_c1 = sector_has_colony(boot_sx, boot_sy) &&
                            (boot_lx >= boot_off_x) && (boot_lx < boot_off_x + 6'd16) &&
                            (boot_ly >= boot_off_y) && (boot_ly < boot_off_y + 6'd16);
    wire       boot_in_c2 = (WORLD_H >= 512) && sector_has_colony(boot_sx, boot_sy) &&
                            (boot_lx >= 6'd24) && (boot_lx < 6'd40) &&
                            (boot_ly >= 6'd24) && (boot_ly < 6'd40);
    wire [5:0] boot_dx = boot_in_c1 ? (boot_lx - boot_off_x) : (boot_lx - 6'd24);
    wire [5:0] boot_dy = boot_in_c1 ? (boot_ly - boot_off_y) : (boot_ly - 6'd24);
    wire [7:0] boot_sb_seed = boot_in_c1 ? boot_seed : (boot_seed ^ 8'h3C);

    wire [3:0] sb_lx = boot_phase ? boot_dx[3:0] : (is_odd_cell ? seed_dx_odd[3:0] : seed_dx_even[3:0]);
    wire [3:0] sb_ly = boot_phase ? boot_dy[3:0] : seed_dy_raw[3:0];
    wire [7:0] sb_sd = boot_phase ? boot_sb_seed : gen_seed_pat;
    wire       sb_bit = starburst_bit(sb_lx, sb_ly, sb_sd);
    wire       sb_hit_cur = boot_phase ? (boot_in_c1 || boot_in_c2)
                                       : (is_odd_cell ? stamp_hit_odd : stamp_hit_even);
    wire [9:0] boot_wx_cur = {bx, is_odd_cell};
    wire       boot_box_cur  = boot_in_icon_box(boot_wx_cur, row_y);
    wire       boot_icon_cur = boot_icon_alive(boot_wx_cur, row_y);
    wire       stamp_cur_q = sb_hit_q && sb_bit_q;

    reg [3:0]  even_cell_q = 4'd0;
    wire [3:0] ca_cur_out = is_odd_cell ? (stamp_cur_q ? 4'b1_000 : next_odd_ca)
                                        : (stamp_cur_q ? 4'b1_000 : next_even_ca);
    wire [3:0] boot_cur_out = boot_icon_q ? 4'b1_000 :
                              (boot_box_q ? 4'b0_000 : (stamp_cur_q ? 4'b1_000 : 4'b0_000));
    wire [3:0] cur_cell_out = boot_phase ? boot_cur_out : ca_cur_out;
    wire [3:0] cur_heat = cell_heat(cur_cell_out);
    reg [4:0]  byte_heat_q = 5'd0;
    wire       born_cur = is_odd_cell ? (ca_cur_out[3] && !c_m_odd[3])
                                      : (ca_cur_out[3] && !c_m_even[3]);

    // Current 16x8 viewport membership (for live view_active telemetry)
    wire [9:0] win_x0 = cam_cell_x - 10'd8;
    wire [8:0] win_y0 = (cam_cell_y >= 9'd4) ? (cam_cell_y - 9'd4)
                                             : (cam_cell_y + WORLD_H[8:0] - 9'd4);
    wire [9:0] dx_view = {bx, 1'b0} - win_x0;
    wire [8:0] dy_view = (row_y >= win_y0) ? (row_y - win_y0)
                                           : (row_y + WORLD_H[8:0] - win_y0);
    wire       in_view = (dx_view < 10'd16) && (dy_view < 9'd8);

    // Strip birth helpers
    wire [1:0] byte_births_cur = {1'b0, born_sum_q[0]} + {1'b0, born_cur};
    wire [7:0] chunk_total_cur = {4'd0, chunk_births} + {6'd0, byte_births_cur};
    wire [7:0] sb_base_cur     = (row_y[2:0] == 3'd0) ? 8'd0 : bb_rq;
    wire [8:0] sb_sum_cur      = {1'b0, sb_base_cur} + {1'b0, chunk_total_cur};

    // Hotspot scan candidate center (exact 16x8 viewport center)
    wire [9:0] cand_x = {scan_sx, 4'd8};
    wire [8:0] cand_y = (WORLD_H < 512) ? 9'd8 : {row_y[8:3], 3'd4};
    wire       cand_far_cam  = (scan_sx[5:2] != cam_cell_x[9:6]) || (cand_y[8:6] != cam_cell_y[8:6]);
    wire       cand_far_best = (scan_sx[5:2] != best_hot_x[9:6]) || (cand_y[8:6] != best_hot_y[8:6]);
    wire       prev_far_cand = (best_hot_x[9:6] != scan_sx[5:2]) || (best_hot_y[8:6] != cand_y[8:6]);

    // Downsampler address calculation
    wire [7:0] ds_src_x = {ds_x[6:0], ds_sub[0]};
    wire [6:0] ds_src_y = {ds_y[5:0], ds_sub[1]};
    wire [14:0] ds_src_addr =
        (ds_lvl == 2'd0) ? {ds_src_y[6:0], ds_src_x[7:0]} :
        (ds_lvl == 2'd1) ? {2'b00, ds_src_y[5:0], ds_src_x[6:0]} :
        (ds_lvl == 2'd2) ? (15'h2000 | {4'b0000, ds_src_y[4:0], ds_src_x[5:0]}) :
                           (15'h2800 | {6'b000000, ds_src_y[3:0], ds_src_x[4:0]});
    wire [14:0] ds_dst_addr =
        (ds_lvl == 2'd0) ? {2'b00, ds_y[5:0], ds_x[6:0]} :
        (ds_lvl == 2'd1) ? (15'h2000 | {4'b0000, ds_y[4:0], ds_x[5:0]}) :
        (ds_lvl == 2'd2) ? (15'h2800 | {6'b000000, ds_y[3:0], ds_x[4:0]}) :
                           (15'h2A00 | {8'b00000000, ds_y[2:0], ds_x[3:0]});
    wire [7:0] ds_max_x =
        (ds_lvl == 2'd0) ? 8'd127 :
        (ds_lvl == 2'd1) ? 8'd63  :
        (ds_lvl == 2'd2) ? 8'd31  : 8'd15;
    wire [6:0] ds_max_y =
        (ds_lvl == 2'd0) ? 7'd63 :
        (ds_lvl == 2'd1) ? 7'd31 :
        (ds_lvl == 2'd2) ? 7'd15 : 7'd7;

    // PSRAM base addresses (zero-LUT bit concatenation: 256 KB aligned)
    wire [8:0] row_plus_2 = (row_y + 9'd2 >= WORLD_H[8:0]) ? (row_y + 9'd2 - WORLD_H[8:0])
                                                           : (row_y + 9'd2);

    // Threshold for interesting 16x8 viewport births
    wire [7:0] hot_thresh = 8'd4;

    integer k;
    initial begin
        for (k = 0; k < 64; k = k + 1) begin
            strip_births[k] = 8'd0;
        end
    end

    always @(posedge clk) begin
        // Default single-cycle strobes
        rb_we     <= 1'b0;
        out_we    <= 1'b0;
        l2_we     <= 1'b0;
        ca_we     <= 1'b0;
        bb_we     <= 1'b0;
        gen_done  <= 1'b0;
        ps_wreq_d <= ps_wreq;

        // Latch manual seed drop request anytime
        if (manual_seed_req) begin
            pend_manual_seed <= 1'b1;
            pend_manual_x    <= manual_seed_x - 10'd8;
            pend_manual_y    <= (manual_seed_y >= 9'd8) ? (manual_seed_y - 9'd8)
                                                       : (manual_seed_y + WORLD_H[8:0] - 9'd8);
        end

        // Supply EBR write data to PSRAM 1 cycle after ps_wreq
        if (ps_wreq_d) begin
            ps_wdata <= out_rq;
        end
        if (ps_wreq) begin
            out_raddr <= out_raddr + 9'd1;
        end

        case (state)
            S_WAIT_PSRAM: begin
                if (psram_ready) begin
                    boot_phase   <= 1'b1;
                    row_y        <= 9'd0;
                    bx           <= 9'd0;
                    comp_phase   <= 2'd0;
                    l2_pair_even <= 5'd0;
                    state        <= S_SEED_ROW;
                end
            end

            // ---------------- Boot seeding into PSRAM !active_buf & SPRAM L2 ----------------
            S_SEED_ROW: begin
                case (comp_phase)
                    2'd0: begin
                        // Pipeline starburst + boot icon eval for even cell
                        sb_bit_q    <= sb_bit;
                        sb_hit_q    <= sb_hit_cur;
                        boot_icon_q <= boot_icon_cur;
                        boot_box_q  <= boot_box_cur;
                        l2_raddr    <= bx[8:1];
                        comp_phase  <= 2'd1;
                    end
                    2'd1: begin
                        even_cell_q <= boot_cur_out;
                        byte_heat_q <= {1'b0, cur_heat};
                        comp_phase  <= 2'd2;
                    end
                    2'd2: begin
                        // Pipeline starburst + boot icon eval for odd cell
                        sb_bit_q    <= sb_bit;
                        sb_hit_q    <= sb_hit_cur;
                        boot_icon_q <= boot_icon_cur;
                        boot_box_q  <= boot_box_cur;
                        comp_phase  <= 2'd3;
                    end
                    default: begin
                        comp_phase <= 2'd0;
                        out_we     <= 1'b1;
                        out_waddr  <= bx;
                        out_wdata  <= {boot_cur_out, even_cell_q};
                        if (!bx[0]) begin
                            l2_pair_even <= byte_heat_q + {1'b0, cur_heat};
                        end else begin
                            l2_we    <= 1'b1;
                            l2_waddr <= bx[8:1];
                            l2_wdata <= ((row_y[1:0] == 2'd0) ? 8'd0 : l2_rq) +
                                        {3'd0, l2_pair_even} + {3'd0, byte_heat_q + {1'b0, cur_heat}};
                        end
                        if (bx == 9'd511) begin
                            bx        <= 9'd0;
                            burst_idx <= 6'd0;
                            state     <= S_SEED_WR_INIT;
                        end else begin
                            bx <= bx + 9'd1;
                        end
                    end
                endcase
            end

            S_SEED_WR_INIT: begin
                ps_wr          <= 1'b1;
                ps_addr        <= {5'd0, ~active_buf, row_y, burst_idx[4:0], 4'b0000};
                out_raddr      <= {burst_idx[4:0], 4'b0000};
                ps_req         <= 1'b1;
                ps_after_state <= (burst_idx == 6'd31) ?
                                  ((row_y[1:0] == 2'd3) ? S_L2_FLUSH :
                                   ((row_y == WORLD_H[8:0] - 9'd1) ? S_L2_CLEAR : S_SEED_ROW))
                                  : S_SEED_WR_INIT;
                burst_idx      <= (burst_idx == 6'd31) ? 6'd0 : (burst_idx + 6'd1);
                state          <= S_PS_REQ;
            end

            // ---------------- Shared PSRAM burst req/wait ----------------
            S_PS_REQ: begin
                if (ps_ack) begin
                    ps_req        <= 1'b0;
                    byte_in_burst <= 5'd0;
                    state         <= S_PS_WAIT;
                end
            end

            S_PS_WAIT: begin
                if (ps_rvalid) begin
                    rb_we         <= 1'b1;
                    rb_waddr      <= {burst_idx[4:0] - 5'd1, byte_in_burst[3:0]};
                    rb_wdata      <= ps_rdata;
                    byte_in_burst <= byte_in_burst + 5'd1;
                end
                if (ps_done) begin
                    if (ps_after_state == S_SEED_ROW) begin
                        row_y <= row_y + 9'd1;
                        bx    <= 9'd0;
                    end else if (ps_after_state == S_L2_FLUSH) begin
                        l2_flush_idx <= 8'd0;
                        l2_raddr     <= 8'd0;
                        comp_phase   <= 2'd0;
                    end else if (ps_after_state == S_L2_CLEAR) begin
                        l2_clr_addr <= {row_y[8:2] + 7'd1, 8'd0};
                    end else if (ps_after_state == S_PRE_FETCH) begin
                        // Just finished a preload burst; check if row complete
                        if (burst_idx == 6'd0) begin // wrapped from 31->0
                            preload_step <= preload_step + 2'd1;
                        end
                    end else if (ps_after_state == S_NEXT_ROW) begin
                        // Finished reading next row
                    end
                    state <= ps_after_state;
                end
            end

            // ---------------- Flush l2_accum[0:255] -> SPRAM L2 ----------------
            S_L2_FLUSH: begin
                if (comp_phase == 2'd0) begin
                    // l2_rq holds l2_accum[l2_flush_idx]
                    comp_phase <= 2'd1;
                end else begin
                    ca_sel_hi  <= 1'b0;
                    ca_we      <= 1'b1;
                    ca_addr    <= {row_y[8:2], l2_flush_idx};
                    ca_wdata   <= l2_rq;
                    comp_phase <= 2'd0;
                    if (l2_flush_idx == 8'd255) begin
                        if (boot_phase) begin
                            if (row_y == WORLD_H[8:0] - 9'd1) begin
                                l2_clr_addr <= {row_y[8:2] + 7'd1, 8'd0};
                                state       <= S_L2_CLEAR;
                            end else begin
                                row_y <= row_y + 9'd1;
                                bx    <= 9'd0;
                                state <= S_SEED_ROW;
                            end
                        end else begin
                            state <= S_NEXT_ROW;
                        end
                    end else begin
                        l2_flush_idx <= l2_flush_idx + 8'd1;
                        l2_raddr     <= l2_flush_idx + 8'd1;
                    end
                end
            end

            // ---------------- Zero unused L2 rows (only matters when WORLD_H < 512) ----------------
            S_L2_CLEAR: begin
                if (WORLD_H >= 512 || l2_clr_addr[14:8] >= 7'd127 && l2_clr_addr[7:0] == 8'd255) begin
                    if (WORLD_H < 512) begin
                        ca_sel_hi <= 1'b0;
                        ca_we     <= 1'b1;
                        ca_addr   <= l2_clr_addr;
                        ca_wdata  <= 8'd0;
                    end
                    ds_lvl <= 2'd0;
                    ds_x   <= 8'd0;
                    ds_y   <= 7'd0;
                    ds_sub <= 2'd0;
                    ds_sum <= 10'd0;
                    state  <= S_DS_START;
                end else begin
                    ca_sel_hi   <= 1'b0;
                    ca_we       <= 1'b1;
                    ca_addr     <= l2_clr_addr;
                    ca_wdata    <= 8'd0;
                    l2_clr_addr <= l2_clr_addr + 15'd1;
                end
            end

            // ---------------- Downsample L2 -> L3 -> L4 -> L5 -> L6 in SPRAM ----------------
            S_DS_START: begin
                ca_sel_hi   <= (ds_lvl != 2'd0);
                ca_we       <= 1'b0;
                ca_addr     <= ds_src_addr;
                ds_rd_phase <= 1'b0;
                state       <= S_DS_RD_WAIT;
            end

            S_DS_RD_WAIT: begin
                if (!ds_rd_phase) begin
                    // Wait 1 cycle for registered ca_addr to be latched by SPRAM
                    ds_rd_phase <= 1'b1;
                end else if (ds_sub == 2'd3) begin
                    ds_sum <= ds_sum + {2'b00, ca_rdata};
                    state  <= S_DS_WRITE;
                end else begin
                    ds_sum <= ds_sum + {2'b00, ca_rdata};
                    ds_sub <= ds_sub + 2'd1;
                    state  <= S_DS_START;
                end
            end

            S_DS_WRITE: begin
                ca_sel_hi <= 1'b1;
                ca_we     <= 1'b1;
                ca_addr   <= ds_dst_addr;
                // Preserve sparse lone colonies/gliders (>=1) across all mipmap levels
                ca_wdata  <= (ds_sum == 10'd0) ? 8'd0 :
                             ((ds_sum < 10'd4) ? 8'd1 : (ds_sum[9:2] + {7'd0, ds_sum[1]}));
                ds_sum    <= 10'd0;
                ds_sub    <= 2'd0;

                if (ds_x == ds_max_x) begin
                    ds_x <= 8'd0;
                    if (ds_y == ds_max_y) begin
                        ds_y <= 7'd0;
                        if (ds_lvl == 2'd3) begin
                            state <= S_SWAP_WAIT;
                        end else begin
                            ds_lvl <= ds_lvl + 2'd1;
                            state  <= S_DS_START;
                        end
                    end else begin
                        ds_y  <= ds_y + 7'd1;
                        state <= S_DS_START;
                    end
                end else begin
                    ds_x  <= ds_x + 8'd1;
                    state <= S_DS_START;
                end
            end

            // ---------------- Atomic swap into active_buf ----------------
            S_SWAP_WAIT: begin
                if (!ren_busy) begin
                    gen_done   <= 1'b1;
                    active_buf <= ~active_buf;
                    if (boot_phase) begin
                        boot_phase  <= 1'b0;
                        seeded      <= 1'b1;
                        view_active <= 1'b1;
                    end else begin
                        view_active <= (view_births >= 6'd2);
                        hot_valid   <= best_hot_valid;
                        if (best_hot_valid) begin
                            hot_x <= best_hot_x;
                            hot_y <= best_hot_y;
                        end
                        if (best_alt_valid) begin
                            alt_hot_x <= best_alt_x;
                            alt_hot_y <= best_alt_y;
                        end
                    end
                    state <= S_GEN_START;
                end
            end

            // ---------------- Start new CA generation ----------------
            S_GEN_START: begin
                // Schedule seed stamp for this generation if manual request or auto-gardener
                if (pend_manual_seed) begin
                    pend_manual_seed <= 1'b0;
                    gen_seed_active  <= 1'b1;
                    gen_seed_x       <= pend_manual_x;
                    gen_seed_y       <= pend_manual_y;
                    gen_seed_pat     <= lfsr[7:0];
                end else if (gen_count == 6'd47 || total_births < 16'd64) begin
                    gen_count       <= 6'd0;
                    gen_seed_active <= 1'b1;
                    // Pick an LFSR location away from the camera center
                    gen_seed_x      <= {cam_cell_x[9:6] ^ 4'b1000 ^ {1'b0, lfsr[2:0]}, lfsr[8:3]};
                    gen_seed_y      <= (WORLD_H < 512) ? 9'd0 :
                                       {cam_cell_y[8:6] ^ 3'b100 ^ {1'b0, lfsr[10:9]}, lfsr[15:10]};
                    gen_seed_pat    <= lfsr[7:0] ^ 8'h6B;
                end else begin
                    gen_seed_active <= 1'b0;
                    gen_count       <= gen_count + 6'd1;
                end

                row_y          <= 9'd0;
                p_prev         <= 2'd0;
                p_curr         <= 2'd1;
                p_next         <= 2'd2;
                next_is_row0   <= 1'b0;
                preload_step   <= 2'd0;
                burst_idx      <= 6'd0;
                chunk_births   <= 4'd0;
                view_births    <= 6'd0;
                total_births   <= 16'd0;
                best_hot_valid <= 1'b0;
                best_score     <= 8'd0;
                best_alt_valid <= 1'b0;
                state          <= S_PRE_FETCH;
            end

            // ---------------- Preload rows WORLD_H-1, 0, 1 ----------------
            S_PRE_FETCH: begin
                if (preload_step == 2'd3) begin
                    pre_step <= 2'd0;
                    rb_raddr <= 9'd511;
                    state    <= S_COMP_PRE;
                end else begin
                    ps_wr <= 1'b0;
                    case (preload_step)
                        2'd0: begin
                            rb_target <= 2'd0; // buf0 <- row WORLD_H-1
                            ps_addr   <= {5'd0, active_buf, WORLD_H[8:0] - 9'd1, burst_idx[4:0], 4'b0000};
                        end
                        2'd1: begin
                            rb_target <= 2'd3; // buf1 + row0_buf <- row 0
                            ps_addr   <= {5'd0, active_buf, 9'd0, burst_idx[4:0], 4'b0000};
                        end
                        default: begin
                            rb_target <= 2'd2; // buf2 <- row 1
                            ps_addr   <= {5'd0, active_buf, 9'd1, burst_idx[4:0], 4'b0000};
                        end
                    endcase
                    ps_req         <= 1'b1;
                    ps_after_state <= S_PRE_FETCH;
                    burst_idx      <= (burst_idx == 6'd31) ? 6'd0 : (burst_idx + 6'd1);
                    state          <= S_PS_REQ;
                end
            end

            // ---------------- Compute pipeline prologue (preload bytes 511, 0, 1) ----------------
            S_COMP_PRE: begin
                case (pre_step)
                    2'd0: begin
                        rb_raddr <= 9'd0;
                        pre_step <= 2'd1;
                    end
                    2'd1: begin
                        l_p      <= d_prev;
                        l_c      <= d_curr;
                        l_n      <= d_next;
                        rb_raddr <= 9'd1;
                        pre_step <= 2'd2;
                    end
                    2'd2: begin
                        m_p      <= d_prev;
                        m_c      <= d_curr;
                        m_n      <= d_next;
                        wrap0_p  <= d_prev;
                        wrap0_c  <= d_curr;
                        wrap0_n  <= d_next;
                        rb_raddr <= 9'd2;
                        pre_step <= 2'd3;
                    end
                    default: begin
                        r_p        <= d_prev;
                        r_c        <= d_curr;
                        r_n        <= d_next;
                        bx         <= 9'd0;
                        comp_phase <= 2'd0;
                        state      <= S_COMP_LOOP;
                    end
                endcase
            end

            // ---------------- Compute 512 bytes (1024 cells) of row_y ----------------
            S_COMP_LOOP: begin
                case (comp_phase)
                    2'd0: begin
                        // Pipeline starburst eval for even cell + issue EBR reads
                        sb_bit_q   <= sb_bit;
                        sb_hit_q   <= sb_hit_cur;
                        l2_raddr   <= bx[8:1];
                        bb_raddr   <= bx[8:3];
                        rb_raddr   <= (bx == 9'd510) ? 9'd0 :
                                      (bx == 9'd511) ? 9'd1 : (bx + 9'd2);
                        comp_phase <= 2'd1;
                    end
                    2'd1: begin
                        even_cell_q <= ca_cur_out;
                        byte_heat_q <= {1'b0, cur_heat};
                        born_sum_q  <= {1'b0, born_cur};
                        comp_phase  <= 2'd2;
                    end
                    2'd2: begin
                        // Pipeline starburst eval for odd cell
                        sb_bit_q   <= sb_bit;
                        sb_hit_q   <= sb_hit_cur;
                        comp_phase <= 2'd3;
                    end
                    default: begin
                        comp_phase <= 2'd0;
                        out_we     <= 1'b1;
                        out_waddr  <= bx;
                        out_wdata  <= {ca_cur_out, even_cell_q};

                        if (born_sum_q[0] || born_cur) begin
                            total_births <= total_births + {14'd0, byte_births_cur};
                            if (in_view && view_births < 6'd60) begin
                                view_births <= view_births + {4'd0, byte_births_cur};
                            end
                        end

                        if (bx[2:0] == 3'd7) begin
                            if (chunk_total_cur != 8'd0 || row_y[2:0] == 3'd0) begin
                                bb_we    <= 1'b1;
                                bb_waddr <= bx[8:3];
                                bb_wdata <= sb_sum_cur[8] ? 8'd255 : sb_sum_cur[7:0];
                            end
                            chunk_births <= 4'd0;
                        end else begin
                            chunk_births <= chunk_births + {2'd0, byte_births_cur};
                        end

                        if (!bx[0]) begin
                            l2_pair_even <= byte_heat_q + {1'b0, cur_heat};
                        end else begin
                            l2_we    <= 1'b1;
                            l2_waddr <= bx[8:1];
                            l2_wdata <= ((row_y[1:0] == 2'd0) ? 8'd0 : l2_rq) +
                                        {3'd0, l2_pair_even} + {3'd0, byte_heat_q + {1'b0, cur_heat}};
                        end

                        // Shift 3-byte window
                        l_p <= m_p; l_c <= m_c; l_n <= m_n;
                        m_p <= r_p; m_c <= r_c; m_n <= r_n;
                        if (bx == 9'd510) begin
                            r_p <= wrap0_p;
                            r_c <= wrap0_c;
                            r_n <= wrap0_n;
                        end else begin
                            r_p <= d_prev;
                            r_c <= d_curr;
                            r_n <= d_next;
                        end

                        if (bx == 9'd511) begin
                            bx        <= 9'd0;
                            burst_idx <= 6'd0;
                            if (row_y[2:0] == 3'd7 || row_y == WORLD_H[8:0] - 9'd1) begin
                                scan_sx    <= 6'd0;
                                bb_raddr   <= 6'd0;
                                scan_phase <= 1'b0;
                                state      <= S_BAND_SCAN;
                            end else begin
                                state <= S_ROW_WR_INIT;
                            end
                        end else begin
                            bx <= bx + 9'd1;
                        end
                    end
                endcase
            end

            // ---------------- Scan 64 exact 16x8 viewports in finished 8-row strip ----------------
            S_BAND_SCAN: begin
                if (!scan_phase) begin
                    scan_phase <= 1'b1;
                end else begin
                    scan_phase <= 1'b0;
                    if (bb_rq >= hot_thresh) begin
                        if (bb_rq > best_score) begin
                            if (best_hot_valid && prev_far_cand) begin
                                best_alt_valid <= 1'b1;
                                best_alt_x     <= best_hot_x;
                                best_alt_y     <= best_hot_y;
                            end
                            best_score     <= bb_rq;
                            best_hot_valid <= 1'b1;
                            best_hot_x     <= cand_x;
                            best_hot_y     <= cand_y;
                        end else if ((!best_alt_valid && cand_far_best) ||
                                     (cand_far_cam && cand_far_best && lfsr[0])) begin
                            best_alt_valid <= 1'b1;
                            best_alt_x     <= cand_x;
                            best_alt_y     <= cand_y;
                        end
                    end
                    bb_we    <= 1'b1;
                    bb_waddr <= scan_sx;
                    bb_wdata <= 8'd0;
                    if (scan_sx == 6'd63) begin
                        burst_idx <= 6'd0;
                        state     <= S_ROW_WR_INIT;
                    end else begin
                        scan_sx  <= scan_sx + 6'd1;
                        bb_raddr <= scan_sx + 6'd1;
                    end
                end
            end

            // ---------------- Write computed out_buf -> PSRAM !active_buf ----------------
            S_ROW_WR_INIT: begin
                ps_wr          <= 1'b1;
                ps_addr        <= {5'd0, ~active_buf, row_y, burst_idx[4:0], 4'b0000};
                out_raddr      <= {burst_idx[4:0], 4'b0000};
                ps_req         <= 1'b1;
                ps_after_state <= (burst_idx == 6'd31) ?
                                  ((row_y[1:0] == 2'd3) ? S_L2_FLUSH : S_NEXT_ROW)
                                  : S_ROW_WR_INIT;
                burst_idx      <= (burst_idx == 6'd31) ? 6'd0 : (burst_idx + 6'd1);
                state          <= S_PS_REQ;
            end

            // ---------------- Rotate row buffers & fetch row_y + 2 ----------------
            S_NEXT_ROW: begin
                if (row_y == WORLD_H[8:0] - 9'd1) begin
                    ds_lvl <= 2'd0;
                    ds_x   <= 8'd0;
                    ds_y   <= 7'd0;
                    ds_sub <= 2'd0;
                    ds_sum <= 10'd0;
                    state  <= S_DS_START;
                end else begin
                    // If row_plus_2 == 0, next row is already cached in row0_buf!
                    if (row_plus_2 == 9'd0) begin
                        p_prev       <= p_curr;
                        p_curr       <= p_next;
                        p_next       <= p_prev;
                        next_is_row0 <= 1'b1;
                        row_y        <= row_y + 9'd1;
                        pre_step     <= 2'd0;
                        rb_raddr     <= 9'd511;
                        state        <= S_COMP_PRE;
                    end else if (burst_idx == 6'd0 && !ps_req) begin
                        // Issue 32 read bursts into old p_prev buffer
                        rb_target      <= p_prev;
                        ps_wr          <= 1'b0;
                        ps_addr        <= {5'd0, active_buf, row_plus_2, burst_idx[4:0], 4'b0000};
                        ps_req         <= 1'b1;
                        ps_after_state <= S_NEXT_ROW;
                        burst_idx      <= 6'd1;
                        state          <= S_PS_REQ;
                    end else if (burst_idx != 6'd0) begin
                        rb_target      <= p_prev;
                        ps_wr          <= 1'b0;
                        ps_addr        <= {5'd0, active_buf, row_plus_2, burst_idx[4:0], 4'b0000};
                        ps_req         <= 1'b1;
                        if (burst_idx == 6'd31) begin
                            // Last burst for this row -> rotate & compute!
                            p_prev         <= p_curr;
                            p_curr         <= p_next;
                            p_next         <= p_prev;
                            next_is_row0   <= 1'b0;
                            row_y          <= row_y + 9'd1;
                            burst_idx      <= 6'd0;
                            pre_step       <= 2'd0;
                            rb_raddr       <= 9'd511;
                            ps_after_state <= S_COMP_PRE;
                        end else begin
                            burst_idx      <= burst_idx + 6'd1;
                            ps_after_state <= S_NEXT_ROW;
                        end
                        state <= S_PS_REQ;
                    end
                end
            end

            default: state <= S_WAIT_PSRAM;
        endcase
    end

endmodule
