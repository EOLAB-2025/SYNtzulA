export DESIGN_NAME     = service_ihp_chip
export PLATFORM        = ihp-sg13g2
export DESIGN_NICKNAME = SYNtzulA_DualCore
export FLOW_VARIANT    = spike_detection_final

export DIE_AREA   =   0   0 2230 2285
export CORE_AREA  = 285 285 1945 2000


# define.v must be read first: its macros (network parameters, CONFIGURABILITY, LOW_POWER, ...)
# are used by the files that follow.
export VERILOG_INCLUDE_DIRS = /home/luca/SYNtzulA/rtl

export VERILOG_FILES =    /home/luca/SYNtzulA/rtl/define.v \
                          /home/luca/SYNtzulA/rtl/syntzulu_common/* \
                          /home/luca/SYNtzulA/rtl/syntzulu_dual_core/* \
                          /home/luca/SYNtzulA/rtl/memorie_ihp/* \
                          /home/luca/SYNtzulA/rtl/serv/* \
                          /home/luca/SYNtzulA/rtl/servant/*                        
 			
export SDC_FILE      =   ./designs/$(PLATFORM)/SYNtzulA/dual_core/constraint_dual_core.sdc

export ADDITIONAL_GDS  = ./platforms/ihp-sg13g2/gds/RM_IHPSG13_1P_256x48_c2_bm_bist.gds \
                         ./platforms/ihp-sg13g2/gds/RM_IHPSG13_1P_256x64_c2_bm_bist.gds \
                         ./platforms/ihp-sg13g2/gds/RM_IHPSG13_2P_256x32_c2_bm_bist.gds \
                         ./platforms/ihp-sg13g2/gds/RM_IHPSG13_1P_2048x64_c2_bm_bist.gds \
                         ./platforms/ihp-sg13g2/gds/RM_IHPSG13_1P_1024x64_c2_bm_bist.gds 
 
export ADDITIONAL_LEFS = ./platforms/ihp-sg13g2/lef/RM_IHPSG13_1P_256x48_c2_bm_bist.lef \
                         ./platforms/ihp-sg13g2/lef/RM_IHPSG13_1P_256x64_c2_bm_bist.lef \
                         ./platforms/ihp-sg13g2/lef/RM_IHPSG13_2P_256x32_c2_bm_bist.lef \
                         ./platforms/ihp-sg13g2/lef/RM_IHPSG13_1P_2048x64_c2_bm_bist.lef \
                         ./platforms/ihp-sg13g2/lef/RM_IHPSG13_1P_1024x64_c2_bm_bist.lef 

export ADDITIONAL_LIBS = ./platforms/ihp-sg13g2/lib/RM_IHPSG13_1P_256x48_c2_bm_bist_typ_1p20V_25C.lib \
                         ./platforms/ihp-sg13g2/lib/RM_IHPSG13_1P_256x64_c2_bm_bist_typ_1p20V_25C.lib \
                         ./platforms/ihp-sg13g2/lib/RM_IHPSG13_2P_256x32_c2_bm_bist_typ_1p20V_25C.lib \
                         ./platforms/ihp-sg13g2/lib/RM_IHPSG13_1P_2048x64_c2_bm_bist_typ_1p20V_25C.lib \
                         ./platforms/ihp-sg13g2/lib/RM_IHPSG13_1P_1024x64_c2_bm_bist_typ_1p20V_25C.lib 
                                            
export MACRO_PLACEMENT = ./designs/$(PLATFORM)/SYNtzulA/dual_core/placement_dual_core.cfg

export FOOTPRINT_TCL = $(DESIGN_HOME)/$(PLATFORM)/SYNtzulA/dual_core/pad_dual_core.tcl
export PDN_TCL = $(DESIGN_HOME)/$(PLATFORM)/SYNtzulA/dual_core/pdn_dual_core.tcl


export PLACE_DENSITY = 0.7

# Same flow settings as the quad core (see config_quad_core.mk for the measurements
# behind each one). Floorplan, macro placement, density and PDN stay those of the dual core.

# Remove the buffers inserted by ABC at the start of floorplan: OpenROAD re-buffers later
# on the real placement.
export REMOVE_ABC_BUFFERS = 1

# ABC script without the liberty wire-load models: they are chosen by area in steps, so the
# number of buffers inserted by ABC can jump when the area of the design crosses a step.
# Needs the SYNTH_ABC_SCRIPT hook in ORFS scripts/synth_preamble.tcl.
export SYNTH_ABC_SCRIPT = ./designs/$(PLATFORM)/SYNtzulA/common/abc_speed_no_wireload.script

export  HOLD_SLACK_MARGIN = 0.3
# Extra hold margin, in ns, only on the paths from spi_clk to wb_clk: with 0.3 ns alone they
# closed at -0.15 ns (6 violations). See common/post_cts_repair.tcl.
export SPI_TO_WB_HOLD_EXTRA = 0.4
# Quad core: 3 ns was not reachable on an 8 ns clock (global route failed with GRT-0232);
# 0.3 ns left no reserve for the ~1 ns lost between global route and the final extraction.
export SETUP_SLACK_MARGIN = 1

# ---------------------------------------------------------------------------
#  Flow fixes ported from SYNtzulu-Conv (scripts in ORFS_setup/common, each one
#  documents its reason). ENABLED as on the quad core: pad nets do-not-touch,
#  slew/cap margin, max wire length, Metal3 wire RC. Disabled: PDN check.
# ---------------------------------------------------------------------------
# Keep the resizer from inserting cells between a pad and the chip pin.
export POST_FLOORPLAN_TCL = ./designs/$(PLATFORM)/SYNtzulA/common/pad_nets_dont_touch.tcl

# Check the power grid connectivity right after pdngen (stage 2_4) instead of at
# the end of the flow. SKIP_PDN_CHECK=1 turns a failure into a warning.
#export POST_PDN_TCL = ./designs/$(PLATFORM)/SYNtzulA/common/check_pdn.tcl

# Slew/cap repair. In the August 2025 runs the slew violations were 0 up to CTS
# and appeared only at global route (quad: 424, then 750 at finish; dual: 155,
# then 403): the pre-route wire estimate is optimistic on a macro dominated
# floorplan, and repair_design could not split long nets because ORFS never
# passes -max_wire_length (the default was 23868 um).
#   SLEW_MARGIN / CAP_MARGIN are PERCENTAGES (the old CAP_MARGIN = 0.1 was 0.1 %)
#   MAX_WIRE_LENGTH is used at placement and CTS through REPAIR_HELPERS_TCL,
#   which platforms/ihp-sg13g2/setRC.tcl sources when the variable is set
#   SIGNAL_WIRE_RC_LAYER is read by the same setRC.tcl
export SLEW_MARGIN = 20
export  CAP_MARGIN = 20
export REPAIR_HELPERS_TCL   = ./designs/$(PLATFORM)/SYNtzulA/common/repair_helpers.tcl
export MAX_WIRE_LENGTH      = 600
export POST_CTS_TCL         = ./designs/$(PLATFORM)/SYNtzulA/common/post_cts_repair.tcl
export PRE_GLOBAL_ROUTE     = ./designs/$(PLATFORM)/SYNtzulA/common/pre_global_route.tcl
export SIGNAL_WIRE_RC_LAYER = Metal3

export GDS_ALLOW_EMPTY = RM_IHPSG13_1P_BITKIT_16x2_LE_con_edge_lr|RM_IHPSG13_1P_BITKIT_16x2_LE_con_tap_lr|RM_IHPSG13_1P_BITKIT_16x2_TAP_LR|RM_IHPSG13_1P_BITKIT_16x2_POWER_ramtap|RM_IHPSG13_1P_BITKIT_16x2_LE_con_corner|RM_IHPSG13_1P_BITKIT_16x2_CORNER|RM_IHPSG13_1P_BITKIT_16x2_TAP|RM_IHPSG13_1P_BITKIT_16x2_EDGE_TB|RM_IHPSG13_2P_BITKIT_16x2_CORNER|RM_IHPSG13_2P_BITKIT_16x2_EDGE_TB|RM_IHPSG13_2P_BITKIT_16x2_LE_con_corner|RM_IHPSG13_2P_BITKIT_16x2_LE_con_edge_lr

