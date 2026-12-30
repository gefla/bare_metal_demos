// EBR-backed synchronous ROM assets for the 40C3 badge showpiece.
// Strict registered reads (no reset on data outputs) ensure clean
// SB_RAM40_4K inference in Yosys synth_ice40.
module rom_assets (
    input  wire        clk,

    // Sine LUT: 256 x 8-bit unsigned (0..255)
    input  wire [7:0]  sine_addr,
    output reg  [7:0]  sine_data,

    // 40C3 Palette LUT: 8 banks x 64 entries = 512 x 24-bit RGB
    //   addr = {bank[2:0], idx[5:0]}
    input  wire [8:0]  pal_addr,
    output reg  [23:0] pal_rgb,

    // Proportional 5x7(+descender) Font ROM: 1024 x 8-bit
    //   addr = {ascii_minus_0x20[6:0], col[2:0]}
    input  wire [9:0]  font_addr,
    output reg  [7:0]  font_data,

    // Marquee Text ROM: 256 x 8-bit (3 passes at offsets 0, 64, 128)
    input  wire [7:0]  text_addr,
    output reg  [7:0]  text_data,

    // Sprite ROM: 256 x 8-bit (0..127: 40C3 logo, 128..255: Fairydust rocket)
    input  wire [7:0]  sprite_addr,
    output reg  [7:0]  sprite_data
);

    reg [7:0]  sine_mem   [0:255];
    reg [15:0] pal_rg_mem [0:511];
    reg [7:0]  pal_b_mem  [0:511];
    reg [7:0]  font_mem   [0:1023];
    reg [7:0]  text_mem   [0:255];
    reg [7:0]  sprite_mem [0:255];

    initial begin
        $readmemh("sine_lut.hex",   sine_mem);
        $readmemh("palette_rg.hex", pal_rg_mem);
        $readmemh("palette_b.hex",  pal_b_mem);
        $readmemh("font_rom.hex",   font_mem);
        $readmemh("text_rom.hex",   text_mem);
        $readmemh("sprite_rom.hex", sprite_mem);
    end

    reg [15:0] pal_rg_q;
    reg [7:0]  pal_b_q;

    always @(posedge clk) begin
        sine_data   <= sine_mem[sine_addr];
        pal_rg_q    <= pal_rg_mem[pal_addr];
        pal_b_q     <= pal_b_mem[pal_addr];
        font_data   <= font_mem[font_addr];
        text_data   <= text_mem[text_addr];
        sprite_data <= sprite_mem[sprite_addr];
    end

    always @(*) begin
        pal_rgb = {pal_rg_q, pal_b_q};
    end

endmodule
