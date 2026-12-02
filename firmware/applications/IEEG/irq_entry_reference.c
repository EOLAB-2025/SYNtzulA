/*
   iEEG application: the timer interrupt routine written in C.

   REFERENCE ONLY. This file is not compiled into the firmware (firmware/Makefile builds
   main.c only). The routine that runs on the chip is irq_entry() in main.c, written in
   assembly; this is the same sequence, statement by statement, to read the logic.

   Why the real one is in assembly: the processor is bit serial (about 36 clock cycles for a
   simple instruction, about 70 for loads, stores and branches). The assembly routine keeps
   addresses, constants and state in the registers s0-s9 from one interrupt to the next and
   saves no register. Compiled from C, the routine would reload them and save the registers
   at every interrupt, lengthening the time in which only the processor works.

   Keep this file aligned with irq_entry() in main.c when the sequence changes.
*/

#include <stdint.h>

#include "peripherals.h"
#include "timer.h"
#include "constants.h"

#define DEV_WRITE(addr, val)    (*((volatile uint32_t *)(addr)) = val)
#define DEV_READ(addr)          (*((volatile uint32_t *)(addr)))

#ifndef SEND_UART
#define SEND_UART 0
#endif
#if SEND_UART
void send_potentials(uint32_t n);
#endif

// state kept from one interrupt to the next (in main.c: register s4)
static uint32_t sample_addr = SAMPLE_ADDR;   // flash address of the next sample

// the interrupt attribute makes the compiler end the routine with mret
void irq_entry_reference(void) __attribute__((interrupt));

void irq_entry_reference(void) {
#if SEND_UART
	// outputs of an inference that ended since the previous interrupt: collected here, before
	// the start of the sample, while the network is idle. The network has two outputs: the
	// potentials of neurons 0 and 1 of the last layer.
	// With SEND_UART = 0 nobody collects the outputs and VALID_INFERENCE is neither read nor
	// cleared: it has no effect on the hardware.
	if (DEV_READ(VALID_INFERENCE) != 0) {
		send_potentials(2);
		DEV_WRITE(VALID_INFERENCE_RST, 1);
		DEV_WRITE(VALID_INFERENCE_RST, 0);
	}
#endif

	// Wakes up the encoding: this write turns its clock (clk_enc) back on.
	// The encoding clock stops by itself at the end of every sample, so it must be restarted
	// here, before the SPI read: the samples read from the flash are stored in the input
	// buffer, which runs on that same clock.
	DEV_WRITE(CLOCK_GATING, GATE_ENC);

	// flash address of the sample, updated before the start of the read so that nothing is
	// left to do after it
	DEV_WRITE(SPI_ADDR, sample_addr);
	sample_addr += SAMPLE_BYTES;

	// starts the loading of the sample and asks at once for the turn-off of the whole system
	// (GATE_GENERAL). The hardware (clock_gating.v) stops the processor clock right after the
	// write and keeps the general clock on until the sample has been read from the flash, the
	// spike detection has processed it and the inference, if this sample starts one (the
	// hardware counts the samples of the step), has ended.
	DEV_WRITE(SPI_START_ADDR, 1);
	DEV_WRITE(CLOCK_GATING, GATE_GENERAL);
	// the return (mret) runs at the next timer interrupt, when the processor clock is back
	// on; the interrupt being still high, execution enters the routine again
}
