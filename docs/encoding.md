# Encoding

The encoding front-end converts the raw samples of the sensor channels into spikes for the
network. It contains two encodings that share the same memories, selected at run time with
`ENCODING_SELECT`:

| `ENCODING_SELECT` | Encoding | Sample width | Max channels | Network inputs per channel | Inference |
|---|---|---|---|---|---|
| 0 (reset) | Delta modulation (DM) | 8 bits | 64 | 2 | Every sample |
| 1 | Spike detection (SD) | 16 bits | 128 | 1 | Every `SD_BIN_SIZE` samples (reset 10) |

Both cores use the same encoding: `rtl/syntzulu_common/encoding_slot.sv`, instance
`encoding_slot_i` in `Syntzulu.sv`. All the blocks below run on `clk_enc`.

```
SPI (16-bit words) --> input_buffer --> encoding_slot_emg  (DM) --+--> 4-bit spike groups --> network
                       (256x48)         encoding_slot_ieeg (SD) --+
                                         |-- mem48 (memory 1)
                                         |-- mem64 (memory 2)
```

## Input buffer

`rtl/syntzulu_common/input_buffer.sv`, on a `RM_IHPSG13_1P_256x48` macro (16 bits used).

- The SPI controller writes the sample as 16-bit words. With `SNN_ADDR` = 5 every word goes
  to the buffer, at consecutive addresses.
- When the last word of the sample has been written, the buffer becomes ready.
- The encoding then pulls one channel at a time with a ready/next handshake: it asserts
  `next`, and the buffer answers one cycle later with the value and `valid`. Only one channel
  is in flight, so a single-port memory is enough.
- In SD, one word holds one 16-bit channel. In DM, one word holds two 8-bit channels; the
  upper byte comes out first.
- The value is sign-extended to 16 bits.

Flash layout of one sample:

| Encoding | Bytes per sample | Order |
|---|---|---|
| DM | `CHANNELS` | One signed byte per channel, channel 0 first |
| SD | `2*CHANNELS` | Two bytes per channel, most significant first, channel 0 first |

The number of channels is `ENCODING_CHANNELS`. It must be a multiple of 4; nothing in the
hardware checks it.

## Shared memories

| Memory | Macro | Delta modulation | Spike detection |
|---|---|---|---|
| Memory 1 (`mem48`) | `RM_IHPSG13_1P_256x48` | Tracked value of each channel (8 bits) | Previous two samples `{x[n-2], x[n-1]}` (32 bits) |
| Memory 2 (`mem64`) | `RM_IHPSG13_1P_256x64` | Delta of each channel (8 bits, read only) | `{REF, NEX_THR, THR}` (49 bits) |

One word per channel. Only the selected encoding reaches the memories.

Memory 2 is **preloaded only in simulation** (`MEM2_INIT_FILE`): `sim/mem/emg/delta.txt` for DM,
`sim/mem/ieeg/thr.txt` for SD. On the chip there is no path to write it from the processor or
the SPI. See [Known limitations](known_limitations.md).

## Delta modulation

Files: `encoding_slot_emg.sv`, `delta_modulator_multichannel_ihp.v`.

For each channel, with `x` the new sample, `old` the tracked value (memory 1) and `delta` the
channel delta (memory 2), all 8-bit signed:

```
if      x < old - delta:  negative spike;  old = old - delta
else if x > old + delta:  positive spike;  old = old + delta
else:                     no spike
```

The tracked value moves by at most one delta per sample.

- Every channel produces two network inputs: positive and negative spike.
- The spikes of two consecutive channels form one 4-bit group:
  `{pos[2k], neg[2k], pos[2k+1], neg[2k+1]}`.
- With `n` channels the network has `2n` inputs, so `SNN_INPUT_CHANNELS` = `2 * ENCODING_CHANNELS`.
- Every sample triggers one inference.
- Throughput: 4 `clk_enc` cycles per channel.
- Memory 1 has no reset: the tracked values start from the contents of the memory.

## Spike detection

Files: `encoding_slot_ieeg.sv`, `spike_detector_ihp.sv`, `mean_removing_filter_ihp.v`,
`threshold_ihp.sv`, `detection_ihp.sv`, `spike_binning.sv`.

Pipeline for each channel, with 16-bit signed samples:

1. **Mean-removing filter.** `e = | x[n] - (x[n-1] + x[n-2]) / 2 |`. The division rounds
   toward zero. The two previous samples are in memory 1.
2. **Adaptive threshold.** For each channel, `NEX_THR` accumulates `e` over a window of
   `WINDOW` = 8192 samples. At the end of the window `THR = NEX_THR >> 13`, the mean of `e`
   over the window, and the accumulation restarts. The window counter is shared by all channels
   and advances once per sample.
3. **Detection.** A spike is emitted when `e > gain * THR` and the channel is not refractory.
   The gain is the `SD_THR_GAIN_ADDR` register (1 to 15, reset 4).
4. **Refractory period.** After a spike, the channel stays silent for the next `R - 1` samples,
   with `R` the `SD_REF_PERIOD_ADDR` register (1 to 16, reset 10): at most one spike every `R`
   samples per channel. The counter is stored in memory 2 on 4 bits, sized on the maximum 16.
5. Four consecutive channels form one 4-bit group. The lowest channel is the most significant bit.

Throughput: 7 `clk_enc` cycles per channel.

### Binning

`spike_binning.sv` ORs the spikes of each group over `B` consecutive samples, with `B` the
`SD_BIN_SIZE_ADDR` register (1 to 16, reset 10).

- Samples 1 to `B - 1` of the window are only accumulated: the network is not woken up.
- After the last group of sample `B`, all the groups are streamed to the network, one
  per cycle, and the inference starts.
- With samples at 1 kHz and `B` = 10, the network runs every 10 ms.

The iEEG firmware writes `SAMPLES_PER_STEP` (`firmware/applications/IEEG/constants.h`) into
`SD_BIN_SIZE_ADDR` and uses the same value to count the samples of a bin.

### Thresholds at start-up

`THR` starts from memory 2. In simulation it is preloaded with `sim/mem/ieeg/thr.txt`, computed
by the Python model. It is updated for the first time after 8192 samples.

## Output to the network

The encoding outputs a stream of 4-bit spike groups with a valid signal and an "active group"
flag (at least one spike in the group). The network stores only the active groups, so silent
inputs cost no processing time. See [SNN core](snn_core.md#event-driven-scheduling).

## Parameters

| Parameter | Value | Where |
|---|---|---|
| `CHANNELS` | 128 (`INPUT_SPIKE_1`) | Maximum channels; DM uses at most half |
| `SD_DW`, `DM_DW` | 16, 8 | Sample width |
| `ORDER` | 2 | Filter order. Only 2 is implemented. |
| `WINDOW` | 8192 | Threshold window, in samples |
| `REF_PERIOD` | 16 | Maximum refractory period, in samples (the value is `SD_REF_PERIOD_ADDR`) |
| `MAX_BIN` | 16 | Maximum samples per network step in SD (the value is `SD_BIN_SIZE_ADDR`) |

The bit-accurate Python models of both encodings are in `training_scripts/common/syntzula_hw.py`.

---
Previous: [Clock gating](clock_gating.md) · Next: [SNN core](snn_core.md) · [Index](README.md)
