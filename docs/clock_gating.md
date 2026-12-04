# Clock gating

All the clock gates of the chip are in one module, `rtl/servant/clock_gating.v`, instantiated
in `rtl/servant/service_ihp.v`. Each gate is an `OPENROAD_CLKGATE` cell (latch-based integrated
clock gate). The `CLOCK_GATING` register in `accelerator_if.v` only sends requests: the rules are
all in `clock_gating.v`.

## Clock tree

```
wb_clk (pad, never stopped)
  |
  +-- gating_general --> clk_gen    everything below, and the accelerator registers, UART
                           |
                           +-- gating_serv --> clk_serv   processor, RAM, ROM, timer register, GPIO
                           +-- gating_snn  --> clk_snn    network, weight memories, write port of the neuron state memories
                           +-- gating_pmem --> clk_pmem   read port of the neuron state memories
                           +-- gating_enc  --> clk_enc    input buffer and encoding

spi_clk (pad, never stopped; twice the frequency of wb_clk, synchronous with it)
  |
  +-- gating_spi --> clk_spi        SPI master and its control

timer_clk (pad, never stopped) --> slow timer counter
```

## Rules

| Gate | Turns on | Turns off |
|---|---|---|
| general | Start of a timer period | Firmware: `GATE_GENERAL`; the clock stops once the encoding has finished the sample and the network has finished the inference |
| spi | Same enable as general | Same enable as general |
| serv | `VALID_INFERENCE` = 1 (level) | Firmware: `GATE_CPU` |
| serv | Start of a timer period | Firmware: `GATE_GENERAL`; the processor stops as soon as the write is over, without waiting for the encoding |
| snn | The input buffer starts delivering a sample that leads to an inference | The last neuron of the last layer has been updated |
| pmem | Network on, or the processor reads `V_INFERENCE` | In every other cycle |
| enc | Firmware: `GATE_ENC`; or any processor access to `SAMPLE_MEM` | The input buffer has delivered the whole sample and the encoding has been idle for 31 cycles |

During reset every gate is open, because the resets are synchronous. After reset the network
and the encoding clocks stay on until the first inference (loading of the weights and of the
first sample).

### General clock

- The timer drives `timer_tick`, a signal of the slow clock domain that toggles once per timer
  period (at the edge where the interrupt line rises), also when the period is a single slow
  clock cycle (`TIME` = 1). It goes through a two flip-flop synchronizer and a detector of both
  edges on `wb_clk`, so the gate enable always changes
  synchronously with `wb_clk`.
- The turn-off request is `GATE_GENERAL`. It is cleared by the hardware at the rising edge of
  the timer interrupt (`general_woke`), whether the clock had stopped or not. Without this, the
  request still high would turn the clock off again at once, or right after the edge if the
  encoding or the network were still working when the timer arrived.
- The turn-off waits for the encoding: the clock stops only when the encoding clock has turned
  itself off (`enc_on` low), i.e. after the sample has been read from the flash, delivered to the
  encoding and processed. The firmware can ask for the turn-off right after starting the read
  of a sample. A turn-off asked after `GATE_ENC` with no sample on its way never happens.
- The turn-off also waits for the network (`snn_on` low): an inference started by the sample
  runs to its end before the clock stops. The network turns on while the encoding is still
  delivering the sample, so the clock cannot stop between the two.
- The encoding and the network may still be working at the next timer interrupt. The clock then
  never stops: the processor wakes up, the next sample can be loaded and encoded while the
  network works, and the new turn-off request waits for both.

### Processor clock

- `GATE_CPU` is accepted only when the bus is free (the write has completed).
- The wake-up is level sensitive on `VALID_INFERENCE`. If the inference is already ready when
  `GATE_CPU` is written, the clock does not stop, so the wake-up cannot be lost.
- The request clears itself when the inference is ready.
- The processor clock also stops when the firmware asks for the general turn-off (`serv_off` in
  `clock_gating.v`), as soon as the write of the request is over. The general clock may stay on
  longer, until the sample has been encoded; the processor does not wait for it.
- It restarts on the rising edge of the timer interrupt, together with the general clock or,
  if the general clock never stopped, on its own. The processor resumes from the instruction
  where it stopped (the `mret` of the interrupt routine); the interrupt line is still high, so
  it enters the routine again. The `mret` must therefore complete within the slow clock
  cycle in which the line is high (with `TIME` = 1 the line is always high).

### Network clock

- A small state machine (`fsm_on_off`) turns it on at `snn_start` and off at `snn_done`.
- `snn_start` is "the input buffer delivers a sample and this sample wakes the network". In
  delta modulation every sample wakes the network. In spike detection only the last sample of
  each 10-sample window does.

### Potential read clock

- The read port of the neuron state memories is used by the network during an inference and by
  the processor when it reads the outputs. Its clock runs in both cases and is off otherwise.

### Encoding clock

- It turns on with `GATE_ENC` (a pulse on the register write).
- It turns off when the input buffer has delivered the whole sample (its ready signal falls)
  and the encoding then stays idle for `ENC_DRAIN` = 31 cycles. These cycles drain the pipeline
  and complete the last memory writes.
- This happens after every sample, even those that do not lead to an inference.

## Constraints for the firmware

- Write `GATE_ENC` before starting the SPI transfer of each sample: the input buffer is clocked
  by `clk_enc`.
- The work of the processor in one timer period must finish before the next timer interrupt.
  The general clock turns back on only on the rising edge of the interrupt: a turn-off
  requested after that edge lasts a whole period.
- The inference may last longer than a timer period, but it must end before the next sample
  that sends spikes to the network is delivered (every sample in delta modulation, the last
  sample of the next window in spike detection). The outputs must be read with the network idle.
- The interrupt line stays high for one cycle of the slow clock (always, with `TIME` = 1). An `mret` executed while it
  is high re-enters the interrupt routine. A routine that ends with `GATE_GENERAL` needs no
  wait: the processor clock stops before the `mret`, which runs at the next timer interrupt.
- The turn-off is asked by a single write of `GATE_GENERAL`. The processor clock stops after
  that write.
- The firmware does not have to wait for the encoding before asking for the turn-off: the
  hardware holds the general clock until the sample has been processed and the inference, if
  any, has ended. The iEEG firmware asks for the turn-off right after starting the SPI read of
  every sample.

## Typical sequence

One inference per sample, with the processor waiting for it (sEMG application). The iEEG
application uses a different sequence, see [Firmware](firmware.md#ieeg-application).

```c
// timer interrupt routine
DEV_WRITE(CLOCK_GATING, GATE_ENC);        // clears the previous requests, encoding on
DEV_WRITE(SPI_ADDR, sample_addr);
DEV_WRITE(SPI_START_ADDR, 1);             // sample: flash -> input buffer
DEV_WRITE(CLOCK_GATING, GATE_CPU);        // processor off until the inference is ready
while (DEV_READ(VALID_INFERENCE) == 0);   // exits at once after wake-up
/* read V_INFERENCE + 4*k and send it on the UART */
DEV_WRITE(VALID_INFERENCE_RST, 1);
DEV_WRITE(VALID_INFERENCE_RST, 0);
DEV_WRITE(CLOCK_GATING, GATE_GENERAL);    // everything off until the next timer interrupt
```

## Observing the gates in simulation

The GTKWave save files in `sim/gtkw/` show the gated clocks:

| File | Waveform |
|---|---|
| `clocks_rtl.gtkw` | RTL simulation (`tb_<core>_core_rtl.vcd`) |
| `clocks_PS.gtkw` | Post-synthesis simulation |
| `clocks_PL.gtkw` | Post-layout simulation |
| `read_potentials_rtl.gtkw` | RTL: the processor reading the output potentials |

Netlist simulations do not write a waveform file unless `VCD=1` is given.

---
Previous: [Architecture](architecture.md) · Next: [Encoding](encoding.md) · [Index](README.md)
