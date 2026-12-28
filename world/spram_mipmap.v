module spram_mipmap (
    input  wire        clk,
    input  wire        active_buf, // 0: renderer=A, ca=B | 1: renderer=B, ca=A

    // CA engine read/write port (accesses !active_buf)
    input  wire        ca_sel_hi,  // 0 = Level 2 (32 KB), 1 = Levels 3..6 (32 KB)
    input  wire        ca_we,
    input  wire [14:0] ca_addr,
    input  wire [7:0]  ca_wdata,
    output wire [7:0]  ca_rdata,

    // Renderer read-only port (accesses active_buf)
    input  wire        ren_sel_hi,
    input  wire [14:0] ren_addr,
    output wire [7:0]  ren_rdata
);

    // Bank A signals
    wire [14:0] a_l2_addr = active_buf ? ca_addr  : ren_addr;
    wire [7:0]  a_l2_wdat = ca_wdata;
    wire        a_l2_we   = active_buf ? (ca_we && !ca_sel_hi) : 1'b0;
    wire [15:0] a_l2_dout;

    wire [14:0] a_hi_addr = active_buf ? ca_addr  : ren_addr;
    wire [7:0]  a_hi_wdat = ca_wdata;
    wire        a_hi_we   = active_buf ? (ca_we &&  ca_sel_hi) : 1'b0;
    wire [15:0] a_hi_dout;

    // Bank B signals
    wire [14:0] b_l2_addr = active_buf ? ren_addr : ca_addr;
    wire [7:0]  b_l2_wdat = ca_wdata;
    wire        b_l2_we   = active_buf ? 1'b0 : (ca_we && !ca_sel_hi);
    wire [15:0] b_l2_dout;

    wire [14:0] b_hi_addr = active_buf ? ren_addr : ca_addr;
    wire [7:0]  b_hi_wdat = ca_wdata;
    wire        b_hi_we   = active_buf ? 1'b0 : (ca_we &&  ca_sel_hi);
    wire [15:0] b_hi_dout;

    SB_SPRAM256KA spram_l2_a (
        .ADDRESS(a_l2_addr[14:1]),
        .DATAIN({a_l2_wdat, a_l2_wdat}),
        .MASKWREN(a_l2_addr[0] ? 4'b1100 : 4'b0011),
        .WREN(a_l2_we),
        .CHIPSELECT(1'b1),
        .CLOCK(clk),
        .STANDBY(1'b0),
        .SLEEP(1'b0),
        .POWEROFF(1'b1),
        .DATAOUT(a_l2_dout)
    );

    SB_SPRAM256KA spram_hi_a (
        .ADDRESS(a_hi_addr[14:1]),
        .DATAIN({a_hi_wdat, a_hi_wdat}),
        .MASKWREN(a_hi_addr[0] ? 4'b1100 : 4'b0011),
        .WREN(a_hi_we),
        .CHIPSELECT(1'b1),
        .CLOCK(clk),
        .STANDBY(1'b0),
        .SLEEP(1'b0),
        .POWEROFF(1'b1),
        .DATAOUT(a_hi_dout)
    );

    SB_SPRAM256KA spram_l2_b (
        .ADDRESS(b_l2_addr[14:1]),
        .DATAIN({b_l2_wdat, b_l2_wdat}),
        .MASKWREN(b_l2_addr[0] ? 4'b1100 : 4'b0011),
        .WREN(b_l2_we),
        .CHIPSELECT(1'b1),
        .CLOCK(clk),
        .STANDBY(1'b0),
        .SLEEP(1'b0),
        .POWEROFF(1'b1),
        .DATAOUT(b_l2_dout)
    );

    SB_SPRAM256KA spram_hi_b (
        .ADDRESS(b_hi_addr[14:1]),
        .DATAIN({b_hi_wdat, b_hi_wdat}),
        .MASKWREN(b_hi_addr[0] ? 4'b1100 : 4'b0011),
        .WREN(b_hi_we),
        .CHIPSELECT(1'b1),
        .CLOCK(clk),
        .STANDBY(1'b0),
        .SLEEP(1'b0),
        .POWEROFF(1'b1),
        .DATAOUT(b_hi_dout)
    );

    // Register byte lane and bank select to align with 1-cycle SPRAM read latency
    reg ca_byte_q = 1'b0;
    reg ca_hi_q   = 1'b0;
    reg ren_byte_q = 1'b0;
    reg ren_hi_q   = 1'b0;
    reg active_q   = 1'b0;

    always @(posedge clk) begin
        ca_byte_q  <= ca_addr[0];
        ca_hi_q    <= ca_sel_hi;
        ren_byte_q <= ren_addr[0];
        ren_hi_q   <= ren_sel_hi;
        active_q   <= active_buf;
    end

    wire [15:0] ca_word  = active_q ? (ca_hi_q  ? a_hi_dout : a_l2_dout)
                                    : (ca_hi_q  ? b_hi_dout : b_l2_dout);
    wire [15:0] ren_word = active_q ? (ren_hi_q ? b_hi_dout : b_l2_dout)
                                    : (ren_hi_q ? a_hi_dout : a_l2_dout);

    assign ca_rdata  = ca_byte_q  ? ca_word[15:8]  : ca_word[7:0];
    assign ren_rdata = ren_byte_q ? ren_word[15:8] : ren_word[7:0];

endmodule
