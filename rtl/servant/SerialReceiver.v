`timescale 1ns / 1ps

module SerialReceiver #(
   parameter CLKS_PER_BIT = 87          // cicli di clock per bit ricevuto
)(
   input        i_Clock,
   input        i_Rx_Serial,
   output reg   o_Rx_DV_reg,
   output [7:0] o_Rx_Byte,
   
   input i_Rst, consumed
);

	wire o_Rx_DV;
	
	receiver #(.CLKS_PER_BIT(CLKS_PER_BIT)) uart_RX(i_Clock, i_Rst, i_Rx_Serial, o_Rx_DV, o_Rx_Byte);
		
	always@(posedge i_Clock) begin
		if(i_Rst || consumed)
			o_Rx_DV_reg <= 0;
		else if(o_Rx_DV)
			o_Rx_DV_reg <= 1;	
	end


endmodule
