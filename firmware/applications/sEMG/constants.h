#define WEIGHT_DEPTH 8192
#define CHANNELS 16
#define TIME 48
#define INPUT_CHANNELS 32
#define NEURON_1 32
#define NEURON_2 32
#define NEURON_3 16
#define NEURON_4 16      // 2 real outputs, padded to 16 (multiple of 4) with zero weights
// true outputs of the network: only these go on the UART (the padding neurons are always 0)
#define OUTPUTS 2
#define LAYERS 4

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
#define NEURON_RESET 0

#define WEIGHT_1_ADDR 1048576
#define WEIGHT_2_ADDR WEIGHT_1_ADDR+WEIGHT_DEPTH
#define WEIGHT_3_ADDR WEIGHT_2_ADDR+WEIGHT_DEPTH
#define WEIGHT_4_ADDR WEIGHT_3_ADDR+WEIGHT_DEPTH
#define SAMPLE_ADDR   WEIGHT_4_ADDR+WEIGHT_DEPTH

// 0 = delta modulation, 1 = spike detection (see peripherals.h)
#define ENCODING_TYPE 0
