module psram_qpi #(
    parameter integer INIT_WAIT_CYCLES  = 4800, // 200 us at 24 MHz
    parameter integer RESET_WAIT_CYCLES = 480   // 20 us at 24 MHz
) (
    input  wire        clk,

    // Burst interface (valid when ready == 1)
    input  wire        req,
    input  wire        wr,        // 1 = write (0x38), 0 = read (0xEB)
    input  wire [23:0] addr,
    input  wire [4:0]  len,       // 1..16 bytes, must not cross 1 KB boundary
    input  wire [7:0]  wdata,
    output reg         wreq = 1'b0,
    output reg  [7:0]  rdata = 8'd0,
    output reg         rvalid = 1'b0,
    output reg         ready = 1'b0,
    output wire        busy,
    output reg         done = 1'b0,
    output wire        activity,

    // Pad signals (wired to SB_IO in top)
    output reg         spi_clk = 1'b0,
    output reg         spi_csn = 1'b1,
    output reg  [3:0]  sio_out = 4'b1100,
    output reg  [3:0]  sio_oe  = 4'b0000,
    input  wire [3:0]  sio_in
);

    localparam [3:0]
        ST_WAIT_BOOT  = 4'd0,
        ST_EXIT_QPI   = 4'd1,
        ST_RST_EN     = 4'd2,
        ST_RST        = 4'd3,
        ST_WAIT_RST   = 4'd4,
        ST_ENTER_QPI  = 4'd5,
        ST_CS_GAP     = 4'd6,
        ST_IDLE       = 4'd7,
        ST_CMD_ADDR   = 4'd8,
        ST_WDATA      = 4'd9,
        ST_RWAIT      = 4'd10,
        ST_RDATA      = 4'd11;

    reg [3:0]  state = ST_WAIT_BOOT;
    reg [3:0]  next_state = ST_EXIT_QPI;
    reg        spi_phase = 1'b0; // 0 = drive/falling edge, 1 = rising edge
    reg [15:0] wait_cnt = 16'd0;
    reg [3:0]  bit_cnt = 4'd0;
    reg [7:0]  cmd_shift = 8'd0;
    reg [31:0] hdr_shift = 32'd0; // {cmd[7:0], addr[23:0]}
    reg        op_wr = 1'b0;
    reg [4:0]  rem_bytes = 5'd0;
    reg        nibble_lo = 1'b0;
    reg [7:0]  tx_byte = 8'd0;
    reg [3:0]  rx_hi = 4'd0;
    reg        rx_arm = 1'b0;
    reg        burst_done_flag = 1'b0;

    assign busy     = (state != ST_IDLE) || !ready;
    assign activity = !spi_csn;

    always @(posedge clk) begin
        wreq   <= 1'b0;
        rvalid <= 1'b0;
        done   <= 1'b0;

        case (state)
            ST_WAIT_BOOT: begin
                spi_csn   <= 1'b1;
                spi_clk   <= 1'b0;
                sio_oe    <= 4'b0000;
                spi_phase <= 1'b0;
                if (wait_cnt >= INIT_WAIT_CYCLES[15:0] - 16'd1) begin
                    wait_cnt  <= 16'd0;
                    spi_csn   <= 1'b0;
                    cmd_shift <= 8'hF5; // Exit QPI (4-bit)
                    bit_cnt   <= 4'd1;  // 2 nibbles
                    state     <= ST_EXIT_QPI;
                end else begin
                    wait_cnt <= wait_cnt + 16'd1;
                end
            end

            ST_EXIT_QPI: begin
                if (!spi_phase) begin
                    spi_clk   <= 1'b0;
                    sio_oe    <= 4'b1111;
                    sio_out   <= cmd_shift[7:4];
                    spi_phase <= 1'b1;
                end else begin
                    spi_clk   <= 1'b1;
                    spi_phase <= 1'b0;
                    if (bit_cnt == 4'd0) begin
                        next_state <= ST_RST_EN;
                        wait_cnt   <= 16'd0;
                        state      <= ST_CS_GAP;
                    end else begin
                        cmd_shift <= {cmd_shift[3:0], 4'b0000};
                        bit_cnt   <= bit_cnt - 4'd1;
                    end
                end
            end

            ST_RST_EN: begin
                if (!spi_phase) begin
                    spi_clk   <= 1'b0;
                    sio_oe    <= 4'b1101;
                    sio_out   <= {2'b11, 1'b0, cmd_shift[7]};
                    spi_phase <= 1'b1;
                end else begin
                    spi_clk   <= 1'b1;
                    spi_phase <= 1'b0;
                    if (bit_cnt == 4'd0) begin
                        next_state <= ST_RST;
                        wait_cnt   <= 16'd0;
                        state      <= ST_CS_GAP;
                    end else begin
                        cmd_shift <= {cmd_shift[6:0], 1'b0};
                        bit_cnt   <= bit_cnt - 4'd1;
                    end
                end
            end

            ST_RST: begin
                if (!spi_phase) begin
                    spi_clk   <= 1'b0;
                    sio_oe    <= 4'b1101;
                    sio_out   <= {2'b11, 1'b0, cmd_shift[7]};
                    spi_phase <= 1'b1;
                end else begin
                    spi_clk   <= 1'b1;
                    spi_phase <= 1'b0;
                    if (bit_cnt == 4'd0) begin
                        wait_cnt <= 16'd0;
                        state    <= ST_WAIT_RST;
                    end else begin
                        cmd_shift <= {cmd_shift[6:0], 1'b0};
                        bit_cnt   <= bit_cnt - 4'd1;
                    end
                end
            end

            ST_WAIT_RST: begin
                spi_clk   <= 1'b0;
                spi_csn   <= 1'b1;
                sio_oe    <= 4'b0000;
                spi_phase <= 1'b0;
                if (wait_cnt >= RESET_WAIT_CYCLES[15:0] - 16'd1) begin
                    wait_cnt  <= 16'd0;
                    spi_csn   <= 1'b0;
                    cmd_shift <= 8'h35; // Enter QPI (1-bit SPI)
                    bit_cnt   <= 4'd7;
                    state     <= ST_ENTER_QPI;
                end else begin
                    wait_cnt <= wait_cnt + 16'd1;
                end
            end

            ST_ENTER_QPI: begin
                if (!spi_phase) begin
                    spi_clk   <= 1'b0;
                    sio_oe    <= 4'b1101;
                    sio_out   <= {2'b11, 1'b0, cmd_shift[7]};
                    spi_phase <= 1'b1;
                end else begin
                    spi_clk   <= 1'b1;
                    spi_phase <= 1'b0;
                    if (bit_cnt == 4'd0) begin
                        next_state <= ST_IDLE;
                        wait_cnt   <= 16'd0;
                        state      <= ST_CS_GAP;
                    end else begin
                        cmd_shift <= {cmd_shift[6:0], 1'b0};
                        bit_cnt   <= bit_cnt - 4'd1;
                    end
                end
            end

            ST_CS_GAP: begin
                spi_clk   <= 1'b0;
                spi_phase <= 1'b0;
                if (wait_cnt == 16'd0) begin
                    // Keep sio_oe during final falling edge cycle, then release CS
                    wait_cnt <= 16'd1;
                end else begin
                    spi_csn <= 1'b1;
                    sio_oe  <= 4'b0000;
                    if (wait_cnt >= 16'd4) begin
                        wait_cnt <= 16'd0;
                        case (next_state)
                            ST_RST_EN: begin
                                spi_csn   <= 1'b0;
                                cmd_shift <= 8'h66;
                                bit_cnt   <= 4'd7;
                                state     <= ST_RST_EN;
                            end
                            ST_RST: begin
                                spi_csn   <= 1'b0;
                                cmd_shift <= 8'h99;
                                bit_cnt   <= 4'd7;
                                state     <= ST_RST;
                            end
                            default: begin
                                ready <= 1'b1;
                                if (burst_done_flag) begin
                                    done            <= 1'b1;
                                    burst_done_flag <= 1'b0;
                                end
                                state <= ST_IDLE;
                            end
                        endcase
                    end else begin
                        wait_cnt <= wait_cnt + 16'd1;
                    end
                end
            end

            ST_IDLE: begin
                spi_csn   <= 1'b1;
                spi_clk   <= 1'b0;
                sio_oe    <= 4'b0000;
                spi_phase <= 1'b0;
                if (req && ready) begin
                    spi_csn   <= 1'b0;
                    op_wr     <= wr;
                    hdr_shift <= {wr ? 8'h38 : 8'hEB, addr};
                    rem_bytes <= len;
                    bit_cnt   <= 4'd7; // 2 cmd nibbles + 6 addr nibbles = 8 SCK
                    nibble_lo <= 1'b0;
                    if (wr) begin
                        wreq <= 1'b1; // request byte 0 immediately
                    end
                    state <= ST_CMD_ADDR;
                end
            end

            ST_CMD_ADDR: begin
                if (!spi_phase) begin
                    spi_clk   <= 1'b0;
                    sio_oe    <= 4'b1111;
                    sio_out   <= hdr_shift[31:28];
                    spi_phase <= 1'b1;
                end else begin
                    spi_clk   <= 1'b1;
                    spi_phase <= 1'b0;
                    if (bit_cnt == 4'd0) begin
                        nibble_lo <= 1'b0;
                        if (op_wr) begin
                            tx_byte <= wdata;
                            if (rem_bytes > 5'd1) begin
                                wreq <= 1'b1; // request byte 1 ahead
                            end
                            state <= ST_WDATA;
                        end else begin
                            bit_cnt <= 4'd5; // 6 wait cycles for QPI Fast Read 0xEB
                            state   <= ST_RWAIT;
                        end
                    end else begin
                        hdr_shift <= {hdr_shift[27:0], 4'b0000};
                        bit_cnt   <= bit_cnt - 4'd1;
                    end
                end
            end

            ST_WDATA: begin
                if (!spi_phase) begin
                    spi_clk   <= 1'b0;
                    sio_oe    <= 4'b1111;
                    sio_out   <= nibble_lo ? tx_byte[3:0] : tx_byte[7:4];
                    spi_phase <= 1'b1;
                end else begin
                    spi_clk   <= 1'b1;
                    spi_phase <= 1'b0;
                    if (!nibble_lo) begin
                        nibble_lo <= 1'b1;
                    end else begin
                        nibble_lo <= 1'b0;
                        if (rem_bytes == 5'd1) begin
                            rem_bytes       <= 5'd0;
                            burst_done_flag <= 1'b1;
                            next_state      <= ST_IDLE;
                            wait_cnt        <= 16'd0;
                            state           <= ST_CS_GAP;
                        end else begin
                            rem_bytes <= rem_bytes - 5'd1;
                            tx_byte   <= wdata;
                            if (rem_bytes > 5'd2) begin
                                wreq <= 1'b1; // request next byte ahead
                            end
                        end
                    end
                end
            end

            ST_RWAIT: begin
                if (!spi_phase) begin
                    spi_clk   <= 1'b0;
                    sio_oe    <= 4'b0000;
                    spi_phase <= 1'b1;
                end else begin
                    spi_clk   <= 1'b1;
                    spi_phase <= 1'b0;
                    if (bit_cnt == 4'd0) begin
                        nibble_lo <= 1'b0;
                        rx_arm    <= 1'b0;
                        state     <= ST_RDATA;
                    end else begin
                        bit_cnt <= bit_cnt - 4'd1;
                    end
                end
            end

            ST_RDATA: begin
                if (!spi_phase) begin
                    spi_clk   <= 1'b0;
                    sio_oe    <= 4'b0000;
                    spi_phase <= 1'b1;
                    if (rx_arm) begin
                        if (!nibble_lo) begin
                            rx_hi     <= sio_in;
                            nibble_lo <= 1'b1;
                        end else begin
                            rdata     <= {rx_hi, sio_in};
                            rvalid    <= 1'b1;
                            nibble_lo <= 1'b0;
                            if (rem_bytes == 5'd1) begin
                                rem_bytes       <= 5'd0;
                                burst_done_flag <= 1'b1;
                                next_state      <= ST_IDLE;
                                wait_cnt        <= 16'd0;
                                state           <= ST_CS_GAP;
                            end else begin
                                rem_bytes <= rem_bytes - 5'd1;
                            end
                        end
                    end
                end else begin
                    spi_clk   <= 1'b1;
                    spi_phase <= 1'b0;
                    rx_arm    <= 1'b1;
                end
            end

            default: state <= ST_IDLE;
        endcase
    end

endmodule
