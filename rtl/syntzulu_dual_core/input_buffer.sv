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

    parameter CHANNELS = 128,
    parameter DW = 15
)
(
	input clk, rst,
	input en,
	input signed [15:0] data_in,

	output reg valid,
	output signed [DW-1:0] data_out,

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
	input [clogb2(CHANNELS-1)-1:0] last_channel
    );

	localparam SIMD = (DW==8)?1:0;
	localparam CHANNELS_INT = SIMD?CHANNELS/2:CHANNELS;

	reg [clogb2(CHANNELS_INT-1)-1:0] pointer;

	// ultima parola del buffer in uso (con DW = 8 ogni parola contiene due canali)
	wire [clogb2(CHANNELS_INT-1)-1:0] last_word;
	assign last_word = last_channel >> SIMD;
	reg read_flag;
	
	reg slow_stream_out;
	generate
    if (SIMD) begin
        always @(posedge clk) begin
            if (rst)
                slow_stream_out <= 0;
            else if (read_flag && next)
                slow_stream_out <= ~slow_stream_out;
        end
    end else begin
        always @(*) begin
            slow_stream_out = 1; // Combinational assignment
        end
    end
	endgenerate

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

	generate
		if(SIMD)
			assign data_out = slow_stream_out?mem_out[15:8]:mem_out[7:0];
		else
			assign data_out = mem_out;
	endgenerate

	assign external_data_out = mem_out;
	
	//  The following function calculates the address width based on specified RAM depth
	function integer clogb2;
	  input integer depth;
		for (clogb2=0; depth>0; clogb2=clogb2+1)
		  depth = depth >> 1;
	endfunction   
    
endmodule 
