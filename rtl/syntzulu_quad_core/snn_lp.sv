`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: 
// Engineer: 
// 
// Create Date: 03.04.2023 11:05:04
// Design Name: 
// Module Name: snn_lp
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


module snn_lp 
#(
	// neuron arithmetic
	parameter WIDTH = 16,
	// 
	parameter MAX_SYNAPSES  = 128,
	parameter MAX_NEURONS = 128,
	parameter LAYERS = 4,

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

    // input
    input clk, clk_output_buffer, rst,
    input en,
    input [3:0] spike_in,
    input active_group_in,

    // output
    output valid,	
	output valid_spike,
    output [3:0] spike_out,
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

	// # layers and channels
	input wire [clogb2(MAX_SYNAPSES)-1:0] snn_input_channels, 
	input wire [clogb2(MAX_NEURONS)-1:0] neuron_1, neuron_2, neuron_3, neuron_4, 
	input wire [2:0] layers,

	// output buffer access
	input output_buffer_ren,
	input [7:0] output_buffer_addr,
	output [31:0] output_buffer_out,


	// 0 = il clock della rete salta questo ciclo (vedi "Scrittura dell'output buffer")
	output snn_clk_en,

	output output_buffer_wr_en_debug,
	output signed [WIDTH-1:0] p1, p2,
	
	input enb_debug
    );
    
    // un solo ciclo di clk per gruppo di neuroni scritto (il secondo dei due)
    assign output_buffer_wr_en_debug = output_buffer_wr_en && wr_phase;
    assign p1 = voltage_1;
    assign p2 = voltage_2;
    
    
    
localparam LAYERS_LOG2 = clogb2(LAYERS-1);
`ifdef CONFIGURABILITY
	localparam TOTAL_NEURONS = 4*MAX_NEURONS; 
`else
	localparam TOTAL_NEURONS = NEURON_1 + NEURON_2 + NEURON_3 + NEURON_4;
`endif




localparam WEIGHT_ADDRESS_SIZE = clogb2(MAX_NEURONS/4-1) + clogb2(MAX_SYNAPSES/4-1) + clogb2(LAYERS-1);

// interconnection signals
wire v1,v2,v3,v4;
wire s1,s2,s3,s4;
wire ag1,ag2,ag3,ag4;

wire ag;

assign ag = ag1 || ag2 || ag3 || ag4;


//   __          __  _       _     _   __  __               __ ___  
//   \ \        / / (_)     | |   | | |  \/  |             /_ |__ \ 
//    \ \  /\  / /__ _  __ _| |__ | |_| \  / | ___ _ __ ___ | |  ) |
//     \ \/  \/ / _ \ |/ _` | '_ \| __| |\/| |/ _ \ '_ ` _ \| | / / 
//      \  /\  /  __/ | (_| | | | | |_| |  | |  __/ | | | | | |/ /_ 
//       \/  \/ \___|_|\__, |_| |_|\__|_|  |_|\___|_| |_| |_|_|____|
//                      __/ |                                       
//                     |___/                                        


wire [31:0] weights_L1, weights_L2, weights_L3, weights_L4;

weights_mem_ihp_qc_v4 

weight_mem
 (
  .addra(weight_mem_L1_wr_addr),      // Port A address bus, driven by axi bus
  .dina(weight_mem_L1_data_in),       // Port A RAM input data, driven by axi bus
  
  .ena1(weight_mem_L1_ena),
  .ena2(weight_mem_L2_ena),
  .ena3(weight_mem_L3_ena),
  .ena4(weight_mem_L4_ena),

  .enb(1'b1),                      // Port B RAM Enable, for additional power savings, disable port when not in use
  .clk(clk),     
  .rst(rst),                       // Port A and B output reset (does not affect memory contents)
  .regceb(1'b1),                   // Port B output register enable
  .addrb(weight_rd_addr),          // Port B address bus, it goes in the accumulator
  .doutb({weights_L1, weights_L2, weights_L3, weights_L4})              // Port B RAM output data
 );
 


/*
  _     ____            _     _ 
 | |   |  _ \          | |   / |
 | |   | |_) |  _____  | |   | |
 | |___|  __/  |_____| | |___| |
 |_____|_|             |_____|_|
                                
*/    
wire signed [WIDTH-1:0] voltage_1;
layer_lp
    #(
	.WIDTH(WIDTH),
	.NEURON(TOTAL_NEURONS/4),   
	.LAYERS(LAYERS),
	.WEIGHT_DEPTH(2**(WEIGHT_ADDRESS_SIZE))
    )
layer_lp_l1_i
    (
	.voltage_decay_1(voltage_decay_1), .voltage_decay_2(voltage_decay_2), .voltage_decay_3(voltage_decay_3), .voltage_decay_4(voltage_decay_4),
	.threshold_1(threshold_1), .threshold_2(threshold_2), .threshold_3(threshold_3), .threshold_4(threshold_4),
	.clk(clk), .rst(rst),
	.en(layer_enable_dd),
	.spike_in(spike_mem_out),
	.active_group_in(),

	.acc_clear(layer_integrated), .acc_clear_and_go(convolution_valid),
	.convolution_pipe_full(convolution_pipe_full),    
	.layer_id(layer_counter),

	.valid(v1),
	.spike_out(s1),
	.active_group_out(ag1),
	.integrated_neuron(integrated_neuron_1),
	.neuron_lp_voltage(voltage_1),
	
	.weights(weights_L1)
    );    
/*
  _     ____            _     ____  
 | |   |  _ \          | |   |___ \ 
 | |   | |_) |  _____  | |     __) |
 | |___|  __/  |_____| | |___ / __/ 
 |_____|_|             |_____|_____|
                                    
*/
wire signed [WIDTH-1:0] voltage_2;
layer_lp
    #(
	.WIDTH(WIDTH),
	.NEURON(TOTAL_NEURONS/4),      
	.LAYERS(LAYERS),
	.WEIGHT_DEPTH(2**(WEIGHT_ADDRESS_SIZE))
    )
layer_lp_l2_i
    (
	.voltage_decay_1(voltage_decay_1), .voltage_decay_2(voltage_decay_2), .voltage_decay_3(voltage_decay_3), .voltage_decay_4(voltage_decay_4),
	.threshold_1(threshold_1), .threshold_2(threshold_2), .threshold_3(threshold_3), .threshold_4(threshold_4),
	.clk(clk), .rst(rst),
	.en(layer_enable_dd),
	.spike_in(spike_mem_out),
	.active_group_in(),
	
	.acc_clear(layer_integrated), .acc_clear_and_go(convolution_valid),
	.convolution_pipe_full(convolution_pipe_full),    
	.layer_id(layer_counter),    

	.valid(v2),
	.spike_out(s2),
	.active_group_out(ag2),
	.neuron_lp_voltage(voltage_2),
	.integrated_neuron(integrated_neuron_2),

	.weights(weights_L2)
    ); 

/*
  _      _____             _      ____  
 | |    |  __ \           | |    |___ \ 
 | |    | |__) |  ______  | |      __) |
 | |    |  ___/  |______| | |     |__ < 
 | |____| |               | |____ ___) |
 |______|_|               |______|____/ 
                                                                                
*/   

wire signed [WIDTH-1:0] voltage_3;
layer_lp
    #(
	.WIDTH(WIDTH),
	.NEURON(TOTAL_NEURONS/4),      
	.LAYERS(LAYERS),
	.WEIGHT_DEPTH(2**(WEIGHT_ADDRESS_SIZE))
    )
layer_lp_l3_i
    (
	.voltage_decay_1(voltage_decay_1), .voltage_decay_2(voltage_decay_2), .voltage_decay_3(voltage_decay_3), .voltage_decay_4(voltage_decay_4),
	.threshold_1(threshold_1), .threshold_2(threshold_2), .threshold_3(threshold_3), .threshold_4(threshold_4),
	.clk(clk), .rst(rst),
	.en(layer_enable_dd),
	.spike_in(spike_mem_out),
	.active_group_in(),
	
	.acc_clear(layer_integrated), .acc_clear_and_go(convolution_valid),
	.convolution_pipe_full(convolution_pipe_full),    
	.layer_id(layer_counter),    

	.valid(v3),
	.spike_out(s3),
	.active_group_out(ag3),
	.neuron_lp_voltage(voltage_3),
	.integrated_neuron(integrated_neuron_3),

	.weights(weights_L3)
    ); 

/*
  _      _____             _   _  _   
 | |    |  __ \           | | | || |  
 | |    | |__) |  ______  | | | || |_ 
 | |    |  ___/  |______| | | |__   _|
 | |____| |               | |____| |  
 |______|_|               |______|_|  
                                      
*/


wire signed [WIDTH-1:0] voltage_4;
layer_lp
    #(
	.WIDTH(WIDTH),
	.NEURON(TOTAL_NEURONS/4),      
	.LAYERS(LAYERS),
	.WEIGHT_DEPTH(2**(WEIGHT_ADDRESS_SIZE))
	)
layer_lp_l4_i
    (
	.voltage_decay_1(voltage_decay_1), .voltage_decay_2(voltage_decay_2), .voltage_decay_3(voltage_decay_3), .voltage_decay_4(voltage_decay_4),
	.threshold_1(threshold_1), .threshold_2(threshold_2), .threshold_3(threshold_3), .threshold_4(threshold_4),
	.clk(clk), .rst(rst),
	.en(layer_enable_dd),
	.spike_in(spike_mem_out),
	.active_group_in(),
	
	.acc_clear(layer_integrated), .acc_clear_and_go(convolution_valid),
	.convolution_pipe_full(convolution_pipe_full),    
	.layer_id(layer_counter),    

	.valid(v4),
	.spike_out(s4),
	.active_group_out(ag4),
	.neuron_lp_voltage(voltage_4),
	.integrated_neuron(integrated_neuron_4),

	.weights(weights_L4)
    ); 
    

// converge
wire [3:0] spike12;
//assign spike12 = i_spike_mem_wr_en[1]?i_spike_mem_dat:{s1[1],s2[1],s1[0],s2[0]};


//assign spike12 = {s1[1],s2[1],s1[0],s2[0]};
//assign spike12 = {s4, s3, s2, s1};

assign spike12 = {s1, s2, s3, s4};


wire valid12; 
assign valid12 = v1 && v2 && v3 && v4;


assign spike_out = spike12;
/////////////////////////////////////////////////
//    ____                  _                  //
//   / ___|___  _   _ _ __ | |_ ___ _ __ ___   //
//  | |   / _ \| | | | '_ \| __/ _ \ '__/ __|  //
//  | |__| (_) | |_| | | | | ||  __/ |  \__ \  //
//   \____\___/ \__,_|_| |_|\__\___|_|  |___/  //
//											   //
/////////////////////////////////////////////////                                          

// counters definition
reg [LAYERS_LOG2-1:0] layer_counter;

// Numero di layer attivi (da 1 a LAYERS): dal registro 'layers', oppure fisso a LAYERS
// se la topologia a runtime e' disattivata.
wire [2:0] n_layers;
`ifdef CONFIGURABILITY
	assign n_layers = layers;
`else
	assign n_layers = LAYERS;
`endif
wire last_layer;
assign last_layer = (layer_counter == n_layers - 1'b1);

reg [clogb2(MAX_NEURONS/4-1)-1:0] neuron_cnt; 
reg [clogb2(MAX_SYNAPSES/4-1)-1:0] spike_wr_addr;

/////// SPIKE MEMORY WRITE PORT COUNTER /////////////////////////////////////////////////

reg spike_written;
reg [clogb2(LAYERS-1)-1:0] spike_written_counter;
wire [clogb2(MAX_SYNAPSES/4-1)-1:0] SYNAPSES;
`ifdef CONFIGURABILITY
	initial $display("Configurability is defined!");
	assign SYNAPSES = (spike_written_counter==0)?snn_input_channels/4-1:
					  (spike_written_counter==1)?neuron_1/4-1:
					  (spike_written_counter==2)?neuron_2/4-1:
										 neuron_3/4-1; //layer_counter==3
`else
	// numero di ingressi del primo layer dal registro snn_input_channels
	// (valore di reset INPUT_SPIKE_1, che resta il massimo hardware)
	assign SYNAPSES = (spike_written_counter==0)?snn_input_channels/4-1:
					  (spike_written_counter==1)?INPUT_SPIKE_2/4-1:
					  (spike_written_counter==2)?INPUT_SPIKE_3/4-1:
										 INPUT_SPIKE_4/4-1; //layer_counter==3
`endif
// it increases when: 
// 	1. spikes are received from the encoding slots (en is high)
//  2. spikes are produced from the SNN subprocessors layer_lp (v1|v2 is high)
wire spike_cnt_en;
assign spike_cnt_en = (en | v1 & !last_layer);
always @(posedge clk)
    if(rst)
        spike_wr_addr <= 0;
    else if (spike_cnt_en)
			if(spike_wr_addr == SYNAPSES)
        		spike_wr_addr <= 0;
			else
				spike_wr_addr <= spike_wr_addr + 1'b1;

// when the spike memory is loaded the inference starts
always @(posedge clk)
    if (rst)
        spike_written <= 0;
    else if( spike_cnt_en && (spike_wr_addr == SYNAPSES) )
            spike_written <= 1;
         else 
            spike_written <= 0;

always @(posedge clk)
    if (rst)
		spike_written_counter <= 0;
	else if(spike_written)
			if(spike_written_counter == n_layers - 1'b1)
				spike_written_counter <= 0;
			else
				spike_written_counter <= spike_written_counter +1'b1;

/////// NEURON COUNTER /////////////////////////////////////////////////

wire [clogb2(MAX_NEURONS/4-1)-1:0] NEURON;
`ifdef CONFIGURABILITY
	assign NEURON =   (layer_counter==0)? neuron_1/4-1:
					  (layer_counter==1)? neuron_2/4-1:
					  (layer_counter==2)? neuron_3/4-1:
										  neuron_4/4-1; //layer_counter==3
`else
	assign NEURON =   (layer_counter==0)? NEURON_1/4-1:
					  (layer_counter==1)? NEURON_2/4-1:
					  (layer_counter==2)? NEURON_3/4-1:
										  NEURON_4/4-1; //layer_counter==3
`endif

// neuron_cnt increases when the weights of a neuron are read
wire stream_out_done;
assign stream_out_done = stream_out_done_2 || stream_out_done_1;
always @(posedge clk)
    if(rst)
        neuron_cnt <= 0;
    else if (stream_out_done)
            if (neuron_cnt < NEURON)
                neuron_cnt <= neuron_cnt + 1'b1;
            else
                neuron_cnt <= 0;
                
assign layer_dispatched = stream_out_done && (neuron_cnt == NEURON); 

/////// LAYER COUNTER /////////////////////////////////////////////////
wire inference_done;
always @(posedge clk)
    if (rst)
        layer_counter <= 0;
    else if (layer_integrated)
			if(last_layer)
        		layer_counter = 0;
			else
        		layer_counter = layer_counter+1'b1;

assign inference_done = (layer_counter == LAYERS) && layer_integrated;

//////////////////////////////////////////////////
//   _        _ __   _______ ____  ____         //
//  | |      / \\ \ / / ____|  _ \/ ___|        //
//  | |     / _ \\ V /|  _| | |_) \___ \        //
//  | |___ / ___ \| | | |___|  _ < ___) |       //
//  |_____/_/   \_\_| |_____|_| \_\____/        //
//    ____ ___  _   _ _____ ____   ___  _       //
//   / ___/ _ \| \ | |_   _|  _ \ / _ \| |      //
//  | |  | | | |  \| | | | | |_) | | | | |      //
//  | |__| |_| | |\  | | | |  _ <| |_| | |___   //
//   \____\___/|_| \_| |_| |_| \_\\___/|_____|  //
//   ____ ___ ____ _   _    _    _     ____     //
//  / ___|_ _/ ___| \ | |  / \  | |   / ___|    //
//  \___ \| | |  _|  \| | / _ \ | |   \___ \    //
//   ___) | | |_| | |\  |/ ___ \| |___ ___) |   //
//  |____/___\____|_| \_/_/   \_\_____|____/    //
//                                              //
//////////////////////////////////////////////////

/////// LAYER ENABLE /////////////////////////////////////////////////
reg layer_enable, layer_enable_d, layer_enable_dd;
always @(posedge clk)
    if (rst)
		layer_enable <= 0;
	else if (stream_out_1 | stream_out_2)
			layer_enable <= 1;
		 else if (stream_out_done && (neuron_cnt == NEURON))
				layer_enable <= 0;

always @(posedge clk)
    if (rst) begin
		layer_enable_d  <= 0;
		layer_enable_dd <= 0;
		end 
	else begin
		layer_enable_d  <= layer_enable;
		layer_enable_dd <= layer_enable_d;
		end

/////// LAYER ACCUMULATOR /////////////////////////////////////////////

wire convolution_valid;

// The conv module valid bit "convolution_pipe_full" is:  en -|_|-|_|-|_|-|_|-|_|- convolution_pipe_full
// By counting the number of clock cycles it is at logic-1, and comparing the value with 
// the number of memory reads per convolution (provided by the stack), it is possible to 
// generate the convolution valid signal "convolution_valid", which is used to: 
//  1. clear the accumulator register
//  2. enable the LIF neuron integration

assign words_to_read = layer_counter[0]? words_to_read_2 : words_to_read_1;

reg [clogb2(MAX_SYNAPSES/4-1)-1:0] convolution_valid_cnt;
always @(posedge clk)
    if (rst)
        convolution_valid_cnt <= 0;
    else if (convolution_pipe_full)
            if(convolution_valid_cnt < words_to_read)
                convolution_valid_cnt <= convolution_valid_cnt + 1'b1;
            else
                convolution_valid_cnt <= 0;
 
assign convolution_valid = (convolution_valid_cnt == words_to_read) && convolution_pipe_full; 

// Moreover, it is necessary to assess when each layer's computation terminates
// to clear the accumulation register

wire integrated_neuron_1, integrated_neuron_2, integrated_neuron_3, integrated_neuron_4;
assign integrated_neuron = integrated_neuron_1; // integrated_neuron 1 and 2 are the same

reg integrated_neuron_r;
always @(posedge clk)
    if(rst)
        integrated_neuron_r <= integrated_neuron;
    else 
        integrated_neuron_r <= integrated_neuron;

// Integrated neurons counter

reg [clogb2(MAX_NEURONS/4-1)-1:0] integrated_neurons_cnt, integrated_neurons_cnt_d; 
always @(posedge clk)
    if (rst)
        integrated_neurons_cnt <= 0;
    else if(integrated_neuron)
            if(integrated_neurons_cnt < NEURON)
                integrated_neurons_cnt <= integrated_neurons_cnt + 1'b1;
            else 
                integrated_neurons_cnt <= 0;

always @(posedge clk)
    if (rst)
        integrated_neurons_cnt_d <= 0;
    else
        integrated_neurons_cnt_d <= integrated_neurons_cnt;      
  
assign layer_integrated = integrated_neuron_r && (integrated_neurons_cnt_d == NEURON); 

//////////////////////////////
//      _             _     //
//  ___| |_ __ _  ___| | __ //
// / __| __/ _` |/ __| |/ / //
// \__ \ || (_| | (__|   <  //
// |___/\__\__,_|\___|_|\_\ //
//                          //
//////////////////////////////

// it stores the addresses of the active spike groups
// At every neuron integration:
//  - spike_rd_addr = stack_data_out
//  - weight_rd_addr = {neuron_cnt, stack_data_out}
// By doing so only the active groups are read, enabling
// both higher performances and least power wastes

wire stream_out_done_1, stream_out_done_2;
wire stream_out_1, stream_out_2;
wire [clogb2(MAX_SYNAPSES/4-1)-1:0] words_to_read_1, words_to_read_2, words_to_read;
wire empty, empty_1, empty_2;

wire stack_en_1;
assign stack_en_1 = (v1 && v2 && ( ag ) && layer_counter[0]) || (en & active_group_in);
assign stream_out_1 = (spike_written && ~spike_written_counter[0]) || (stream_out_done_1  && (neuron_cnt != NEURON));
stack
#(
.DATA_WIDTH(clogb2(MAX_SYNAPSES/4-1)),
.DEPTH(MAX_SYNAPSES/4)
 )
stack_1
 (
.clk(clk), .rst(rst),
.din(spike_wr_addr),
.wr_en(stack_en_1), 
.clear(layer_integrated && ~layer_counter[0]),
.stream_out(stream_out_1),

.dout(spike_rd_addr_1),
.done(stream_out_done_1),
.active_entries(words_to_read_1),
.empty(empty_1)
);

wire stack_en_2;
assign stack_en_2 = v1 && v2 && ( ag ) && ~layer_counter[0];
assign stream_out_2 = (spike_written && spike_written_counter[0]) || (stream_out_done_2 && (neuron_cnt != NEURON));
stack
#(
.DATA_WIDTH(clogb2(MAX_SYNAPSES/4-1)),
.DEPTH(MAX_SYNAPSES/4)
 )
stack_2
 (
.clk(clk), .rst(rst),
.din(spike_wr_addr),
.wr_en(stack_en_2), 
.clear(layer_integrated && layer_counter[0]),
.stream_out(stream_out_2),

.dout(spike_rd_addr_2),
.done(stream_out_done_2),
.active_entries(words_to_read_2),
.empty(empty_2)
);

// stack enable to stream out the rd_address for spike_mem and weight_mem
wire [clogb2(MAX_SYNAPSES/4-1)-1:0] spike_rd_addr;
assign spike_rd_addr = layer_counter[0]?spike_rd_addr_2:spike_rd_addr_1;
assign empty = layer_counter[0]?empty_2:empty_1;

/////////////////////////////////////////////////////  
//            _ _                                  //
//  ___ _ __ (_) | _____   _ __ ___   ___ _ __ ___ //
// / __| '_ \| | |/ / _ \ | '_ ` _ \ / _ \ '_ ` _  //
// \__ \ |_) | |   <  __/ | | | | | |  __/ | | | | //
// |___/ .__/|_|_|\_\___| |_| |_| |_|\___|_| |_| | //
//     |_|                                         //
///////////////////////////////////////////////////// 

wire [3:0] spike_mem_out_1;
wire [clogb2(MAX_SYNAPSES/4-1)-1:0] spike_rd_addr_1;
wire spike_wr_en_1; 

wire [3:0] spike_mem_out_2;
wire [clogb2(MAX_SYNAPSES/4-1)-1:0] spike_rd_addr_2;
wire spike_wr_en_2; 

//assign spike_wr_en_1 = (v1 && v2 &&  layer_counter[0]) || (en & active_group_in) || i_spike_mem_wr_en[0];
assign spike_wr_en_1 = (v1 && v2 &&  layer_counter[0]) || (en & active_group_in);
//assign spike_wr_en_2 = 	v1 && v2 && ~layer_counter[0] || i_spike_mem_wr_en[1]; 
assign spike_wr_en_2 = 	v1 && v2 && ~layer_counter[0];

wire [3:0] spike_mem_in_1;
//assign spike_mem_in_1 = i_spike_mem_wr_en[0]?i_spike_mem_dat:en?spike_in:spike12;
assign spike_mem_in_1 = en ? spike_in : spike12;

wire [clogb2(MAX_SYNAPSES/4-1)-1:0] spike_rd_addr_1_mux, spike_rd_addr_2_mux, spike_wr_addr_mux;
assign spike_rd_addr_1_mux = i_spike_mem_rd_en[0] ? i_spike_mem_adr : spike_rd_addr_1;
assign spike_rd_addr_2_mux = i_spike_mem_rd_en[1] ? i_spike_mem_adr : spike_rd_addr_2;
assign o_spike_mem_dat = {spike_mem_out_2,spike_mem_out_1};
//assign spike_wr_addr_mux = i_spike_mem_wr_en[0] | i_spike_mem_wr_en[1] ? i_spike_mem_adr : spike_wr_addr;
assign spike_wr_addr_mux = spike_wr_addr;


// written when en is 1 and layer is 0
BRAM_singlePort_readFirst #(
  .RAM_WIDTH(4),            
  .RAM_DEPTH(MAX_SYNAPSES/4),             
  .RAM_PERFORMANCE("HIGH_PERFORMANCE"), 
  .INIT_FILE("")          
)
	spike_mem_1
(
  .addra(spike_wr_addr_mux),    
  .addrb(spike_rd_addr_1_mux),  
  .dina(spike_mem_in_1),   
  .clk(clk),      
  .wea(spike_wr_en_1),      
  .ena(spike_wr_en_1),      
  .enb(1'b1),      
  .rst(rst),      
  .regceb(1'b1),
  
  .doutb(spike_mem_out_1)   
    );

BRAM_singlePort_readFirst #(
  .RAM_WIDTH(4),             
  .RAM_DEPTH(MAX_SYNAPSES/4),             
  .RAM_PERFORMANCE("HIGH_PERFORMANCE"), 
  .INIT_FILE("")             
)
	spike_mem_2
(
  .addra(spike_wr_addr_mux),   
  .addrb(spike_rd_addr_2_mux),  
  .dina(spike12),    
  .clk(clk),     
  .wea(spike_wr_en_2),  
  .ena(spike_wr_en_2), 
  .enb(1'b1),      
  .rst(rst),     
  .regceb(1'b1),
  
  .doutb(spike_mem_out_2)   // Port B RAM output data
    );

wire [3:0] spike_mem_out;
assign spike_mem_out = empty?4'b0:layer_counter[0]?spike_mem_out_2:spike_mem_out_1;

// weight_rd_addr concat neuron_cnt and spike_rd_addr 
wire [WEIGHT_ADDRESS_SIZE-1:0] weight_rd_addr;

// Indirizzamento compatto (come nel dual core): ogni layer inizia dove finisce il precedente
// e lo spazio dipende dalla topologia impostata nei registri, non dai massimi.
//   parola = base del layer + gruppo di 4 neuroni * (ingressi del layer / 4) + gruppo di 4 ingressi
// Una parola (128 bit) contiene i pesi di un gruppo di 4 ingressi per i 4 neuroni elaborati insieme.
// La rete e' valida se la somma, sui layer, di (ingressi/4) * (neuroni/4) non supera
// la profondita' della memoria dei pesi (2048 parole).
// --- Versione precedente: 7 moltiplicatori combinatori sul percorso dell'indirizzo ---
// wire [31:0] layer_base_address_1,  layer_base_address_2,  layer_base_address_3,  layer_base_address_4;
// wire [31:0] neuron_base_address_1, neuron_base_address_2, neuron_base_address_3, neuron_base_address_4;
//
// assign layer_base_address_1 = 32'd0;
// assign layer_base_address_2 = layer_base_address_1 + (snn_input_channels/4) * (neuron_1/4);
// assign layer_base_address_3 = layer_base_address_2 + (neuron_1/4)           * (neuron_2/4);
// assign layer_base_address_4 = layer_base_address_3 + (neuron_2/4)           * (neuron_3/4);
//
// assign neuron_base_address_1 = neuron_cnt * (snn_input_channels/4);
// assign neuron_base_address_2 = neuron_cnt * (neuron_1/4);
// assign neuron_base_address_3 = neuron_cnt * (neuron_2/4);
// assign neuron_base_address_4 = neuron_cnt * (neuron_3/4);
//
// assign weight_rd_addr = (layer_counter == 0) ? layer_base_address_1 + neuron_base_address_1 + spike_rd_addr :
//                         (layer_counter == 1) ? layer_base_address_2 + neuron_base_address_2 + spike_rd_addr :
//                         (layer_counter == 2) ? layer_base_address_3 + neuron_base_address_3 + spike_rd_addr :
//                                                layer_base_address_4 + neuron_base_address_4 + spike_rd_addr;

// --- Versione attuale: accumulatore, nessun moltiplicatore ---
// neuron_cnt avanza sempre di uno (su stream_out_done, anche quando lo stack e' vuoto),
// quindi la base del gruppo di 4 neuroni si ottiene sommando lo stride a ogni passo invece di
// moltiplicare. I salti dovuti alla sparsity sono solo in spike_rd_addr, che viene
// sommato a parte e non entra nell'accumulatore.
// La somma fatta sull'ultimo passo di un layer porta group_base all'inizio del layer
// successivo (base + gruppi * stride), quindi non serve calcolare le basi dei layer:
// basta azzerare alla fine dell'ultimo layer. layer_counter cambia solo su
// layer_integrated, dopo l'ultimo stream_out_done, quindi lo stride dell'ultima somma
// e' ancora quello del layer corrente.
wire [WEIGHT_ADDRESS_SIZE-1:0] weight_stride;   // parole di peso per gruppo di 4 neuroni
assign weight_stride = (layer_counter == 0) ? snn_input_channels/4 :
                       (layer_counter == 1) ? neuron_1/4 :
                       (layer_counter == 2) ? neuron_2/4 :
                                              neuron_3/4;

reg [WEIGHT_ADDRESS_SIZE-1:0] group_base;
always @(posedge clk)
    if (rst)
        group_base <= 0;
    else if (stream_out_done)
            if (neuron_cnt == NEURON && last_layer)
                group_base <= 0;
            else
                group_base <= group_base + weight_stride;

assign weight_rd_addr = group_base + spike_rd_addr;
///////////////////////////////////////////
//   ___  _   _ _____ ____  _   _ _____  //
//  / _ \| | | |_   _|  _ \| | | |_   _| //
// | | | | | | | | | | |_) | | | | | |   //
// | |_| | |_| | | | |  __/| |_| | | |   //
//  \___/ \___/  |_| |_|    \___/  |_|   //
//  ____  _   _ _____ _____ _____ ____   //
// | __ )| | | |  ___|  ___| ____|  _ \  //
// |  _ \| | | | |_  | |_  |  _| | |_) | //
// | |_) | |_| |  _| |  _| | |___|  _ <  //
// |____/ \___/|_|   |_|   |_____|_| \_\ //
//                                       //
///////////////////////////////////////////

wire output_buffer_wr_en;
assign output_buffer_wr_en = integrated_neuron && last_layer;

///////////////////////////////////////////////////////////////////////
// Scrittura dell'output buffer in due colpi di clock.
//
// Con potenziali fino a 32 bit i neuroni integrati insieme non stanno in una sola parola
// dell'output buffer. Invece di allargare la memoria, durante l'ultimo layer il clock
// della rete va a meta' frequenza (snn_clk_en, usato dal clock gate in Syntzulu.sv):
// ogni stato della rete dura due cicli di clk, e l'output buffer, che e' sul clock non
// rallentato, scrive una parola nel primo ciclo (wr_phase = 0) e una nel secondo
// (wr_phase = 1). La logica della rete non cambia: vede solo un clock piu' lento.
//
//   layer_busy : dall'inizio della lettura dei pesi di un layer alla sua fine
//   slow       : ultimo layer in elaborazione
// Il clock rallenta solo a layer in corso, cosi' gli spike in ingresso (un ciclo di clk
// ciascuno) non vengono mai persi, nemmeno con una rete di un solo layer.
///////////////////////////////////////////////////////////////////////
reg layer_busy;
always @(posedge clk)
    if (rst)
        layer_busy <= 0;
    else if (stream_out_1 | stream_out_2)
        layer_busy <= 1;
    else if (layer_integrated)
        layer_busy <= 0;

wire slow;
assign slow = last_layer && layer_busy;

reg wr_phase;
always @(posedge clk_output_buffer)
    if (rst || !slow)
        wr_phase <= 0;
    else
        wr_phase <= ~wr_phase;

// rst forza il clock acceso: layer_busy e il contatore dei layer sono azzerati dal reset
// sincrono sul clock della rete, quindi quel clock non puo' dipendere da loro mentre il reset
// e' attivo. Senza, se all'accensione valgono slow = 1 il clock resta fermo per tutto il
// reset e la rete non viene mai inizializzata (in simulazione su netlist: clk_snn resta a x).
assign snn_clk_en = rst || !slow || wr_phase;

// Due potenziali per parola, estesi in segno a 32 bit: i neuroni 0-1 del gruppo nel primo
// ciclo, i neuroni 2-3 nel secondo. In lettura output_buffer_addr e' l'indice del neurone
// (parola = addr/2, il bit 0 sceglie la meta'): ogni lettura restituisce un potenziale.
wire signed [31:0] voltage_1_32, voltage_2_32, voltage_3_32, voltage_4_32;
assign voltage_1_32 = voltage_1;
assign voltage_2_32 = voltage_2;
assign voltage_3_32 = voltage_3;
assign voltage_4_32 = voltage_4;
wire [63:0] output_buffer_din;
assign output_buffer_din = wr_phase ? {voltage_4_32, voltage_3_32} : {voltage_2_32, voltage_1_32};

output_buffer_qc #(
  .RAM_WIDTH(64),            
  .RAM_DEPTH(MAX_NEURONS/2),             
  .RAM_PERFORMANCE("LOW_LATENCY"), 
  .INIT_FILE("")          
)
	output_buffer
(
  .addra({integrated_neurons_cnt, wr_phase}),
  .addrb(output_buffer_addr),  
  .dina(output_buffer_din),   
  .clk(clk_output_buffer),      
  .wea(output_buffer_wr_en),      
  .ena(output_buffer_wr_en),      
  .enb(output_buffer_ren),      
  .rst(rst),      
  .regceb(1'b1),
  
  .doutb(output_buffer_out)   //
    );

`ifdef CONFIGURABILITY	
	assign valid = integrated_neuron_r && integrated_neurons_cnt_d == NEURON && last_layer;	
	assign valid_spike = valid12 && last_layer;
`else 
	assign valid = integrated_neuron_r && integrated_neurons_cnt_d == NEURON && layer_counter == LAYERS-1;	
	assign valid_spike = valid12 && layer_counter == LAYERS-1;
`endif
	

//  The following function calculates the address width based on specified RAM depth
	function integer clogb2;
	  input integer depth;
		for (clogb2=0; depth>0; clogb2=clogb2+1)
		  depth = depth >> 1;
	endfunction 
	
	function integer max;
	  input integer j,k;
		if(j>k)
		  max = j;
	endfunction 	


endmodule

