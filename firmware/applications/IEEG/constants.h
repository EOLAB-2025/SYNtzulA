#define WEIGHT_DEPTH 8192
#define CHANNELS 96
// 16-bit samples in spike detection: 2 bytes per channel in the flash, the most significant one first
#define SAMPLE_BYTES (2*CHANNELS)
// spike detection settings (SD_BIN_SIZE_ADDR, SD_THR_GAIN_ADDR, SD_REF_PERIOD_ADDR registers):
// samples per bin = per inference, threshold gain, refractory period in samples
#define SAMPLES_PER_STEP 12
#define SD_THR_GAIN 5
#define SD_REF_PERIOD 12
#define ENCODING_TYPE 1
// one timer interrupt per sample; the network runs one inference every SAMPLES_PER_STEP periods.
// period = (TIME+2) clock cycles of the timer clock: with TIME 6 and a 100 kHz timer clock, 8 clock cycles = 80 us (12.5 kHz sampling)
#define TIME 6
#define LAYERS 4
#define INPUT_CHANNELS 96
#define NEURON_1 64
#define NEURON_2 128
#define NEURON_3 64
#define NEURON_4 16

// decay (multiplier, 4096 = no decay) and threshold of each layer
#define VOLTAGE_DECAY_1 (4096-410)
#define VOLTAGE_DECAY_2 (4096-410)
#define VOLTAGE_DECAY_3 (4096-410)
#define VOLTAGE_DECAY_4 (4096-205)
#define THRESHOLD_1 64
#define THRESHOLD_2 64
#define THRESHOLD_3 64
// output layer: unreachable threshold (the hardware saturates it to the precision of the potential)
#define THRESHOLD_4 0x7FFFFFFF
// reset after a spike (NEURON_RESET_ADDR register): 0 = to zero, 1 = subtraction of the threshold
#define NEURON_RESET 1

#define WEIGHT_1_ADDR 1048576
#define WEIGHT_2_ADDR WEIGHT_1_ADDR+WEIGHT_DEPTH
#define WEIGHT_3_ADDR WEIGHT_2_ADDR+WEIGHT_DEPTH
#define WEIGHT_4_ADDR WEIGHT_3_ADDR+WEIGHT_DEPTH
#define SAMPLE_ADDR   WEIGHT_4_ADDR+WEIGHT_DEPTH
