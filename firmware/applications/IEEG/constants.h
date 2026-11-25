#define WEIGHT_DEPTH 8192
#define CHANNELS 128
// campioni a 16 bit in spike detection: 2 byte per canale nella flash, il piu' significativo per primo
#define SAMPLE_BYTES (2*CHANNELS)
#define SAMPLES_PER_STEP 10
#define ENCODING_TYPE 1
// un interrupt del timer per campione: i campioni arrivano a 1 kHz, quindi la rete fa
// un'inferenza ogni SAMPLES_PER_STEP periodi (10 ms).
// periodo = (TIME+2) colpi del clock lento (10 kHz): TIME 8 -> 10 colpi -> 1 ms
#define TIME 8
#define LAYERS 4
#define INPUT_CHANNELS 128
#define NEURON_1 32
#define NEURON_2 64
#define NEURON_3 32
#define NEURON_4 16

// decay (moltiplicatore, 4096 = nessun decadimento) e soglia di ogni layer
#define VOLTAGE_DECAY_1 (4096-232)
#define VOLTAGE_DECAY_2 (4096-245)
#define VOLTAGE_DECAY_3 (4096-230)
#define VOLTAGE_DECAY_4 (4096-293)
#define THRESHOLD_1 51
#define THRESHOLD_2 51
#define THRESHOLD_3 51
// layer di uscita: soglia irraggiungibile (l'hardware la satura alla precisione del potenziale)
#define THRESHOLD_4 0x7FFFFFFF

#define WEIGHT_1_ADDR 1048576
#define WEIGHT_2_ADDR WEIGHT_1_ADDR+WEIGHT_DEPTH
#define WEIGHT_3_ADDR WEIGHT_2_ADDR+WEIGHT_DEPTH
#define WEIGHT_4_ADDR WEIGHT_3_ADDR+WEIGHT_DEPTH
#define SAMPLE_ADDR   WEIGHT_4_ADDR+WEIGHT_DEPTH
