#!/usr/bin/env python3
"""Render simulated 16x8 SK9822 frames from frames_dump.txt into:
  1. An ASCII luminance preview printed to stdout
  2. A crisp upscaled PNG contact sheet (pure Python stdlib, zero PIL deps)
"""

import struct
import sys
import zlib


def inverse_gamma(c):
    """Display linear LED values as approximate sRGB so PNG looks like real LEDs."""
    return max(0, min(255, int(round((c / 255.0) ** 0.55 * 255.0))))


def parse_dump(path):
    frames = []
    cur_label = None
    cur_rows = []
    with open(path, "r", encoding="ascii") as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            if line.startswith("FRAME "):
                if cur_label is not None and len(cur_rows) == 8:
                    frames.append((cur_label, cur_rows))
                cur_label = line[6:]
                cur_rows = []
            else:
                parts = line.split()
                if len(parts) == 16:
                    row = []
                    for p in parts:
                        r = int(p[0:2], 16)
                        g = int(p[2:4], 16)
                        b = int(p[4:6], 16)
                        row.append((r, g, b))
                    cur_rows.append(row)
    if cur_label is not None and len(cur_rows) == 8:
        frames.append((cur_label, cur_rows))
    return frames


def write_png(path, width, height, pixels):
    """Write an RGB8 PNG from a flat bytearray of length width * height * 3."""
    def chunk(ctype, data):
        c = ctype + data
        return struct.pack(">I", len(data)) + c + struct.pack(">I", zlib.crc32(c) & 0xFFFFFFFF)

    raw = bytearray()
    stride = width * 3
    for y in range(height):
        raw.append(0)
        raw.extend(pixels[y * stride : (y + 1) * stride])

    ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    idat = zlib.compress(bytes(raw), 6)
    with open(path, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n")
        f.write(chunk(b"IHDR", ihdr))
        f.write(chunk(b"IDAT", idat))
        f.write(chunk(b"IEND", b""))


def print_ascii(frames):
    ramp = " .:-=+*#%@"
    for label, rows in frames:
        print(f"=== {label} ===")
        for row in rows:
            chars = []
            for (r, g, b) in row:
                lum = max(r, g, b)
                idx = min(len(ramp) - 1, lum * len(ramp) // 256)
                chars.append(ramp[idx])
            print("  |" + "".join(chars) + "|")


def render_contact_sheet(frames, out_png):
    cols = 3
    n = len(frames)
    rows_g = (n + cols - 1) // cols

    cell = 16       # 16x16 px per LED
    pad_led = 2     # dark bezel gap between LEDs
    frame_w = 16 * cell
    frame_h = 8 * cell
    margin = 16
    gutter = 14

    width = margin * 2 + cols * frame_w + (cols - 1) * gutter
    height = margin * 2 + rows_g * frame_h + (rows_g - 1) * gutter

    buf = bytearray([8, 10, 8] * (width * height))

    def set_px(x, y, r, g, b):
        if 0 <= x < width and 0 <= y < height:
            o = (y * width + x) * 3
            buf[o] = r
            buf[o + 1] = g
            buf[o + 2] = b

    for fi, (label, frows) in enumerate(frames):
        gc = fi % cols
        gr = fi // cols
        ox = margin + gc * (frame_w + gutter)
        oy = margin + gr * (frame_h + gutter)

        # Dark PCB bezel
        for y in range(oy - 2, oy + frame_h + 2):
            for x in range(ox - 2, ox + frame_w + 2):
                set_px(x, y, 22, 32, 22)

        for ly in range(8):
            for lx in range(16):
                r, g, b = frows[ly][lx]
                dr, dg, db = inverse_gamma(r), inverse_gamma(g), inverse_gamma(b)
                # Subtle round LED body look
                x0 = ox + lx * cell + pad_led
                y0 = oy + ly * cell + pad_led
                sz = cell - pad_led * 2
                for py in range(sz):
                    for px in range(sz):
                        # Soft dark corners inside each SMD LED package
                        if (px == 0 or px == sz - 1) and (py == 0 or py == sz - 1):
                            set_px(x0 + px, y0 + py, dr // 3, dg // 3, db // 3)
                        else:
                            set_px(x0 + px, y0 + py, dr, dg, db)

    write_png(out_png, width, height, buf)
    print(f"Wrote contact sheet {out_png} ({width}x{height}, {n} frames)")


def main():
    in_path = sys.argv[1] if len(sys.argv) > 1 else "frames_dump.txt"
    out_png = sys.argv[2] if len(sys.argv) > 2 else "preview_contact_sheet.png"
    frames = parse_dump(in_path)
    if not frames:
        print(f"No frames parsed from {in_path}", file=sys.stderr)
        sys.exit(1)
    print_ascii(frames)
    render_contact_sheet(frames, out_png)


if __name__ == "__main__":
    main()
