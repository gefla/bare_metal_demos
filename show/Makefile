TOP := design
SYNTH_TOP := top
DEVICE := up5k
PACKAGE := sg48

SLOT ?= 3
FREQ_MHZ ?= 24

ifeq ($(SLOT),1)
FLASH_ADDR := -a 0x020000
BOOT_BTN := OK
else ifeq ($(SLOT),2)
FLASH_ADDR := -a 0x040000
BOOT_BTN := LEFT
else ifeq ($(SLOT),3)
FLASH_ADDR := -a 0x060000
BOOT_BTN := RIGHT
else
$(error Invalid SLOT=$(SLOT). Only slots 1, 2, and 3 are allowed.)
endif

HEX_ASSETS := sine_lut.hex palette_rg.hex palette_b.hex font_rom.hex text_rom.hex sprite_rom.hex
SOURCES := design.v buttons.v sk9822.v rom_assets.v show_ctrl.v fx_marquee.v fx_matrix.v fx_fire.v fx_spectrum.v pixel_engine.v
TESTBENCH := design_tb.v
VCD := design_tb.vcd

#SIMULATOR ?= icarus
SIMULATOR ?= verilator

#WAVEFORM_VIEWER ?= gtkwave
WAVEFORM_VIEWER ?= surfer

.PHONY: all assets build flash gui report verify-rom sim simulation preview wave waveform clean help

all: build

assets: $(HEX_ASSETS)

$(HEX_ASSETS): gen_assets.py
	python3 gen_assets.py

build: assets $(TOP).bin

$(TOP).json: $(SOURCES) $(HEX_ASSETS)
	yosys -p "synth_ice40 -top $(SYNTH_TOP) -dsp -json $@" $(SOURCES)

$(TOP).asc: $(TOP).json $(TOP).pcf
	nextpnr-ice40 --$(DEVICE) --package $(PACKAGE) --json $< --pcf $(TOP).pcf --asc $@ --freq $(FREQ_MHZ) 2>&1 | tee $(TOP).nextpnr.log

gui: $(TOP).json $(TOP).pcf
	nextpnr-ice40 --$(DEVICE) --package $(PACKAGE) --json $< --pcf $(TOP).pcf --gui

$(TOP).bin: $(TOP).asc
	icepack $< $@

report: $(TOP).asc
	@echo "=== Resource Utilization (iCE40UP5K-SG48) ==="
	@grep -A 25 "Device utilisation:" $(TOP).nextpnr.log 2>/dev/null || true
	@echo ""
	@echo "=== Timing ==="
	@grep "Max frequency for clock" $(TOP).nextpnr.log 2>/dev/null || true
	@if [ -f $(TOP).bin ]; then echo "Binary: $$(ls -lh $(TOP).bin | awk '{print $$5}')"; fi

flash: $(TOP).bin
	tinyprog -p $< $(FLASH_ADDR)
	@echo
	@echo "Flashed to slot $(SLOT). Hold $(BOOT_BTN) and press reset to start it."
	@echo

verify-rom: assets
	@yosys -q -p "synth_ice40 -top rom_assets; write_verilog -noattr /tmp/rom_assets_synth.v" rom_assets.v
	@CELLS_SIM="$$(dirname "$$(which yosys)")/../share/yosys/ice40/cells_sim.v"; \
	printf '%s\n' \
	  '`timescale 1ns/1ps' \
	  'module rom_verify_tb;' \
	  '  reg clk = 0; always #5 clk = ~clk;' \
	  '  reg [7:0] sine_addr=0, text_addr=0, sprite_addr=0; reg [8:0] pal_addr=0; reg [9:0] font_addr=0;' \
	  '  wire [7:0] sine_data, text_data, sprite_data, font_data; wire [23:0] pal_rgb;' \
	  '  rom_assets dut(.clk(clk),.sine_addr(sine_addr),.sine_data(sine_data),.pal_addr(pal_addr),.pal_rgb(pal_rgb),.font_addr(font_addr),.font_data(font_data),.text_addr(text_addr),.text_data(text_data),.sprite_addr(sprite_addr),.sprite_data(sprite_data));' \
	  '  reg [7:0] e_s[0:255], e_t[0:255], e_sp[0:255], e_f[0:1023], e_pb[0:511]; reg [15:0] e_prg[0:511];' \
	  '  integer i, p, ms=0, mp=0, mf=0, mt=0, msp=0;' \
	  '  initial begin' \
	  '    $$readmemh("sine_lut.hex",e_s); $$readmemh("palette_rg.hex",e_prg); $$readmemh("palette_b.hex",e_pb);' \
	  '    $$readmemh("font_rom.hex",e_f); $$readmemh("text_rom.hex",e_t); $$readmemh("sprite_rom.hex",e_sp);' \
	  '    for (i=0;i<256;i=i+1) begin sine_addr=i[7:0]; text_addr=i[7:0]; sprite_addr=i[7:0]; @(posedge clk); #1;' \
	  '      if (sine_data!==e_s[i]) ms=ms+1; if (text_data!==e_t[i]) mt=mt+1; if (sprite_data!==e_sp[i]) msp=msp+1; end' \
	  '    for (i=0;i<512;i=i+1) begin pal_addr=i[8:0]; @(posedge clk); #1; if (pal_rgb!=={e_prg[i],e_pb[i]}) mp=mp+1; end' \
	  '    for (i=0;i<1024;i=i+1) begin font_addr=i[9:0]; @(posedge clk); #1; if (font_data!==e_f[i]) mf=mf+1; end' \
	  '    for (p=0;p<3;p=p+1) begin $$write("Pass %0d: ", p);' \
	  '      for (i=0;i<64;i=i+1) begin text_addr={p[1:0],i[5:0]}; @(posedge clk); #1; if (text_data[7]) $$write("%c", text_data[6:0]); else i=64; end' \
	  '      $$display(""); end' \
	  '    $$display("MISMATCHES: sine=%0d pal=%0d font=%0d text=%0d sprite=%0d", ms, mp, mf, mt, msp);' \
	  '    if (ms+mp+mf+mt+msp != 0) $$fatal(1, "ROM verification failed");' \
	  '    $$finish;' \
	  '  end' \
	  'endmodule' > /tmp/rom_assets_tb.v && \
	iverilog -g2012 -o /tmp/rom_assets_tb.vvp /tmp/rom_assets_tb.v /tmp/rom_assets_synth.v "$$CELLS_SIM" && \
	vvp /tmp/rom_assets_tb.vvp && \
	rm -f /tmp/rom_assets_synth.v /tmp/rom_assets_tb.v /tmp/rom_assets_tb.vvp

ifeq ($(SIMULATOR),icarus)
sim simulation: assets
	iverilog -g2012 -s design_tb -o design_tb.vvp $(TESTBENCH) $(SOURCES)
	vvp design_tb.vvp
else ifeq ($(SIMULATOR),verilator)
sim simulation: assets
	verilator --binary --timing --trace -Wno-fatal -Mdir obj_dir --top-module design_tb $(TESTBENCH) $(SOURCES)
	./obj_dir/Vdesign_tb
else
sim simulation:
	@echo "Unknown simulator '$(SIMULATOR)'; choose icarus or verilator" >&2
	@exit 1
endif

preview: assets
	verilator --binary --timing -Wno-fatal -Mdir obj_dir --top-module design_tb $(TESTBENCH) $(SOURCES)
	./obj_dir/Vdesign_tb +DUMP_FRAMES
	python3 render_preview.py frames_dump.txt preview_contact_sheet.png

ifeq ($(WAVEFORM_VIEWER),gtkwave)
wave waveform: sim
	gtkwave $(VCD)
else ifeq ($(WAVEFORM_VIEWER),surfer)
wave waveform: sim
	surfer $(VCD)
else
wave waveform: sim
	@echo "Unknown waveform viewer '$(WAVEFORM_VIEWER)'; choose gtkwave or surfer" >&2
	@exit 1
endif

clean:
	rm -f abc.history $(TOP).asc $(TOP).json $(TOP).bin $(TOP).nextpnr.log
	rm -f design_tb.vvp $(VCD) frames_dump.txt preview_contact_sheet.png
	rm -rf obj_dir

help:
	@echo "targets: all, assets, build, report, sim/simulation, preview, wave/waveform, flash, clean, help"
	@echo "vars:    SLOT=1|2|3 (default: 3), FREQ_MHZ=24, SIMULATOR=verilator|icarus"
