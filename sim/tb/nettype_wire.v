// Va messo sulla riga di comando subito PRIMA di una netlist (sintesi o finale).
//
// I file del testbench e di rtl/servant impostano `default_nettype none, che vale anche
// per i file compilati dopo. La netlist finale scritta da OpenROAD usa alcune reti senza
// dichiararle (gli anelli di alimentazione del pad ring, es.
// \IO_CORNER_NORTH_WEST_INST.iovss_RING , collegati ai bondpad): con "none" la
// compilazione si ferma su quelle. Qui si torna al comportamento standard del Verilog.
`default_nettype wire
