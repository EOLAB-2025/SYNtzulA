// Unico file di configurazione dell'hardware.
// E' il primo file della lista sia in simulazione (Makefile) sia in sintesi
// (VERILOG_FILES in orfs_setup), quindi le sue macro valgono per tutti i file che seguono.

// ---------------------------------------------------------------------------------
// Parametri della rete
// INPUT_SPIKE_1 e' il massimo hardware di ingressi della SNN e di canali dell'encoding.
// NEURON_1..4 sono i valori di reset dei registri della topologia (il firmware puo'
// riscriverli; il massimo hardware e' MAX_NEURONS = 128 per layer).
// Decay e soglie non sono qui: li scrive il firmware nei registri.
// ---------------------------------------------------------------------------------
`define DW 8
`define INPUT_CHANNELS 16
`define INPUT_SPIKE_1 128
`define NEURON_1 64
`define NEURON_2 128
`define NEURON_3 64
`define NEURON_4 16

// ---------------------------------------------------------------------------------
// Funzioni incluse nell'hardware
// ---------------------------------------------------------------------------------
`define CONFIGURABILITY       // topologia della rete dai registri (ingressi, neuroni per layer, numero di layer)
`define ACCESSIBILITY
//`define UART_HP
`define LOW_POWER

// ---------------------------------------------------------------------------------
// Solo testbench: cartella dei file dell'applicazione (sim/mem, sim/target, sim/results).
// Si sceglie l'iEEG con -D IEEG sulla riga di comando, altrimenti sEMG.
// ---------------------------------------------------------------------------------
`ifdef IEEG
	`define PATH "ieeg"
`else
	`define PATH "emg"
`endif
