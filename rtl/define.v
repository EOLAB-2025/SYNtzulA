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
`define INPUT_SPIKE_1 128
`define NEURON_1 64
`define NEURON_2 128
`define NEURON_3 64
`define NEURON_4 16

// Bit di precisione del potenziale di membrana (con segno), da 16 a 32.
// Lo stato dei neuroni e le uscite della rete sono salvati in memorie da 32 bit per
// neurone: questo parametro decide quanti bit vengono usati dall'aritmetica.
// Il firmware lo legge dal registro POTENTIAL_WIDTH (0x407A0000).
`define POTENTIAL_WIDTH 32

// Baud rate di trasmissione della UART sul chip (clock a 22,2 MHz: 96 cicli per bit).
// A 230400 baud i 16 potenziali da 32 bit dell'sEMG (64 byte) escono in circa 2,8 ms.
// La ricezione non dipende da questo valore (87 cicli per bit, vedi accelerator_top.v).
`define UART_TX_BAUD 230400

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
