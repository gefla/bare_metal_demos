# Mega-World Cellular Automaton (`world`)

A live **1024×512 Conway's Life** (`B3/S23`) universe for the `bare_metal` Lattice iCE40UP5K-SG48 badge board, treating the 16×8 SK9822 RGB LED matrix as a smooth **trilinear-filtered viewport** across 7 zoom octaves (`1×` individual cells with age/decay trails up to `64×` full-world galaxy overview).

## Architecture

| Module | Purpose |
| --- | --- |
| `design.v` | Top-level wiring: 12 MHz → 24 MHz PLL, `SB_IO` QPI pad drivers, 2-port PSRAM arbiter (renderer priority), white finger LED telemetry. |
| `psram_qpi.v` | `LY68L6400` 8 MB QPI PSRAM controller at 12 MHz SCK with warm-reset safe init (`0xF5 → 0x66 → 0x99 → 0x35`), `0x38` write / `0xEB` read (6 wait cycles), ≤16-byte bursts. |
| `spram_mipmap.v` | Double-buffered 128 KB internal SPRAM (`4 × SB_SPRAM256KA`) holding mipmap Levels 2–6 (`256×128` down to `16×8`). |
| `ca_engine.v` | Procedural galaxy seeding with central R-pentomino/glider/blinker boot cluster, toroidal streaming B3/S23 simulation across 1024×512 cells, 4-bit age/decay trails, L2–L6 mipmap downsampler, exact `16×8` viewport hotspot tracking, live `view_active` monitor, and auto-gardener. |
| `renderer.v` | 60 Hz trilinear mipmap renderer with 2-EBR local patch cache for `1×`/`2×` zoom, crisp `1×` cell silhouettes with subtle brief decay afterglow, 4 curated palettes, and boosted heatmap curve. |
| `camera_ctrl.v` | Smooth fixed-point pan/zoom camera, 4 palettes, manual seed drop, and passive badge demo choreography (stationary `1×` watch + parabolic zoom/S-curve pan hops). |
| `buttons.v` | 2-FF sync, 8 ms debounce, OK short/long-press (>1 s) detector, and 30 s inactivity timeout. |
| `sk9822.v` | 16×8 SK9822 LED matrix driver at minimum global brightness (`5'd1`) with 50% RGB attenuation for comfortable indoor viewing. |

## Memory Map

- **External QPI PSRAM (8 MB)** — 4 bits/cell (`{alive, age_or_decay[2:0]}`), 2 cells/byte, 512 bytes/row:
  - `0x000000 – 0x03FFFF`: World Buffer 0 (256 KB)
  - `0x040000 – 0x07FFFF`: World Buffer 1 (256 KB)
- **Internal SPRAM (128 KB, double-buffered)** — Bank A / Bank B (64 KB each):
  - `spram_l2` (32 KB): Level 2 (`256×128`)
  - `spram_hi` (32 KB): Level 3 (`128×64`, `0x0000`), Level 4 (`64×32`, `0x2000`), Level 5 (`32×16`, `0x2800`), Level 6 (`16×8`, `0x2A00`)

## Controls

- **Badge Demo Mode** (starts automatically at boot at `1×` full detail, after **30 s** of inactivity, or when holding **`OK` > 1 s**):
  - Holds **stationary and pixel-crisp at `1×`** (~11 s) on an active Life region (starting on an R-pentomino + approaching glider + blinker), hopping early if the viewport goes quiet for 3 consecutive generations.
  - Transitions between exact `16×8` active hotspots using a smooth **parabolic zoom-out → `64×` peak → zoom-in arc** with S-curve toroidal panning (~5.7 s), always starting and landing cleanly on full `1×` cell detail. Rotates palettes every 3 hops.
  - Press **any button** to exit demo mode and take manual control.
- **Interactive Mode**:
  - **D-pad (`UP`/`DOWN`/`LEFT`/`RIGHT`)**: Smooth toroidal panning (velocity scales automatically with zoom level).
  - **`OK` short press**: Cycle zoom octaves (`1× → 2× → 4× → 8× → 16× → 32× → 64× → 1×`).
  - **`OK` long press (> 1 s)**: Enter passive badge demo mode immediately.
  - **`UP + DOWN`**: Cycle color palette (Bioluminescent Ocean, Solar Plasma, Cyber Matrix, Synthwave Nebula).
  - **`LEFT + RIGHT`**: Drop a fresh 4-way symmetric starburst colony at the camera center.

## White Finger LED Telemetry (Backside)

All three backside indicator LEDs are dimmed via a shared 9-bit PWM (~46.9 kHz) for comfortable viewing:

- **Index**: PSRAM read/write activity pulse (3.1% duty).
- **Middle**: Breathing PWM glow in badge demo mode (up to 11.7% duty), dim constant in interactive mode (1.6% duty).
- **Pinky**: Brief 40 ms blink on each CA generation swap or button press (6.3% duty).

## Build, Simulate, and Flash

```sh
make                          # Build design.bin (24 MHz)
make report                   # Show utilization and timing summary
make sim                      # Run self-checking testbench (Verilator)
SIMULATOR=icarus make sim     # Run with Icarus Verilog
make wave                     # Open design_tb.vcd in surfer
make flash                    # Flash to SLOT 3 (default)
make SLOT=1 flash             # Flash to SLOT 1 (hold OK on reset)
make SLOT=2 flash             # Flash to SLOT 2 (hold LEFT on reset)
make clean                    # Remove build and sim outputs
```
