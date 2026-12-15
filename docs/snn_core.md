# SNN core

The network engine is `snn_lp` (`rtl/syntzulu_<dual|quad>_core/snn_lp.sv`), instantiated in
`Syntzulu.sv`. It runs a fully connected feed-forward spiking network with leaky
integrate-and-fire neurons. The topology, decays and thresholds are set by the firmware at run
time.

## Hierarchy

```
Syntzulu ("mosquito")
├── encoding_slot_i              see encoding.md
└── snn_lp_i                     clk_snn; read port of the state memories on clk_pmem
    ├── weight memory            dual: wmem (weights_mem_ihp_dc_v2)  quad: weight_mem (weights_mem_ihp_qc_v4)
    ├── layer_lp_l1_i … l<N>_i   one per core: 2 (dual) or 4 (quad)
    │   ├── conv_i               4 weights × 4 spikes per cycle, accumulator
    │   └── neuron_lp_i
    │       └── Voltage_i        integrator + neuron state memory (RM_IHPSG13_2P_256x32)
    ├── stack_1, stack_2         addresses of the active input groups (ping-pong)
    └── spike_mem_1, spike_mem_2 spikes of the current and the next layer (ping-pong, 32 × 4 bits)
```

The files that differ between the variants are `Syntzulu.sv`, `snn_lp.sv`, `layer_lp.sv` and
`neuron_lp.sv`. Everything else is in `rtl/syntzulu_common/`.

## Neuron model

For every neuron, once per inference (time step):

```
I    = sum over the inputs i of  w_i * s_i              (w_i: 8-bit signed weight, s_i: input spike 0/1)
V    = trunc0( V * decay / 4096 ) + I                    (trunc0: rounds toward zero)
if V >= threshold:  spike = 1,  V = 0  (NEURON_RESET = 0)  or  V = V - threshold  (NEURON_RESET = 1)
else:               spike = 0
```

- `decay` (14 bits) and `threshold` (signed) are per layer, from the registers
  `VOLTAGE_DECAY_x` and `THRESHOLD_x`. `decay` = 4096 means no leak.
- `V` has `POTENTIAL_WIDTH` bits (32 on the chip, configurable 16–32 in `rtl/define.v`). The sum
  wraps on overflow; there is no saturation.
- The reset after a spike is chosen by `NEURON_RESET_ADDR` (`0x407B_0000`), for the whole
  network: 0 = to zero (reset value), 1 = subtraction of the threshold, as `reset_mechanism="subtract"`
  in snnTorch. The comparison is `V >= threshold` (snnTorch uses `>`). There is no refractory
  period in the network.
- The state is kept between inferences in the neuron state memories. It is cleared only by the
  chip reset.
- A neuron whose inputs are all silent still gets its leak update.

Implementation: `conv.sv` (synaptic current, 18 bits), `integrator.sv` (4-stage pipeline:
multiply, shift with rounding toward zero, add, compare), `integrator_and_fifo.sv`.

The **output layer** normally has threshold `0x7FFFFFFF`, so it never spikes: the network
output is the membrane potential of the output neurons, not a spike count.

The bit-accurate model is `snn_int` in `training_scripts/common/syntzula_hw.py`.

## Topology

| Register | Meaning | Hardware limit | Set in `rtl/define.v` by |
|---|---|---|---|
| `SNN_INPUT_CHANNELS` | Inputs of layer 1 | 128 | `INPUT_SPIKE_1` |
| `NEURON_1_ADDR` … `NEURON_4_ADDR` | Neurons of each layer | 128 each | `NEURON_1` … `NEURON_4` |
| `LAYERS_ADDR` | Number of layers | 4 | fixed |

The firmware writes the topology in these registers at run time (see
[Register map](register_map.md)). The hardware limit of each layer is a macro of `rtl/define.v`:
`NEURON_1` … `NEURON_4` are the maximum number of neurons of layers 1 to 4, and they are also
the reset values of the registers. They size the hardware: the register and counter widths
(largest layer), the spike memories (largest number of inputs of a layer) and the addressing of
the neuron state memories (sum of the four). Changing them needs a new synthesis.

Each macro must be a multiple of 4 and at most 128, the limit of the weight address. The sum
of the four must not exceed 512 on the dual core and 1024 on the quad core, because each core
has 256 words of neuron state.

### Limits

- Inputs and neurons per layer: multiples of 4, at most 128.
- Weight memory: Σ over the layers of (inputs/4) · (neurons/2) ≤ 4096 words on the dual core,
  Σ (inputs/4) · (neurons/4) ≤ 2048 words on the quad core. These are the same condition:
  at most 4096 × 64 bits of weights. The hardware does not check it.
- Total neurons: a multiple of 8 on the dual core, of 16 on the quad core (export scripts).
- The training and export flow supports exactly 4 layers.
- Fewer real outputs than neurons: pad the output layer to a multiple of 4 (or more, to meet the
  total-neuron rule) with zero-weight neurons, and read only the real ones. Both example
  applications have 2 real outputs padded to 16.

Example: the default topology 128 → 64 → 128 → 64 → 16 uses 3200 words on the dual core.
A 4 × 128 × 128 network would need 8192 and does not fit.

## Weight memory

### Layout

The weights are stored layer after layer, with no gaps ("compact" layout). Within a layer,
for neuron group `g` and input group `j` (4 inputs):

```
word = layer_base + g * (inputs_of_layer / 4) + j
```

- Dual core: a 64-bit word holds 4 inputs × 2 neurons (group `g` = neuron pair). Neuron `2g`
  uses bits [31:0] (core 1), neuron `2g+1` bits [63:32] (core 2).
- Quad core: a 128-bit word holds 4 inputs × 4 neurons (group `g` = 4 neurons), one 32-bit
  slice per core.
- Within a 32-bit slice, the most significant byte is the weight of the first input of the group.

The read address is computed with an accumulator instead of multipliers: a register
`group_base` adds the words of one neuron group after each group, and resets after the last
group of the last layer. `weight_rd_addr = group_base + spike_rd_addr`.

### Loading

The weights are loaded from the SPI flash with four transfers, one per write lane
(`SNN_ADDR` = 1 … 4). Each transfer writes 8192 bytes: one 16-bit lane of every word.

| Lane | Dual core: bits written | Quad core: bits written |
|---|---|---|
| 1 | [31:16] | [63:48] |
| 2 | [15:0] | [47:32] |
| 3 | [63:48] | [31:16] |
| 4 | [47:32] | [15:0] |

On the quad core the write side is a 4096 × 64 space: words 0–2047 go to the macros of cores
1–2, words 2048–4095 to the macros of cores 3–4.

The flash images are generated by `training_scripts/common/syntzula_hw.py`. The quad image is
derived from the dual one by `tools/flash_dual_to_quad.py`. See [Training](training.md).

## Event-driven scheduling

The layers are processed one after the other. Within a layer all the cores work in lockstep:
each core updates one neuron of the current group, using the same input spikes and its own
slice of the weight word.

1. The spikes of the layer input are written in a spike memory as 4-bit groups. At the same
   time, the address of every group with at least one spike is pushed on a stack.
2. For each neuron group, the stack replays the addresses of the active groups only. For each
   address the spike memory and the weight memory are read, and each core adds up to 4 weights.
3. When all the active groups have been read, each core updates the membrane potential of its
   neuron. The output spike goes into the other spike memory and stack, which hold the input of
   the next layer.
4. When all the neuron groups have been processed, the layer counter advances and the two
   spike memories swap roles.

The cost of a layer is proportional to (neuron groups) × (active input groups), so sparse
inputs are faster. An empty layer input still updates every neuron (leak only).

At the end of the last layer, `snn_done` pulses: the network clock turns off and
`VALID_INFERENCE` is set.

## Neuron state memories and outputs

Each core has one dual-port `RM_IHPSG13_2P_256x32` memory (`bram_fifo.sv`). It holds the
potentials of the neurons of that core, in processing order: layer 1, layer 2, …, last layer.
Port A (on `clk_snn`) writes the new potentials. Port B reads the old potential before each
update, and the processor reads the outputs through it (on `clk_pmem`).

There is no separate output buffer:

- When the last layer starts, a register stores where its first neuron is in the memory.
- A processor read of `V_INFERENCE + 4*n` selects core `n mod 2` (dual) or `n mod 4` (quad) and
  reads word `last_layer_start + n/2` (or `n/4`) from port B.
- The value is sign-extended to 32 bits.
- The network has priority on port B. The processor reads the outputs after the inference,
  while the network is idle.

The outputs stay readable until the next inference updates the last layer.

## Debug access

With `ACCESSIBILITY` defined, the processor can read the two spike memories (`SPIKE_MEM_1`,
`SPIKE_MEM_2`) and read or write the input buffer (`SAMPLE_MEM`). See [Register map](register_map.md).

---
Previous: [Encoding](encoding.md) · Next: [Firmware](firmware.md) · [Index](README.md)
