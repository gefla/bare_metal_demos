module renderer #(
    parameter integer WORLD_H = 512
) (
    input  wire        clk,
    input  wire        frame_tick,
    input  wire        seeded,
    input  wire        active_buf,

    // Camera state
    input  wire [13:0] cam_x,      // Q10.4
    input  wire [12:0] cam_y,      // Q9.4
    input  wire [9:0]  cam_zoom,   // Q3.7 (0..768)
    input  wire [1:0]  palette,

    // PSRAM read-only burst interface (via arbiter)
    output reg         ps_req = 1'b0,
    output reg  [23:0] ps_addr = 24'd0,
    output reg  [4:0]  ps_len = 5'd16,
    input  wire        ps_ack,
    input  wire [7:0]  ps_rdata,
    input  wire        ps_rvalid,
    input  wire        ps_done,

    // SPRAM mipmap read-only port
    output reg         ren_sel_hi = 1'b0,
    output reg  [14:0] ren_addr = 15'd0,
    input  wire [7:0]  ren_rdata,

    // SK9822 framebuffer write port
    output reg         wr_en = 1'b0,
    output reg  [3:0]  wr_x = 4'd0,
    output reg  [2:0]  wr_y = 3'd0,
    output reg  [7:0]  wr_r = 8'd0,
    output reg  [7:0]  wr_g = 8'd0,
    output reg  [7:0]  wr_b = 8'd0,

    output wire        busy
);

    // ------------------------------------------------------------------
    // 2-EBR Local Patch Cache (1024 x 8 bits)
    //   zoom_level == 0: 20 rows x 18 bytes (stride 32) raw 4-bit cells
    //   zoom_level == 1: 18 rows x 32 bytes (stride 32) 8-bit L1 heat
    // ------------------------------------------------------------------
    reg [7:0] patch_ram [0:1023];
    reg [9:0] p_raddr = 10'd0;
    reg [7:0] p_rdata = 8'd0;
    reg       p_we = 1'b0;
    reg [9:0] p_waddr = 10'd0;
    reg [7:0] p_wdata = 8'd0;

    always @(posedge clk) begin
        p_rdata <= patch_ram[p_raddr];
        if (p_we) patch_ram[p_waddr] <= p_wdata;
    end

    // ------------------------------------------------------------------
    // Color & heat helpers (shift-add only, zero DSPs)
    // ------------------------------------------------------------------
    function [3:0] cell_heat;
        input [3:0] c;
        begin
            if (c[3]) begin
                case (c[2:0])
                    3'd0:    cell_heat = 4'd15;
                    3'd1:    cell_heat = 4'd13;
                    3'd2:    cell_heat = 4'd11;
                    3'd3:    cell_heat = 4'd9;
                    default: cell_heat = 4'd7;
                endcase
            end else begin
                case (c[2:0])
                    3'd7:    cell_heat = 4'd6;
                    3'd6:    cell_heat = 4'd4;
                    3'd5:    cell_heat = 4'd3;
                    3'd4:    cell_heat = 4'd2;
                    3'd3:    cell_heat = 4'd1;
                    default: cell_heat = 4'd0;
                endcase
            end
        end
    endfunction

    // Multiply 8-bit value by 3 using shift-add (avoids DSP inference)
    function [7:0] mul3_sat;
        input [7:0] x;
        reg [9:0] t;
        begin
            t = {2'b00, x} + {1'b0, x, 1'b0};
            mul3_sat = (t > 10'd255) ? 8'd255 : t[7:0];
        end
    endfunction

    // Non-linear gamma boost: void (0) stays pitch black while sparse Life
    // galaxies (L6 = 1..20) glow vividly across the 16x8 SK9822 matrix.
    function [7:0] boost_heat;
        input [7:0] v;
        reg [9:0] t;
        begin
            if (v == 8'd0) begin
                boost_heat = 8'd0;
            end else if (v == 8'd1) begin
                boost_heat = 8'd24;
            end else if (v == 8'd2) begin
                boost_heat = 8'd44;
            end else if (v < 8'd16) begin
                t = 10'd44 + (({2'b00, v} - 10'd2) << 3); // 52..148
                boost_heat = t[7:0];
            end else if (v < 8'd48) begin
                t = 10'd148 + (({2'b00, v} - 10'd15) << 1); // 150..212
                boost_heat = t[7:0];
            end else begin
                t = 10'd212 + (({2'b00, v} - 10'd47) >> 2); // 212..255
                boost_heat = (t > 10'd255) ? 8'd255 : t[7:0];
            end
        end
    endfunction

    function [23:0] heatmap_color;
        input [7:0] v;
        input [1:0] pal;
        reg [7:0] b;
        reg [7:0] s;
        reg [7:0] r, g, bl;
        begin
            b = boost_heat(v);
            if (b < 8'd85)       s = mul3_sat(b);
            else if (b < 8'd170) s = mul3_sat(b - 8'd85);
            else                 s = mul3_sat(b - 8'd170);

            r = 8'd0; g = 8'd0; bl = 8'd0;
            if (b != 8'd0) begin
                case (pal)
                    2'd0: begin // Bioluminescent Ocean
                        if (b < 8'd85) begin
                            r  = {2'b00, s[7:2]};
                            g  = {3'b000, s[7:3]};
                            bl = {1'b0, s[7:1]} + 8'd20;
                        end else if (b < 8'd170) begin
                            r  = 8'd63 - {2'b00, s[7:2]};
                            g  = 8'd32 + s - {3'b000, s[7:3]};
                            bl = 8'd148 + {2'b00, s[7:2]};
                        end else begin
                            r  = s;
                            g  = 8'd255;
                            bl = 8'd255;
                        end
                    end
                    2'd1: begin // Solar Plasma
                        if (b < 8'd85) begin
                            r  = s;
                            g  = 8'd0;
                            bl = 8'd40 + {2'b00, s[7:2]};
                        end else if (b < 8'd170) begin
                            r  = 8'd255;
                            g  = s;
                            bl = 8'd103 - {1'b0, s[7:1]};
                        end else begin
                            r  = 8'd255;
                            g  = 8'd255;
                            bl = s;
                        end
                    end
                    2'd2: begin // Cyber Matrix
                        if (b < 8'd85) begin
                            r  = 8'd0;
                            g  = {1'b0, s[7:1]} + 8'd16;
                            bl = {2'b00, s[7:2]};
                        end else if (b < 8'd170) begin
                            r  = {2'b00, s[7:2]};
                            g  = 8'd144 + {2'b00, s[7:2]};
                            bl = 8'd63 + {3'b000, s[7:3]};
                        end else begin
                            r  = 8'd64 + {1'b0, s[7:1]};
                            g  = 8'd255;
                            bl = 8'd95 + {1'b0, s[7:1]};
                        end
                    end
                    default: begin // Synthwave Nebula
                        if (b < 8'd85) begin
                            r  = {1'b0, s[7:1]};
                            g  = 8'd0;
                            bl = 8'd32 + s - {2'b00, s[7:2]};
                        end else if (b < 8'd170) begin
                            r  = 8'd127 + {1'b0, s[7:1]};
                            g  = {2'b00, s[7:2]};
                            bl = 8'd223;
                        end else begin
                            r  = 8'd255 - {2'b00, s[7:2]};
                            g  = 8'd64 + {1'b0, s[7:1]} + {2'b00, s[7:2]};
                            bl = 8'd255;
                        end
                    end
                endcase
            end
            heatmap_color = {r, g, bl};
        end
    endfunction

    // Crisp per-cell colors at 1x zoom so Game of Life patterns read clearly
    // (bright alive cells + subtle brief decay afterglow; decay <= 5 is black).
    function [23:0] cell_color;
        input [3:0] c;
        input [1:0] pal;
        begin
            case (pal)
                2'd0: begin // Ocean
                    if (c[3]) begin
                        case (c[2:0])
                            3'd0:    cell_color = 24'hE8FFFF;
                            3'd1:    cell_color = 24'h40F0FF;
                            3'd2:    cell_color = 24'h00C0FF;
                            3'd3:    cell_color = 24'h0080E8;
                            default: cell_color = 24'h1058B8;
                        endcase
                    end else begin
                        case (c[2:0])
                            3'd7:    cell_color = 24'h260C30; // ~15% afterglow
                            3'd6:    cell_color = 24'h120618; // ~7% afterglow
                            default: cell_color = 24'h000000;
                        endcase
                    end
                end
                2'd1: begin // Solar
                    if (c[3]) begin
                        case (c[2:0])
                            3'd0:    cell_color = 24'hFFFFE0;
                            3'd1:    cell_color = 24'hFFE040;
                            3'd2:    cell_color = 24'hFF9000;
                            3'd3:    cell_color = 24'hFF4800;
                            default: cell_color = 24'hC82810;
                        endcase
                    end else begin
                        case (c[2:0])
                            3'd7:    cell_color = 24'h26060E;
                            3'd6:    cell_color = 24'h120208;
                            default: cell_color = 24'h000000;
                        endcase
                    end
                end
                2'd2: begin // Cyber Matrix
                    if (c[3]) begin
                        case (c[2:0])
                            3'd0:    cell_color = 24'hE8FFE8;
                            3'd1:    cell_color = 24'h40FF60;
                            3'd2:    cell_color = 24'h00E040;
                            3'd3:    cell_color = 24'h00A838;
                            default: cell_color = 24'h007030;
                        endcase
                    end else begin
                        case (c[2:0])
                            3'd7:    cell_color = 24'h001E22;
                            3'd6:    cell_color = 24'h000E10;
                            default: cell_color = 24'h000000;
                        endcase
                    end
                end
                default: begin // Synthwave
                    if (c[3]) begin
                        case (c[2:0])
                            3'd0:    cell_color = 24'hE8FFFF;
                            3'd1:    cell_color = 24'hFF60D0;
                            3'd2:    cell_color = 24'hFF20A0;
                            3'd3:    cell_color = 24'hC020E0;
                            default: cell_color = 24'h7028D0;
                        endcase
                    end else begin
                        case (c[2:0])
                            3'd7:    cell_color = 24'h140828;
                            3'd6:    cell_color = 24'h0A0414;
                            default: cell_color = 24'h000000;
                        endcase
                    end
                end
            endcase
        end
    endfunction

    // SPRAM address generator for levels 2..6 (wrapped mod level size)
    function [14:0] spram_mip_addr;
        input [2:0] lvl;
        input [7:0] x;
        input [6:0] y;
        begin
            case (lvl)
                3'd2:    spram_mip_addr = {y[6:0], x[7:0]};
                3'd3:    spram_mip_addr = {2'b00, y[5:0], x[6:0]};
                3'd4:    spram_mip_addr = 15'h2000 | {4'b0000, y[4:0], x[5:0]};
                3'd5:    spram_mip_addr = 15'h2800 | {6'b000000, y[3:0], x[4:0]};
                default: spram_mip_addr = 15'h2A00 | {8'b00000000, y[2:0], x[3:0]};
            endcase
        end
    endfunction

    // ------------------------------------------------------------------
    // Latched frame state
    // ------------------------------------------------------------------
    reg [13:0] f_x = 14'd0;
    reg [12:0] f_y = 13'd0;
    reg [9:0]  f_zoom = 10'd768;
    reg [1:0]  f_pal = 2'd0;
    reg        f_buf = 1'b0;

    wire [2:0] f_lvl  = (f_zoom[9:7] > 3'd6) ? 3'd6 : f_zoom[9:7];
    wire [3:0] f_frac = f_zoom[6:3];
    wire [4:0] f_step = 5'd16 + {1'b0, f_frac}; // 16..31

    // Patch fetch origin
    reg [9:0] org_x = 10'd0;
    reg [8:0] org_y = 9'd0;
    reg [8:0] fetch_bx = 9'd0;
    reg [5:0] fetch_row = 6'd0;
    reg [5:0] fetch_rem = 6'd0;
    reg [5:0] fetch_col = 6'd0;
    reg [4:0] cur_chunk = 5'd0;
    reg [1:0] z1_rmw_state = 2'd0;
    reg [7:0] z1_add_val = 8'd0;
    reg [9:0] z1_rmw_addr = 10'd0;

    // ------------------------------------------------------------------
    // FSM states
    // ------------------------------------------------------------------
    localparam [3:0]
        S_IDLE       = 4'd0,
        S_FETCH_NEXT = 4'd1,
        S_FETCH_ACK  = 4'd2,
        S_FETCH_WAIT = 4'd3,
        S_PIX_CALC   = 4'd4,
        S_L_ISSUE    = 4'd5,
        S_L_WAIT     = 4'd6,
        S_L_CAP      = 4'd7,
        S_H_ISSUE    = 4'd8,
        S_H_WAIT     = 4'd9,
        S_H_CAP      = 4'd10,
        S_Z0_BLUR    = 4'd11,
        S_Z0_BLUR_W  = 4'd12,
        S_BLEND      = 4'd13,
        S_PIX_NEXT   = 4'd14;

    reg [3:0] state = S_IDLE;
    assign busy = (state != S_IDLE);

    reg [3:0] px = 4'd0;
    reg [2:0] py = 3'd0;

    // Per-pixel coordinates in Q10.4 / Q9.4
    reg signed [15:0] u_L = 16'sd0, v_L = 16'sd0;
    reg signed [15:0] u_H = 16'sd0, v_H = 16'sd0;
    reg [3:0] fx_L = 4'd0, fy_L = 4'd0;
    reg [3:0] fx_H = 4'd0, fy_H = 4'd0;
    reg [1:0] sub = 2'd0;

    // Sampled values
    reg [7:0] s_L0, s_L1, s_L2, s_L3;
    reg [7:0] s_H0, s_H1, s_H2, s_H3;
    reg [23:0] cc0, cc1, cc2, cc3;
    reg [1:0] blur_k = 2'd0;
    reg [7:0] blur_acc = 8'd0;

    // Single shared sequential lerp engine (1 DSP instead of 32!)
    //   lerp_out = lerp_a + (((lerp_b - lerp_a) * lerp_w) >>> 4)
    reg [7:0] lerp_a = 8'd0;
    reg [7:0] lerp_b = 8'd0;
    reg [3:0] lerp_w = 4'd0;
    wire signed [8:0]  lerp_diff = $signed({1'b0, lerp_b}) - $signed({1'b0, lerp_a});
    wire signed [13:0] lerp_prod = lerp_diff * $signed({1'b0, lerp_w});
    wire signed [9:0]  lerp_sum  = $signed({2'b00, lerp_a}) + lerp_prod[13:4];
    wire [7:0]         lerp_res  = lerp_sum[7:0];

    // Blend sequencer registers
    reg [4:0] bstep = 5'd0;
    reg [7:0] tmp_top = 8'd0;
    reg [7:0] val_L_q = 8'd0;
    reg [7:0] val_H_q = 8'd0;
    reg [7:0] r0_q = 8'd0, g0_q = 8'd0, b0_q = 8'd0;
    reg [23:0] hm_q = 24'd0;

    // ------------------------------------------------------------------
    // 3-EBR Palette ROM (4 palettes x 128 boosted levels x 24-bit RGB)
    //   Replaces ~300 LUTs of combinational boost/palette math!
    // ------------------------------------------------------------------
    reg [7:0] pal_r [0:511];
    reg [7:0] pal_g [0:511];
    reg [7:0] pal_b [0:511];
    integer pi, pv;
    reg [23:0] p_rgb;
    initial begin
        for (pi = 0; pi < 4; pi = pi + 1) begin
            for (pv = 0; pv < 128; pv = pv + 1) begin
                p_rgb = heatmap_color({pv[6:0], 1'b0}, pi[1:0]);
                pal_r[{pi[1:0], pv[6:0]}] = p_rgb[23:16];
                pal_g[{pi[1:0], pv[6:0]}] = p_rgb[15:8];
                pal_b[{pi[1:0], pv[6:0]}] = p_rgb[7:0];
            end
        end
    end

    // Shared color lookup (1 cell_color + 3-EBR palette ROM)
    reg        z0_odd_q = 1'b0;
    wire [3:0] z0_cx_nib = z0_odd_q ? p_rdata[7:4] : p_rdata[3:0];
    wire [23:0] cc_lookup = cell_color(z0_cx_nib, f_pal);
    wire [7:0] hm_in = (f_lvl == 3'd0) ? val_H_q :
                       ((f_frac == 4'd0 || f_lvl == 3'd6) ? val_L_q : lerp_res);
    wire [6:0] pal_idx = (hm_in == 8'd1) ? 7'd1 : hm_in[7:1];
    wire [8:0] pal_addr = {f_pal, pal_idx};
    reg  [7:0] pal_rq = 8'd0, pal_gq = 8'd0, pal_bq = 8'd0;
    always @(posedge clk) begin
        pal_rq <= pal_r[pal_addr];
        pal_gq <= pal_g[pal_addr];
        pal_bq <= pal_b[pal_addr];
    end

    // Compute pixel centered offset for current (px, py)
    wire signed [5:0]  px_off = $signed({1'b0, px, 1'b0}) - 6'sd15;
    wire signed [4:0]  py_off = $signed({1'b0, py, 1'b0}) - 5'sd7;
    wire signed [11:0] dx_mul = px_off * $signed({1'b0, f_step});
    wire signed [11:0] dy_mul = py_off * $signed({1'b0, f_step});
    wire signed [15:0] u_L_next = $signed({2'b00, f_x >> f_lvl}) + {{5{dx_mul[11]}}, dx_mul[11:1]} - 16'sd8;
    wire signed [15:0] v_L_next = $signed({3'b000, f_y >> f_lvl}) + {{5{dy_mul[11]}}, dy_mul[11:1]} - 16'sd8;
    wire signed [15:0] u_H_next = (u_L_next - 16'sd8) >>> 1;
    wire signed [15:0] v_H_next = (v_L_next - 16'sd8) >>> 1;

    // PSRAM base & burst chunking (zero-LUT bit concatenation)
    wire [9:0]  bytes_to_end = 10'd512 - {1'b0, fetch_bx};
    wire [5:0]  max_rem = (fetch_rem < 6'd16) ? fetch_rem : 6'd16;
    wire [4:0]  next_chunk = (bytes_to_end < {4'd0, max_rem}) ? bytes_to_end[4:0] : max_rem[4:0];
    wire [8:0]  cur_fetch_y = (org_y + {3'd0, fetch_row} >= WORLD_H[8:0]) ?
                              (org_y + {3'd0, fetch_row} - WORLD_H[8:0]) :
                              (org_y + {3'd0, fetch_row});

    // Safe clamped patch coords (toroidally wrapped mod WORLD_H)
    wire [9:0] z0_cx_raw = (u_L[13:4] - org_x) + {9'd0, sub[0]};
    wire [8:0] z0_cy_mod = (v_L[12:4] >= org_y) ? (v_L[12:4] - org_y)
                                                : (v_L[12:4] + WORLD_H[8:0] - org_y);
    wire [8:0] z0_cy_raw = z0_cy_mod + {8'd0, sub[1]};
    wire [5:0] z0_cx = (z0_cx_raw >= 10'd36) ? (z0_cx_raw[9] ? 6'd0 : 6'd35) : z0_cx_raw[5:0];
    wire [4:0] z0_cy = (z0_cy_raw >= 9'd20)  ? (z0_cy_raw[8] ? 5'd0 : 5'd19) : z0_cy_raw[4:0];

    wire [7:0] l1_org_y = org_y[8:1];
    wire [8:0] l1_rel_x_raw = u_L[12:4] - org_x[9:1] + {8'd0, sub[0]};
    wire [7:0] l1_rel_y_mod = (v_L[11:4] >= l1_org_y) ? (v_L[11:4] - l1_org_y)
                                                      : (v_L[11:4] + WORLD_H[8:1] - l1_org_y);
    wire [7:0] l1_rel_y_raw = l1_rel_y_mod + {7'd0, sub[1]};
    wire [4:0] z1_lx = (l1_rel_x_raw >= 9'd32) ? (l1_rel_x_raw[8] ? 5'd0 : 5'd31) : l1_rel_x_raw[4:0];
    wire [4:0] z1_ly = (l1_rel_y_raw >= 8'd18) ? (l1_rel_y_raw[7] ? 5'd0 : 5'd17) : l1_rel_y_raw[4:0];

    wire [9:0] blur_cx_raw = ({u_H[12:4], 1'b0} - org_x) + {8'd0, sub[0], blur_k[0]};
    wire [8:0] blur_cy_mod = ({v_H[11:4], 1'b0} >= org_y) ? ({v_H[11:4], 1'b0} - org_y)
                                                          : ({v_H[11:4], 1'b0} + WORLD_H[8:0] - org_y);
    wire [8:0] blur_cy_raw = blur_cy_mod + {7'd0, sub[1], blur_k[1]};
    wire [5:0] blur_cx = (blur_cx_raw >= 10'd36) ? (blur_cx_raw[9] ? 6'd0 : 6'd35) : blur_cx_raw[5:0];
    wire [4:0] blur_cy = (blur_cy_raw >= 9'd20)  ? (blur_cy_raw[8] ? 5'd0 : 5'd19) : blur_cy_raw[4:0];

    reg        bl_odd_q = 1'b0;
    wire [3:0] bl_nib = bl_odd_q ? p_rdata[7:4] : p_rdata[3:0];
    wire [4:0] rx_pair_heat = {1'b0, cell_heat(ps_rdata[3:0])} + {1'b0, cell_heat(ps_rdata[7:4])};

    wire [5:0] fetch_row_bytes = (f_lvl == 3'd0) ? 6'd18 : 6'd32;
    wire [5:0] fetch_max_rows  = (f_lvl == 3'd0) ? 6'd20 : 6'd36;

    wire [7:0] spr_x_L = u_L[11:4] + {7'd0, sub[0]};
    wire [6:0] spr_y_L = v_L[10:4] + {6'd0, sub[1]};
    wire [7:0] spr_x_H = u_H[11:4] + {7'd0, sub[0]};
    wire [6:0] spr_y_H = v_H[10:4] + {6'd0, sub[1]};
    wire [2:0] h_lvl = (f_lvl < 3'd6) ? (f_lvl + 3'd1) : 3'd6;

    always @(posedge clk) begin
        wr_en <= 1'b0;
        p_we  <= 1'b0;

        // Background 2-cycle RMW for zoom_level == 1 odd rows during PSRAM read
        if (z1_rmw_state == 2'd1) begin
            z1_rmw_state <= 2'd2;
        end else if (z1_rmw_state == 2'd2) begin
            p_we         <= 1'b1;
            p_waddr      <= z1_rmw_addr;
            p_wdata      <= (p_rdata + z1_add_val) << 2;
            z1_rmw_state <= 2'd0;
        end

        case (state)
            S_IDLE: begin
                if (frame_tick && seeded) begin
                    f_x    <= cam_x;
                    f_y    <= cam_y;
                    f_zoom <= cam_zoom;
                    f_pal  <= palette;
                    f_buf  <= active_buf;
                    px     <= 4'd0;
                    py     <= 3'd0;
                    if (cam_zoom[9:7] < 3'd2) begin
                        if (cam_zoom[9:7] == 3'd0) begin
                            org_x     <= (cam_x[13:4] - 10'd18) & 10'h3FE;
                            org_y     <= (cam_y[12:4] >= 9'd10) ? (cam_y[12:4] - 9'd10)
                                                                : (cam_y[12:4] + WORLD_H[8:0] - 9'd10);
                            fetch_bx  <= (cam_x[13:5] - 9'd9);
                            fetch_rem <= 6'd18;
                        end else begin
                            org_x     <= ((cam_x[13:5] - 9'd16) << 1);
                            org_y     <= (cam_y[12:5] >= 8'd9) ? ({cam_y[12:5] - 8'd9, 1'b0})
                                                               : ({cam_y[12:5] + WORLD_H[8:1] - 8'd9, 1'b0});
                            fetch_bx  <= (cam_x[13:5] - 9'd16);
                            fetch_rem <= 6'd32;
                        end
                        fetch_row    <= 6'd0;
                        fetch_col    <= 6'd0;
                        z1_rmw_state <= 2'd0;
                        state        <= S_FETCH_NEXT;
                    end else begin
                        state <= S_PIX_CALC;
                    end
                end
            end

            // ---------------- Fetch local patch from PSRAM (zoom 0 or 1) ----------------
            S_FETCH_NEXT: begin
                if (fetch_row >= fetch_max_rows) begin
                    px    <= 4'd0;
                    py    <= 3'd0;
                    state <= S_PIX_CALC;
                end else begin
                    cur_chunk <= next_chunk;
                    ps_addr   <= {5'd0, f_buf, cur_fetch_y, fetch_bx};
                    ps_len    <= next_chunk;
                    ps_req    <= 1'b1;
                    state     <= S_FETCH_ACK;
                end
            end

            S_FETCH_ACK: begin
                if (ps_ack) begin
                    ps_req <= 1'b0;
                    state  <= S_FETCH_WAIT;
                end
            end

            S_FETCH_WAIT: begin
                if (ps_rvalid) begin
                    if (f_lvl == 3'd0) begin
                        p_we    <= 1'b1;
                        p_waddr <= {fetch_row[4:0], fetch_col[4:0]};
                        p_wdata <= ps_rdata;
                    end else if (!fetch_row[0]) begin
                        p_we    <= 1'b1;
                        p_waddr <= {fetch_row[5:1], fetch_col[4:0]};
                        p_wdata <= {3'd0, rx_pair_heat};
                    end else begin
                        p_raddr      <= {fetch_row[5:1], fetch_col[4:0]};
                        z1_rmw_addr  <= {fetch_row[5:1], fetch_col[4:0]};
                        z1_add_val   <= {3'd0, rx_pair_heat};
                        z1_rmw_state <= 2'd1;
                    end
                    fetch_col <= fetch_col + 6'd1;
                end
                if (ps_done) begin
                    fetch_bx <= fetch_bx + {4'd0, cur_chunk};
                    if (fetch_rem <= {1'b0, cur_chunk}) begin
                        fetch_row <= fetch_row + 6'd1;
                        fetch_col <= 6'd0;
                        fetch_bx  <= org_x[9:1];
                        fetch_rem <= fetch_row_bytes;
                    end else begin
                        fetch_rem <= fetch_rem - {1'b0, cur_chunk};
                    end
                    state <= S_FETCH_NEXT;
                end
            end

            // ---------------- Compute coordinates for pixel (px, py) ----------------
            S_PIX_CALC: begin
                u_L      <= u_L_next;
                v_L      <= v_L_next;
                u_H      <= u_H_next;
                v_H      <= v_H_next;
                fx_L     <= u_L_next[3:0];
                fy_L     <= v_L_next[3:0];
                fx_H     <= u_H_next[3:0];
                fy_H     <= v_H_next[3:0];
                sub      <= 2'd0;
                blur_k   <= 2'd0;
                blur_acc <= 8'd0;
                bstep    <= 5'd0;
                state    <= S_L_ISSUE;
            end

            // ---------------- Sample 4 neighbors at Level L ----------------
            S_L_ISSUE: begin
                if (f_lvl == 3'd0) begin
                    p_raddr  <= {z0_cy, z0_cx[5:1]};
                    z0_odd_q <= z0_cx[0];
                end else if (f_lvl == 3'd1) begin
                    p_raddr <= {z1_ly, z1_lx};
                end else begin
                    ren_sel_hi <= (f_lvl >= 3'd3);
                    ren_addr   <= spram_mip_addr(f_lvl, spr_x_L, spr_y_L);
                end
                state <= S_L_WAIT;
            end

            S_L_WAIT: begin
                state <= S_L_CAP;
            end

            S_L_CAP: begin
                if (f_lvl == 3'd0) begin
                    // Convert single cell through shared cell_color LUT
                    case (sub)
                        2'd0: cc0 <= cc_lookup;
                        2'd1: cc1 <= cc_lookup;
                        2'd2: cc2 <= cc_lookup;
                        2'd3: cc3 <= cc_lookup;
                    endcase
                end else if (f_lvl == 3'd1) begin
                    case (sub)
                        2'd0: s_L0 <= p_rdata;
                        2'd1: s_L1 <= p_rdata;
                        2'd2: s_L2 <= p_rdata;
                        2'd3: s_L3 <= p_rdata;
                    endcase
                end else begin
                    case (sub)
                        2'd0: s_L0 <= ren_rdata;
                        2'd1: s_L1 <= ren_rdata;
                        2'd2: s_L2 <= ren_rdata;
                        2'd3: s_L3 <= ren_rdata;
                    endcase
                end

                if (sub == 2'd3) begin
                    sub <= 2'd0;
                    if (f_lvl == 3'd0) begin
                        if (f_frac != 4'd0) begin
                            blur_k   <= 2'd0;
                            blur_acc <= 8'd0;
                            state    <= S_Z0_BLUR;
                        end else begin
                            bstep <= 5'd0;
                            state <= S_BLEND;
                        end
                    end else if (f_frac != 4'd0 && f_lvl < 3'd6) begin
                        state <= S_H_ISSUE;
                    end else begin
                        bstep <= 5'd16; // scalar path
                        state <= S_BLEND;
                    end
                end else begin
                    sub   <= sub + 2'd1;
                    state <= S_L_ISSUE;
                end
            end

            // ---------------- Sample 4 neighbors at Level L+1 (SPRAM) ----------------
            S_H_ISSUE: begin
                ren_sel_hi <= (h_lvl >= 3'd3);
                ren_addr   <= spram_mip_addr(h_lvl, spr_x_H, spr_y_H);
                state      <= S_H_WAIT;
            end

            S_H_WAIT: begin
                state <= S_H_CAP;
            end

            S_H_CAP: begin
                case (sub)
                    2'd0: s_H0 <= ren_rdata;
                    2'd1: s_H1 <= ren_rdata;
                    2'd2: s_H2 <= ren_rdata;
                    2'd3: s_H3 <= ren_rdata;
                endcase
                if (sub == 2'd3) begin
                    sub   <= 2'd0;
                    bstep <= 5'd16; // scalar path
                    state <= S_BLEND;
                end else begin
                    sub   <= sub + 2'd1;
                    state <= S_H_ISSUE;
                end
            end

            // ---------------- Zoom-0 Level-1 blur (4 x 2x2 cell heat averages) ----------------
            S_Z0_BLUR: begin
                p_raddr  <= {blur_cy, blur_cx[5:1]};
                bl_odd_q <= blur_cx[0];
                state    <= S_Z0_BLUR_W;
            end

            S_Z0_BLUR_W: begin
                if (blur_k == 2'd3) begin
                    case (sub)
                        2'd0: s_H0 <= (blur_acc + {4'd0, cell_heat(bl_nib)}) << 2;
                        2'd1: s_H1 <= (blur_acc + {4'd0, cell_heat(bl_nib)}) << 2;
                        2'd2: s_H2 <= (blur_acc + {4'd0, cell_heat(bl_nib)}) << 2;
                        2'd3: s_H3 <= (blur_acc + {4'd0, cell_heat(bl_nib)}) << 2;
                    endcase
                    blur_acc <= 8'd0;
                    blur_k   <= 2'd0;
                    if (sub == 2'd3) begin
                        sub   <= 2'd0;
                        bstep <= 5'd0;
                        state <= S_BLEND;
                    end else begin
                        sub   <= sub + 2'd1;
                        state <= S_Z0_BLUR;
                    end
                end else begin
                    blur_acc <= blur_acc + {4'd0, cell_heat(bl_nib)};
                    blur_k   <= blur_k + 2'd1;
                    state    <= S_Z0_BLUR;
                end
            end

            // ---------------- Shared sequential lerp/bilerp/trilinear + palette ----------------
            S_BLEND: begin
                case (bstep)
                    // --- Zoom 0 RGB bilinear (steps 0..8) ---
                    5'd0: begin lerp_a <= cc0[23:16]; lerp_b <= cc1[23:16]; lerp_w <= fx_L; bstep <= 5'd1; end
                    5'd1: begin tmp_top <= lerp_res;  lerp_a <= cc2[23:16]; lerp_b <= cc3[23:16]; lerp_w <= fx_L; bstep <= 5'd2; end
                    5'd2: begin lerp_a <= tmp_top;    lerp_b <= lerp_res;   lerp_w <= fy_L; bstep <= 5'd3; end
                    5'd3: begin r0_q <= lerp_res;     lerp_a <= cc0[15:8];  lerp_b <= cc1[15:8];  lerp_w <= fx_L; bstep <= 5'd4; end
                    5'd4: begin tmp_top <= lerp_res;  lerp_a <= cc2[15:8];  lerp_b <= cc3[15:8];  lerp_w <= fx_L; bstep <= 5'd5; end
                    5'd5: begin lerp_a <= tmp_top;    lerp_b <= lerp_res;   lerp_w <= fy_L; bstep <= 5'd6; end
                    5'd6: begin g0_q <= lerp_res;     lerp_a <= cc0[7:0];   lerp_b <= cc1[7:0];   lerp_w <= fx_L; bstep <= 5'd7; end
                    5'd7: begin tmp_top <= lerp_res;  lerp_a <= cc2[7:0];   lerp_b <= cc3[7:0];   lerp_w <= fx_L; bstep <= 5'd8; end
                    5'd8: begin lerp_a <= tmp_top;    lerp_b <= lerp_res;   lerp_w <= fy_L; bstep <= 5'd9; end
                    5'd9: begin
                        b0_q <= lerp_res;
                        if (f_frac == 4'd0) begin
                            wr_en <= 1'b1;
                            wr_x  <= px;
                            wr_y  <= py;
                            wr_r  <= r0_q;
                            wr_g  <= g0_q;
                            wr_b  <= lerp_res;
                            state <= S_PIX_NEXT;
                        end else begin
                            // Compute scalar L1 heat for crossfade
                            lerp_a <= s_H0; lerp_b <= s_H1; lerp_w <= fx_H;
                            bstep  <= 5'd10;
                        end
                    end
                    5'd10: begin tmp_top <= lerp_res; lerp_a <= s_H2; lerp_b <= s_H3; lerp_w <= fx_H; bstep <= 5'd11; end
                    5'd11: begin lerp_a <= tmp_top;   lerp_b <= lerp_res; lerp_w <= fy_H; bstep <= 5'd12; end
                    5'd12: begin val_H_q <= lerp_res; bstep <= 5'd13; end
                    5'd13: begin bstep <= 5'd14; end // wait 1 cycle for palette ROM
                    5'd14: begin
                        hm_q   <= {pal_rq, pal_gq, pal_bq};
                        lerp_a <= r0_q; lerp_b <= pal_rq; lerp_w <= f_frac;
                        bstep  <= 5'd15;
                    end
                    5'd15: begin
                        wr_r   <= lerp_res;
                        lerp_a <= g0_q; lerp_b <= hm_q[15:8]; lerp_w <= f_frac;
                        bstep  <= 5'd25;
                    end

                    // --- Zoom >= 1 scalar bilinear + trilinear (steps 16..24) ---
                    5'd16: begin lerp_a <= s_L0;    lerp_b <= s_L1;     lerp_w <= fx_L; bstep <= 5'd17; end
                    5'd17: begin tmp_top <= lerp_res; lerp_a <= s_L2;   lerp_b <= s_L3; lerp_w <= fx_L; bstep <= 5'd18; end
                    5'd18: begin lerp_a <= tmp_top; lerp_b <= lerp_res; lerp_w <= fy_L; bstep <= 5'd19; end
                    5'd19: begin
                        val_L_q <= lerp_res;
                        if (f_frac == 4'd0 || f_lvl == 3'd6) begin
                            bstep <= 5'd27; // wait 1 cycle for palette ROM with updated val_L_q
                        end else begin
                            lerp_a <= s_H0; lerp_b <= s_H1; lerp_w <= fx_H;
                            bstep  <= 5'd20;
                        end
                    end
                    5'd27: begin bstep <= 5'd24; end
                    5'd20: begin tmp_top <= lerp_res; lerp_a <= s_H2; lerp_b <= s_H3; lerp_w <= fx_H; bstep <= 5'd21; end
                    5'd21: begin lerp_a <= tmp_top;   lerp_b <= lerp_res; lerp_w <= fy_H; bstep <= 5'd22; end
                    5'd22: begin val_H_q <= lerp_res; bstep <= 5'd23; end
                    5'd23: begin lerp_a <= val_L_q;   lerp_b <= val_H_q;  lerp_w <= f_frac; bstep <= 5'd24; end
                    5'd24: begin
                        // pal_addr was driven by hm_in during step 19/23 -> pal_r/g/bq valid!
                        wr_en <= 1'b1;
                        wr_x  <= px;
                        wr_y  <= py;
                        wr_r  <= pal_rq;
                        wr_g  <= pal_gq;
                        wr_b  <= pal_bq;
                        state <= S_PIX_NEXT;
                    end

                    // Finish Zoom 0 crossfade write (G then B)
                    5'd25: begin
                        wr_g   <= lerp_res;
                        lerp_a <= b0_q; lerp_b <= hm_q[7:0]; lerp_w <= f_frac;
                        bstep  <= 5'd26;
                    end
                    5'd26: begin
                        wr_en <= 1'b1;
                        wr_x  <= px;
                        wr_y  <= py;
                        wr_b  <= lerp_res;
                        state <= S_PIX_NEXT;
                    end

                    default: state <= S_PIX_NEXT;
                endcase
            end

            S_PIX_NEXT: begin
                if (px == 4'd15) begin
                    px <= 4'd0;
                    if (py == 3'd7) begin
                        py    <= 3'd0;
                        state <= S_IDLE;
                    end else begin
                        py    <= py + 3'd1;
                        state <= S_PIX_CALC;
                    end
                end else begin
                    px    <= px + 4'd1;
                    state <= S_PIX_CALC;
                end
            end

            default: state <= S_IDLE;
        endcase
    end

endmodule
