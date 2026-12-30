# 40C3 "Model Citizens" Badge Showpiece (`show`)

A standalone **40C3 ("Model Citizens", Dec 2026)** demoscene & typography showpiece for the `bare_metal` Lattice **iCE40UP5K-SG48** badge board (16×8 SK9822 RGB LED matrix, 5 buttons, 3 backside white finger LEDs, 12 MHz crystal → 24 MHz PLL).

## 40C3 Visual Identity

Built directly around the official **40C3 "Model Citizens"** style guide (CC0 palette, retro-arcade *Jersey 10* + terminal *Hack* sensibilities):

- **Official Palette (gamma-corrected $\gamma = 2.0$ for bare SK9822 LEDs)**:
  - Dark `#031202`, Neutral `#DFEED5`, Primary `#75B54B`
  - Accents: Teal `#13AEA3`, Periwinkle `#999FCD`, Lilac `#B78FBF`, Hot Magenta `#EB5D9D`, Coral `#EB6F83`, Orange `#F28931`, Golden Amber `#FAB93E`, Sage `#7EAE83`, Moss `#3B5831`, Stone `#B69D93`, Umber `#584744`
- **4 Switchable Color Moods** (hold `OK` ≥ 0.8 s):
  0. *Official 40C3 Full*
  1. *Terminal Phosphor Green*
  2. *Neon Cyber Magenta/Teal*
  3. *Sunset Chaos Amber/Coral*

## 7-Scene Showreel

All scenes run at 60 fps and transition via **0.4 s (24-frame) CRT glitch tears**. The badge boots directly into **Auto-Cycle Showreel** mode opening with `YveDeLarc`.

| # | Scene | Highlights |
|---|---|---|
| **0** | **Cyber-Marquee** | Crisp proportional 5×7 (+ row-7 descenders) mixed-case scroller with 40C3 chromatic wave over a subtle `#031202`/`#3B5831` dot-matrix grid. Cycles 3 passes with an animated **5×5 Hacker Glider** (`*`):<br>• `YveDeLarc  *  40C3  *  hack the planet!`<br>• `MODEL CITIZENS  *  UNMODELABLE  *  40C3`<br>• `YveDeLarc  *  BE EXCELLENT!  *  0x40C3  *  CHAOS!` |
| **1** | **40C3 Chromatic Plasma** | 4-wave sine interference (`x`, `y`, `x+y`, radial distance) mapped through the 64-entry gamma-corrected 40C3 palette. |
| **2** | **"Model Citizens" Micro-Demo** | 3-act animated story (12 s):<br>• **Act 1**: Wide cybernetic **Surveillance Eye** with darting teal iris, magenta catchlight, periodic blink, and sweeping `#F28931` profiling laser beam.<br>• **Act 2**: Glitch shatter into centered 15×7 **`40C3`** logo with diagonal `#DFEED5` specular sheen.<br>• **Act 3**: **Fairydust Rocket** flying left-to-right across a twinkling `#999FCD` starfield with blazing amber/orange/magenta exhaust plume. |
| **3** | **Phosphor Matrix Rain** | 16 independent rain streams in 40C3 phosphor green/teal with bright `#DFEED5` heads and rare `#EB5D9D`/`#FAB93E` rogue "unmodelable" anomaly drops. |
| **4** | **Neon Cyber-Fire** | Real-time cellular flame (16×9 single-port EBR heat buffer, top-down update) with LFSR ember injection, gentle wind drift, and 40C3 magenta → coral → orange → amber → mint ramp. |
| **5** | **16-Band Congress Beat Spectrum** | Synthetic 128 BPM rhythm engine (kick, acid bass, sweeping arpeggio, hi-hats) with vertical gradient bars and gravity-falling `#DFEED5` peak-hold caps. |
| **6** | **Geometric "Model Kit" Morphing Tunnel** | Concentric Chebyshev square ↔ Manhattan diamond morphing rings echoing 40C3's modular "Bep" geometry. |

## Button Controls

Brightness works **at any time** without disrupting Auto-Cycle.

| Input | Action | Feedback |
|---|---|---|
| **`UP`** (press / hold repeat) | **Brightness UP** (`0 → 7`) | 1.0 s 8-segment Brightness Bar HUD on rows 6–7 (`#75B54B → #FAB93E → #EB5D9D`) |
| **`DOWN`** (press / hold repeat) | **Brightness DOWN** (`7 → 0`) | Same 1.0 s Brightness Bar HUD (visible even at Level 0) |
| **`LEFT` / `RIGHT`** | **Previous / Next Scene** *(locks scene)* | 0.4 s CRT glitch cut + brief top-row scene-index dot |
| **`OK` short press** (< 0.8 s) | **Toggle Auto-Cycle vs. Scene Lock** | 0.6 s centered `▶` (`#75B54B`, Auto) or `❚❚` (`#FAB93E`, Locked) icon |
| **`OK` long press** (≥ 0.8 s) | **Cycle Color Mood** (`0..3`) | 0.4 s perimeter flash in the new mood's accent color |
| **`LEFT + RIGHT`** | **Instant `YveDeLarc` Shoutout** | Immediate glitch jump to Scene 0 Pass 0 |

## 8-Level Perceptually-Spaced Brightness Curve

Combines SK9822's 5-bit global brightness register (`hdr_bri`) with pure shift RGB scaling (0 DSPs):

| Level | Venue | SK9822 `bri` | RGB Scale | Peak vs. Max |
|---:|---|---:|---|---:|
| **0** | Dark Lecture / Stealth | `1` | `c >> 3` (min 1 if `c ≥ 8`) | 0.40% |
| **1** | Night Owl / Dim Lounge | `1` | `c >> 2` | 0.81% |
| **2** | **Indoor Default (Boot)** | `1` | `c >> 1` (matches `world/`) | **1.61%** |
| **3** | Bright Indoor / Corridor | `1` | `c` | 3.23% |
| **4** | Congress Foyer | `2` | `c` | 6.45% |
| **5** | Well-Lit Hall | `5` | `c` | 16.1% |
| **6** | Crowd Beacon | `11` | `c` | 35.5% |
| **7** | Main Hall / Outdoor *(power-safe cap)* | `22` | `c` | 71.0% |

## Backside White Finger LEDs (9-bit PWM Dimmed)

- **Index**: 128 BPM beat pulse (4.7% duty).
- **Middle**: Breathing PWM in Auto-Cycle (up to 11.7% duty); dim steady (1.6%) when Scene-Locked.
- **Pinky**: 40 ms confirmation blink on any button press or scene cut (6.3% duty).

## Architecture & Resources (iCE40UP5K-SG48)

Uses a single time-multiplexed 128-pixel/frame shader pipeline sharing synchronous EBR ROM ports (no PSRAM or SPRAM needed; `usb_det = 0`, `spi_csn_flash = 1`, `spi_csn_ram = 1`).

| File | Purpose |
|---|---|
| `gen_assets.py` | Deterministic generator for `sine_lut.hex`, `palette_rg.hex`, `palette_b.hex`, `font_rom.hex`, `text_rom.hex`, `sprite_rom.hex`. |
| `design.v` | Top-level wiring: 12 → 24 MHz PLL, 60 Hz tick, backside PWM LEDs, safe tie-offs. |
| `buttons.v` | 2-FF sync, 8 ms debounce, `UP`/`DOWN` auto-repeat, `LEFT+RIGHT` chord, `OK` short/long detector. |
| `sk9822.v` | 16×8 SK9822 driver with 8-level brightness curve (`MAX_BRI = 22`). |
| `rom_assets.v` | Synchronous EBR ROM wrappers (`$readmemh`). |
| `show_ctrl.v` | 7-scene showreel sequencer, transition controller, mood/brightness state, HUD timers, 128 BPM beat clock. |
| `fx_marquee.v` | Proportional 5×7(+descender) scroller with 16-column buffer & glider icon flag. |
| `fx_matrix.v` | 16-column phosphor rain + LFSR anomaly drops. |
| `fx_fire.v` | Single-port 16×9 EBR cellular fire simulation. |
| `fx_spectrum.v` | 2-stage pipelined 16-band 128 BPM synthetic spectrum analyzer. |
| `pixel_engine.v` | Shared-port sequential shader pipeline, CRT glitch transitions, HUD compositor. |
| `design_tb.v` | Self-checking testbench (wire-level SK9822 decoder, button/brightness/chord/mood/scene checks, `+DUMP_FRAMES`). |
| `render_preview.py` | Renders simulated frames into ASCII + upscaled PNG contact sheet. |

**Place & Route Summary (`nextpnr-ice40 --up5k --package sg48 --freq 24`)**:
- `ICESTORM_LC`: **4,074 / 5,280 (77%)**
- `ICESTORM_RAM`: **11 / 30 (36%)**
- `ICESTORM_DSP`: **0 / 8 (0%)**
- `ICESTORM_SPRAM`: **0 / 4 (0%)**
- `clk24` Fmax: **24.67 MHz (PASS at 24.00 MHz)**
- Bitstream: `design.bin` (102 KB)

## Build, Simulate, Preview, and Flash

```sh
make                          # Generate assets + build design.bin (24 MHz)
make report                   # Show utilization and timing summary
make sim                      # Run self-checking testbench (Verilator)
make preview                  # Dump simulated frames & render preview_contact_sheet.png
SIMULATOR=icarus make sim     # Run with Icarus Verilog
make wave                     # Open design_tb.vcd in surfer
make flash                    # Flash to SLOT 3 (default: hold RIGHT on reset)
make SLOT=1 flash             # Flash to SLOT 1 (hold OK on reset)
make SLOT=2 flash             # Flash to SLOT 2 (hold LEFT on reset)
make clean                    # Remove build, sim, and preview outputs
```
