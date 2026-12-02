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

// rtl/define.v is not included here: it is the first file of the list, both in simulation
// (Makefile) and in synthesis (VERILOG_FILES in the ORFS_setup configs)


module Syntzulu
#(

	parameter ENCODING_BYPASS = 0,
	parameter ORDER = 2,
	parameter WINDOW = 8192,
	parameter REF_PERIOD = 16,       // MAXIMUM refractory period of the spike detection, in samples
	parameter MAX_BIN = 16,          // MAXIMUM samples per bin of the spike detection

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
	// decay and threshold of each layer: runtime values, from the registers written by the firmware
	input [13:0] voltage_decay_1, voltage_decay_2, voltage_decay_3, voltage_decay_4,
	input [WIDTH-1:0] threshold_1, threshold_2, threshold_3, threshold_4,
	input neuron_reset_sub,          // reset after a spike: 0 = to zero, 1 = subtraction (NEURON_RESET register)

    input rst,
    input en,
	// ready-made clocks and status signals for clock_gating.v
	input clk_snn, clk_enc, clk_pot_rd,
	output snn_start, snn_done,
	output enc_ready, enc_active,
    input signed [15:0] data_in,
    input detect,
    input encoding_bypass,
    input encoding_sel,                                           // 0 = delta modulation, 1 = spike detection
    input [clogb2(MAX_SYNAPSES)-1:0] encoding_channels,         // active channels of the encoding
    // spike detection settings, from the registers written by the firmware (see encoding_slot)
    input [3:0] sd_thr_gain,
    input [clogb2(REF_PERIOD)-1:0] sd_ref_period,
    input [clogb2(MAX_BIN)-1:0] sd_bin_size,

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
	
	input enb_debug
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
 wire snn_wake;      // permission to turn on the network clock (see encoding_slot)
 wire active_group_out_bin;

// hardware maximum of the encoding = maximum number of inputs of the SNN (INPUT_SPIKE_1):
// spike detection up to INPUT_SPIKE_1 channels, delta modulation up to INPUT_SPIKE_1/2
encoding_slot #(
	.BYPASS(ENCODING_BYPASS),    
	.CHANNELS(INPUT_SPIKE_1),
    .ORDER(ORDER),
    .WINDOW(WINDOW),
    .REF_PERIOD(REF_PERIOD),
	.MAX_BIN(MAX_BIN)
`ifdef IEEG
	// simulation only: initial thresholds of the spike detection (the default is the sEMG delta file)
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
	sd_thr_gain,
	sd_ref_period,
	sd_bin_size,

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
	.reset_sub(neuron_reset_sub),
	.clk(clk_snn),
	.clk_pot_rd(clk_pot_rd),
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
	.p1(p1),
	.p2(p2),
	
	.enb_debug(enb_debug)
	); 

`endif

    // The clock gating is in clock_gating.v (service_ihp): only the status signals come out of here.
    // The network turns on when the input buffer starts delivering a sample that will lead
    // to an inference (in spike detection snn_wake limits the turn-on to the last sample
    // of the binning window) and turns off once the outputs are ready.
    assign snn_start = input_buffer_valid && snn_wake;
    assign snn_done  = valid_potential;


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
