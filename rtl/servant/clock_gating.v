// Clock gating of the whole chip: the only place where a clock is stopped.
//
//   clk     --> gating_general --> clk_gen   the whole system
//   clk_gen --> gating_serv    --> clk_serv  processor
//   clk_gen --> gating_snn     --> clk_snn   network (and write of the potential memories)
//   clk_gen --> gating_enc     --> clk_enc   encoding
//   clk_gen --> gating_pmem    --> clk_pmem  read of the potential memories
//   spi_clk --> gating_spi     --> clk_spi   SPI master and its control (clock at twice the frequency)
//
//   gate      si accende                                si spegne
//   general   fronte di salita del timer                firmware (GATE_SERV, poi GATE_GENERAL)
//   serv      inferenza pronta                          firmware (GATE_CPU)
//   snn       l'input buffer comincia a consegnare      uscite pronte
//   enc       firmware (GATE_ENC)                       campione elaborato
//   pmem      rete accesa, o il processore legge        negli altri cicli
//
// All the gates are open during reset: the resets are synchronous and without a clock they have no effect.
// After the reset the network and the encoding stay on until the first inference (loading of the
// weights and of the first sample).
//
// Constraint for the firmware: the work of the processor in one period must finish before the
// next timer. The timer interrupt is a pulse (two clock cycles of the slow clock) and the general
// clock turns back on only on its edge: a turn-off requested after that edge lasts a whole period.
// The encoding and the network may instead still be working at the next timer: the general clock
// simply stays on, and a turn-off request still pending at the timer edge is dropped.
module clock_gating (
	input  wire clk,              // clock from the pad, never stopped
	input  wire spi_clk,          // clock of the SPI from the pad: twice the frequency of clk, synchronous with it
	input  wire rst,
	input  wire timer_irq,        // asincrono: viene dal clock lento del timer

	// richieste del firmware (registro CLOCK_GATING, in accelerator_if)
	input  wire general_off_req,  // livello: spegni tutto
	input  wire cpu_sleep_req,    // livello: ferma il processore
	input  wire enc_on_req,       // impulso: accendi l'encoding

	// stato del sistema
	input  wire inference_ready,  // livello: uscite della rete pronte e non ancora lette
	input  wire snn_start,        // l'input buffer comincia a consegnare
	input  wire snn_done,         // uscite pronte
	input  wire enc_ready,        // l'input buffer sta consegnando il campione all'encoding
	input  wire enc_active,       // c'e' un dato in consegna o uno spike in uscita
	input  wire pmem_rd,          // il processore legge un potenziale di uscita
	input  wire sample_mem_access,// il processore accede alla memoria dell'input buffer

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
	// timer_irq goes through a two flip-flop synchronizer on the never stopped clock, then through an
	// edge detector: the enable of the gate always changes synchronously with clk.
	///////////////////////////////////////////////////////////////////////
	reg [2:0] timer_sync;
	always @(posedge clk)
		if (rst)
			timer_sync <= 3'b000;
		else
			timer_sync <= {timer_sync[1:0], timer_irq};

	wire timer_rise;
	assign timer_rise = timer_sync[1] & ~timer_sync[2];

	// general_woke resta alto finche' accelerator_if non ha azzerato la richiesta (lo fa al
	// primo colpo di clk_gen): senza, la richiesta ancora alta rispegnerebbe subito.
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
				if (general_off)
					general_woke <= 1'b1;
			end else if (general_off_req && !general_woke)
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

	OPENROAD_CLKGATE gating_serv (clk_gen, ~cpu_sleep | rst, clk_serv);

	///////////////////////////////////////////////////////////////////////
	// Clock of the network and of the read of the potential memories
	///////////////////////////////////////////////////////////////////////
	wire snn_on;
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
	reg        enc_on, enc_ready_d, enc_delivered;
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
