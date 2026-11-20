`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: 
// Engineer: 
// 
// Create Date: 06.03.2024 16:14:13
// Design Name: 
// Module Name: delta_modulator_multichannel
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


module delta_modulator_multichannel_ihp #(
	parameter CHANNELS = 16,    
	parameter WIDTH = 16
    )
(
  input wire clk,           // Clock input
  input wire rst,           // Reset input
  input wire en,
  input wire signed [WIDTH-1:0] samples, // Analog input samples (8-bit resolution)
  output reg pos_spike, neg_spike,     // Delta modulation output
  output reg valid,

  // handshake con la sorgente dei campioni (input buffer):
  //   ready = c'e' almeno un campione disponibile
  //   next  = richiesta di un campione; la sorgente risponde nel ciclo
  //           successivo con en = 1 e samples valido per un ciclo
  input  wire ready,
  output wire next,

  // ultimo canale attivo = numero di canali - 1, configurabile a runtime (<= CHANNELS-1)
  input wire [clogb2(CHANNELS-1)-1:0] last_channel,

  // Memoria 1 (single port): campione precedente, una parola per canale
  output wire [clogb2(CHANNELS-1)-1:0] mem1_addra,   // indirizzo di scrittura
  output wire [clogb2(CHANNELS-1)-1:0] mem1_addrb,   // indirizzo di lettura
  output wire [WIDTH-1:0] mem1_dina,
  output wire mem1_wea,
  output wire mem1_ena,
  output wire mem1_enb,
  input  wire [WIDTH-1:0] mem1_doutb,

  // Memoria 2 (single port): delta, una parola per canale, sola lettura
  output wire [clogb2(CHANNELS-1)-1:0] mem2_addrb,
  output wire mem2_enb,
  input  wire [WIDTH-1:0] mem2_doutb
);

    reg signed [WIDTH-1:0] data_in_pipe;
	wire signed [WIDTH-1:0] delta;   

    reg [clogb2(CHANNELS-1)-1:0] channel_cnt, r_channel_cnt, rr_channel_cnt;
    always @(posedge clk)
        if (rst) begin
            channel_cnt <= 0;
            r_channel_cnt <= 0;
			rr_channel_cnt <= 0;
          end
        else begin
            if(en)
                channel_cnt    <= (channel_cnt == last_channel) ? 0 : channel_cnt + 1'b1;  
                r_channel_cnt  <= channel_cnt;
	        rr_channel_cnt <= r_channel_cnt;
          end
    
    wire signed [WIDTH-1:0] data_old; // old sample

  reg signed [WIDTH-1:0] prev_sample;    // next value to store
  reg en_d, en_dd;

    // sample_mem: stessi segnali dell'istanza originale, portati alle porte
    assign mem1_addra = rr_channel_cnt;
    assign mem1_addrb = channel_cnt;
    assign mem1_dina  = prev_sample;
    assign mem1_wea   = en_dd;
    assign mem1_ena   = en_dd;
    assign mem1_enb   = en;
    assign data_old   = mem1_doutb;

    // delta_mem: stessi segnali dell'istanza originale, portati alle porte
    assign mem2_addrb = channel_cnt;
    assign mem2_enb   = en;
    assign delta      = mem2_doutb;

  reg signed [WIDTH-1:0] samples_d;
  always @(posedge clk) samples_d <= samples;


  always @(posedge clk ) begin
    if (rst) begin
      prev_sample <= 0;
      {pos_spike, neg_spike} <= 0;
    end else 
	begin
           if (samples_d < (data_old - delta))
		begin
				{pos_spike, neg_spike} <= 2'b01;
            			prev_sample <= data_old-delta;
		end
      else if (samples_d > (data_old + delta))
			begin
				{pos_spike, neg_spike} <= 2'b10;
				prev_sample <= data_old+delta;
			end
		  else
			begin
				{pos_spike, neg_spike} <= 2'b00;
				prev_sample <= data_old;
			end
    end
  end
  
  always @(posedge clk)
		begin
			en_d  <= en;
			en_dd <= en_d;
        	valid <= en_d;
		end

  // Handshake: un campione alla volta.
  // Il campione successivo viene richiesto solo dopo che quello in corso ha
  // scritto il suo nuovo valore nella Memoria 1 (ultimo accesso della pipeline).
  reg busy;
  assign next = ready && !busy;

  always @(posedge clk)
      if (rst)
          busy <= 0;
      else if (next)
          busy <= 1;
      else if (mem1_wea)
          busy <= 0;

////////////////////////////
//  _               ____  //
// | | ___   __ _  |___ \ //
// | |/ _ \ / _` |   __)  //
// | | (_) | (_| |  / __/ //
// |_|\___/ \__, | |_____ //
//          |___/         //
////////////////////////////
   
//  The following function calculates the address width based on specified RAM depth
function integer clogb2;
  input integer depth;
    for (clogb2=0; depth>0; clogb2=clogb2+1)
      depth = depth >> 1;
endfunction 
  
endmodule
