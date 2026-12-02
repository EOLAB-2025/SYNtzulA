/*   
   Firmware iEEG per SYNtzulA: encoding a spike detection.

   Rispetto all'applicazione sEMG (delta modulation) cambia il ritmo: la spike
   detection accumula gli spike su SAMPLES_PER_STEP campioni consecutivi e solo
   dopo l'ultimo li passa alla rete.

   I campioni arrivano uno per periodo del timer (1 ms, vedi TIME in constants.h),
   quindi la rete fa un'inferenza ogni SAMPLES_PER_STEP periodi (10 ms).
   Dopo ogni campione il sistema viene spento del tutto e resta acceso solo il timer;
   sull'ultimo campione del passo il processore dorme durante l'inferenza, poi manda le
   due uscite della rete sulla UART e spegne tutto. Vedi irq_entry().

   All'avvio imposta i registri di encoding e rete:
     ENCODING_SELECT    = spike detection
     ENCODING_CHANNELS  = canali dell'encoding
     SNN_INPUT_CHANNELS = ingressi del primo layer della SNN
*/

#include <stdint.h>

#include "riscv-csr.h"
#include "riscv-interrupts.h"
#include "timer.h"
#include "peripherals.h"
#include "constants.h"

#define DEV_WRITE(addr, val)    (*((volatile uint32_t *)(addr)) = val)
#define DEV_READ(addr)          (*((volatile uint32_t *)(addr)))

// timer isr: un campione per interrupt
static void irq_entry(void);

// Load SNN weight or sample (blocking)
static void load_data(uint32_t spi_addr, uint32_t snn_addr, uint32_t spi_read_size);
static void send_potentials(uint32_t n);

// byte mandati sulla UART per ogni potenziale (2 o 4): impostato in main dal registro POTENTIAL_WIDTH
volatile uint32_t potential_bytes = 2;
inline static void uart_send(uint32_t data);

// indirizzo in flash del prossimo campione e posizione del campione nel passo della rete
volatile uint32_t sample_addr = 0;
volatile uint32_t sample_cnt  = 0;

int main(void) {
	// enable clocks	
	DEV_WRITE(CLOCK_GATING, 0);     

	// encoding and network: encoding used, channels of the encoding, inputs of the first layer of the SNN
	DEV_WRITE(ENCODING_SELECT,    ENCODING_TYPE);
	DEV_WRITE(ENCODING_CHANNELS,  CHANNELS);
	// spike detection: threshold gain, refractory period and samples per bin.
	// The hardware counts the samples of a bin: the firmware does not know which sample
	// starts an inference.
	DEV_WRITE(SD_THR_GAIN_ADDR,   SD_THR_GAIN);
	DEV_WRITE(SD_REF_PERIOD_ADDR, SD_REF_PERIOD);
	DEV_WRITE(SD_BIN_SIZE_ADDR,   SAMPLES_PER_STEP);
	DEV_WRITE(SNN_INPUT_CHANNELS, INPUT_CHANNELS);

	// bytes per potential on the UART, from the hardware precision
	potential_bytes = (DEV_READ(POTENTIAL_WIDTH_ADDR) > 16) ? 4 : 2;

	// network topology: neurons per layer and number of layers
	DEV_WRITE(NEURON_1_ADDR, NEURON_1);
	DEV_WRITE(NEURON_2_ADDR, NEURON_2);
	DEV_WRITE(NEURON_3_ADDR, NEURON_3);
	DEV_WRITE(NEURON_4_ADDR, NEURON_4);
	DEV_WRITE(LAYERS_ADDR,   LAYERS);
	// reset of the neurons after a spike: to zero or subtraction of the threshold
	DEV_WRITE(NEURON_RESET_ADDR, NEURON_RESET);

	// neurons: decay and threshold of each layer (the output layer has the unreachable threshold)
	DEV_WRITE(VOLTAGE_DECAY_1_ADDR, VOLTAGE_DECAY_1);
	DEV_WRITE(VOLTAGE_DECAY_2_ADDR, VOLTAGE_DECAY_2);
	DEV_WRITE(VOLTAGE_DECAY_3_ADDR, VOLTAGE_DECAY_3);
	DEV_WRITE(VOLTAGE_DECAY_4_ADDR, VOLTAGE_DECAY_4);
	DEV_WRITE(THRESHOLD_1_ADDR, THRESHOLD_1);
	DEV_WRITE(THRESHOLD_2_ADDR, THRESHOLD_2);
	DEV_WRITE(THRESHOLD_3_ADDR, THRESHOLD_3);
	DEV_WRITE(THRESHOLD_4_ADDR, THRESHOLD_4);

	// interrupts off during the configuration
	clear_csr(mstatus, MSTATUS_MIE_BIT_MASK);
	write_csr(mie, 0);

	// timer interrupt routine
	write_csr(mtvec, ((uint_xlen_t) irq_entry));

	// wait for uButton to be pressed on iCEBreaker board
	DEV_WRITE(SERVANT_GPIO_ADDR,0xaaaaaaaa);
	while(DEV_READ(SERVANT_GPIO_ADDR) & 0xf0000000);
	DEV_WRITE(SERVANT_GPIO_ADDR,0x55555555);

	// Load synaptic weights from flash
	load_data(WEIGHT_1_ADDR, 1, WEIGHT_DEPTH);
	load_data(WEIGHT_2_ADDR, 2, WEIGHT_DEPTH);
	load_data(WEIGHT_3_ADDR, 3, WEIGHT_DEPTH);
	load_data(WEIGHT_4_ADDR, 4, WEIGHT_DEPTH);

	// the samples go to the encoding (destination 5), SAMPLE_BYTES bytes per sample
	// (16 bits per channel):
	// set only once, the interrupt routine changes only the flash address
	DEV_WRITE(SNN_ADDR, 5);
	DEV_WRITE(SPI_READ_SIZE_ADDR, SAMPLE_BYTES);
	sample_addr = SAMPLE_ADDR;
	sample_cnt  = 0;



	// Un interrupt del timer per campione: periodo = (TIME+2) colpi del clock lento.
	//
	// ATTENZIONE: la chiamata e il blocco in assembly qui sotto devono restare le ultime
	// istruzioni di main(), attaccati e in quest'ordine.
	// irq_entry() non e' una vera routine di interrupt (termina con ret, non con mret):
	// ritorna all'indirizzo lasciato in ra dalla chiamata a mtimer_set_raw_time_cmp, cioe'
	// alla prima istruzione del blocco in assembly, che riabilita gli interrupt. E' lo
	// stesso meccanismo del firmware sEMG.
	// Il blocco e' in assembly perche' deve ricaricare la costante a ogni passaggio: scritto
	// in C, il compilatore teneva la maschera in un registro che la stessa istruzione
	// sovrascrive (csrrs s0,mie,s0), e al secondo passaggio l'interrupt del timer veniva
	// disabilitato invece che abilitato: il firmware elaborava un solo campione.
	mtimer_set_raw_time_cmp(TIME);
	__asm__ volatile (
		"li   t0, 128\n"        // MIE.MTIE: interrupt del timer
		"csrs mie, t0\n"
		"csrsi mstatus, 8\n"    // MSTATUS.MIE: abilitazione generale
	);

    while (1);
    
    return 0;
}

// One timer period = one sample. One network step = SAMPLES_PER_STEP samples, counted by the
// hardware (SD_BIN_SIZE register): after the last sample of a step the spikes go to the
// network and the inference starts on its own.
//
//   campioni 1 .. SAMPLES_PER_STEP-1
//     il timer riaccende il clock generale -> carica il campione -> aspetta la fine della
//     spike detection -> spegne tutto il sistema (resta acceso solo il timer)
//
//   ultimo campione del passo
//     il timer riaccende il clock generale -> avvia il caricamento del campione ->
//     spegne il processore (GATE_CPU): SPI, spike detection, binning e rete lavorano da
//     soli -> a inferenza pronta l'hardware riaccende il processore -> manda le due
//     uscite della rete sulla UART -> spegne tutto il sistema
//
// VINCOLI
//   - nessuna chiamata a funzione non inline qui dentro: una chiamata cambia ra e il
//     ret finale non tornerebbe piu' in main() (vedi il commento in fondo a main)
//   - il sistema si puo' spegnere solo quando l'interrupt del timer e' tornato basso:
//     finche' e' alto tiene azzerato gate_serv, lo spegnimento non avrebbe effetto e lo
//     stesso interrupt farebbe rientrare qui, caricando un campione in piu'. L'interrupt
//     resta alto per due colpi del clock lento (contatore a TIME+1 e a 0).
static void irq_entry(void)  {	

	uint32_t t, t2;
	volatile uint32_t wait;

	// azzera le richieste di clock gating e accende l'encoding, che si spegne da solo
	// dopo ogni campione: va fatto prima di avviare la lettura dalla flash
	DEV_WRITE(CLOCK_GATING, GATE_ENC);

	// avvia il caricamento del campione
	DEV_WRITE(SPI_ADDR, sample_addr);
	DEV_WRITE(SPI_START_ADDR, 1);
	sample_addr += SAMPLE_BYTES;
	sample_cnt  += 1;

	if (sample_cnt == SAMPLES_PER_STEP) {
		sample_cnt = 0;

		// spegne il processore: lo riaccende l'hardware quando VALID_INFERENCE va a 1.
		// Se l'inferenza fosse gia' pronta la richiesta non avrebbe effetto.
		DEV_WRITE(CLOCK_GATING, GATE_CPU);
		// controllo: al risveglio l'inferenza e' gia' pronta e il ciclo esce subito
		while(DEV_READ(VALID_INFERENCE) == 0);

		// la rete ha due uscite: i potenziali dei neuroni 0 e 1 dell'ultimo layer
		send_potentials(2);

		DEV_WRITE(VALID_INFERENCE_RST,1);
		DEV_WRITE(VALID_INFERENCE_RST,0);
	}
	else {
		// aspetta la fine della lettura dalla flash
		while(DEV_READ(SPI_START_ADDR));
		// e poi la spike detection, che impiega 7 cicli di clock per canale (circa 40 us
		// con 128 canali). Il clock generale non va fermato prima, o l'encoding resterebbe
		// a meta'. Ogni giro di questo ciclo dura circa 16 us (misurato in simulazione:
		// la variabile e' volatile e il processore seriale la rilegge e riscrive in
		// memoria a ogni giro), quindi CHANNELS/8 giri danno un margine molto ampio.
		for(wait=0;wait<CHANNELS/8;wait=wait+1);
	}

	// aspetta che l'interrupt del timer sia tornato basso (vedi VINCOLI): il contatore
	// deve essere tra 1 e TIME-1. Il contatore gira sul clock lento, non sincronizzato
	// con quello del processore: si accetta il valore solo se due letture consecutive
	// coincidono, cosi' una lettura fatta durante un cambio di valore viene scartata.
	do {
		t  = DEV_READ(RISCV_MTIME_ADDR);
		t2 = DEV_READ(RISCV_MTIME_ADDR);
	} while (t != t2 || t == 0 || t >= TIME);

	// spegne tutto il sistema: resta acceso solo il timer, che al prossimo
	// interrupt riaccende il clock generale
	DEV_WRITE(CLOCK_GATING, GATE_SERV);
	DEV_WRITE(CLOCK_GATING, GATE_GENERAL);
}

// Manda sulla UART i potenziali dei primi n neuroni del layer di uscita, ognuno dal byte
// piu' significativo. Ogni lettura di V_INFERENCE + 4*k restituisce il potenziale del
// neurone k esteso in segno a 32 bit. I byte per valore dipendono dalla precisione
// dell'hardware (POTENTIAL_WIDTH in rtl/define.v): 2 fino a 16 bit, 4 oltre.
static void send_potentials(uint32_t n) {
	uint32_t k;
	int volatile potential;
	for (k = 0; k < n; k = k + 1) {
		potential = DEV_READ(V_INFERENCE + (k << 2));
		if (potential_bytes == 4) {
			uart_send(potential>>24);
			uart_send(potential>>16);
		}
		uart_send(potential>>8);
		uart_send(potential);
	}
}

static void load_data(uint32_t spi_addr, uint32_t snn_addr, uint32_t spi_read_size) {
    DEV_WRITE(SPI_ADDR, spi_addr);
    DEV_WRITE(SNN_ADDR, snn_addr);
    DEV_WRITE(SPI_READ_SIZE_ADDR, spi_read_size);
    DEV_WRITE(SPI_START_ADDR, 1);
    while(DEV_READ(SPI_START_ADDR));
}

inline static void uart_send(uint32_t data) {
	DEV_WRITE(UART_DATA_ADDR, data);
    DEV_WRITE(UART_SEND_ADDR, 1);
    while(!DEV_READ(UART_READY_ADDR));
}

