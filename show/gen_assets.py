#!/usr/bin/env python3
"""Deterministic ROM asset generator for the 40C3 'Model Citizens' badge show.

Outputs (in the same directory as this script):
  - sine_lut.hex     : 256 x 8-bit unsigned sine LUT (0..255)
  - palette_rg.hex   : 512 x 16-bit {R, G} gamma-corrected 40C3 palettes (8 banks x 64)
  - palette_b.hex    : 512 x 8-bit  B      gamma-corrected 40C3 palettes (8 banks x 64)
  - font_rom.hex     : 1024 x 8-bit proportional 5x7(+descender) font (ASCII 0x20..0x7F)
  - text_rom.hex     : 256 x 8-bit  3 null-terminated marquee passes at offsets 0, 64, 128
  - sprite_rom.hex   : 256 x 8-bit  16x8 color-index sprites (0..127: 40C3, 128..255: rocket)
"""

import math
import os

OUT_DIR = os.path.dirname(os.path.abspath(__file__))

# ------------------------------------------------------------------
# Official 40C3 ("Model Citizens", Dec 2026) sRGB Palette
# ------------------------------------------------------------------
C_BLACK   = (0x00, 0x00, 0x00)
C_DARK    = (0x03, 0x12, 0x02)  # #031202
C_NEUTRAL = (0xDF, 0xEE, 0xD5)  # #DFEED5
C_PRIMARY = (0x75, 0xB5, 0x4B)  # #75B54B
C_TEAL    = (0x13, 0xAE, 0xA3)  # #13AEA3
C_PERI    = (0x99, 0x9F, 0xCD)  # #999FCD
C_LILAC   = (0xB7, 0x8F, 0xBF)  # #B78FBF
C_MAGENTA = (0xEB, 0x5D, 0x9D)  # #EB5D9D
C_CORAL   = (0xEB, 0x6F, 0x83)  # #EB6F83
C_ORANGE  = (0xF2, 0x89, 0x31)  # #F28931
C_AMBER   = (0xFA, 0xB9, 0x3E)  # #FAB93E
C_SAGE    = (0x7E, 0xAE, 0x83)  # #7EAE83
C_MOSS    = (0x3B, 0x58, 0x31)  # #3B5831
C_STONE   = (0xB6, 0x9D, 0x93)  # #B69D93
C_UMBER   = (0x58, 0x47, 0x44)  # #584744


def gamma_ch(v):
    """Apply gamma 2.0 for linear SK9822 LED PWM; preserve dark non-zero tones."""
    val = int(round((max(0.0, min(255.0, v)) / 255.0) ** 2.0 * 255.0))
    if v >= 16 and val < 1:
        val = 1
    return max(0, min(255, val))


def lerp_stops(stops, n=64):
    """Piecewise-linear interpolation over [(pos 0..1, (r,g,b)), ...]."""
    out = []
    for i in range(n):
        t = i / float(n)
        for j in range(len(stops) - 1):
            p0, c0 = stops[j]
            p1, c1 = stops[j + 1]
            if p0 <= t <= p1 or j == len(stops) - 2:
                span = (p1 - p0) if (p1 > p0) else 1.0
                f = max(0.0, min(1.0, (t - p0) / span))
                r = c0[0] + (c1[0] - c0[0]) * f
                g = c0[1] + (c1[1] - c0[1]) * f
                b = c0[2] + (c1[2] - c0[2]) * f
                out.append((gamma_ch(r), gamma_ch(g), gamma_ch(b)))
                break
    return out


def lerp_ramp(stops, n=64):
    """Non-periodic thermal ramp covering t in [0.0, 1.0] inclusive."""
    out = []
    for i in range(n):
        t = i / float(n - 1)
        for j in range(len(stops) - 1):
            p0, c0 = stops[j]
            p1, c1 = stops[j + 1]
            if p0 <= t <= p1 or j == len(stops) - 2:
                span = (p1 - p0) if (p1 > p0) else 1.0
                f = max(0.0, min(1.0, (t - p0) / span))
                r = c0[0] + (c1[0] - c0[0]) * f
                g = c0[1] + (c1[1] - c0[1]) * f
                b = c0[2] + (c1[2] - c0[2]) * f
                out.append((gamma_ch(r), gamma_ch(g), gamma_ch(b)))
                break
    # Ensure exact pure black at index 0 for clean fire/spectrum voids
    out[0] = (0, 0, 0)
    return out


def write_hex(filename, values, width_hex):
    path = os.path.join(OUT_DIR, filename)
    fmt = f"{{:0{width_hex}X}}\n"
    with open(path, "w", encoding="ascii") as f:
        for v in values:
            f.write(fmt.format(v))


def gen_sine():
    vals = []
    for i in range(256):
        s = 127.5 + 127.5 * math.sin(2.0 * math.pi * i / 256.0)
        vals.append(max(0, min(255, int(round(s)))))
    write_hex("sine_lut.hex", vals, 2)


def gen_palettes():
    # Cyclic moods (banks 0..3) for Plasma, Tunnel, Marquee chromatic wave
    bank0 = lerp_stops([
        (0.00, C_DARK),
        (0.10, C_MOSS),
        (0.22, C_TEAL),
        (0.35, C_PRIMARY),
        (0.47, C_AMBER),
        (0.58, C_ORANGE),
        (0.70, C_MAGENTA),
        (0.81, C_LILAC),
        (0.90, C_PERI),
        (0.96, C_TEAL),
        (1.00, C_DARK),
    ])
    bank1 = lerp_stops([
        (0.00, C_DARK),
        (0.14, C_MOSS),
        (0.28, C_SAGE),
        (0.42, C_PRIMARY),
        (0.55, C_NEUTRAL),
        (0.68, C_TEAL),
        (0.82, C_PRIMARY),
        (0.92, C_MOSS),
        (1.00, C_DARK),
    ])
    bank2 = lerp_stops([
        (0.00, C_DARK),
        (0.16, C_TEAL),
        (0.30, C_PERI),
        (0.44, C_LILAC),
        (0.58, C_MAGENTA),
        (0.70, C_NEUTRAL),
        (0.82, C_CORAL),
        (0.92, C_PERI),
        (1.00, C_DARK),
    ])
    bank3 = lerp_stops([
        (0.00, C_DARK),
        (0.14, C_UMBER),
        (0.28, C_MAGENTA),
        (0.42, C_CORAL),
        (0.56, C_ORANGE),
        (0.70, C_AMBER),
        (0.82, C_NEUTRAL),
        (0.92, C_ORANGE),
        (1.00, C_DARK),
    ])

    # Thermal/intensity ramps (banks 4..7) for Fire, Spectrum, Matrix
    bank4 = lerp_ramp([
        (0.00, C_BLACK),
        (0.08, C_DARK),
        (0.20, C_MOSS),
        (0.34, C_LILAC),
        (0.48, C_MAGENTA),
        (0.62, C_CORAL),
        (0.76, C_ORANGE),
        (0.89, C_AMBER),
        (1.00, C_NEUTRAL),
    ])
    bank5 = lerp_ramp([
        (0.00, C_BLACK),
        (0.10, C_DARK),
        (0.26, C_MOSS),
        (0.48, C_PRIMARY),
        (0.70, C_TEAL),
        (0.86, C_SAGE),
        (1.00, C_NEUTRAL),
    ])
    bank6 = lerp_ramp([
        (0.00, C_BLACK),
        (0.16, C_TEAL),
        (0.38, C_PERI),
        (0.58, C_LILAC),
        (0.80, C_MAGENTA),
        (1.00, C_NEUTRAL),
    ])
    bank7 = lerp_ramp([
        (0.00, C_BLACK),
        (0.16, C_UMBER),
        (0.36, C_CORAL),
        (0.58, C_ORANGE),
        (0.80, C_AMBER),
        (1.00, C_NEUTRAL),
    ])

    all_colors = bank0 + bank1 + bank2 + bank3 + bank4 + bank5 + bank6 + bank7
    assert len(all_colors) == 512
    rg = [(r << 8) | g for (r, g, b) in all_colors]
    b_vals = [b for (r, g, b) in all_colors]
    write_hex("palette_rg.hex", rg, 4)
    write_hex("palette_b.hex", b_vals, 2)


# ------------------------------------------------------------------
# Crisp Proportional 5x7(+row7 descender) Pixel Font
#   Row strings: '#' = lit, '.' = dark. Up to 8 rows (row 7 = descender).
# ------------------------------------------------------------------
GLYPHS = {
    " ": [
        "...",
        "...",
        "...",
        "...",
        "...",
        "...",
        "...",
    ],
    "!": [
        "#",
        "#",
        "#",
        "#",
        "#",
        ".",
        "#",
    ],
    # '*' is the iconic 5x5 Hacker Glider (flagged as icon via width bit 7)
    "*": [
        ".....",
        "..#..",
        "...#.",
        ".###.",
        ".....",
        ".....",
        ".....",
    ],
    "-": [
        "...",
        "...",
        "...",
        "###",
        "...",
        "...",
        "...",
    ],
    ".": [
        ".",
        ".",
        ".",
        ".",
        ".",
        ".",
        "#",
    ],
    ":": [
        ".",
        ".",
        "#",
        ".",
        ".",
        ".",
        "#",
    ],
    "0": [
        ".##.",
        "#..#",
        "#.##",
        "##.#",
        "#..#",
        "#..#",
        ".##.",
    ],
    "1": [
        ".#.",
        "##.",
        ".#.",
        ".#.",
        ".#.",
        ".#.",
        "###",
    ],
    "2": [
        ".##.",
        "#..#",
        "...#",
        "..#.",
        ".#..",
        "#...",
        "####",
    ],
    "3": [
        "###.",
        "...#",
        "...#",
        ".##.",
        "...#",
        "...#",
        "###.",
    ],
    "4": [
        "..#.",
        ".##.",
        "#.#.",
        "#.#.",
        "####",
        "..#.",
        "..#.",
    ],
    "5": [
        "####",
        "#...",
        "###.",
        "...#",
        "...#",
        "#..#",
        ".##.",
    ],
    "6": [
        ".##.",
        "#...",
        "###.",
        "#..#",
        "#..#",
        "#..#",
        ".##.",
    ],
    "7": [
        "####",
        "...#",
        "..#.",
        ".#..",
        ".#..",
        ".#..",
        ".#..",
    ],
    "8": [
        ".##.",
        "#..#",
        "#..#",
        ".##.",
        "#..#",
        "#..#",
        ".##.",
    ],
    "9": [
        ".##.",
        "#..#",
        "#..#",
        ".###",
        "...#",
        "...#",
        ".##.",
    ],
    "A": [
        ".##.",
        "#..#",
        "#..#",
        "####",
        "#..#",
        "#..#",
        "#..#",
    ],
    "B": [
        "###.",
        "#..#",
        "#..#",
        "###.",
        "#..#",
        "#..#",
        "###.",
    ],
    "C": [
        ".###",
        "#...",
        "#...",
        "#...",
        "#...",
        "#...",
        ".###",
    ],
    "D": [
        "###.",
        "#..#",
        "#..#",
        "#..#",
        "#..#",
        "#..#",
        "###.",
    ],
    "E": [
        "####",
        "#...",
        "#...",
        "###.",
        "#...",
        "#...",
        "####",
    ],
    "F": [
        "####",
        "#...",
        "#...",
        "###.",
        "#...",
        "#...",
        "#...",
    ],
    "G": [
        ".###",
        "#...",
        "#...",
        "#.##",
        "#..#",
        "#..#",
        ".###",
    ],
    "H": [
        "#..#",
        "#..#",
        "#..#",
        "####",
        "#..#",
        "#..#",
        "#..#",
    ],
    "I": [
        "###",
        ".#.",
        ".#.",
        ".#.",
        ".#.",
        ".#.",
        "###",
    ],
    "J": [
        "..##",
        "...#",
        "...#",
        "...#",
        "#..#",
        "#..#",
        ".##.",
    ],
    "K": [
        "#..#",
        "#.#.",
        "##..",
        "#.#.",
        "#..#",
        "#..#",
        "#..#",
    ],
    "L": [
        "#...",
        "#...",
        "#...",
        "#...",
        "#...",
        "#...",
        "####",
    ],
    "M": [
        "#...#",
        "##.##",
        "#.#.#",
        "#...#",
        "#...#",
        "#...#",
        "#...#",
    ],
    "N": [
        "#..#",
        "##.#",
        "##.#",
        "#.##",
        "#.##",
        "#..#",
        "#..#",
    ],
    "O": [
        ".##.",
        "#..#",
        "#..#",
        "#..#",
        "#..#",
        "#..#",
        ".##.",
    ],
    "P": [
        "###.",
        "#..#",
        "#..#",
        "###.",
        "#...",
        "#...",
        "#...",
    ],
    "Q": [
        ".##.",
        "#..#",
        "#..#",
        "#..#",
        "#.##",
        "#..#",
        ".###",
    ],
    "R": [
        "###.",
        "#..#",
        "#..#",
        "###.",
        "#.#.",
        "#..#",
        "#..#",
    ],
    "S": [
        ".###",
        "#...",
        "#...",
        ".##.",
        "...#",
        "...#",
        "###.",
    ],
    "T": [
        "#####",
        "..#..",
        "..#..",
        "..#..",
        "..#..",
        "..#..",
        "..#..",
    ],
    "U": [
        "#..#",
        "#..#",
        "#..#",
        "#..#",
        "#..#",
        "#..#",
        ".##.",
    ],
    "V": [
        "#...#",
        "#...#",
        "#...#",
        "#...#",
        ".#.#.",
        ".#.#.",
        "..#..",
    ],
    "W": [
        "#...#",
        "#...#",
        "#...#",
        "#...#",
        "#.#.#",
        "##.##",
        "#...#",
    ],
    "X": [
        "#..#",
        "#..#",
        ".##.",
        ".##.",
        ".##.",
        "#..#",
        "#..#",
    ],
    "Y": [
        "#...#",
        "#...#",
        ".#.#.",
        "..#..",
        "..#..",
        "..#..",
        "..#..",
    ],
    "Z": [
        "####",
        "...#",
        "..#.",
        ".#..",
        "#...",
        "#...",
        "####",
    ],
    "a": [
        "....",
        "....",
        ".##.",
        "...#",
        ".###",
        "#..#",
        ".###",
    ],
    "b": [
        "#...",
        "#...",
        "###.",
        "#..#",
        "#..#",
        "#..#",
        "###.",
    ],
    "c": [
        "...",
        "...",
        ".##",
        "#..",
        "#..",
        "#..",
        ".##",
    ],
    "d": [
        "...#",
        "...#",
        ".###",
        "#..#",
        "#..#",
        "#..#",
        ".###",
    ],
    "e": [
        "....",
        "....",
        ".##.",
        "#..#",
        "####",
        "#...",
        ".###",
    ],
    "f": [
        ".##",
        "#..",
        "###",
        "#..",
        "#..",
        "#..",
        "#..",
    ],
    "g": [
        "....",
        "....",
        ".###",
        "#..#",
        "#..#",
        ".###",
        "...#",
        ".##.",
    ],
    "h": [
        "#...",
        "#...",
        "###.",
        "#..#",
        "#..#",
        "#..#",
        "#..#",
    ],
    "i": [
        "#",
        ".",
        "#",
        "#",
        "#",
        "#",
        "#",
    ],
    "k": [
        "#...",
        "#...",
        "#..#",
        "#.#.",
        "##..",
        "#.#.",
        "#..#",
    ],
    "l": [
        "#.",
        "#.",
        "#.",
        "#.",
        "#.",
        "#.",
        ".#",
    ],
    "n": [
        "....",
        "....",
        "###.",
        "#..#",
        "#..#",
        "#..#",
        "#..#",
    ],
    "o": [
        "....",
        "....",
        ".##.",
        "#..#",
        "#..#",
        "#..#",
        ".##.",
    ],
    "p": [
        "....",
        "....",
        "###.",
        "#..#",
        "#..#",
        "###.",
        "#...",
        "#...",
    ],
    "r": [
        "...",
        "...",
        "#.#",
        "##.",
        "#..",
        "#..",
        "#..",
    ],
    "s": [
        "...",
        "...",
        ".##",
        "#..",
        ".#.",
        "..#",
        "##.",
    ],
    "t": [
        ".#.",
        ".#.",
        "###",
        ".#.",
        ".#.",
        ".#.",
        "..#",
    ],
    "u": [
        "....",
        "....",
        "#..#",
        "#..#",
        "#..#",
        "#..#",
        ".###",
    ],
    "v": [
        "...",
        "...",
        "#.#",
        "#.#",
        "#.#",
        ".#.",
        ".#.",
    ],
    "x": [
        "...",
        "...",
        "#.#",
        ".#.",
        ".#.",
        "#.#",
        "#.#",
    ],
    "y": [
        "....",
        "....",
        "#..#",
        "#..#",
        "#..#",
        ".###",
        "...#",
        ".##.",
    ],
    "z": [
        "...",
        "...",
        "###",
        "..#",
        ".#.",
        "#..",
        "###",
    ],
}


def gen_font():
    # 128 chars * 8 bytes = 1024 entries (addressed by {ascii_off[6:0], col[2:0]})
    # ascii_off = ord(ch) - 0x20, covering 0x20..0x7F (indices 0..95)
    rom = [0] * 1024
    for code in range(0x20, 0x80):
        ch = chr(code)
        off = code - 0x20
        base = off * 8
        rows = GLYPHS.get(ch)
        if rows is None:
            rows = GLYPHS[" "]
        width = len(rows[0])
        assert 1 <= width <= 5, f"Glyph '{ch}' width {width} out of range 1..5"
        assert len(rows) in (7, 8), f"Glyph '{ch}' height {len(rows)} must be 7 or 8"
        for c in range(width):
            col_mask = 0
            for r, row in enumerate(rows):
                if row[c] == "#":
                    col_mask |= (1 << r)
            rom[base + c] = col_mask
        # Byte 5: width in bits [2:0], icon flag in bit 7 for '*' glider
        meta = width & 0x07
        if ch == "*":
            meta |= 0x80
        rom[base + 5] = meta
    write_hex("font_rom.hex", rom, 2)


def gen_text():
    passes = [
        "YveDeLarc  *  40C3  *  hack the planet!",
        "MODEL CITIZENS  *  UNMODELABLE  *  40C3",
        "YveDeLarc  *  BE EXCELLENT!  *  0x40C3  *  CHAOS!",
    ]
    rom = [0] * 256
    for idx, text in enumerate(passes):
        assert len(text) < 63, f"Pass {idx} too long: {len(text)}"
        base = idx * 64
        for i, ch in enumerate(text):
            assert ch in GLYPHS, f"Missing glyph '{ch}' in pass {idx}"
            # Set bit 7 = 1 as an explicit valid-char flag so all 8 bits are
            # actively used (avoids Yosys 0.71 7-bit -> SB_RAM40_4K INIT bug).
            rom[base + i] = 0x80 | ord(ch)
        rom[base + len(text)] = 0
    write_hex("text_rom.hex", rom, 2)


def gen_sprites():
    rom = [0] * 256

    # Sprite 0 (addr 0..127): Centered 15x7 blocky Jersey-10 style '40C3'
    # 0=bg, 1=primary fill (#75B54B), 2=highlight edge (#DFEED5)
    logo_40c3 = [
        "1.1.222.222.222.",
        "1.1.1.1.1...1.1.",
        "1.1.1.1.1.....1.",
        "111.1.1.1....11.",
        "..1.1.1.1.....1.",
        "..1.1.1.1...1.1.",
        "..1.111.111.111.",
        "................",
    ]
    # Sprite 1 (addr 128..255): Fairydust Rocket (pointing RIGHT)
    # 0=transparent, 1=nosecone magenta, 2=hull cream, 3=porthole teal,
    # 4=fins green, 5=nozzle amber
    rocket = [
        "....44..........",
        "....4222211.....",
        "...5223322111...",
        "..5522332221111.",
        "...5223322111...",
        "....4222211.....",
        "....44..........",
        "................",
    ]
    for name, grid, base in (("40C3", logo_40c3, 0), ("rocket", rocket, 128)):
        assert len(grid) == 8, name
        for y, row in enumerate(grid):
            assert len(row) == 16, f"{name} row {y} len {len(row)}"
            for x, ch in enumerate(row):
                rom[base + y * 16 + x] = 0 if ch == "." else int(ch)
    write_hex("sprite_rom.hex", rom, 2)


def main():
    os.makedirs(OUT_DIR, exist_ok=True)
    gen_sine()
    gen_palettes()
    gen_font()
    gen_text()
    gen_sprites()
    print(f"Generated 40C3 ROM assets in {OUT_DIR}")


if __name__ == "__main__":
    main()
