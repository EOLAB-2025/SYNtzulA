/*   
   iEEG firmware for SYNtzulA: spike detection encoding.

   Compared with the sEMG application (delta modulation) the pace changes: the spike
   detection accumulates the spikes over SAMPLES_PER_STEP consecutive samples and only
   after the last one passes them to the network.

   The samples arrive one per timer period (TIME in constants.h and the frequency of the
   timer clock), so the network runs one inference every SAMPLES_PER_STEP periods.
   Every interrupt does the same thing: it starts the loading of a sample and asks for the
   turn-off of the whole system. The hardware counts the samples of the step and, after
   the last one, runs the inference before turning off; the inference may last longer than
   a timer period, in which case the following samples are loaded while the network works.
   With SEND_UART = 1 the outputs are collected at the first interrupt that finds the
   inference ready; with SEND_UART = 0 the firmware does not look at the inference at all.
   See irq_entry().

   The timer interrupt routine is a naked routine written in assembly that ends with mret.
   Its constants and its state (flash address of the next sample) stay in the registers
   s0-s9 from one interrupt to the next: main() loads them
   and then only loops, so nothing else uses the registers. See irq_entry().

   REAL TIME. The work of the processor for a sample must end before the next timer
   interrupt (80 us at 12.5 kHz). For this reason the outputs are not sent on the UART by default
   (SEND_UART = 0): 8 bytes take 96 clock cycles per bit, about 110 us at 70 MHz, longer
   than the sampling period. The outputs stay readable in V_INFERENCE until the next inference.

   At startup it sets the encoding and network registers:
     ENCODING_SELECT    = spike detection
     ENCODING_CHANNELS  = channels of the encoding
     SNN_INPUT_CHANNELS = inputs of the first layer of the SNN
*/

#include <stdint.h>

#include "riscv-csr.h"
#include "riscv-interrupts.h"
#include "timer.h"
#include "peripherals.h"
#include "constants.h"

#define DEV_WRITE(addr, val)    (*((volatile uint32_t *)(addr)) = val)

// 1 = sends the two outputs on the UART after every inference (not compatible with the
// real-time sampling, see the header); 0 = no transmission
#ifndef SEND_UART
#define SEND_UART 0
#endif
#define DEV_READ(addr)          (*((volatile uint32_t *)(addr)))

// the value of a macro as text, for the assembly blocks
#define STR_(x) #x
#define STR(x)  STR_(x)

// timer isr: one sample per interrupt (naked: no code added by the compiler, it ends with mret)
void irq_entry(void) __attribute__((naked, aligned(4)));

// Load SNN weight or sample (blocking)
static void load_data(uint32_t spi_addr, uint32_t snn_addr, uint32_t spi_read_size);
// bytes sent on the UART for each potential (2 or 4): set in main from the POTENTIAL_WIDTH register
volatile uint32_t potential_bytes = 2;
#if SEND_UART
// called only from the assembly of irq_entry()
void send_potentials(uint32_t n) __attribute__((used, noinline));
inline static void uart_send(uint32_t data);
#endif

// "addi" of irq_entry(): the immediate is 12 bits signed
_Static_assert(SAMPLE_BYTES < 2048, "SAMPLE_BYTES does not fit in the addi of irq_entry()");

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

	// One timer interrupt per sample: period = (TIME+2) clock cycles of the slow clock.
	mtimer_set_raw_time_cmp(TIME);

	// WARNING: this block must remain the last thing main() does.
	// It loads the registers used by irq_entry() (see the table there), enables the timer
	// interrupt and loops forever: the loop is inside the block, so no instruction of the
	// compiler runs after the registers have been loaded. Every interrupt is taken in the
	// loop and mret returns to it.
	__asm__ volatile (
		"li   s0,  " STR(GATE_ENC) "\n"
		"li   s1,  " STR(CLOCK_GATING) "\n"
		"li   s2,  " STR(SPI_ADDR) "\n"
		"li   s3,  " STR(SPI_START_ADDR) "\n"
		"li   s4,  " STR(SAMPLE_ADDR) "\n"
		"li   s5,  " STR(VALID_INFERENCE) "\n"
		"li   s7,  " STR(GATE_GENERAL) "\n"
		"li   s8,  " STR(VALID_INFERENCE_RST) "\n"
		"li   s9,  1\n"
		"li   t0, 128\n"        // MIE.MTIE: timer interrupt
		"csrs mie, t0\n"
		"csrsi mstatus, 8\n"    // MSTATUS.MIE: global enable
		"1: j 1b\n"
	);
	__builtin_unreachable();
}

// One timer period = one sample. One network step = SAMPLES_PER_STEP samples, counted by the
// hardware (SD_BIN_SIZE register): after the last sample of a step the spikes go to the
// network and the inference starts on its own.
//
// Every interrupt runs the same sequence:
//   1. only with SEND_UART = 1: if an inference is ready (VALID_INFERENCE = 1), sends the two
//      outputs of the network on the UART, then clears VALID_INFERENCE.
//      This comes before the start of the sample: the outputs are read with the network idle,
//      also when the new sample is the one that starts the next inference.
//      With SEND_UART = 0 nobody collects the outputs, so VALID_INFERENCE is neither read nor
//      cleared: it only tells a new inference from one already seen and has no effect on the
//      hardware (the network sets it again at every inference and overwrites the outputs).
//      The routine is then the same, instruction by instruction, for every sample.
//   2. turns on the encoding (GATE_ENC) and starts the loading of the sample
//   3. asks at once for the turn-off of the whole system (GATE_GENERAL)
//
// After the request the hardware (clock_gating.v) stops the processor clock right after the
// write, before the mret, and the general clock when the sample has been read, the spike
// detection has processed it and, if the sample started an inference, the network has finished.
// At the next timer the processor runs the pending mret and, the interrupt being still high,
// enters the routine again.
//
// The inference may last longer than a timer period: the general clock then stays on across
// the timer, the following samples are loaded and encoded while the network works, and
// (SEND_UART = 1) the outputs are collected at the first interrupt after the end of the inference.
// The inference must end before the last sample of the next step is delivered: the hardware
// does not hold back the spikes of a new step while the network is still working.
//
// The same sequence written in C, to read the logic, is in irq_entry_reference.c (not compiled).
//
// NAKED ROUTINE
//   The compiler adds no instruction: no register is saved or restored, which is correct
//   because the interrupted code is the empty loop at the end of main(). The routine ends
//   with mret, which returns to the loop and re-enables the interrupts (MSTATUS.MIE is
//   restored from MPIE).
//   Each instruction of the processor (bit serial) takes about 36 clock cycles, about 70 for
//   loads, stores and branches. To keep short the part in which only the processor works
//   (before the start of the SPI read), addresses, constants and state stay in registers
//   that are never reloaded:
//
//     s0  GATE_ENC                 s5  address of VALID_INFERENCE      (SEND_UART = 1 only)
//     s1  address of CLOCK_GATING  s7  GATE_GENERAL
//     s2  address of SPI_ADDR      s8  address of VALID_INFERENCE_RST  (SEND_UART = 1 only)
//     s3  address of SPI_START     s9  1
//     s4  flash address of the
//         next sample
//
//   t0 is a temporary. Only s registers hold values across a call: send_potentials()
//   (SEND_UART = 1) preserves them, as every C function does.
//
// CONSTRAINTS
//   - an mret executed while the timer interrupt is still high makes execution re-enter here
//     for the same interrupt, loading one extra sample. The interrupt stays high for two clock
//     cycles of the slow clock (counter at TIME+1 and at 0). No wait is needed: the hardware
//     stops the processor clock right after the turn-off request, before the mret, which runs
//     at the next timer.
//   - the turn-off is asked by the write of GATE_GENERAL, and the processor stops after that write.
//   - a turn-off request still pending at the next timer (general clock never stopped) is
//     cleared by the hardware: the routine does not have to clear it.
#if SEND_UART
// outputs of an inference that ended since the previous interrupt: collected before the start
// of the sample, while the network is idle. The network has two outputs: the potentials of
// neurons 0 and 1 of the last layer.
#define ISR_COLLECT_OUTPUTS \
		"lw   t0, 0(s5)\n"                      /* VALID_INFERENCE */ \
		"beqz t0, 1f\n" \
		"li   a0, 2\n" \
		"call send_potentials\n" \
		"sw   s9,   0(s8)\n"                    /* VALID_INFERENCE_RST = 1 */ \
		"sw   zero, 0(s8)\n"                    /* VALID_INFERENCE_RST = 0 */ \
		"1:\n"
#else
#define ISR_COLLECT_OUTPUTS ""
#endif

void irq_entry(void) {
	__asm__ (
		ISR_COLLECT_OUTPUTS

		// Wakes up the encoding: this write turns its clock (clk_enc) back on.
		// The encoding clock stops by itself at the end of every sample, so it must be restarted
		// here, before the SPI read: the samples read from the flash are stored in the input
		// buffer, which runs on that same clock.
		"sw   s0, 0(s1)\n"                      // CLOCK_GATING = GATE_ENC

		// flash address of the sample, updated before the start of the read so that nothing is
		// left to do after it
		"sw   s4, 0(s2)\n"                      // SPI_ADDR = flash address of the sample
		"addi s4, s4, " STR(SAMPLE_BYTES) "\n"

		// starts the loading of the sample and asks at once for the turn-off of the whole
		// system. The hardware stops the processor clock right after the write of the request and keeps
		// the general clock on until the sample has been read from the flash, the spike
		// detection has processed it and the inference, if this sample starts one, has ended.
		"sw   s9,  0(s3)\n"                     // SPI_START = 1
		"sw   s7,  0(s1)\n"                     // CLOCK_GATING = GATE_GENERAL

		// runs at the next timer interrupt, when the processor clock is back on: it returns to the
		// loop of main() and, the interrupt being still high, execution enters here again
		"mret\n"
	);
}

// Sends on the UART the potentials of the first n neurons of the output layer, each one from the
// most significant byte. Each read of V_INFERENCE + 4*k returns the potential of
// neuron k sign-extended to 32 bits. The bytes per value depend on the hardware
// precision (POTENTIAL_WIDTH in rtl/define.v): 2 up to 16 bits, 4 beyond.
#if SEND_UART
void send_potentials(uint32_t n) {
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
#endif

static void load_data(uint32_t spi_addr, uint32_t snn_addr, uint32_t spi_read_size) {
    DEV_WRITE(SPI_ADDR, spi_addr);
    DEV_WRITE(SNN_ADDR, snn_addr);
    DEV_WRITE(SPI_READ_SIZE_ADDR, spi_read_size);
    DEV_WRITE(SPI_START_ADDR, 1);
    while(DEV_READ(SPI_START_ADDR));
}

#if SEND_UART
inline static void uart_send(uint32_t data) {
	DEV_WRITE(UART_DATA_ADDR, data);
    DEV_WRITE(UART_SEND_ADDR, 1);
    while(!DEV_READ(UART_READY_ADDR));
}
#endif

