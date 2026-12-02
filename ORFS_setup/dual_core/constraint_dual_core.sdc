#################################################################### Design 
current_design service_ihp_chip

#################################################################### System clock
set clk_name  wb_clk
set clk_port_name wb_clk
set clk_period 8
set clk_port [get_ports $clk_port_name]
create_clock -name $clk_name -period $clk_period $clk_port

#################################################################### SPI clock
# Second clock from the pad, for the SPI master and its control only: twice the frequency of
# wb_clk and synchronous with it (same source, rising edges aligned at the pads). The paths
# between the two domains are therefore timed, on one period of spi_clk; the pulses from the SPI
# control to the accelerator interface last two cycles of spi_clk (spi_acc_control.v).
set spi_clk_period [expr {$clk_period / 2.0}]
create_clock -name spi_clk -period $spi_clk_period [get_ports spi_clk]

#################################################################### Clock of the timer in charge of the gating
# 122 kHz: with TIME = 8 the timer period is 10 cycles = 82 us, one sample at 12.2 kHz (iEEG).
# It also covers the 10 kHz used by the sEMG application.
set clk_name  timer_clk
set clk_port_name timer_clk
set clk_period 8197
set clk_port [get_ports $clk_port_name]
create_clock -name $clk_name -period $clk_period $clk_port

set_max_fanout 8 [current_design]

################################################################## timer_clk is asynchronous to wb_clk and spi_clk
# The timer pad is driven by an independent source: no path to or from it has a fixed phase, so
# setup and hold checks across the domains are meaningless. The timer interrupt goes through a
# two flip-flop synchronizer (clock_gating.v); the processor reads of the timer counter (mtime)
# are not synchronized.
set_clock_groups -asynchronous -group [get_clocks {wb_clk spi_clk}] -group [get_clocks timer_clk]


################################################################## snn_address (destination of the SPI data) -> weight memories: two clock cycles.
# The firmware writes it only while the SPI is stopped, long before the first data arrives.
# -from on the flip-flops (get_cells): from the Q pin OpenSTA ignores the constraint.
# Same constraint as the quad core; it replaces the old set_max_delay constraints.

set snn_addr_regs [get_cells {service_ihp.acc_top.aif.snn_address[*]$_DFFE_PP_}]
set weight_mem_in [get_pins  {service_ihp.mosquito.snn_lp_i.wmem.wmem*/A_WEN
                              service_ihp.mosquito.snn_lp_i.wmem.wmem*/A_MEN
                              service_ihp.mosquito.snn_lp_i.wmem.wmem*/A_ADDR[*]
                              service_ihp.mosquito.snn_lp_i.wmem.wmem*/A_DIN[*]
                              service_ihp.mosquito.snn_lp_i.wmem.wmem*/A_BM[*]}]

set_multicycle_path 2 -setup -from $snn_addr_regs -to $weight_mem_in
set_multicycle_path 1 -hold  -from $snn_addr_regs -to $weight_mem_in
