// 16-column 40C3 Phosphor Matrix Rain with rogue anomaly drops.
// Sequential 16-cycle update per frame; synchronous pixel lookup.
module fx_matrix (
    input  wire       clk,
    input  wire       fx_tick,

    // Pixel lookup (1-cycle synchronous)
    input  wire [3:0] px_x,
    input  wire [2:0] px_y,
    output reg  [2:0] mat_val = 3'd0,    // 0 = dark, 1..7 = trail brightness
    output reg        mat_head = 1'b0,
    output reg        mat_anom = 1'b0,
    output reg        busy = 1'b0
);

    // 16-bit Galois LFSR
    reg [15:0] lfsr = 16'h40C3;
    wire lfsr_fb = lfsr[0];
    wire [15:0] lfsr_next = {1'b0, lfsr[15:1]} ^ (lfsr_fb ? 16'hB400 : 16'h0000);

    // Per-column state
    reg [6:0] head_y   [0:15]; // Q4.3 (0..127 -> rows 0..15 wrapped)
    reg [2:0] speed    [0:15]; // 1..4 subpixels per frame
    reg [2:0] tail_len [0:15]; // 4..7 rows
    reg [15:0] anomaly = 16'h1040;

    integer i;
    initial begin
        for (i = 0; i < 16; i = i + 1) begin
            head_y[i]   = (i[6:0] * 7'd19 + 7'd7);
            speed[i]    = 3'd2 + ((i % 3 == 0) ? 3'd0 : (i % 3 == 1) ? 3'd1 : 3'd2);
            tail_len[i] = 3'd5 + (i[1] ? 3'd2 : 3'd0);
        end
    end

    reg [3:0] upd_col = 4'd0;

    always @(posedge clk) begin
        if (busy) begin
            lfsr <= lfsr_next;
            begin : upd_block
                reg [6:0] cur;
                reg [6:0] nxt;
                cur = head_y[upd_col];
                nxt = cur + {4'd0, speed[upd_col]};
                head_y[upd_col] <= nxt;
                // Re-randomize speed/tail/anomaly on wrap
                if (nxt < cur) begin
                    speed[upd_col]    <= 3'd2 + {1'b0, lfsr[1:0]};      // 2..5
                    tail_len[upd_col] <= 3'd4 + {1'b0, lfsr[3:2]};      // 4..7
                    anomaly[upd_col]  <= (lfsr[6:4] == 3'b101);         // ~1/8 anomaly
                end
            end
            if (upd_col == 4'd15) begin
                busy    <= 1'b0;
                upd_col <= 4'd0;
            end else begin
                upd_col <= upd_col + 4'd1;
            end
        end else if (fx_tick) begin
            busy    <= 1'b1;
            upd_col <= 4'd0;
        end
    end

    // Registered pixel lookup (wrapped distance behind drop head)
    reg [3:0] hy;
    reg [3:0] row_dist;
    reg [2:0] tlen;
    always @(posedge clk) begin
        hy       = head_y[px_x][6:3];
        tlen     = tail_len[px_x];
        row_dist = hy - {1'b0, px_y};
        if (row_dist == 4'd0) begin
            mat_val  <= 3'd7;
            mat_head <= 1'b1;
            mat_anom <= anomaly[px_x];
        end else if (row_dist <= {1'b0, tlen}) begin
            mat_val  <= 3'd7 - row_dist[2:0];
            mat_head <= 1'b0;
            mat_anom <= anomaly[px_x];
        end else begin
            mat_val  <= 3'd0;
            mat_head <= 1'b0;
            mat_anom <= 1'b0;
        end
    end

endmodule
