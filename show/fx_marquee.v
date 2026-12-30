// Scrolling proportional 5x7(+descender) marquee engine with icon highlight.
// Maintains a 16-column shift buffer (col_bits[0..15]) and fetches glyphs
// sequentially from text_rom and font_rom.
module fx_marquee #(
    parameter integer SCROLL_DIV = 3 // 20 px/sec at 60 Hz
) (
    input  wire       clk,
    input  wire       fx_tick,
    input  wire       active,
    input  wire [1:0] pass_sel,
    input  wire       restart,

    // ROM ports
    output reg  [7:0] text_addr = 8'd0,
    input  wire [7:0] text_data,
    output reg  [9:0] font_addr = 10'd0,
    input  wire [7:0] font_data,

    // Pixel read interface (combinational from 16-col shift buffer)
    input  wire [3:0] px_x,
    input  wire [2:0] px_y,
    output wire       marquee_px,
    output wire       marquee_icon,

    output reg        busy = 1'b0,
    output reg        pass_done = 1'b0
);

    reg [7:0]  col_bits [0:15];
    reg [15:0] col_icon = 16'd0;

    integer ci;
    initial begin
        for (ci = 0; ci < 16; ci = ci + 1) col_bits[ci] = 8'd0;
    end

    assign marquee_px   = col_bits[px_x][px_y];
    assign marquee_icon = col_icon[px_x];

    localparam [3:0] ST_IDLE       = 4'd0;
    localparam [3:0] ST_TEXT_WAIT  = 4'd1;
    localparam [3:0] ST_TEXT_READ  = 4'd2;
    localparam [3:0] ST_META_WAIT  = 4'd3;
    localparam [3:0] ST_META_READ  = 4'd4;
    localparam [3:0] ST_COL_WAIT   = 4'd5;
    localparam [3:0] ST_COL_SHIFT  = 4'd6;
    localparam [3:0] ST_SHIFT_BLK  = 4'd7;

    reg [3:0] state = ST_IDLE;
    reg [3:0] scroll_cnt = 4'd0;
    reg [5:0] char_idx = 6'd0;
    reg [6:0] ascii_off = 7'd0;
    reg [2:0] glyph_w = 3'd0;
    reg [2:0] glyph_col = 3'd0;
    reg       glyph_is_icon = 1'b0;
    reg       in_gap = 1'b0;
    reg       in_trail = 1'b0;
    reg [4:0] trail_cnt = 5'd0;
    reg       need_char = 1'b1;

    task automatic shift_in_col(input [7:0] bits, input icon_bit);
        integer k;
        begin
            for (k = 0; k < 15; k = k + 1) begin
                col_bits[k] <= col_bits[k + 1];
            end
            col_bits[15] <= bits;
            col_icon     <= {col_icon[14:0], icon_bit};
        end
    endtask

    always @(posedge clk) begin
        pass_done <= 1'b0;

        if (restart) begin
            for (ci = 0; ci < 16; ci = ci + 1) col_bits[ci] <= 8'd0;
            col_icon      <= 16'd0;
            scroll_cnt    <= 4'd0;
            char_idx      <= 6'd0;
            glyph_w       <= 3'd0;
            glyph_col     <= 3'd0;
            glyph_is_icon <= 1'b0;
            in_gap        <= 1'b0;
            in_trail      <= 1'b0;
            trail_cnt     <= 5'd0;
            need_char     <= 1'b1;
            busy          <= 1'b0;
            state         <= ST_IDLE;
        end else begin
            case (state)
                ST_IDLE: begin
                    busy <= 1'b0;
                    if (fx_tick && active) begin
                        if (scroll_cnt + 4'd1 >= SCROLL_DIV[3:0]) begin
                            scroll_cnt <= 4'd0;
                            busy       <= 1'b1;
                            if (in_trail) begin
                                state <= ST_SHIFT_BLK;
                            end else if (in_gap) begin
                                state <= ST_SHIFT_BLK;
                            end else if (need_char) begin
                                text_addr <= {pass_sel, char_idx};
                                state     <= ST_TEXT_WAIT;
                            end else begin
                                font_addr <= {ascii_off, glyph_col};
                                state     <= ST_COL_WAIT;
                            end
                        end else begin
                            scroll_cnt <= scroll_cnt + 4'd1;
                        end
                    end
                end

                ST_TEXT_WAIT: state <= ST_TEXT_READ;

                ST_TEXT_READ: begin
                    // Bit 7 is the valid-character flag (0x00 = end-of-string).
                    // Consuming bit 7 also keeps text_mem 8 bits wide in Yosys.
                    if (!text_data[7]) begin
                        in_trail  <= 1'b1;
                        trail_cnt <= 5'd16;
                        need_char <= 1'b0;
                        state     <= ST_SHIFT_BLK;
                    end else begin : decode_char
                        reg [6:0] off;
                        off = (text_data[6:0] >= 7'h20) ? (text_data[6:0] - 7'h20) : 7'd0;
                        ascii_off <= off;
                        font_addr <= {off, 3'd5};
                        char_idx  <= char_idx + 6'd1;
                        state     <= ST_META_WAIT;
                    end
                end

                ST_META_WAIT: state <= ST_META_READ;

                ST_META_READ: begin
                    glyph_w       <= (font_data[2:0] == 3'd0) ? 3'd3 : font_data[2:0];
                    glyph_is_icon <= font_data[7];
                    glyph_col     <= 3'd0;
                    need_char     <= 1'b0;
                    font_addr     <= {ascii_off, 3'd0};
                    state         <= ST_COL_WAIT;
                end

                ST_COL_WAIT: state <= ST_COL_SHIFT;

                ST_COL_SHIFT: begin
                    shift_in_col(font_data, glyph_is_icon);
                    if (glyph_col + 3'd1 >= glyph_w) begin
                        in_gap    <= 1'b1;
                        glyph_col <= 3'd0;
                    end else begin
                        glyph_col <= glyph_col + 3'd1;
                    end
                    busy  <= 1'b0;
                    state <= ST_IDLE;
                end

                ST_SHIFT_BLK: begin
                    shift_in_col(8'd0, 1'b0);
                    if (in_gap) begin
                        in_gap    <= 1'b0;
                        need_char <= 1'b1;
                    end else if (in_trail) begin
                        if (trail_cnt <= 5'd1) begin
                            in_trail  <= 1'b0;
                            trail_cnt <= 5'd0;
                            char_idx  <= 6'd0;
                            need_char <= 1'b1;
                            pass_done <= 1'b1;
                        end else begin
                            trail_cnt <= trail_cnt - 5'd1;
                        end
                    end
                    busy  <= 1'b0;
                    state <= ST_IDLE;
                end

                default: state <= ST_IDLE;
            endcase
        end
    end

endmodule
