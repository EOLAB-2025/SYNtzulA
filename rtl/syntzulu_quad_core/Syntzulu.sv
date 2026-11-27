`timescale 1ns / 1ns
//////////////////////////////////////////////////////////////////////////////////
// Company: 
// Engineer: 
// 
// Create Date: 10.11.2022 18:17:57
// Design Name: 
// Module Name: spike_decoder
// Project Name: 
// Target Devices: 
// Tool Versions: 
// Description: 
// 
// Dependencies: 
// 
// Revision:
// Revision 0.01 - File Created
// Additional Comments:
// 
//////////////////////////////////////////////////////////////////////////////////

// rtl/define.v non viene incluso qui: e' il primo file della lista, sia in simulazione
// (Makefile) sia in sintesi (VERILOG_FILES nei config di ORFS_setup)


module Syntzulu
#(

	parameter ENCODING_BYPASS = 0,
	parameter ORDER = 2,
	parameter WINDOW = 8192,
	parameter REF_PERIOD = 10,       // periodo refrattario della spike detection, in campioni

	// neuron arithmetic
	parameter WIDTH = 16,
	// 
	parameter MAX_SYNAPSES  = 128,
	parameter MAX_NEURONS = 128,

	// weight mem 1
	parameter INPUT_SPIKE_1 = 32, 
	parameter NEURON_1 = 64,   

	// weight mem 2
	parameter INPUT_SPIKE_2 = NEURON_1,
	parameter NEURON_2 = 128,

	// weight mem 3
	parameter INPUT_SPIKE_3 = NEURON_2, 
	parameter NEURON_3 = 64,   

	// weight mem 4
	parameter INPUT_SPIKE_4 = NEURON_3,
	parameter NEURON_4 = 16,

	parameter WEIGHT_DEPTH_12 = 8192,
	parameter WEIGHT_DEPTH_34 = 8192
)
(
	// decay e soglia di ogni layer: valori a runtime, dai registri scritti dal firmware
	input [13:0] voltage_decay_1, voltage_decay_2, voltage_decay_3, voltage_decay_4,
	input [WIDTH-1:0] threshold_1, threshold_2, threshold_3, threshold_4,

    input clk,  rst,
    input en,
	input enc_wake,       // risveglio dal timer: accende il clock dell'encoding
    input signed [15:0] data_in,
    input detect,
    input encoding_bypass,
    input encoding_sel,                                           // 0 = delta modulation, 1 = spike detection
    input [clogb2(MAX_SYNAPSES)-1:0] encoding_channels,         // canali attivi dell'encoding

    output valid,
    output signed [WIDTH-1:0] v,
    output signed [WIDTH-1:0] f1,
    output signed [WIDTH-1:0] f2,
    output signed [WIDTH-1:0] f3,
    output signed [WIDTH-1:0] f4,

    output signed [WIDTH-1:0] neuron_lp_voltage,
	output integrated_neuron,

    // weight mem 1
    input [7:0] weight_mem_L1_wren,
    input [clogb2(WEIGHT_DEPTH_12-1)-1:0] weight_mem_L1_wr_addr,
    input [16-1:0] weight_mem_L1_data_in,
    output [16-1:0] weight_mem_L1_data_out,
    input weight_mem_L1_ena,

    // weight mem 2
    input [7:0] weight_mem_L2_wren,
    input [clogb2(WEIGHT_DEPTH_12-1)-1:0] weight_mem_L2_wr_addr,
    input [16-1:0] weight_mem_L2_data_in,
    output [16-1:0] weight_mem_L2_data_out,
    input weight_mem_L2_ena,

    // weight mem 3
    input [7:0] weight_mem_L3_wren,
    input [clogb2(WEIGHT_DEPTH_34-1)-1:0] weight_mem_L3_wr_addr,
    input [16-1:0] weight_mem_L3_data_in,
    output [16-1:0] weight_mem_L3_data_out,
    input weight_mem_L3_ena,

    // weight mem 4
    input [7:0] weight_mem_L4_wren,
    input [clogb2(WEIGHT_DEPTH_34-1)-1:0] weight_mem_L4_wr_addr,
    input [16-1:0] weight_mem_L4_data_in,
    output [16-1:0] weight_mem_L4_data_out,
    input weight_mem_L4_ena,
	
	//spike mem 1 & 2
	output wire [7:0] o_spike_mem_dat,
	input wire [7:0] i_spike_mem_adr,
	input wire [1:0] i_spike_mem_rd_en,	
	input wire [1:0] i_spike_mem_wr_en,
	input wire [3:0] i_spike_mem_dat,
	// sample mem
	output wire [15:0] o_sample_mem_dat,	
	input wire [7:0] i_sample_mem_adr,
	input wire       i_sample_mem_rd_en,	 
	input wire        i_sample_mem_wr_en,
	input wire [15:0] i_sample_mem_dat,
	// # layers and channels
	input wire [clogb2(MAX_SYNAPSES)-1:0] snn_input_channels, 
	input wire [clogb2(MAX_NEURONS)-1:0] neuron_1, neuron_2, neuron_3, neuron_4, 
	/*neuron_5, neuron_6, neuron_7, neuron_8,*/
	input wire [2:0] layers,
	// output buffer access
	input output_buffer_ren,
	input [7:0] output_buffer_addr,
	output [31:0] output_buffer_out,
	
	output output_buffer_wr_en_debug,
	output signed [WIDTH-1:0] p1, p2,
	
	input enb_debug,
	
	input gate_general
    );

 localparam SPIKE  = 4;

/////////////////////////////////////////////////////////////////////////// 
//  _____ _   _  ____ ___  ____ ___ _   _  ____   ____  _     ___ _____  //
// | ____| \ | |/ ___/ _ \|  _ \_ _| \ | |/ ___| / ___|| |   / _ \_   _| //
// |  _| |  \| | |  | | | | | | | ||  \| | |  _  \___ \| |  | | | || |   //
// | |___| |\  | |__| |_| | |_| | || |\  | |_| |  ___) | |__| |_| || |   //
// |_____|_| \_|\____\___/|____/___|_| \_|\____| |____/|_____\___/ |_|   //
//                                                                       //                                    
///////////////////////////////////////////////////////////////////////////
    
 wire [SPIKE-1:0] spike_bin;
 wire valid_bin;
 wire snn_wake;      // consenso ad accendere il clock della rete (vedi encoding_slot)
 wire active_group_out_bin;

// massimo hardware dell'encoding = massimo di ingressi della SNN (INPUT_SPIKE_1):
// spike detection fino a INPUT_SPIKE_1 canali, delta modulation fino a INPUT_SPIKE_1/2
encoding_slot #(
	.BYPASS(ENCODING_BYPASS),    
	.CHANNELS(INPUT_SPIKE_1),
    .ORDER(ORDER),
    .WINDOW(WINDOW),
    .REF_PERIOD(REF_PERIOD)
`ifdef IEEG
	// solo simulazione: soglie iniziali della spike detection (il default e' il file dei delta sEMG)
	, .MEM2_INIT_FILE("./sim/mem/ieeg/thr.txt")
`endif
)
encoding_slot_i
(
    clk_enc, rst,
    en,
    data_in,
    detect,

    spike_bin,
    valid_bin,
    active_group_out_bin,

	valid_potential,
	
	o_sample_mem_dat,	
	i_sample_mem_adr,
	i_sample_mem_rd_en,
	i_sample_mem_wr_en,
	i_sample_mem_dat,	
	encoding_bypass,
	
	enb_debug,
	
	input_buffer_valid,

	encoding_sel,
	encoding_channels[clogb2(INPUT_SPIKE_1)-1:0],

	snn_wake,
	enc_ready,
	enc_active
    );   

//////////////////////////////////////////////
//                                          //
//  ____        _ _    _                    //
// / ___| _ __ (_) | _(_)_ __   __ _        //
// \___ \| '_ \| | |/ / | '_ \ / _` |       //
//  ___) | |_) | |   <| | | | | (_| |       //
// |____/| .__/|_|_|\_\_|_| |_|\__, |       //
//       |_|                   |___/        //
//  _   _                      _            //
// | \ | | ___ _   _ _ __ __ _| |           //
// |  \| |/ _ \ | | | '__/ _` | |           //
// | |\  |  __/ |_| | | | (_| | |           //
// |_| \_|\___|\__,_|_|  \__,_|_|           //
//  _   _      _                      _     //
// | \ | | ___| |___      _____  _ __| | __ //
// |  \| |/ _ \ __\ \ /\ / / _ \| '__| |/ / //
// | |\  |  __/ |_ \ V  V / (_) | |  |   <  //
// |_| \_|\___|\__| \_/\_/ \___/|_|  |_|\_\ //
//                                          //
//                                          //
//////////////////////////////////////////////

wire valid_potential;
wire [SPIKE-1:0] spike_out_snn;
wire valid_spike;

`ifdef SNN_PS

	snn_lp_ps	snn_lp_ps
	(
	.clk(clk_snn),
	.rst(rst),
	.en(valid_bin),
	.spike_in(spike_bin),
	.active_group_in(active_group_out_bin),

	.valid(valid_potential), 	
	.valid_spike(valid_spike),
	.spike_out(spike_out_snn),
	.integrated_neuron(integrated_neuron),

	.weight_mem_L1_wren(weight_mem_L1_wren),
	.weight_mem_L1_wr_addr(weight_mem_L1_wr_addr),
	.weight_mem_L1_data_in(weight_mem_L1_data_in),
	.weight_mem_L1_data_out(weight_mem_L1_data_out),
	.weight_mem_L1_ena(weight_mem_L1_ena),
	
	.weight_mem_L2_wren(weight_mem_L2_wren),
	.weight_mem_L2_wr_addr(weight_mem_L2_wr_addr),
	.weight_mem_L2_data_in(weight_mem_L2_data_in),
	.weight_mem_L2_data_out(weight_mem_L2_data_out),
	.weight_mem_L2_ena(weight_mem_L2_ena),
	
	.weight_mem_L3_wren(weight_mem_L3_wren),
	.weight_mem_L3_wr_addr(weight_mem_L3_wr_addr),
	.weight_mem_L3_data_in(weight_mem_L3_data_in),
	.weight_mem_L3_data_out(weight_mem_L3_data_out),
	.weight_mem_L3_ena(weight_mem_L3_ena),
	
	.weight_mem_L4_wren(weight_mem_L4_wren),
	.weight_mem_L4_wr_addr(weight_mem_L4_wr_addr),
	.weight_mem_L4_data_in(weight_mem_L4_data_in),
	.weight_mem_L4_data_out(weight_mem_L4_data_out),
	.weight_mem_L4_ena(weight_mem_L4_ena),
	
	.o_spike_mem_dat(o_spike_mem_dat),
	.i_spike_mem_adr(i_spike_mem_adr),
	.i_spike_mem_rd_en(i_spike_mem_rd_en),
	.i_spike_mem_wr_en(i_spike_mem_wr_en),
	.i_spike_mem_dat(i_spike_mem_dat),
	
	.snn_input_channels(snn_input_channels),
	.neuron_1(neuron_1),
	.neuron_2(neuron_2),
	.neuron_3(neuron_3),
	.neuron_4(neuron_4),
	.layers(layers),
	
	.output_buffer_ren(output_buffer_ren),
	.output_buffer_addr(output_buffer_addr),
	.output_buffer_out(output_buffer_out),
	
	.output_buffer_wr_en_debug(output_buffer_wr_en_debug),
	.snn_clk_en(snn_clk_en),
	.p1(p1),
	.p2(p2)
	); 

`else

	snn_lp
	#(
	.WIDTH(WIDTH),

	.MAX_SYNAPSES(MAX_SYNAPSES),
	.MAX_NEURONS(MAX_SYNAPSES),

	.INPUT_SPIKE_1(INPUT_SPIKE_1), 
	.NEURON_1(NEURON_1),   

	.INPUT_SPIKE_2(INPUT_SPIKE_2),
	.NEURON_2(NEURON_2),

	.INPUT_SPIKE_3(INPUT_SPIKE_3), 
	.NEURON_3(NEURON_3),   

	.INPUT_SPIKE_4(INPUT_SPIKE_4),
	.NEURON_4(NEURON_4),

	.WEIGHT_DEPTH_12(WEIGHT_DEPTH_12),
	.WEIGHT_DEPTH_34(WEIGHT_DEPTH_34)
	)

	snn_lp_i
	(
	.voltage_decay_1(voltage_decay_1), .voltage_decay_2(voltage_decay_2), .voltage_decay_3(voltage_decay_3), .voltage_decay_4(voltage_decay_4),
	.threshold_1(threshold_1), .threshold_2(threshold_2), .threshold_3(threshold_3), .threshold_4(threshold_4),
	.clk(clk_snn),
	.clk_output_buffer(clk),
	.rst(rst),
	.en(valid_bin),
	.spike_in(spike_bin),
	.active_group_in(active_group_out_bin),

	.valid(valid_potential), 	
	.valid_spike(valid_spike),
	.spike_out(spike_out_snn),
	.integrated_neuron(integrated_neuron),

	.weight_mem_L1_wren(weight_mem_L1_wren),
	.weight_mem_L1_wr_addr(weight_mem_L1_wr_addr),
	.weight_mem_L1_data_in(weight_mem_L1_data_in),
	.weight_mem_L1_data_out(weight_mem_L1_data_out),
	.weight_mem_L1_ena(weight_mem_L1_ena),
	
	.weight_mem_L2_wren(weight_mem_L2_wren),
	.weight_mem_L2_wr_addr(weight_mem_L2_wr_addr),
	.weight_mem_L2_data_in(weight_mem_L2_data_in),
	.weight_mem_L2_data_out(weight_mem_L2_data_out),
	.weight_mem_L2_ena(weight_mem_L2_ena),
	
	.weight_mem_L3_wren(weight_mem_L3_wren),
	.weight_mem_L3_wr_addr(weight_mem_L3_wr_addr),
	.weight_mem_L3_data_in(weight_mem_L3_data_in),
	.weight_mem_L3_data_out(weight_mem_L3_data_out),
	.weight_mem_L3_ena(weight_mem_L3_ena),
	
	.weight_mem_L4_wren(weight_mem_L4_wren),
	.weight_mem_L4_wr_addr(weight_mem_L4_wr_addr),
	.weight_mem_L4_data_in(weight_mem_L4_data_in),
	.weight_mem_L4_data_out(weight_mem_L4_data_out),
	.weight_mem_L4_ena(weight_mem_L4_ena),
	
	.o_spike_mem_dat(o_spike_mem_dat),
	.i_spike_mem_adr(i_spike_mem_adr),
	.i_spike_mem_rd_en(i_spike_mem_rd_en),
	.i_spike_mem_wr_en(i_spike_mem_wr_en),
	.i_spike_mem_dat(i_spike_mem_dat),
	
	.snn_input_channels(snn_input_channels),
	.neuron_1(neuron_1),
	.neuron_2(neuron_2),
	.neuron_3(neuron_3),
	.neuron_4(neuron_4),
	.layers(layers),
	
	.output_buffer_ren(output_buffer_ren),
	.output_buffer_addr(output_buffer_addr),
	.output_buffer_out(output_buffer_out),
	
	.output_buffer_wr_en_debug(output_buffer_wr_en_debug),
	.snn_clk_en(snn_clk_en),
	.p1(p1),
	.p2(p2),
	
	.enb_debug(enb_debug)
	); 

`endif

    wire gate_snn, gate_enc;
    // Il clock della rete si accende quando l'input buffer comincia a consegnare un campione
    // che portera' a un'inferenza, e si spegne a uscite pronte. In spike detection snn_wake
    // limita l'accensione all'ultimo campione della finestra di binning: nei campioni
    // precedenti lavora solo l'encoding.
    // snn_clk_en: durante l'ultimo layer la rete fa saltare al proprio clock un ciclo su due,
    // per scrivere l'output buffer in due colpi (vedi snn_lp.sv). Lo spegnimento aspetta il
    // ciclo in cui il clock passa, cosi' la rete riceve il fronte che chiude l'inferenza.
    wire snn_clk_en;
    fsm_on_off       gating_snn_fsm (clk, rst, input_buffer_valid && snn_wake, valid_potential && snn_clk_en, gate_snn);    
    OPENROAD_CLKGATE gating_snn     (clk, gate_snn && snn_clk_en, clk_snn);   
    
    ///////////////////////////////////////////////////////////////////////
    // Clock dell'encoding
    //   si accende  : al risveglio dal timer, insieme al processore (enc_wake), quindi
    //                 ben prima che l'SPI consegni il primo dato del campione
    //   si spegne   : quando l'encoding ha consegnato l'ultimo spike del campione, cioe'
    //                 l'input buffer si e' svuotato (enc_ready scende) e poi l'encoding
    //                 resta fermo per ENC_DRAIN cicli (svuotamento della sua pipeline e
    //                 ultime scritture nelle memorie)
    // Dopo il reset e' acceso: copre il primo campione, che il firmware puo' caricare prima
    // di attivare il timer. Resta spento durante inferenza e trasmissione delle uscite.
    // rst e gli accessi del processore alla memoria dei campioni tengono acceso il clock.
    ///////////////////////////////////////////////////////////////////////
    localparam ENC_DRAIN = 31;
    wire enc_ready, enc_active;
    reg  enc_on, enc_ready_d, enc_delivered;
    reg  [4:0] enc_idle_cnt;
    always @(posedge clk)
        if (rst) begin
            enc_on        <= 1'b1;
            enc_ready_d   <= 1'b0;
            enc_delivered <= 1'b0;
            enc_idle_cnt  <= 0;
        end else begin
            enc_ready_d <= enc_ready;
            if (enc_wake) begin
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

    OPENROAD_CLKGATE gating_enc (clk, enc_on || rst || i_sample_mem_rd_en || i_sample_mem_wr_en, clk_enc);


///////////////////////////////////////////////////////////////////////////
//   ____  _____ ____ ___  ____ ___ _   _  ____   ____  _     ___ _____  //
//  |  _ \| ____/ ___/ _ \|  _ \_ _| \ | |/ ___| / ___|| |   / _ \_   _| //
//  | | | |  _|| |  | | | | | | | ||  \| | |  _  \___ \| |  | | | || |   //
//  | |_| | |__| |__| |_| | |_| | || |\  | |_| |  ___) | |__| |_| || |   //
//  |____/|_____\____\___/|____/___|_| \_|\____| |____/|_____\___/ |_|   //
//                                                                       //
///////////////////////////////////////////////////////////////////////////
 
assign valid = valid_potential;
   
//  The following function calculates the address width based on specified RAM depth
function integer clogb2;
  input integer depth;
    for (clogb2=0; depth>0; clogb2=clogb2+1)
      depth = depth >> 1;
endfunction   
    
endmodule
