// Clock gating di tutto il chip: l'unico punto in cui un clock viene fermato.
//
//   clk     --> gating_general --> clk_gen   tutto il sistema
//   clk_gen --> gating_serv    --> clk_serv  processore
//   clk_gen --> gating_snn     --> clk_snn   rete (e scrittura delle memorie dei potenziali)
//   clk_gen --> gating_enc     --> clk_enc   encoding
//   clk_gen --> gating_pmem    --> clk_pmem  lettura delle memorie dei potenziali
//
//   gate      si accende                                si spegne
//   general   fronte di salita del timer                firmware (GATE_SERV, poi GATE_GENERAL)
//   serv      inferenza pronta                          firmware (GATE_CPU)
//   snn       l'input buffer comincia a consegnare      uscite pronte
//   enc       firmware (GATE_ENC)                       campione elaborato
//   pmem      rete accesa, o il processore legge        negli altri cicli
//
// Tutti i gate sono aperti durante il reset: i reset sono sincroni e senza clock non agiscono.
// Dopo il reset rete ed encoding restano accesi fino alla prima inferenza (caricamento dei
// pesi e del primo campione).
//
// Vincolo per il firmware: il lavoro di un periodo deve finire prima del timer successivo.
// L'interrupt del timer e' un impulso (due colpi del clock lento) e il clock generale si
// riaccende solo sul suo fronte: uno spegnimento chiesto dopo quel fronte dura un periodo intero.
module clock_gating (
	input  wire clk,              // clock dal pad, mai fermato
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

	output wire general_on,       // 1 = clock generale acceso
	output reg  general_woke,     // risveglio avvenuto: accelerator_if azzera la richiesta
	output reg  cpu_sleep         // 1 = clock del processore fermo
);

	///////////////////////////////////////////////////////////////////////
	// Clock generale
	// timer_irq passa da un sincronizzatore a due flip-flop sul clock mai fermato, poi da un
	// rilevatore di fronte: l'abilitazione del gate cambia sempre in modo sincrono con clk.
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
	// Clock del processore
	// Risveglio a livello su inference_ready: se l'inferenza e' gia' pronta il clock non
	// si ferma, quindi il risveglio non puo' essere perso.
	///////////////////////////////////////////////////////////////////////
	always @(posedge clk_gen)
		if (rst || inference_ready)
			cpu_sleep <= 1'b0;
		else if (cpu_sleep_req)
			cpu_sleep <= 1'b1;

	OPENROAD_CLKGATE gating_serv (clk_gen, ~cpu_sleep | rst, clk_serv);

	///////////////////////////////////////////////////////////////////////
	// Clock della rete e della lettura delle memorie dei potenziali
	///////////////////////////////////////////////////////////////////////
	wire snn_on;
	fsm_on_off       gating_snn_fsm (clk_gen, rst, snn_start, snn_done, snn_on);
	OPENROAD_CLKGATE gating_snn     (clk_gen, snn_on | rst, clk_snn);
	OPENROAD_CLKGATE gating_pmem    (clk_gen, snn_on | pmem_rd | rst, clk_pmem);

	///////////////////////////////////////////////////////////////////////
	// Clock dell'encoding
	// Si spegne quando l'input buffer ha consegnato tutto il campione (enc_ready scende) e
	// poi l'encoding resta fermo per ENC_DRAIN cicli (svuotamento della pipeline e ultime
	// scritture nelle memorie). Vale per ogni campione, anche quelli senza inferenza.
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
