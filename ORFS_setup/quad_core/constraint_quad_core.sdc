#################################################################### Design 
current_design service_ihp_chip

#################################################################### Clock del sistema 
set clk_name  wb_clk
set clk_port_name wb_clk
set clk_period 8
set clk_port [get_ports $clk_port_name]
create_clock -name $clk_name -period $clk_period $clk_port

#################################################################### Clock del timer responsabile gating 
set clk_name  timer_clk
set clk_port_name timer_clk
set clk_period 100000
set clk_port [get_ports $clk_port_name]
create_clock -name $clk_name -period $clk_period $clk_port

set_max_fanout 8 [current_design]


################################################################## snn_address (destinazione dei dati SPI) -> memorie dei pesi: due cicli di clock.
# Il firmware lo scrive solo a SPI ferma, molto prima che arrivi il primo dato.
# -from sui flip-flop (get_cells): dal pin Q OpenSTA ignora il vincolo.

set snn_addr_regs [get_cells {service_ihp.acc_top.aif.snn_address[*]$_DFFE_PP_}]
set weight_mem_in [get_pins  {service_ihp.mosquito.snn_lp_i.weight_mem.mem*/A_WEN
                              service_ihp.mosquito.snn_lp_i.weight_mem.mem*/A_MEN
                              service_ihp.mosquito.snn_lp_i.weight_mem.mem*/A_ADDR[*]
                              service_ihp.mosquito.snn_lp_i.weight_mem.mem*/A_DIN[*]
                              service_ihp.mosquito.snn_lp_i.weight_mem.mem*/A_BM[*]}]

set_multicycle_path 2 -setup -from $snn_addr_regs -to $weight_mem_in
set_multicycle_path 1 -hold  -from $snn_addr_regs -to $weight_mem_in
