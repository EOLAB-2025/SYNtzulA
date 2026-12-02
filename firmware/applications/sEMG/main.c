/*   
   This firmware is written for SYNtzulu: A Tiny RISC-V-Controlled SNN
   Processor for Real-Time Sensor Data Analysis on Low-Power FPGAs.

   Baremetal main program with timer interrupt.

   This firmware demonstrates a baremetal implementation of a simple 
   RISC-V program with a timer-based interrupt mechanism. It manages 
   synaptic weight loading, sample loading, inference execution, 
   and result transmission via UART.

   Designed for educational and experimental purposes.
*/

#include <stdint.h>

// RISC-V CSR definitions and access classes
#include "riscv-csr.h"
#include "riscv-interrupts.h"
#include "timer.h"
#include "peripherals.h"
#include "constants.h"

#define DEV_WRITE(addr, val)    (*((volatile uint32_t *)(addr)) = val)
#define DEV_READ(addr)          (*((volatile uint32_t *)(addr)))

// timer isr
static void irq_entry(void);

// Load SNN weight or sample
static void load_data(uint32_t spi_addr, uint32_t snn_addr, uint32_t spi_read_size); // blocking

// Load SNN sample (assuming snn_addr and spi_read_size are kept from the settings in main() )
static void load_sample(uint32_t spi_addr);
static void load_inference(uint32_t spi_addr);

// Read SNN inference via UART
static void read_inference(uint32_t inference_addr);
inline static void uart_send(uint32_t data);

// Read sample mem
static void read_sample_mem();
// send inference 
static void send_inference();
static void send_potentials(uint32_t n);

// bytes sent on the UART for each potential (2 or 4): set in main from the POTENTIAL_WIDTH register
volatile uint32_t potential_bytes = 2;

// sample address
volatile uint32_t sample_addr = 0;

int main(void) {
	// enable clocks	
	DEV_WRITE(CLOCK_GATING, 0);     

	// encoding and network: encoding used, channels of the encoding, inputs of the first layer of the SNN
	DEV_WRITE(ENCODING_SELECT,    ENCODING_TYPE);
	DEV_WRITE(ENCODING_CHANNELS,  CHANNELS);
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

	// Global interrupt disable
	clear_csr(mstatus, MSTATUS_MIE_BIT_MASK);
	write_csr(mie, 0);

	// Setup the IRQ handler entry point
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

	// load data of first time step
	load_data(SAMPLE_ADDR,   5,  CHANNELS);
	sample_addr = SAMPLE_ADDR + CHANNELS;

	// Setup timer at every sample time. Before the sending on the UART: this way the interrupt, high
	// since reset, has already gone low when the interrupts are enabled, and the first one arrives with the edge.
	mtimer_set_raw_time_cmp(TIME);

	// tx first inference
	send_inference();	
	// Enable MIE.MTI
	set_csr(mie, MIE_MTI_BIT_MASK);
	// Global interrupt enable 
	set_csr(mstatus, MSTATUS_MIE_BIT_MASK);

    while (1);
    
    return 0;
}

// One timer period:
//   1. the timer turns the general clock back on and the processor enters here
//   2. the processor starts the loading of the sample and turns itself off (GATE_CPU):
//      SPI, encoding and network work on their own
//   3. when the inference is ready the hardware turns the processor back on, which sends the results on the UART
//   4. the processor turns off the whole system: only the timer stays on, which restarts from point 1
static void irq_entry(void)  {	

	// Wakes up the encoding: this write turns its clock (clk_enc) back on.
	// The encoding clock stops by itself at the end of every sample, so it must be restarted
	// here, before the SPI read: the samples read from the flash are stored in the input
	// buffer, which runs on that same clock.
	// Writing only GATE_ENC also sets the other bits of the register to 0, which clears any
	// turn-off request left from the previous sample.
	DEV_WRITE(CLOCK_GATING, GATE_ENC);

	// Load new samples
	DEV_WRITE(SPI_ADDR, sample_addr);
        DEV_WRITE(SPI_START_ADDR, 1);
	sample_addr += CHANNELS;

	// turns off the processor: the hardware turns it back on when VALID_INFERENCE goes to 1.
	// If the inference were already ready the request would have no effect.
	DEV_WRITE(CLOCK_GATING, GATE_CPU);

	// check: at wake-up the inference is already ready and the loop exits immediately
	while(DEV_READ(VALID_INFERENCE) == 0); 

	// tx inference via uart
	// the potentials of the true outputs of the network (OUTPUTS), without the padding neurons
	send_potentials(OUTPUTS);
	DEV_WRITE(VALID_INFERENCE_RST, 1);		
	DEV_WRITE(VALID_INFERENCE_RST, 0);

	// spegne tutto il sistema: resta acceso solo il timer, che al prossimo
	// interrupt riaccende il clock generale
	DEV_WRITE(CLOCK_GATING, GATE_SERV);
	DEV_WRITE(CLOCK_GATING, GATE_GENERAL);
   	
}

// Sends on the UART the potentials of the first n neurons of the output layer, each one from the
// most significant byte. Each read of V_INFERENCE + 4*k returns the potential of
// neuron k sign-extended to 32 bits. The bytes per value depend on the hardware
// precision (POTENTIAL_WIDTH in rtl/define.v): 2 up to 16 bits, 4 beyond.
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

inline static void load_sample(uint32_t spi_addr) {
    DEV_WRITE(SPI_ADDR, spi_addr);
    DEV_WRITE(SPI_START_ADDR, 1);
}

inline static void uart_send(uint32_t data) {
	DEV_WRITE(UART_DATA_ADDR, data);
    DEV_WRITE(UART_SEND_ADDR, 1);
    while(!DEV_READ(UART_READY_ADDR));
}

inline static void read_inference(uint32_t inference_addr) {
    uint16_t inference = (uint16_t)DEV_READ(inference_addr);
    DEV_WRITE(UART_DATA_ADDR, inference>>8);
    DEV_WRITE(UART_SEND_ADDR, 1);
    while(!DEV_READ(UART_READY_ADDR));
    DEV_WRITE(UART_DATA_ADDR, inference);
    DEV_WRITE(UART_SEND_ADDR, 1);
    while(!DEV_READ(UART_READY_ADDR));
}

inline static void load_inference(uint32_t inference_addr) {
    uint16_t inference = (uint16_t)DEV_READ(inference_addr);
    DEV_WRITE(UART_DATA_ADDR, inference>>8);
    DEV_WRITE(UART_DATA_ADDR, inference);
}

static void read_sample_mem() {
	uint32_t k,dummy; 
		for(k=0;k<8*4;k=k+4) {
			dummy = DEV_READ(SAMPLE_MEM+k);
			uart_send(dummy>>8);
			uart_send(dummy); 
		}
}

static void send_inference() {
	// turns off the processor until the inference is ready (see irq_entry)
	DEV_WRITE(CLOCK_GATING, GATE_CPU);
	while(DEV_READ(VALID_INFERENCE) == 0);
	// the potentials of the true outputs of the network (OUTPUTS), without the padding neurons
	send_potentials(OUTPUTS);
	DEV_WRITE(VALID_INFERENCE_RST,1);		
	DEV_WRITE(VALID_INFERENCE_RST,0);
}
