// Memoria dual port 256x32 (macro IHP RM_IHPSG13_2P_256x32_c2_bm_bist).
// Porta A: sola scrittura. Porta B: sola lettura, dato disponibile nel ciclo successivo
// alla richiesta (come una BRAM). Ogni porta ha il suo clock (clka scrittura, clkb lettura).
// Usata per lo stato dei neuroni (potenziale di membrana), fino a 32 bit per neurone.
module ihp_dualport_256x32
(
  input         clka,
  input         clkb,
  // porta A: scrittura
  input  [7:0]  addra,
  input  [31:0] dina,
  input         wea,
  // porta B: lettura
  input  [7:0]  addrb,
  input         enb,
  output [31:0] doutb
);

	RM_IHPSG13_2P_256x32_c2_bm_bist mem0(
	    .A_CLK(clka),
	    .A_MEN(wea),
	    .A_WEN(wea),
	    .A_REN(1'b0),
	    .A_ADDR(addra),
	    .A_DIN(dina),
	    .A_DLY(1'b1),
	    .A_DOUT(),
	    .A_BM(32'hFFFFFFFF),
	    .A_BIST_CLK(1'b0),
	    .A_BIST_EN(1'b0),
	    .A_BIST_MEN(1'b0),
	    .A_BIST_WEN(1'b0),
	    .A_BIST_REN(1'b0),
	    .A_BIST_ADDR(8'b0),
	    .A_BIST_DIN(32'b0),
	    .A_BIST_BM(32'b0),

	    .B_CLK(clkb),
	    .B_MEN(enb),
	    .B_WEN(1'b0),
	    .B_REN(enb),
	    .B_ADDR(addrb),
	    .B_DIN(32'b0),
	    .B_DLY(1'b1),
	    .B_DOUT(doutb),
	    .B_BM(32'hFFFFFFFF),
	    .B_BIST_CLK(1'b0),
	    .B_BIST_EN(1'b0),
	    .B_BIST_MEN(1'b0),
	    .B_BIST_WEN(1'b0),
	    .B_BIST_REN(1'b0),
	    .B_BIST_ADDR(8'b0),
	    .B_BIST_DIN(32'b0),
	    .B_BIST_BM(32'b0)
	);

endmodule
