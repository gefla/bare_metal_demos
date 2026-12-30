// 16-band synthetic 128 BPM Congress beat spectrum analyzer
// with smooth bar decay and gravity-falling peak-hold caps.
// 2-stage pipelined per-column update for crisp timing (>35 MHz on iCE40UP5K).
module fx_spectrum (
    input  wire        clk,
    input  wire        fx_tick,
    input  wire        beat_pulse,
    input  wire [15:0] global_frame,

    input  wire [3:0]  px_x,
    output reg  [5:0]  spec_bar_h = 6'd0,
    output reg  [5:0]  spec_peak_h = 6'd0,
    output reg         busy = 1'b0
);

    reg [5:0] bar_h     [0:15];
    reg [5:0] peak_h    [0:15];
    reg [3:0] peak_hold [0:15];

    integer i;
    initial begin
        for (i = 0; i < 16; i = i + 1) begin
            bar_h[i]     = 6'd16 + (i[4:0] * 5'd3);
            peak_h[i]    = bar_h[i] + 6'd4;
            peak_hold[i] = 4'd8;
        end
    end

    reg [15:0] lfsr = 16'hBEEF;
    wire [15:0] lfsr_next = {1'b0, lfsr[15:1]} ^ (lfsr[0] ? 16'hB400 : 16'h0000);

    reg [3:0] beat_step = 4'd0;
    reg [3:0] upd_col = 4'd0;
    reg       stage_wr = 1'b0; // 0: read & compute tgt, 1: update & write back
    reg       kick_lat = 1'b0;
    reg       half_lat = 1'b0;
    reg [4:0] sub_cnt = 5'd0;

    // Pipeline registers between stage 0 and stage 1
    reg [5:0] cur_bar_q = 6'd0;
    reg [5:0] cur_peak_q = 6'd0;
    reg [3:0] cur_hold_q = 4'd0;
    reg [5:0] tgt_q = 6'd0;

    // Bouncing arpeggio center across bands 6..12
    wire [2:0] arp_phase = global_frame[6:4];
    wire [3:0] arp_band  = arp_phase[2] ? (4'd13 - {1'b0, arp_phase[1:0]}) :
                                          (4'd6  + {1'b0, arp_phase[1:0]});

    wire [3:0] diff_arp = (upd_col > arp_band) ? (upd_col - arp_band) : (arp_band - upd_col);

    always @(posedge clk) begin
        if (busy) begin
            if (!stage_wr) begin
                // Stage 0: latch array reads & compute target amplitude
                lfsr       <= lfsr_next;
                cur_bar_q  <= bar_h[upd_col];
                cur_peak_q <= peak_h[upd_col];
                cur_hold_q <= peak_hold[upd_col];

                if (upd_col <= 4'd3 && kick_lat) begin
                    tgt_q <= 6'd60 - {upd_col, 2'b00} - {4'd0, lfsr[1:0]};
                end else if (upd_col >= 4'd3 && upd_col <= 4'd6) begin
                    if (beat_step[1:0] == 2'd1 || beat_step[1:0] == 2'd3)
                        tgt_q <= 6'd46 - {upd_col - 4'd3, 2'b00} + {3'd0, lfsr[2:0]};
                    else if (half_lat)
                        tgt_q <= 6'd38 + {3'd0, lfsr[2:0]};
                    else
                        tgt_q <= 6'd6;
                end else if (upd_col >= 4'd6 && upd_col <= 4'd12) begin
                    if (diff_arp == 4'd0)      tgt_q <= 6'd52 + {3'd0, lfsr[2:0]};
                    else if (diff_arp == 4'd1) tgt_q <= 6'd36 + {3'd0, lfsr[2:0]};
                    else if (diff_arp == 4'd2) tgt_q <= 6'd20 + {3'd0, lfsr[2:0]};
                    else                       tgt_q <= 6'd4;
                end else begin
                    if (half_lat || (beat_step[0] && lfsr[3]))
                        tgt_q <= 6'd32 + {1'b0, lfsr[4:0]};
                    else
                        tgt_q <= 6'd12 + {2'b00, lfsr[3:0]};
                end

                stage_wr <= 1'b1;
            end else begin : wr_blk
                // Stage 1: attack/decay & peak-hold gravity using registered operands
                reg [5:0] nxt;
                if (tgt_q > cur_bar_q)
                    nxt = tgt_q;
                else if (cur_bar_q >= 6'd3)
                    nxt = cur_bar_q - 6'd2;
                else
                    nxt = 6'd0;

                bar_h[upd_col] <= nxt;

                if (nxt >= cur_peak_q) begin
                    peak_h[upd_col]    <= nxt;
                    peak_hold[upd_col] <= 4'd10;
                end else if (cur_hold_q != 4'd0) begin
                    peak_hold[upd_col] <= cur_hold_q - 4'd1;
                end else if (cur_peak_q >= 6'd2) begin
                    peak_h[upd_col] <= cur_peak_q - 6'd1;
                end else begin
                    peak_h[upd_col] <= 6'd0;
                end

                stage_wr <= 1'b0;
                if (upd_col == 4'd15) begin
                    busy     <= 1'b0;
                    upd_col  <= 4'd0;
                    kick_lat <= 1'b0;
                    half_lat <= 1'b0;
                end else begin
                    upd_col <= upd_col + 4'd1;
                end
            end
        end else if (fx_tick) begin
            busy     <= 1'b1;
            upd_col  <= 4'd0;
            stage_wr <= 1'b0;
            if (beat_pulse) begin
                beat_step <= beat_step + 4'd1;
                kick_lat  <= 1'b1;
                sub_cnt   <= 5'd0;
            end else begin
                sub_cnt <= sub_cnt + 5'd1;
                if (sub_cnt == 5'd13) half_lat <= 1'b1;
            end
        end
    end

    always @(posedge clk) begin
        spec_bar_h  <= bar_h[px_x];
        spec_peak_h <= peak_h[px_x];
    end

endmodule
