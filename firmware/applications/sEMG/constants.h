#define WEIGHT_DEPTH 8192
#define CHANNELS 16
#define TIME 50
#define INPUT_CHANNELS 32
#define NEURON_1 32
#define NEURON_2 32
#define NEURON_3 16
#define NEURON_4 16      // 2 uscite reali, portate a 16 (multiplo di 4) con pesi a zero
// uscite vere della rete: solo queste vanno sulla UART (i neuroni di riempimento valgono sempre 0)
#define OUTPUTS 2
#define LAYERS 4

// decay (moltiplicatore, 4096 = nessun decadimento) e soglia di ogni layer
#define VOLTAGE_DECAY_1 (4096-410)
#define VOLTAGE_DECAY_2 (4096-410)
#define VOLTAGE_DECAY_3 (4096-410)
#define VOLTAGE_DECAY_4 (4096-205)
#define THRESHOLD_1 64
#define THRESHOLD_2 64
#define THRESHOLD_3 64
// layer di uscita: soglia irraggiungibile (l'hardware la satura alla precisione del potenziale)
#define THRESHOLD_4 0x7FFFFFFF

#define WEIGHT_1_ADDR 1048576
#define WEIGHT_2_ADDR WEIGHT_1_ADDR+WEIGHT_DEPTH
#define WEIGHT_3_ADDR WEIGHT_2_ADDR+WEIGHT_DEPTH
#define WEIGHT_4_ADDR WEIGHT_3_ADDR+WEIGHT_DEPTH
#define SAMPLE_ADDR   WEIGHT_4_ADDR+WEIGHT_DEPTH

// 0 = delta modulation, 1 = spike detection (vedi peripherals.h)
#define ENCODING_TYPE 0
