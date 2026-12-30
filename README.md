# bare_metal_demos

Verilog FPGA demos and a reproducible Nix development environment for the [Wenzel Labs](https://wenzellabs.de/) **Bare Metal** (`bare_metal`) wearable FPGA badge — an open-source Lattice **iCE40UP5K-SG48** board featuring a 16×8 SK9822 RGB LED matrix, 5 navigation buttons, 3 backside white LEDs, 8 MB QPI PSRAM, and 16 MB SPI flash (USB bootloader + 3 user bitstream slots).

## What's in Here

- **[`show/`](show/README.md)** — **40C3 "Model Citizens" Badge Showpiece**: 7-scene 60 fps demoscene & typography showreel (proportional marquee, chromatic plasma, 3-act micro-demo, phosphor rain, cellular fire, 128 BPM beat spectrum, morphing tunnel) with 4 switchable color moods and 8-level brightness control.
- **[`world/`](world/README.md)** — **Mega-World Cellular Automaton**: Live 1024×512 Conway's Game of Life (`B3/S23`) running in external QPI PSRAM with double-buffered internal SPRAM mipmaps and a smooth 7-octave (`1×`–`64×`) trilinear-filtered viewport.
- **[`flake.nix`](flake.nix)** — Nix flake dev shell bundling the open-source iCE40 toolchain (`yosys`, `nextpnr`, `icestorm`), simulators and waveform viewers (`verilator`, `iverilog`, `surfer`, `gtkwave`), and `tinyprog` (patched for macOS `libusb`).

## Quick Start

Enter the development shell with `nix develop` (or `direnv allow` via `.envrc`), then build, simulate, or flash from either demo directory:

```sh
cd show          # or: cd world
make             # synthesize, place-and-route, and pack design.bin
make sim         # run the self-checking Verilator testbench
make flash       # flash to SLOT 3 (default); override with SLOT=1 or SLOT=2
```

To boot a flashed slot on the badge, hold **`OK`** (Slot 1), **`LEFT`** (Slot 2), or **`RIGHT`** (Slot 3) while pressing reset.

## Further Information

- [Wenzel Labs](https://wenzellabs.de/) — Creator of the Bare Metal FPGA badge
- [Bare Metal Hardware & Docs (Codeberg)](https://codeberg.org/wenzellabs/bare_metal) ([GitHub mirror](https://github.com/wenzellabs/bare_metal)) — Schematics, pinout, and examples
- [Bare Metal Bootloader & `tinyprog`](https://codeberg.org/wenzellabs/bare_metal_bootloader) — Multi-slot USB bootloader and programmer
- [Wenzel Labs on Lectronz](https://lectronz.com/stores/wenzellabs) — Hardware boards and kits

## License

Licensed under the [GNU General Public License v3.0](LICENSE) (`GPL-3.0-or-later`).
