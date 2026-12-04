# ============================================================
#  Paths / configuration
# ============================================================
OPENROAD_PATH  ?= /home/luca/OpenROAD-flow-scripts_new
PLATFORM       := ihp-sg13g2
DESIGN         := SYNtzulA
RTL_ROOT       := $(PWD)/rtl

# Design directory inside OpenROAD (the config-internal paths are relative to this name)
ORFS_DESIGN_DIR := $(OPENROAD_PATH)/flow/designs/$(PLATFORM)/$(DESIGN)

# ============================================================
#  OpenROAD setup
#  Copy the configs into the ORFS design, replacing the SUB
#  placeholder with the real path of the repo's rtl directory.
# ============================================================
# ORFS does not keep the configuration a run was made with, so setup_orfs saves each
# config as config_<DESIGN_NICKNAME>_<FLOW_VARIANT>.mk in two places:
#   - the results folder of the run: flow/results/<platform>/<DESIGN_NICKNAME>/<FLOW_VARIANT>/
#   - ORFS_setup/runs/ in this repo (survives a clean of the ORFS results)
# To compare the settings of two runs, diff the two files, for example:
#   diff ORFS_setup/runs/config_SYNtzulA_QuadCore_spike_detection.mk ORFS_setup/runs/config_SYNtzulA_QuadCore_addr_acc.mk
# A copy is overwritten when setup_orfs is run again with the same FLOW_VARIANT:
# change FLOW_VARIANT whenever the settings change.
RUNS_DIR := ORFS_setup/runs
define SAVE_RUN_CONFIG
	@v=$$(sed -n 's/^export FLOW_VARIANT *= *//p' ORFS_setup/config_$(1)_core.mk | tr -d ' '); \
	 n=$$(sed -n 's/^export DESIGN_NICKNAME *= *//p' ORFS_setup/config_$(1)_core.mk | tr -d ' '); \
	 d=$(OPENROAD_PATH)/flow/results/$(PLATFORM)/$$n/$$v; \
	 mkdir -p $$d $(RUNS_DIR); \
	 cp $(ORFS_DESIGN_DIR)/config_$(1)_core.mk $$d/config_$${n}_$${v}.mk; \
	 cp $(ORFS_DESIGN_DIR)/config_$(1)_core.mk $(RUNS_DIR)/config_$${n}_$${v}.mk; \
	 echo "config saved as config_$${n}_$${v}.mk in $$d and in $(RUNS_DIR)"
endef

.PHONY: setup_orfs
setup_orfs:
	mkdir -p $(ORFS_DESIGN_DIR)
	sed 's|SUB|$(RTL_ROOT)|g' ORFS_setup/config_dual_core.mk > $(ORFS_DESIGN_DIR)/config_dual_core.mk
	sed 's|SUB|$(RTL_ROOT)|g' ORFS_setup/config_quad_core.mk > $(ORFS_DESIGN_DIR)/config_quad_core.mk
	# -p keeps the modification times: ORFS reruns a stage when one of its input files (SDC,
	# pads, PDN, macro placement) is newer than its result, so a plain copy would restart the
	# whole flow at every setup. With -p only the stages whose inputs really changed are redone.
	# The config and the scripts in common/ are not tracked by ORFS: after changing them,
	# clean the stage by hand (make ... clean_cts, clean_route, ...).
	cp -rp ORFS_setup/dual_core $(ORFS_DESIGN_DIR)/
	cp -rp ORFS_setup/quad_core $(ORFS_DESIGN_DIR)/
	cp -rp ORFS_setup/common    $(ORFS_DESIGN_DIR)/
	$(call SAVE_RUN_CONFIG,dual)
	$(call SAVE_RUN_CONFIG,quad)
	@echo "netlists will be taken from: dual core -> $(call flow_variant_of,ORFS_setup/config_dual_core.mk), quad core -> $(call flow_variant_of,ORFS_setup/config_quad_core.mk)"

# ============================================================
#  Simulation
#  Shared source lists (written only once)
# ============================================================
SIM_TB  := sim/tb/Ihp_chip_tb.v sim/tb/servant_sim.v sim/tb/uart_decoder.v \
           sim/tb/vlog_tb_utils.v sim/tb/flash_spi_sim.sv

# RTL sources shared by the RTL simulation (memories, behavioural models, std cells).
# File order matters: the testbench and the servant/serv files set
# `default_nettype none`, and the last serv file restores `default_nettype wire`.
# The SNN core files rely on implicit nets, so they must be compiled AFTER
# rtl/servant/* and rtl/serv/*, and these libraries after the core.
SIM_LIB := rtl/memorie_ihp/* rtl/behavioural_ihp/* ORFS_netlists/std_cells/*

# SNN and encoding sources shared by the dual and the quad core. The files that differ
# (Syntzulu, snn_lp, layer_lp, neuron_lp) are in rtl/syntzulu_<dual|quad>_core.
SIM_SNN := rtl/syntzulu_common/*

# Sources for the post-synthesis simulation (netlist + behavioural models)
PS_RTL  := rtl/behavioural_ihp/* rtl/servant/service_ihp_top.v \
           rtl/servant/servant_clock_gen.v ORFS_netlists/std_cells/*

# OpenROAD results and local netlist directories
ORFS_RESULTS   := $(OPENROAD_PATH)/flow/results/$(PLATFORM)
# FLOW_VARIANT of the ORFS run to take the netlists from (last element of the results path).
# It is read, separately for each core, from the config installed in ORFS by the last
# "make setup_orfs", so it always matches the run that setup prepared. Before the first
# setup it falls back to the config in ORFS_setup. To use another run, pass it explicitly:
#   make simulate_service_ihp_quad_core_PostSintesi ORFS_VARIANT=<name>
ORFS_VARIANT ?=
flow_variant_of = $(strip $(shell sed -n 's/^export FLOW_VARIANT *= *//p' $(1) 2>/dev/null))
orfs_variant = $(or $(ORFS_VARIANT),$(call flow_variant_of,$(ORFS_DESIGN_DIR)/config_$(1)_core.mk),$(call flow_variant_of,ORFS_setup/config_$(1)_core.mk))
# post-synthesis netlist (1_synth.v) goes here
PS_NETLIST_DIR := ORFS_netlists/post_synthesis
# post-layout netlist (6_final.v) goes here
PL_NETLIST_DIR := ORFS_netlists/final_layout

# Memory 2 of the encoding (the 64-bit macro, instance mem64 of the encoding slot) must hold
# the deltas (delta modulation) or the initial thresholds (spike detection) at the start of a
# simulation. In the RTL the file is a parameter of the encoding slot; the netlists have no
# parameter, so in the netlist simulations the testbench loads the file into the memory
# model (see "MEMORY 2 PRELOAD" in sim/tb/Ihp_chip_tb.v). The netlists are never modified.
# MEM2_INIT is the file loaded: it follows the selected application, see below.

# ---- Application ----
# The hardware is the same for every application. The application only selects the
# firmware (firmware/applications/sEMG or IEEG), the flash with the weights and the test
# files (sim/mem/<app>, sim/target/<app>, sim/results/<app>).
# Every simulation target takes the application in one of these two ways (default: sEMG):
#   make simulate_dual_core IEEG
#   make simulate_dual_core APP=ieeg
#     emg  : delta modulation, one inference per sample
#     ieeg : spike detection, one inference every SAMPLES_PER_STEP samples
#            (test files generated by tmp/ieeg/export_hw.py)
APP ?= emg
SIM_APP := $(shell echo $(APP) | tr A-Z a-z)
ifneq ($(filter IEEG ieeg,$(MAKECMDGOALS)),)
SIM_APP := ieeg
endif
ifneq ($(filter EMG emg,$(MAKECMDGOALS)),)
SIM_APP := emg
endif
ifeq ($(filter emg ieeg,$(SIM_APP)),)
$(error unknown application "$(APP)": use emg or ieeg)
endif

# the application names on the command line are only selectors: nothing to build
.PHONY: IEEG ieeg EMG emg
IEEG ieeg EMG emg:
	@:

ifeq ($(SIM_APP),ieeg)
APP_DEFS  := -D IEEG
MEM2_INIT ?= sim/mem/ieeg/thr.txt
else
APP_DEFS  :=
MEM2_INIT ?= sim/mem/emg/delta.txt
endif
# file name for the testbench, as a Verilog string
MEM2_DEF := -D 'MEM2_INIT="$(MEM2_INIT)"'

.PHONY: simulate_dual_core simulate_quad_core firmware sim_files_dual sim_files_quad \
        simulate_service_ihp_dual_core_PostSintesi \
        simulate_service_ihp_quad_core_PostSintesi \
        simulate_service_ihp_dual_core_PostLayout \
        simulate_service_ihp_quad_core_PostLayout \
        netlist_dual_core netlist_quad_core \
        netlist_layout_dual_core netlist_layout_quad_core

# ---- Firmware ----
# Each simulation target rebuilds the firmware of the selected application, so the image
# loaded by the testbench (firmware/build/exe_ROM.txt) always matches what is being simulated.
RISCV ?= /opt/riscv32/bin

# folder of the application in firmware/applications/
FW_APP_emg  := sEMG
FW_APP_ieeg := IEEG

firmware:
	cd firmware && PATH=$(RISCV):$$PATH $(MAKE) --no-print-directory compile app=$(FW_APP_$(SIM_APP))

# flash with the weights of the selected application and core, and the results folder
sim_files_dual sim_files_quad: sim_files_%:
	mkdir -p ./sim/results/$(SIM_APP)
	cp ./sim/mem/$(SIM_APP)/flash_$*_core.txt ./sim/mem/$(SIM_APP)/flash.txt

# ---- RTL ----
# FAST_UART=1 (default): in simulation the UART runs at ~2 Mbaud instead of 115200, so
# the firmware upload and the result transmission take much less simulated time.
# The chip itself is unchanged. Use FAST_UART=0 to simulate with the real UART speed.
FAST_UART ?= 1
ifeq ($(FAST_UART),1)
SIM_DEFS := -D FAST_UART
endif

# SKIP_BOOT=1: the testbench writes the firmware straight into the processor RAM and starts
# the chip as if the UART upload had already finished (the boot ROM is not executed).
# Works for the RTL and for the netlist simulations; default is the real upload.
SKIP_BOOT ?= 0
ifeq ($(SKIP_BOOT),1)
BOOT_DEFS := -D SKIP_BOOT
endif

# CLK_MHZ: frequency of the system clock generated by the testbench (default 22.5 MHz).
#   The SPI clock is always twice that (45 MHz by default) and synchronous with it.
# TIMER_KHZ: frequency of the timer clock. The firmware timer period is TIME cycles of it.
#   ieeg: default 12.2 kHz -> with TIME = 1 one sample per timer clock cycle, every 82 us
#   emg : default 10 kHz  -> with TIME = 50 one sample every 5 ms
# Both work for the RTL and for the netlist simulations.
CLK_MHZ   ?= 22.5
ifeq ($(SIM_APP),ieeg)
TIMER_KHZ ?= 12.2
else
TIMER_KHZ ?= 10
endif
CLK_DEFS  := -D CLK_HALF_NS=$(shell awk 'BEGIN{printf "%.3f", 500/$(CLK_MHZ)}') \
             -D TIMER_HALF_NS=$(shell awk 'BEGIN{printf "%.3f", 500000/$(TIMER_KHZ)}')

simulate_dual_core: firmware sim_files_dual
	iverilog -D SIM -D DUAL_CORE $(APP_DEFS) $(SIM_DEFS) $(BOOT_DEFS) $(CLK_DEFS) -o rtl_sim \
	    rtl/define.v $(SIM_TB) rtl/servant/* rtl/serv/* $(SIM_SNN) rtl/syntzulu_dual_core/* $(SIM_LIB)
	vvp rtl_sim

simulate_quad_core: firmware sim_files_quad
	iverilog -D SIM -D QUAD_CORE $(APP_DEFS) $(SIM_DEFS) $(BOOT_DEFS) $(CLK_DEFS) -o rtl_sim \
	    rtl/define.v $(SIM_TB) rtl/servant/* rtl/serv/* $(SIM_SNN) rtl/syntzulu_quad_core/* $(SIM_LIB)
	vvp rtl_sim

# Netlist simulations are slow, and dumping every signal of the netlist to a VCD file
# makes them several times slower. The dump is therefore off by default here:
# use VCD=1 to get the waveform file (tb_<core>_core_PS.vcd post-synthesis, tb_<core>_core_PL.vcd post-layout).
VCD ?= 0
# POWER=1: run for the Genus power estimation. The testbench dumps to the VCD only the
# interval holding the selected inference and idle windows, writes their instants to
# sim/results/<app>/power_windows.txt and stops (see "POWER WINDOWS" in the testbench).
# WINDOW=N selects which occurrence (default 2).
POWER  ?= 0
WINDOW ?= 2
ifeq ($(POWER),1)
NETLIST_VVP_ARGS := +power +window=$(WINDOW)
else ifeq ($(VCD),1)
NETLIST_VVP_ARGS :=
else
NETLIST_VVP_ARGS := -none
endif

# ---- Import synthesized netlist from OpenROAD ----
# PS_SRC is the file taken from the results folder: the netlist written by synthesis by
# default. With REMOVE_ABC_BUFFERS the buffers inserted by ABC are still in 1_synth.v; a
# lighter netlist, without them, can be written from the floorplan database with
#   openroad: read_db 2_1_floorplan.odb ; write_verilog 2_1_floorplan.v
# and simulated with:  make simulate_service_ihp_quad_core_PostSintesi PS_SRC=2_1_floorplan.v
PS_SRC ?= 1_synth.v

# HEARTBEAT=<ns>: print the simulated time every <ns> nanoseconds, to see how fast a
# netlist simulation is advancing (e.g. HEARTBEAT=1000000 -> one line per simulated ms).
HEARTBEAT ?=
HEARTBEAT_ARG = $(if $(HEARTBEAT),+heartbeat=$(HEARTBEAT))
netlist_dual_core:
	cp $(ORFS_RESULTS)/SYNtzulA_DualCore/$(call orfs_variant,dual)/$(PS_SRC) $(PS_NETLIST_DIR)/DualCore.v

netlist_quad_core:
	cp $(ORFS_RESULTS)/SYNtzulA_QuadCore/$(call orfs_variant,quad)/$(PS_SRC) $(PS_NETLIST_DIR)/QuadCore.v

# ---- Post-synthesis (imports the netlist first) ----
# Same netlist for every application: with IEEG the Memory 2 is preloaded with the initial
# thresholds instead of the deltas, and the iEEG firmware and flash are used.
simulate_service_ihp_dual_core_PostSintesi: netlist_dual_core firmware sim_files_dual
	iverilog -D PS -D SIM -D DUAL_CORE $(APP_DEFS) $(MEM2_DEF) $(BOOT_DEFS) $(CLK_DEFS) -o rtl_sim \
	    rtl/define.v $(SIM_TB) $(PS_RTL) sim/tb/nettype_wire.v $(PS_NETLIST_DIR)/DualCore.v
	vvp rtl_sim $(NETLIST_VVP_ARGS) $(HEARTBEAT_ARG)

simulate_service_ihp_quad_core_PostSintesi: netlist_quad_core firmware sim_files_quad
	iverilog -D PS -D SIM -D QUAD_CORE $(APP_DEFS) $(MEM2_DEF) $(BOOT_DEFS) $(CLK_DEFS) -o rtl_sim \
	    rtl/define.v $(SIM_TB) $(PS_RTL) sim/tb/nettype_wire.v $(PS_NETLIST_DIR)/QuadCore.v
	vvp rtl_sim $(NETLIST_VVP_ARGS) $(HEARTBEAT_ARG)

# ---- Post-layout netlist: from OpenROAD if a layout is there, otherwise the one in the repo ----
# The final netlists are kept in the repository (ORFS_netlists/final_layout/<Core>.v, as written
# by OpenROAD), so the post-layout simulation works without running the flow. When the ORFS
# results folder holds a 6_final.v, it replaces the copy in the repository; otherwise the copy
# in the repository is used as it is.
# If the ORFS run exists but has not reached the end (synthesis done, no 6_final.v), the import
# stops with an error instead of silently simulating the netlist of an older layout;
# USE_REPO_NETLIST=1 forces the copy in the repository.
# The netlist is compiled as it is: the testbench preloads the memory of the encoding.
USE_REPO_NETLIST ?= 0
define IMPORT_PL_NETLIST
	@src=$(ORFS_RESULTS)/SYNtzulA_$(1)/$(call orfs_variant,$(2))/6_final.v; \
	 dst=$(PL_NETLIST_DIR)/$(1).v; \
	 if [ -f $$src ]; then \
	     if cmp -s $$src $$dst; then echo "post-layout netlist: $$dst (same as the ORFS result)"; \
	     else cp $$src $$dst; echo "post-layout netlist: $$dst updated from $$src"; fi; \
	 elif [ -f $$(dirname $$src)/1_synth.v ] && [ "$(USE_REPO_NETLIST)" != "1" ]; then \
	     echo "ERROR: the ORFS run in $$(dirname $$src) has no 6_final.v: the flow is not finished."; \
	     echo "       The netlist in the repository ($$dst) may belong to an older layout."; \
	     echo "       Wait for the flow, or add USE_REPO_NETLIST=1 to simulate the netlist in the repository."; \
	     exit 1; \
	 elif [ -f $$dst ]; then echo "post-layout netlist: $$dst from the repository (no ORFS result in $$src)"; \
	 else echo "post-layout netlist not found: neither $$src nor $$dst"; exit 1; fi
endef

netlist_layout_dual_core:
	$(call IMPORT_PL_NETLIST,DualCore,dual)

netlist_layout_quad_core:
	$(call IMPORT_PL_NETLIST,QuadCore,quad)

# ---- Post-layout (imports the final netlist first) ----
simulate_service_ihp_dual_core_PostLayout: netlist_layout_dual_core firmware sim_files_dual
	iverilog -D PS -D PL -D SIM -D DUAL_CORE $(APP_DEFS) $(MEM2_DEF) $(BOOT_DEFS) $(CLK_DEFS) -o rtl_sim \
	    rtl/define.v $(SIM_TB) $(PS_RTL) sim/tb/nettype_wire.v $(PL_NETLIST_DIR)/DualCore.v
	vvp rtl_sim $(NETLIST_VVP_ARGS) $(HEARTBEAT_ARG)

simulate_service_ihp_quad_core_PostLayout: netlist_layout_quad_core firmware sim_files_quad
	iverilog -D PS -D PL -D SIM -D QUAD_CORE $(APP_DEFS) $(MEM2_DEF) $(BOOT_DEFS) $(CLK_DEFS) -o rtl_sim \
	    rtl/define.v $(SIM_TB) $(PS_RTL) sim/tb/nettype_wire.v $(PL_NETLIST_DIR)/QuadCore.v
	vvp rtl_sim $(NETLIST_VVP_ARGS) $(HEARTBEAT_ARG)

# ---- Genus power estimation package ----
#   make simulate_service_ihp_quad_core_PostLayout POWER=1 SKIP_BOOT=1
#   make genus_power CORE=quad                 (sEMG and CORNER=typ by default; add IEEG or APP=ieeg)
# Builds genus_scripts/SYNtzulA_<Dual|Quad>Core_<variant>(.zip), same name as the ORFS results
# folder, with the Genus scripts for the inference, idle, SPI and UART windows, the libs, the
# final netlist/sdc/spef and the post-layout VCD (tb_<core>_core_PL.vcd).
CORE   ?= quad
CORNER ?= typ
GENUS_ARGS ?=

.PHONY: genus_power
genus_power:
	python3 tools/gen_genus_power.py --core $(CORE) --app $(SIM_APP) --variant $(call orfs_variant,$(CORE)) --corner $(CORNER) $(GENUS_ARGS)
