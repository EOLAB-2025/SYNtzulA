// Single hardware configuration file.
// It is the first file of the list both in simulation (Makefile) and in synthesis
// (VERILOG_FILES in ORFS_setup), so its macros apply to all the files that follow.

// ---------------------------------------------------------------------------------
// Network parameters
// INPUT_SPIKE_1 is the hardware maximum of SNN inputs and of encoding channels.
// NEURON_1..4 are the hardware maximum of neurons of each layer. They size the hardware
// (register and counter widths, spike memories, neuron state addressing) and are also the
// reset values of the topology registers: the firmware writes there the real topology,
// which must not exceed these values.
// Each value must be a multiple of 4 and at most 128 (limit of the weight address).
// The sum of the four must not exceed 512 on the dual core and 1024 on the quad core
// (256 words of neuron state per core).
// Decay and thresholds are not here: the firmware writes them into the registers.
// ---------------------------------------------------------------------------------
`define INPUT_SPIKE_1 128
`define NEURON_1 128
`define NEURON_2 128
`define NEURON_3 128
`define NEURON_4 128

// Derived from the values above, do not edit:
//   MAX_NEURONS  = largest layer
//   MAX_SYNAPSES = largest number of inputs of a layer (network inputs or previous layer)
`define MAX2(a, b) (((a) > (b)) ? (a) : (b))
`define MAX_NEURONS  `MAX2(`MAX2(`NEURON_1, `NEURON_2), `MAX2(`NEURON_3, `NEURON_4))
`define MAX_SYNAPSES `MAX2(`MAX2(`INPUT_SPIKE_1, `NEURON_1), `MAX2(`NEURON_2, `NEURON_3))

// Precision bits of the membrane potential (signed), from 16 to 32.
// The neuron state and the network outputs are stored in memories of 32 bits per
// neuron: this parameter decides how many bits are used by the arithmetic.
// The firmware reads it from the POTENTIAL_WIDTH register (0x407A0000).
`define POTENTIAL_WIDTH 32

// Transmission baud rate of the UART on the chip (22.2 MHz clock: 96 cycles per bit).
// At 230400 baud the 16 32-bit potentials of the sEMG (64 bytes) come out in about 2.8 ms.
// The reception does not depend on this value (87 cycles per bit, see accelerator_top.v).
`define UART_TX_BAUD 230400

// ---------------------------------------------------------------------------------
// Features included in the hardware
// ---------------------------------------------------------------------------------
`define CONFIGURABILITY       // network topology from the registers (inputs, neurons per layer, number of layers)
`define ACCESSIBILITY
//`define UART_HP
`define LOW_POWER

// ---------------------------------------------------------------------------------
// Testbench only: folder of the application files (sim/mem, sim/target, sim/results).
// The iEEG is selected with -D IEEG on the command line, otherwise sEMG.
// TB_OUTPUT_NEURONS is the number of neurons of the output layer of the application
// (NEURON_4 in firmware/applications/<app>/constants.h): the testbench counts the
// outputs of an inference with it. Both applications have 16.
// ---------------------------------------------------------------------------------
`define TB_OUTPUT_NEURONS 16
`ifdef IEEG
    `define PATH "ieeg"
`else
    `define PATH "emg"
`endif
