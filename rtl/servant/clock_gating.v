// Clock gating of the whole chip: the only place where a clock is stopped.
//
//   clk     --> gating_general --> clk_gen   the whole system
//   clk_gen --> gating_serv    --> clk_serv  processor
//   clk_gen --> gating_snn     --> clk_snn   network (and write of the potential memories)
//   clk_gen --> gating_enc     --> clk_enc   encoding
//   clk_gen --> gating_pmem    --> clk_pmem  read of the potential memories
//   spi_clk --> gating_spi     --> clk_spi   SPI master and its control (clock at twice the frequency)
//
//   gate      turns on                                  turns off
//   general   timer period (timer_tick)                 firmware (GATE_GENERAL), but only
//                                                       once the encoding has finished the sample
//                                                       and the network has finished the inference
//   serv      inference ready                           firmware (GATE_CPU)
//             timer period (timer_tick)                 firmware asks for the general turn-off
//                                                       (GATE_GENERAL): the processor
//                                                       stops at once, without waiting for the encoding
//   snn       the input buffer starts delivering        outputs ready
//   enc       firmware (GATE_ENC)                       sample processed
//   pmem      network on, or the processor reads        in the other cycles
//   spi       same as general                           same as general
//
// All the gates are open during reset: the resets are synchronous and without a clock they have no effect.
// After the reset the network and the encoding stay on until the first inference (loading of the
// weights and of the first sample).
//
// Constraint for the firmware: the work of the processor in one period must finish before the
// next timer. The timer toggles timer_tick once per period and the general
// clock turns back on only on that toggle: a turn-off requested after that edge lasts a whole period.
// The encoding and the network may instead still be working at the next timer: the general clock
// simply stays on, and a turn-off request still pending at the timer edge is dropped.
module clock_gating (
        input  wire clk,              // clock from the pad, never stopped
        input  wire spi_clk,          // clock of the SPI from the pad: twice the frequency of clk, synchronous with it
        input  wire rst,
        input  wire timer_tick,       // asynchronous: it toggles once per timer period, on the slow clock of the timer

        // requests of the firmware (CLOCK_GATING register, in accelerator_if)
        input  wire general_off_req,  // level: turn everything off
        input  wire cpu_sleep_req,    // level: stop the processor
        input  wire bus_free,         // the processor has no access to the accelerator in progress
        input  wire enc_on_req,       // pulse: turn on the encoding

        // state of the system
        input  wire inference_ready,  // level: outputs of the network ready and not yet read
        input  wire snn_start,        // the input buffer starts delivering
        input  wire snn_done,         // outputs ready
        input  wire enc_ready,        // the input buffer is delivering the sample to the encoding
        input  wire enc_active,       // there is a data item being delivered or a spike at the output
        input  wire pmem_rd,          // the processor reads an output potential
        input  wire sample_mem_access,// the processor accesses the memory of the input buffer

        output wire clk_gen,
        output wire clk_serv,
        output wire clk_snn,
        output wire clk_enc,
        output wire clk_pmem,
        output wire clk_spi,

        output wire general_on,       // 1 = general clock on
        output reg  general_woke,     // wake-up happened: accelerator_if clears the request
        output reg  cpu_sleep         // 1 = processor clock stopped
    );

    ///////////////////////////////////////////////////////////////////////
    // General clock
    // timer_tick toggles once per timer period, also when the period is a single cycle of the slow
    // clock. It goes through a two flip-flop synchronizer on the never stopped clock, then through a
    // detector of both edges (timer_rise = start of a timer period): the enable of the gate always changes synchronously with clk.
    ///////////////////////////////////////////////////////////////////////
    reg [2:0] timer_sync;
    always @(posedge clk)
        if (rst)
            timer_sync <= 3'b000;
        else
            timer_sync <= {timer_sync[1:0], timer_tick};

    wire timer_rise;
    assign timer_rise = timer_sync[1] ^ timer_sync[2];

    // general_woke stays high until accelerator_if has cleared the request (it does so at the
    // first clock cycle of clk_gen): without it, the request still high would turn it off again at once.
    //
    // The turn-off waits for the encoding: enc_on is high from the GATE_ENC of the firmware until
    // the sample has been read from the flash, delivered to the encoding and the pipeline has
    // drained (see "Encoding clock" below). The firmware can therefore ask for the turn-off right
    // after starting the read of a sample, without waiting for the encoding: the clock stops as
    // soon as the sample has been processed. A turn-off asked with enc_on high and no sample on
    // its way would never happen.
    //
    // The turn-off also waits for the network (snn_on): an inference started by the sample runs
    // to its end before the clock stops. The network turns on while the encoding is still
    // delivering the sample, so enc_on and snn_on overlap and the clock cannot stop in between.
    //
    // A request still pending at the timer edge (the encoding or the network took longer than
    // the period, so the clock never stopped) is dropped like one that has been served:
    // general_woke makes accelerator_if clear it. Otherwise the clock could stop right after
    // the edge, as soon as the work ends, and stay off for a whole period.
    reg  enc_on;
    wire snn_on;
    reg general_off;
    always @(posedge clk)
        if (rst) begin
            general_off  <= 1'b0;
            general_woke <= 1'b0;
        end else begin
            if (!general_off_req)
                general_woke <= 1'b0;
            if (timer_rise) begin
                general_off <= 1'b0;
                if (general_off || general_off_req)
                    general_woke <= 1'b1;
            end else if (general_off_req && !general_woke && !enc_on && !snn_on)
            general_off <= 1'b1;
        end

    assign general_on = ~general_off;
    OPENROAD_CLKGATE gating_general (clk, general_on | rst, clk_gen);

    ///////////////////////////////////////////////////////////////////////
    // SPI clock
    // It follows the general clock: same enable, generated on clk. clk and spi_clk are synchronous,
    // so the enable reaches the gate within one period of spi_clk. Both clocks see their last
    // edge on the same edge of clk; at wake-up spi_clk restarts half a period of clk earlier.
    ///////////////////////////////////////////////////////////////////////
    OPENROAD_CLKGATE gating_spi (spi_clk, general_on | rst, clk_spi);

    ///////////////////////////////////////////////////////////////////////
    // Processor clock
    // Level-sensitive wake-up on inference_ready: if the inference is already ready the clock does not
    // stop, so the wake-up cannot be lost.
    ///////////////////////////////////////////////////////////////////////
    always @(posedge clk_gen)
        if (rst || inference_ready)
            cpu_sleep <= 1'b0;
        else if (cpu_sleep_req)
            cpu_sleep <= 1'b1;

    // Second reason to stop the processor: the firmware has asked for the general turn-off.
    // The general clock (and the SPI one) must stay on until the sample has been read from the
    // flash and encoded (enc_on), but the processor has nothing left to do: its clock stops as
    // soon as the write of the request is over (bus_free), like cpu_sleep_req in accelerator_if.
    //
    // Wake-up, two cases:
    //   - the general clock was off: general_woke is high at the first edge of clk_gen and stays
    //     high until accelerator_if has cleared the request, so serv_off is cleared before the
    //     request and cannot be set again by it;
    //   - the general clock never stopped (the sample or the inference took longer than the
    //     period): timer_rise is seen here directly, because clk_gen is running. The request is
    //     still high for a few cycles: serv_woke keeps the processor on until accelerator_if has
    //     cleared it (general_woke is raised in this case too).
    // In both cases the processor resumes from where it stopped (the mret of the interrupt
    // routine) and, the timer interrupt being still high, enters the routine again.
    reg serv_off, serv_woke;
    always @(posedge clk_gen)
        if (rst || !general_off_req) begin
            serv_off  <= 1'b0;
            serv_woke <= 1'b0;
        end else if (general_woke || timer_rise) begin
            serv_off  <= 1'b0;
            serv_woke <= 1'b1;
        end else if (!serv_woke && bus_free)
    serv_off  <= 1'b1;

    OPENROAD_CLKGATE gating_serv (clk_gen, ~(cpu_sleep | serv_off) | rst, clk_serv);

    ///////////////////////////////////////////////////////////////////////
    // Clock of the network and of the read of the potential memories
    ///////////////////////////////////////////////////////////////////////
    fsm_on_off       gating_snn_fsm (clk_gen, rst, snn_start, snn_done, snn_on);
    OPENROAD_CLKGATE gating_snn     (clk_gen, snn_on | rst, clk_snn);
    OPENROAD_CLKGATE gating_pmem    (clk_gen, snn_on | pmem_rd | rst, clk_pmem);

    ///////////////////////////////////////////////////////////////////////
    // Encoding clock
    // It turns off when the input buffer has delivered the whole sample (enc_ready falls) and
    // then the encoding stays idle for ENC_DRAIN cycles (draining of the pipeline and last
    // writes into the memories). It applies to every sample, even those without inference.
    ///////////////////////////////////////////////////////////////////////
    localparam ENC_DRAIN = 31;
    reg        enc_ready_d, enc_delivered;
    reg  [4:0] enc_idle_cnt;
    always @(posedge clk_gen)
        if (rst) begin
            enc_on        <= 1'b1;
            enc_ready_d   <= 1'b0;
            enc_delivered <= 1'b0;
            enc_idle_cnt  <= 0;
        end else begin
            enc_ready_d <= enc_ready;
            if (enc_on_req) begin
                enc_on        <= 1'b1;
                enc_delivered <= 1'b0;
                enc_idle_cnt  <= 0;
            end else begin
                if (enc_ready_d && !enc_ready)
                    enc_delivered <= 1'b1;
                if (!enc_delivered || enc_active)
                    enc_idle_cnt <= 0;
                else if (enc_idle_cnt == ENC_DRAIN) begin
                    enc_on        <= 1'b0;
                    enc_delivered <= 1'b0;
                    enc_idle_cnt  <= 0;
                end else
                enc_idle_cnt <= enc_idle_cnt + 1'b1;
            end
        end

    OPENROAD_CLKGATE gating_enc (clk_gen, enc_on | rst | sample_mem_access, clk_enc);

endmodule
