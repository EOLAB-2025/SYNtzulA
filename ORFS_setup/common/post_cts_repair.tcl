##############################################################################
# Copied from SYNtzulu-Conv/ORFS_setup (the numbers quoted in the comments below were
# measured on that design). SYNtzulA shows the same pattern in its August 2025 runs:
# quad core 0 slew violations up to CTS, 424 at global route, 750 at finish, with
# "Using max wire length 23868um" in the resizer logs.
# post_cts_repair.tcl - hooked in as POST_CTS_TCL by config_dual_core.mk / config_quad_core.mk
#
# WHY THIS EXISTS
#
# In variant 1 the slew violation count per stage was:
#
#     3_4_place_resized      0        <- resizer says the design is clean
#     3_5_place_dp           0
#     4_1_cts                0
#     5_1_grt              816        <- routing disagrees
#     6_finish             939
#
# Nothing degrades between CTS and global route. What changes is the source of
# the parasitics: up to CTS they are estimated from the placement, from global
# route on they are real. estimate_parasitics -placement builds a Steiner tree
# in free space and multiplies its length by the unit RC of setRC.tcl - but in
# a floorplan that is 86 % macro by area the nets do not run in free space,
# they run around the blocks. The real wire is far longer than the estimate,
# so repair_design finds nothing to do while the placement can still be
# changed, and by the time the truth arrives the cells are frozen: at global
# route it found 644 slew violations and managed to insert exactly 1 buffer.
#
# The second half of the story is RSZ-0058 in 3_4_place_resized.log:
#
#     [INFO RSZ-0058] Using max wire length 23868um
#
# 23.8 mm of allowed unbuffered wire on a 3.23 mm die. That is the default
# OpenROAD computes when -max_wire_length is not given, and ORFS never gives
# it (there is no flow variable for it). So the "this net is too long, break
# it" rule can never fire, and the ONLY thing that can trigger buffering at
# placement time is the slew/cap check - the one running on the estimate that
# is wrong. Hence 0 violations found, hence no buffers, hence 939 at the end.
#
# WHAT THIS DOES
#
# Forces the wire length criterion to a value that means something on this die.
# 600 um is roughly a fifth of the core edge: a net longer than that on this
# floorplan is almost certainly detouring around a macro. Every such net gets
# split into <= 600 um segments with a buffer at each cut, which restores the
# edge and turns one quadratic RC segment into two shorter ones.
#
# Tune 600 by how many buffers it inserts (RSZ-0038 in the log). Too small and
# it floods the channels, too large and nothing happens.
##############################################################################

# The parasitics currently in memory are whatever CTS left behind; re-estimate
# before asking repair_design to make decisions from them.
estimate_parasitics -placement

# -slew_margin/-cap_margin are PERCENTAGES: the Tcl wrapper of repair_design
# routes both through rsz::parse_percent_margin_arg. Overfixing by 20 % is the
# headroom against the underestimate described above. Keep these in step with
# SLEW_MARGIN / CAP_MARGIN in config_dual_core.mk / config_quad_core.mk.
repair_design -max_wire_length 600 -slew_margin 20 -cap_margin 20 -verbose

# MANDATORY, do not drop this. repair_design drops the buffers it inserts at
# the ideal coordinates it computed for them - overlapping macros, off site,
# on top of each other. Nothing legalises them afterwards, because this hook
# is the last thing scripts/cts.tcl runs before write_db.
#
# Leaving them unlegalised kills global routing with one of these per buffer:
#
#     [ERROR DRT-0073] No access point for wire595/A.
#     [ERROR DRT-0073] No access point for max_length1011/A.
#
# ("wire*" and "max_length*" are the names the resizer gives to wire length
# repair buffers, so the error names the cells this file created.)
#
# This is the same detailed_placement / check_placement pair that cts.tcl runs
# after its own repair_timing_helper, a few lines above where we are hooked in.
# The placement padding it needs is already set in this session by cts.tcl.
set result [catch {detailed_placement} msg]
if {$result != 0} {
    utl::error FLW 104 "detailed_placement failed after the post-CTS repair: $msg"
}
check_placement -verbose

# The 1014 buffers moved when they were legalised, so the parasitics computed
# before legalisation are stale. Refresh them or the report below is fiction.
estimate_parasitics -placement

# The point of this file is the numbers below, not the repair itself. If
# 3_4_place_resized still reports 0 slew violations on the next run and the
# count still explodes at 5_1_grt, then nothing has moved and the estimate is
# still hiding the problem - do not read the final slack as an improvement.
report_check_types -max_slew -max_capacitance -max_fanout -violators

##############################################################################
# Extra hold repair on the paths from spi_clk to wb_clk (SPI_TO_WB_HOLD_EXTRA, in ns).
#
# The registers of the SPI master (spi_clk tree) feed the registers of the accelerator
# interface (wb_clk tree, after the general clock gate). The two trees start from two pads
# and are not balanced with each other: on the dual core the capture clock arrives about
# 1.1 ns after the launch clock. The hold repair compensates with delay buffers on the data,
# but the latency of the gated wb_clk tree is underestimated before routing: with
# HOLD_SLACK_MARGIN = 0.3 these paths had +0.30 ns after CTS and -0.15 ns after the final
# extraction (6 violations, spi.rd_data -> aif.data1/data2).
#
# Raising HOLD_SLACK_MARGIN for the whole design is not an option: 0.7 inserted 5528 hold
# buffers instead of 554, the wire length went from 2.1 to 7.3 million um and global route
# failed with congestion (GRT-0116).
#
# So the extra margin is asked only where it is needed: a hold uncertainty between the two
# clocks is set, the hold repair is run again, and the uncertainty is removed, so that the
# SDC written by the flow and the final reports are not changed.
##############################################################################
if { [info exists ::env(SPI_TO_WB_HOLD_EXTRA)] && $::env(SPI_TO_WB_HOLD_EXTRA) ne "" } {
    puts "Extra hold repair spi_clk -> wb_clk: $::env(SPI_TO_WB_HOLD_EXTRA) ns"
    set_clock_uncertainty -hold $::env(SPI_TO_WB_HOLD_EXTRA) \
        -from [get_clocks spi_clk] -to [get_clocks wb_clk]
    # -setup_margin: without it the hold buffers may use up the setup slack down to zero
    # (first try: the path to wmem0_2047/A_MEN went from 0.73 to 0.03 ns of setup slack).
    repair_timing -hold -hold_margin $::env(HOLD_SLACK_MARGIN) \
        -setup_margin $::env(SETUP_SLACK_MARGIN) -verbose
    unset_clock_uncertainty -hold -from [get_clocks spi_clk] -to [get_clocks wb_clk]

    set result [catch {detailed_placement} msg]
    if {$result != 0} {
        utl::error FLW 105 "detailed_placement failed after the spi_clk -> wb_clk hold repair: $msg"
    }
    check_placement -verbose
    estimate_parasitics -placement
}
