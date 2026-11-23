/*   
   Firmware iEEG per SYNtzulA: encoding a spike detection.

   Rispetto all'applicazione sEMG (delta modulation) cambia il ritmo: la spike
   detection accumula gli spike su SAMPLES_PER_STEP campioni consecutivi e solo
   dopo l'ultimo li passa alla rete. Quindi si caricano SAMPLES_PER_STEP campioni,
   si aspetta l'inferenza e la si trasmette via UART, senza interrupt del timer.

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

// Load SNN weight or sample (blocking)
static void load_data(uint32_t spi_addr, uint32_t snn_addr, uint32_t spi_read_size);
inline static void uart_send(uint32_t data);
// wait for the inference and send it via UART
static void send_inference();

int main(void) {
	// enable clocks	
	DEV_WRITE(CLOCK_GATING, 0);     

	// encoding e rete: encoding usato, canali dell'encoding, ingressi del primo layer della SNN
	DEV_WRITE(ENCODING_SELECT,    ENCODING_TYPE);
	DEV_WRITE(ENCODING_CHANNELS,  CHANNELS);
	DEV_WRITE(SNN_INPUT_CHANNELS, INPUT_CHANNELS);

	// topologia della rete: neuroni per layer e numero di layer
	DEV_WRITE(NEURON_1_ADDR, NEURON_1);
	DEV_WRITE(NEURON_2_ADDR, NEURON_2);
	DEV_WRITE(NEURON_3_ADDR, NEURON_3);
	DEV_WRITE(NEURON_4_ADDR, NEURON_4);
	DEV_WRITE(LAYERS_ADDR,   LAYERS);

	// neuroni: decay e soglia di ogni layer (il layer di uscita ha la soglia irraggiungibile)
	DEV_WRITE(VOLTAGE_DECAY_1_ADDR, VOLTAGE_DECAY_1);
	DEV_WRITE(VOLTAGE_DECAY_2_ADDR, VOLTAGE_DECAY_2);
	DEV_WRITE(VOLTAGE_DECAY_3_ADDR, VOLTAGE_DECAY_3);
	DEV_WRITE(VOLTAGE_DECAY_4_ADDR, VOLTAGE_DECAY_4);
	DEV_WRITE(THRESHOLD_1_ADDR, THRESHOLD_1);
	DEV_WRITE(THRESHOLD_2_ADDR, THRESHOLD_2);
	DEV_WRITE(THRESHOLD_3_ADDR, THRESHOLD_3);
	DEV_WRITE(THRESHOLD_4_ADDR, THRESHOLD_4);

	// nessun interrupt: i campioni vengono caricati in sequenza
    clear_csr(mstatus, MSTATUS_MIE_BIT_MASK);
    write_csr(mie, 0);
	
	// wait for uButton to be pressed on iCEBreaker board
	DEV_WRITE(SERVANT_GPIO_ADDR,0xaaaaaaaa);
	while(DEV_READ(SERVANT_GPIO_ADDR) & 0xf0000000);
	DEV_WRITE(SERVANT_GPIO_ADDR,0x55555555);

    // Load synaptic weights from flash
    load_data(WEIGHT_1_ADDR, 1, WEIGHT_DEPTH);
    load_data(WEIGHT_2_ADDR, 2, WEIGHT_DEPTH);
    load_data(WEIGHT_3_ADDR, 3, WEIGHT_DEPTH);
    load_data(WEIGHT_4_ADDR, 4, WEIGHT_DEPTH);

	uint32_t sample_addr = SAMPLE_ADDR;
	uint32_t i;

    while (1) {
		// un passo della rete = SAMPLES_PER_STEP campioni da CHANNELS byte.
		// load_data ritorna a lettura finita; l'encoding elabora il campione mentre
		// il processore prepara la lettura successiva.
		for(i=0;i<SAMPLES_PER_STEP;i=i+1) {
			load_data(sample_addr, 5, CHANNELS);
			sample_addr += CHANNELS;
		}
		send_inference();
	}
    
    return 0;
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

static void send_inference() {
	while(DEV_READ(VALID_INFERENCE) == 0);
	int volatile potential;
	int i;		
	for(i=0;i<8*4;i=i+4) {
			potential = DEV_READ(V_INFERENCE+i); 
			uart_send(potential>>8);			
			uart_send(potential);			
			uart_send(potential>>24);			
			uart_send(potential>>16);		
		}
	DEV_WRITE(VALID_INFERENCE_RST,1);		
	DEV_WRITE(VALID_INFERENCE_RST,0);
}
