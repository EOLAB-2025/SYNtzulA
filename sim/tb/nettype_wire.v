// It must be put on the command line right BEFORE a netlist (synthesis or final).
//
// The testbench and rtl/servant files set `default_nettype none, which also applies
// to the files compiled afterwards. The final netlist written by OpenROAD uses some nets without
// declaring them (the power rings of the pad ring, e.g.
// \IO_CORNER_NORTH_WEST_INST.iovss_RING , connected to the bondpads): with "none" the
// compilation stops on those. Here we go back to the standard Verilog behaviour.
`default_nettype wire
