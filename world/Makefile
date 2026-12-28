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

SOURCES := design.v buttons.v psram_qpi.v spram_mipmap.v ca_engine.v camera_ctrl.v renderer.v sk9822.v
TESTBENCH := design_tb.v
VCD := design_tb.vcd

# Select one simulator and one waveform viewer by overriding or uncommenting.
#SIMULATOR ?= icarus
SIMULATOR ?= verilator

#WAVEFORM_VIEWER ?= gtkwave
WAVEFORM_VIEWER ?= surfer

.PHONY: all build flash gui report sim simulation wave waveform clean help

all: build

build: $(TOP).bin

$(TOP).json: $(SOURCES)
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

ifeq ($(SIMULATOR),icarus)
sim simulation:
	iverilog -g2012 -s design_tb -o design_tb.vvp $(TESTBENCH) $(SOURCES)
	vvp design_tb.vvp
else ifeq ($(SIMULATOR),verilator)
sim simulation:
	verilator --binary --timing --trace -Wno-fatal -Mdir obj_dir --top-module design_tb $(TESTBENCH) $(SOURCES)
	./obj_dir/Vdesign_tb
else
sim simulation:
	@echo "Unknown simulator '$(SIMULATOR)'; choose icarus or verilator" >&2
	@exit 1
endif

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
	rm -f design_tb.vvp $(VCD)
	rm -rf obj_dir

help:
	@echo "targets: build, flash, gui, report, sim/simulation, wave/waveform, clean, help"
	@echo "vars:    SLOT=1|2|3 (default: 3), FREQ_MHZ=24, SIMULATOR=verilator|icarus"
