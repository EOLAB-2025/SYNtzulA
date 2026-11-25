`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: 
// 
// Create Date: 26.01.2024 15:32
// Design Name: 
// Module Name: input_buffer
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


module input_buffer
#(

    parameter CHANNELS = 128      // numero massimo di canali (a 16 bit: una parola per canale)
)
(
	input clk, rst,
	input en,
	input signed [15:0] data_in,

	output reg valid,
	output signed [15:0] data_out,

	input external_access_en,
	input [clogb2(CHANNELS-1)-1:0] external_addr,
	output signed [15:0] external_data_out,
	input external_access_wren,
	input signed [15:0] external_data_in,

	input enb_debug,

	// handshake con l'encoding:
	//   ready = il buffer e' pieno e ha ancora campioni da consegnare
	//   next  = richiesta di un campione; il campione esce nel ciclo
	//           successivo, con valid alto per un ciclo
	// Con next fisso a 1 il comportamento e' quello originale (burst).
	output ready,
	input next,

	// ultimo canale attivo = numero di canali - 1, configurabile a runtime (<= CHANNELS-1)
	input [clogb2(CHANNELS-1)-1:0] last_channel,

	// larghezza dei campioni, scelta a runtime (va cambiata solo a buffer vuoto):
	//   0 = 8 bit : ogni parola da 16 bit contiene due canali (delta modulation)
	//   1 = 16 bit: ogni parola contiene un canale (spike detection)
	input wide
    );

	localparam CHANNELS_INT = CHANNELS;   // parole del buffer: una per canale nel caso a 16 bit

	reg [clogb2(CHANNELS_INT-1)-1:0] pointer;

	// ultima parola del buffer in uso (a 8 bit ogni parola contiene due canali)
	wire [clogb2(CHANNELS_INT-1)-1:0] last_word;
	assign last_word = wide ? last_channel : (last_channel >> 1);
	reg read_flag;
	
	// a 8 bit seleziona quale dei due canali della parola esce; a 16 bit resta a 1,
	// cosi' il puntatore avanza di una parola per ogni campione consegnato
	reg byte_sel;
	always @(posedge clk)
		if (rst || wide)
			byte_sel <= 0;
		else if (read_flag && next)
			byte_sel <= ~byte_sel;

	wire slow_stream_out;
	assign slow_stream_out = wide ? 1'b1 : byte_sel;

	wire [15:0] data_in_mux;
	assign data_in_mux = external_access_wren ? external_data_in : data_in;
	
	wire wr_en;
	assign wr_en = en | external_access_wren;
	
	wire [15:0] mem_out;

	ihp_single_port_256x48 #(
	.RAM_WIDTH(16),
	.RAM_DEPTH(CHANNELS_INT),
	.RAM_PERFORMANCE("LOW_LATENCY"),
	.INIT_FILE("")
	) 
	buffer (
		.addra(adr),
		.addrb(adr),
		.dina(data_in_mux),
		.clk(clk),
		.wea(wr_en),
		.ena(wr_en),
		.enb(enb_debug),
		.rst(rst),
		.regceb(1'b1),
		.doutb(mem_out)
	);

	wire [clogb2(CHANNELS_INT-1)-1:0] adr;
	assign adr = external_access_en | external_access_wren ? external_addr : pointer;

	always @(posedge clk)
		if(rst)
			pointer <= 0;
		else if(wr_en)
				if(pointer != last_word)
					pointer <= pointer + 1'b1;
				else
					pointer <= 0;
			 else if(read_flag && slow_stream_out && next)// if !wr_en
					if(pointer != last_word)
						pointer <= pointer + 1'b1;
					else
						pointer <= 0;
	
	always @(posedge clk)
		if(rst)
			read_flag <= 1'b0;
		else if(wr_en && pointer == last_word)
				read_flag <= 1'b1;
				else if(read_flag && slow_stream_out && pointer == last_word && next)
						read_flag <= 1'b0;

	always @(posedge clk)
		if(rst)
			valid <= 0;
		else
			valid <= read_flag && next;

	assign ready = read_flag;

	// a 8 bit il canale esce esteso in segno su 16 bit
	wire [7:0] byte_out;
	assign byte_out = slow_stream_out ? mem_out[15:8] : mem_out[7:0];
	assign data_out = wide ? mem_out : {{8{byte_out[7]}}, byte_out};

	assign external_data_out = mem_out;
	
	//  The following function calculates the address width based on specified RAM depth
	function integer clogb2;
	  input integer depth;
		for (clogb2=0; depth>0; clogb2=clogb2+1)
		  depth = depth >> 1;
	endfunction   
    
endmodule 
