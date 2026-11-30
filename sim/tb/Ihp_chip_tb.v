`timescale 1ns / 1ps
`default_nettype none
module servant_tb;

   parameter memfile = "firmware/build/exe.hex";
   parameter memsize = 8192;
   parameter with_csr = 1;

   reg wb_clk = 1'b0;
   reg wb_rst = 1'b1;

   wire q;
   reg [2:0] buttons = 15;

   //always  #31 wb_clk <= !wb_clk;
   //always  #12.5 wb_clk <= !wb_clk;	// 40 MHz
   always  #22.5 wb_clk <= !wb_clk;	// 22 MHz   
   
   initial #62 wb_rst <= 1'b0;




	reg i_Rx_Serial;
	reg clk;
	wire ready_next; // deve essere collegato al tuo uart_decoder
	reg rst_ready_next;

  integer fd;
  reg [7:0] byte;
  integer code;
  integer byte_n=0;
  integer fw_bytes;
  reg [15:0] fw_words;

  // avvio rapido (-D SKIP_BOOT): percorsi della RAM del processore e del registro di fine boot,
  // nell'RTL e nella netlist (dove i nomi gerarchici sono identificatori con escape)
  integer    boot_k;
  reg [31:0] boot_word;
`ifdef PS
  `define TB_BOOT_RAM    servant_sim_i.service_ihp_top.service_ihp_chip.\service_ihp.servant.ram.sevant_ram.ram .i_SRAM_1P_behavioral_bm_bist.memory
  `define TB_FINISH_BOOT servant_sim_i.service_ihp_top.service_ihp_chip.\service_ihp.acc_top.aif.finish_boot 
`else
  `define TB_BOOT_RAM    servant_sim_i.service_ihp_top.service_ihp_chip.service_ihp.servant.ram.sevant_ram.ram.i_SRAM_1P_behavioral_bm_bist.memory
  `define TB_FINISH_BOOT servant_sim_i.service_ihp_top.service_ihp_chip.service_ihp.acc_top.aif.finish_boot
`endif

//    ______ _____ _____  __  ____          __     _____  ______   _    _ _____  _      ____          _____  
//   |  ____|_   _|  __ \|  \/  \ \        / /\   |  __ \|  ____| | |  | |  __ \| |    / __ \   /\   |  __ \ 
//   | |__    | | | |__) | \  / |\ \  /\  / /  \  | |__) | |__    | |  | | |__) | |   | |  | | /  \  | |  | |
//   |  __|   | | |  _  /| |\/| | \ \/  \/ / /\ \ |  _  /|  __|   | |  | |  ___/| |   | |  | |/ /\ \ | |  | |
//   | |     _| |_| | \ \| |  | |  \  /\  / ____ \| | \ \| |____  | |__| | |    | |___| |__| / ____ \| |__| |
//   |_|    |_____|_|  \_\_|  |_|   \/  \/_/    \_\_|  \_\______|  \____/|_|    |______\____/_/    \_\_____/ 
//                                                                                                           
//                                                                                                           
	initial begin
		i_Rx_Serial = 1; // UART idle high

		// dimensione del codice in parole da 32 bit, ricavata da exe_ROM.txt
		// (un byte per riga), cosi' segue il firmware quando viene ricompilato
		fw_bytes = 0;
		fd = $fopen("firmware/build/exe_ROM.txt", "r");
		if (fd == 0) begin
			$display("Errore: impossibile aprire 'exe_ROM.txt'");
		end
		while (!$feof(fd)) begin
			code = $fscanf(fd, "%h\n", byte);
			if (code == 1) fw_bytes = fw_bytes + 1;
		end
		$fclose(fd);
		fw_words = fw_bytes / 4;
		$display("firmware: %0d byte, %0d parole", fw_bytes, fw_words);

`ifdef SKIP_BOOT
		// Avvio rapido (solo simulazione): il firmware viene scritto direttamente nella RAM
		// del processore e il chip parte come se il caricamento via UART fosse gia' finito.
		// Il bootloader in ROM non viene eseguito, quindi questa modalita' non lo verifica.
		//   - parola k della RAM = 4 byte consecutivi di exe_ROM.txt, il primo nel byte piu'
		//     significativo: e' l'ordine con cui il bootloader li assembla
		//   - finish_boot forzato a 1: il processore legge la RAM invece della ROM di avvio
		#1;   // dopo l'azzeramento iniziale del modello della memoria, prima della fine del reset
		fd = $fopen("firmware/build/exe_ROM.txt", "r");
		boot_k = 0;
		while (!$feof(fd)) begin
			code = $fscanf(fd, "%h\n", byte);
			if (code == 1) begin
				boot_word = {boot_word[23:0], byte};
				byte_n = byte_n + 1;
				if (byte_n % 4 == 0) begin
					`TB_BOOT_RAM[boot_k] = {32'b0, boot_word};
					boot_k = boot_k + 1;
				end
			end
		end
		$fclose(fd);
		force `TB_FINISH_BOOT = 1'b1;
		$display("SKIP_BOOT: %0d parole scritte direttamente in RAM, caricamento via UART saltato", boot_k);
`else
		//invio dimensione del codice: byte alto, poi byte basso
		@(posedge ready_next);
		send_uart_byte(fw_words[15:8]);

		@(posedge ready_next);
		send_uart_byte(fw_words[7:0]);

		// Apri il file
		fd = $fopen("firmware/build/exe_ROM.txt", "r");
		if (fd == 0) begin
			$display("Errore: impossibile aprire 'exe_ROM.txt'");
		end

		while (!$feof(fd)) begin
			code = $fscanf(fd, "%h\n", byte); // legge un byte esadecimale
			if (code == 1) begin
				// Attendi segnale di pronto
				@(posedge ready_next); // aspetta che ready_next vada alto
				
				send_uart_byte(byte);
				byte_n = byte_n + 1;
				$display("invio %d\n", byte_n);
			end
		end
`endif


	end
 
        // tempo di un bit verso il chip (cicli per bit del ricevitore * periodo del clock in ns)
        // e baud del decoder dei byte trasmessi dal chip: devono corrispondere ai valori
        // di accelerator_top.v, che cambiano con FAST_UART
`ifdef FAST_UART
        parameter BIT_TIME = 11 * 45;
        parameter TX_BAUD  = 2020202;      // 22.2 MHz / 11 cicli per bit
`else
        parameter BIT_TIME = 87 * 45;
        parameter TX_BAUD  = `UART_TX_BAUD;   // baud di trasmissione del chip (rtl/define.v)
`endif
 
	// UART 8N1 - start(0), 8 data bit (LSB first), stop(1)
	task send_uart_byte(input [7:0] data);
		integer i;
		begin
			// Start bit
			i_Rx_Serial = 0;
			#(BIT_TIME);

			// Data bits
			for (i = 0; i < 8; i = i + 1) begin
				i_Rx_Serial = data[i];
				#(BIT_TIME);
			end

			// Stop bit
			i_Rx_Serial = 1;
			#(BIT_TIME);
		end
		
	endtask


   uart_decoder #(TX_BAUD) uart_decoder (wb_clk, q, ready_next);
   
   
   
   

   servant_sim
     #(.memfile  (memfile),
       .memsize  (memsize),
       .with_csr (with_csr))
   servant_sim_i
   
     (
      .wb_clk (wb_clk),
      .wb_rst (wb_rst),
      .pc_adr (),
      .pc_vld (),
      .q      (q),
      .buttons(buttons),
      .i_rxd(i_Rx_Serial)
      );


parameter OUTPUT_FILE_TARGET = {"sim/results/",`PATH,"/snn_inference.txt"};
parameter TARGET_FILE = {"sim/target/",`PATH,"/snn_inference.txt"};
parameter TARGET_FILE_BINNING= {"sim/target/",`PATH,"/encoded_input.txt"};
parameter OUTPUT_FILE_BINNING = {"sim/results/",`PATH,"/encoded_input.txt"};

parameter MAX_ERRORS = 1000;

integer i,j,k;
integer f_in, f_out_spikes,f_t;
integer f_t_bin, f_out_bin;
integer f_out_target, f_out;
integer f_out_snn_L1, f_t_L1;
integer f_out_snn_L2, f_t_L2;
integer f_out_snn_L3, f_t_L3;


initial begin
 
	`ifdef DUAL_CORE 
		`ifdef PL
			$dumpfile("tb_dual_core_PL.vcd");
		`elsif PS
			$dumpfile("tb_dual_core_PS.vcd");
		`elsif FINAL
			$dumpfile("tb_dual_core_final.vcd");
		`else
			$dumpfile("tb_dual_core_rtl.vcd");	
		`endif 		
	`endif 

	`ifdef QUAD_CORE 
		`ifdef PL
			$dumpfile("tb_quad_core_PL.vcd");
		`elsif PS
			$dumpfile("tb_quad_core_PS.vcd");
		`elsif FINAL
			$dumpfile("tb_quad_core_final.vcd");
		`else
			$dumpfile("tb_quad_core_rtl.vcd");	
		`endif 		
	`endif 	

	$dumpvars(0, servant_tb); 
	// +power: il VCD serve solo per la stima di potenza, quindi si registra soltanto
	// l'intervallo che contiene le finestre scelte (vedi "FINESTRE DI POTENZA" piu' sotto)
	if ($test$plusargs("power")) $dumpoff;
	

        f_out_target =  $fopen(TARGET_FILE,"r");
        f_out =         $fopen(OUTPUT_FILE_TARGET,"w");
    
	f_t_bin =       $fopen(TARGET_FILE_BINNING,"r");
	f_out_bin =     $fopen(OUTPUT_FILE_BINNING,"w");

    //wait(dut.control_i.state == 11);
	#20000
	buttons = 0;
	#700000000; 

	//$fclose(f_out_spikes);
        $fclose(f_out);
	$fclose(f_out_target);
	$fclose(f_out_bin);	
	$fclose(f_t_bin);	

    //$finish;

end

`ifndef PSIM

	/*
	  ___        __                              
	 |_ _|_ __  / _| ___ _ __ ___ _ __   ___ ___ 
	  | || '_ \| |_ / _ \ '__/ _ \ '_ \ / __/ _ \
	  | || | | |  _|  __/ | |  __/ | | | (_|  __/
	 |___|_| |_|_|  \___|_|  \___|_| |_|\___\___|
		                                         
	*/

	reg signed [31:0] prediction_snn;
	reg signed [31:0] target_prediction_snn;
	integer ll = 0;
	integer errors_snn_inference = 0; integer n;
	integer dummy;

	// potenziali dei primi due neuroni di uscita, alla precisione dell'hardware (rtl/define.v)
	wire signed [`POTENTIAL_WIDTH-1:0] p1;
	wire signed [`POTENTIAL_WIDTH-1:0] p2;
	wire valid_snn;
	wire [31:0] N4;
	
`ifndef QUAD_CORE	
	assign N4        = servant_sim_i.service_ihp_top.NEURON_4/2;
`else
	assign N4        = servant_sim_i.service_ihp_top.NEURON_4/4;
`endif

	assign valid_snn = servant_sim_i.service_ihp_top.service_ihp_chip.output_buffer_wr_en_debug;

`ifndef PS	
	assign p1        = servant_sim_i.service_ihp_top.service_ihp_chip.service_ihp.p1;
	assign p2        = servant_sim_i.service_ihp_top.service_ihp_chip.service_ihp.p2;
`else
	// Sulle netlist i nomi p1/p2 non sono affidabili: sono reti combinatorie e spariscono
	// quando i buffer vengono tolti o rifatti (REMOVE_ABC_BUFFERS, ottimizzazioni di OpenROAD).
	// Si legge quindi l'uscita del registro del potenziale (integrator.comparator_in), che
	// conserva il nome in ogni netlist. Nell'ultimo layer il neurone non genera spike, quindi
	// quel registro coincide con il potenziale scritto nell'output buffer.
	// p1 = neurone del primo core (layer_lp_l1_i), p2 = neurone del secondo (layer_lp_l2_i).
	generate
	if (`POTENTIAL_WIDTH > 0) begin : p_bit0
		assign p1[0] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l1_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[0] ;
		assign p2[0] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l2_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[0] ;
	end
	if (`POTENTIAL_WIDTH > 1) begin : p_bit1
		assign p1[1] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l1_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[1] ;
		assign p2[1] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l2_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[1] ;
	end
	if (`POTENTIAL_WIDTH > 2) begin : p_bit2
		assign p1[2] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l1_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[2] ;
		assign p2[2] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l2_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[2] ;
	end
	if (`POTENTIAL_WIDTH > 3) begin : p_bit3
		assign p1[3] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l1_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[3] ;
		assign p2[3] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l2_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[3] ;
	end
	if (`POTENTIAL_WIDTH > 4) begin : p_bit4
		assign p1[4] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l1_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[4] ;
		assign p2[4] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l2_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[4] ;
	end
	if (`POTENTIAL_WIDTH > 5) begin : p_bit5
		assign p1[5] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l1_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[5] ;
		assign p2[5] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l2_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[5] ;
	end
	if (`POTENTIAL_WIDTH > 6) begin : p_bit6
		assign p1[6] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l1_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[6] ;
		assign p2[6] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l2_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[6] ;
	end
	if (`POTENTIAL_WIDTH > 7) begin : p_bit7
		assign p1[7] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l1_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[7] ;
		assign p2[7] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l2_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[7] ;
	end
	if (`POTENTIAL_WIDTH > 8) begin : p_bit8
		assign p1[8] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l1_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[8] ;
		assign p2[8] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l2_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[8] ;
	end
	if (`POTENTIAL_WIDTH > 9) begin : p_bit9
		assign p1[9] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l1_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[9] ;
		assign p2[9] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l2_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[9] ;
	end
	if (`POTENTIAL_WIDTH > 10) begin : p_bit10
		assign p1[10] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l1_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[10] ;
		assign p2[10] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l2_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[10] ;
	end
	if (`POTENTIAL_WIDTH > 11) begin : p_bit11
		assign p1[11] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l1_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[11] ;
		assign p2[11] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l2_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[11] ;
	end
	if (`POTENTIAL_WIDTH > 12) begin : p_bit12
		assign p1[12] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l1_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[12] ;
		assign p2[12] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l2_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[12] ;
	end
	if (`POTENTIAL_WIDTH > 13) begin : p_bit13
		assign p1[13] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l1_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[13] ;
		assign p2[13] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l2_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[13] ;
	end
	if (`POTENTIAL_WIDTH > 14) begin : p_bit14
		assign p1[14] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l1_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[14] ;
		assign p2[14] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l2_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[14] ;
	end
	if (`POTENTIAL_WIDTH > 15) begin : p_bit15
		assign p1[15] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l1_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[15] ;
		assign p2[15] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l2_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[15] ;
	end
	if (`POTENTIAL_WIDTH > 16) begin : p_bit16
		assign p1[16] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l1_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[16] ;
		assign p2[16] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l2_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[16] ;
	end
	if (`POTENTIAL_WIDTH > 17) begin : p_bit17
		assign p1[17] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l1_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[17] ;
		assign p2[17] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l2_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[17] ;
	end
	if (`POTENTIAL_WIDTH > 18) begin : p_bit18
		assign p1[18] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l1_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[18] ;
		assign p2[18] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l2_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[18] ;
	end
	if (`POTENTIAL_WIDTH > 19) begin : p_bit19
		assign p1[19] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l1_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[19] ;
		assign p2[19] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l2_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[19] ;
	end
	if (`POTENTIAL_WIDTH > 20) begin : p_bit20
		assign p1[20] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l1_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[20] ;
		assign p2[20] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l2_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[20] ;
	end
	if (`POTENTIAL_WIDTH > 21) begin : p_bit21
		assign p1[21] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l1_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[21] ;
		assign p2[21] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l2_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[21] ;
	end
	if (`POTENTIAL_WIDTH > 22) begin : p_bit22
		assign p1[22] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l1_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[22] ;
		assign p2[22] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l2_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[22] ;
	end
	if (`POTENTIAL_WIDTH > 23) begin : p_bit23
		assign p1[23] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l1_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[23] ;
		assign p2[23] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l2_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[23] ;
	end
	if (`POTENTIAL_WIDTH > 24) begin : p_bit24
		assign p1[24] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l1_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[24] ;
		assign p2[24] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l2_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[24] ;
	end
	if (`POTENTIAL_WIDTH > 25) begin : p_bit25
		assign p1[25] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l1_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[25] ;
		assign p2[25] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l2_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[25] ;
	end
	if (`POTENTIAL_WIDTH > 26) begin : p_bit26
		assign p1[26] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l1_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[26] ;
		assign p2[26] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l2_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[26] ;
	end
	if (`POTENTIAL_WIDTH > 27) begin : p_bit27
		assign p1[27] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l1_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[27] ;
		assign p2[27] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l2_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[27] ;
	end
	if (`POTENTIAL_WIDTH > 28) begin : p_bit28
		assign p1[28] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l1_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[28] ;
		assign p2[28] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l2_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[28] ;
	end
	if (`POTENTIAL_WIDTH > 29) begin : p_bit29
		assign p1[29] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l1_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[29] ;
		assign p2[29] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l2_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[29] ;
	end
	if (`POTENTIAL_WIDTH > 30) begin : p_bit30
		assign p1[30] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l1_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[30] ;
		assign p2[30] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l2_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[30] ;
	end
	if (`POTENTIAL_WIDTH > 31) begin : p_bit31
		assign p1[31] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l1_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[31] ;
		assign p2[31] = servant_sim_i.service_ihp_top.service_ihp_chip. \service_ihp.mosquito.snn_lp_i.layer_lp_l2_i.neuron_lp_i.Voltage_i.integrator_i.comparator_in[31] ;
	end
	endgenerate
`endif


	// ==========================================================================
	//  FINESTRE DI POTENZA : start_inference / end_inference / start_idle / end_idle
	//
	//  Istanti da dare a Genus (read_vcd -start_time/-end_time) per stimare la potenza
	//  su due intervalli. Le sonde esistono con lo stesso nome nell'RTL, nella netlist di
	//  sintesi e in quella finale (pin del chip, reti del livello top, pin di una macro):
	//
	//    INFERENCE  dal primo enable che arriva alla SNN, cioe' il primo gruppo di spike che
	//               l'encoding le consegna (valid_bin, uscita registrata dell'encoding
	//               collegata all'ingresso en della rete), a quando l'ultimo gruppo di
	//               neuroni del layer di uscita e' stato scritto (N4-esimo impulso di
	//               output_buffer_wr_en_debug).
	//               E' il solo lavoro della rete: NON comprende la lettura del campione
	//               dalla flash, l'encoding del campione (in iEEG: dei campioni del passo,
	//               gli spike escono dopo l'ultimo) ne' l'invio del risultato sulla UART.
	//    IDLE       clock fermo: gate_general = 0, cioe' il clock gating generale e' attivo
	//               (il firmware sEMG lo attiva dopo ogni inferenza, il timer lo toglie).
	//               Il firmware iEEG non usa il gating: li' l'idle non esiste.
	//    SPI        lettura del campione dalla flash: chip select basso, l'ultima lettura
	//               prima dell'inferenza scelta.
	//    UART       invio del risultato dell'inferenza scelta: dal primo bit di start alla
	//               fine dell'ultimo byte.
	//    ACTIVE     per riferimento, tutto il periodo a clock acceso tra due idle
	//               (inferenza + invio sulla UART).
	//
	//  Si campiona su wb_clk del testbench, che non viene mai fermato.
	//
	//  +window=N  quale occorrenza riportare (default 2: la prima inferenza comprende il
	//             caricamento dei pesi e non e' rappresentativa)
	//  +power     registra nel VCD solo l'intervallo delle finestre scelte e chiude la
	//             simulazione appena sono state misurate entrambe
	// ==========================================================================
	parameter POWER_WINDOW_FILE = {"sim/results/",`PATH,"/power_windows.txt"};

	// 1 = clock generale acceso. Sulle netlist si legge il registro general_off di
	// clock_gating.v: il filo gate_general non ha carichi e la sintesi lo elimina.
`ifdef PS
	wire gate_general_probe = ~servant_sim_i.service_ihp_top.service_ihp_chip.\service_ihp.clock_gating_i.general_off ;
`else
	wire gate_general_probe = servant_sim_i.service_ihp_top.service_ihp_chip.gate_general;
`endif
	// primo enable alla SNN = valid_bin dell'encoding (un flip-flop: il nome resta nelle netlist)
`ifdef PS
	wire snn_en_probe = servant_sim_i.service_ihp_top.service_ihp_chip.\service_ihp.mosquito.encoding_slot_i.valid_bin ;
`else
	wire snn_en_probe = servant_sim_i.service_ihp_top.service_ihp_chip.service_ihp.mosquito.encoding_slot_i.valid_bin;
`endif

	integer window_sel = 2;
	integer pw_dummy, f_win;
	reg     power_mode = 1'b0;
	initial begin
		pw_dummy   = $value$plusargs("window=%d", window_sel);
		power_mode = $test$plusargs("power");
	end

	integer idle_n = 0, infer_n = 0, infer_pulses = 0;
	real start_idle = -1.0, end_idle = -1.0, start_inference = -1.0, end_inference = -1.0;
	real start_active = -1.0, end_active = -1.0;
	real t_idle_open, t_infer_open, t_active_open;
	reg  idle_open = 1'b0, infer_open = 1'b0, active_open = 1'b0, pw_dumping = 1'b0;
	reg  gate_q = 1'b1, idle_sel = 1'b0;

	wire spi_ss_probe = servant_sim_i.SPI_SS;   // chip select della flash, attivo basso
	localparam real UART_BIT_NS = 1.0e9 / TX_BAUD;
	real start_spi = -1.0, end_spi = -1.0, start_uart = -1.0, end_uart = -1.0;
	real t_ss_fall = -1.0, t_ss_rise = -1.0;
	reg  ss_q = 1'b1, uart_done = 1'b0;

	// UART: un byte dura 10 bit dal fronte di discesa dello start
	initial forever begin
		@(negedge q);
		if (infer_n == window_sel && !uart_done) begin
			if (start_uart < 0.0) start_uart = $realtime;
			end_uart = $realtime + 10.0 * UART_BIT_NS;
		end
		#(9.5 * UART_BIT_NS);
	end

	task pw_dump_on;
		if (power_mode && !pw_dumping) begin
			$dumpon;
			pw_dumping = 1'b1;
			$display("#[POWER     t=%0.3f ns  inizio registrazione VCD]", $realtime);
		end
	endtask

	always @(posedge wb_clk) begin
		gate_q <= gate_general_probe;

		// ---- SPI: chip select basso; vale l'ultima lettura prima dell'inferenza scelta ----
		ss_q <= spi_ss_probe;
		if (ss_q === 1'b1 && spi_ss_probe === 1'b0) begin
			t_ss_fall = $realtime;
			if (infer_n + 1 == window_sel && !infer_open) pw_dump_on;
		end
		if (ss_q === 1'b0 && spi_ss_probe === 1'b1) begin
			t_ss_rise = $realtime;
			if (start_spi >= 0.0 && end_spi < 0.0) end_spi = $realtime;
		end
		// la finestra UART si chiude quando il sistema si ferma o riparte un'inferenza
		if (start_uart >= 0.0 && ((gate_q === 1'b1 && gate_general_probe === 1'b0) || (!infer_open && snn_en_probe === 1'b1)))
			uart_done = 1'b1;

		// ---- IDLE: clock fermo, delimitato dai fronti di gate_general ----
		if (gate_q === 1'b1 && gate_general_probe === 1'b0) begin
			t_idle_open = $realtime;
			idle_open   = 1'b1;
			// l'idle scelto e' il primo dopo l'inferenza scelta (stesso periodo)
			idle_sel    = (infer_n == window_sel) && (start_idle < 0.0);
			if (active_open) begin
				active_open = 1'b0;
				if (idle_sel) begin start_active = t_active_open; end_active = $realtime; end
			end
		end
		if (gate_q === 1'b0 && gate_general_probe === 1'b1) begin
			t_active_open = $realtime;
			active_open   = 1'b1;
			if (idle_open) begin
				idle_open = 1'b0;
				idle_n    = idle_n + 1;
				$display("#[IDLE      #%0d  start=%0.3f ns  end=%0.3f ns  dur=%0.3f ns]", idle_n, t_idle_open, $realtime, $realtime - t_idle_open);
				if (idle_sel) begin start_idle = t_idle_open; end_idle = $realtime; end
			end
		end

		// ---- INFERENCE: primo enable alla SNN -> uscite scritte ----
		if (!infer_open && snn_en_probe === 1'b1) begin
			t_infer_open = $realtime;
			infer_open   = 1'b1;
			infer_pulses = 0;
			if (infer_n + 1 == window_sel) begin
				pw_dump_on;
				start_spi = t_ss_fall;
				if (t_ss_rise > t_ss_fall) end_spi = t_ss_rise;
			end
		end
		if (infer_open && valid_snn === 1'b1) begin
			infer_pulses = infer_pulses + 1;
			if (infer_pulses == N4) begin
				infer_open = 1'b0;
				infer_n    = infer_n + 1;
				$display("#[INFERENCE #%0d  start=%0.3f ns  end=%0.3f ns  dur=%0.3f ns]", infer_n, t_infer_open, $realtime, $realtime - t_infer_open);
				if (infer_n == window_sel) begin start_inference = t_infer_open; end_inference = $realtime; end
			end
		end

		// ---- con +power: chiude quando le finestre scelte sono state misurate ----
		// (se dopo l'inferenza scelta il clock non viene mai fermato, come in iEEG,
		//  si chiude alla fine dell'inferenza successiva: l'idle non esiste)
		if (power_mode && start_inference >= 0.0 && (start_idle >= 0.0 || (infer_n > window_sel && idle_n == 0 && !idle_open))) begin
			report_power_windows;
			// niente $dumpoff: scriverebbe i real come NaN, che Genus non accetta
			$finish;
		end
	end

	task report_power_windows;
		begin
			$display("");
			$display("=== FINESTRE DI POTENZA (occorrenza #%0d) ===", window_sel);
			if (start_inference < 0.0) $display("inference = n/d   (inferenze complete viste: %0d)", infer_n);
			else $display("start_inference = %0.3f ns   end_inference = %0.3f ns   durata %0.3f ns", start_inference, end_inference, end_inference - start_inference);
			if (start_idle < 0.0) $display("idle      = n/d   (finestre di idle viste: %0d: il firmware usa il clock gating?)", idle_n);
			else $display("start_idle      = %0.3f ns   end_idle      = %0.3f ns   durata %0.3f ns", start_idle, end_idle, end_idle - start_idle);
			if (start_spi >= 0.0 && end_spi >= 0.0) $display("start_spi       = %0.3f ns   end_spi       = %0.3f ns   durata %0.3f ns", start_spi, end_spi, end_spi - start_spi);
			else $display("spi       = n/d");
			if (start_uart >= 0.0) $display("start_uart      = %0.3f ns   end_uart      = %0.3f ns   durata %0.3f ns", start_uart, end_uart, end_uart - start_uart);
			else $display("uart      = n/d");
			if (start_active >= 0.0) $display("start_active    = %0.3f ns   end_active    = %0.3f ns   durata %0.3f ns", start_active, end_active, end_active - start_active);
			f_win = $fopen(POWER_WINDOW_FILE, "w");
			if (f_win) begin
				$fwrite(f_win, "start_inference %0.3f\n", start_inference);
				$fwrite(f_win, "end_inference   %0.3f\n", end_inference);
				$fwrite(f_win, "start_idle      %0.3f\n", start_idle);
				$fwrite(f_win, "end_idle        %0.3f\n", end_idle);
				$fwrite(f_win, "start_active    %0.3f\n", start_active);
				$fwrite(f_win, "end_active      %0.3f\n", end_active);
				$fwrite(f_win, "start_spi       %0.3f\n", (end_spi >= 0.0) ? start_spi : -1.0);
				$fwrite(f_win, "end_spi         %0.3f\n", end_spi);
				$fwrite(f_win, "start_uart      %0.3f\n", start_uart);
				$fwrite(f_win, "end_uart        %0.3f\n", end_uart);
				$fclose(f_win);
				$display("scritte in %0s", POWER_WINDOW_FILE);
			end
		end
	endtask

	reg [31:0] wr_cnt;	
	initial wr_cnt = 0; 

	always @(posedge wb_clk) begin
		if (valid_snn) begin
			ll <= ll + 1;			
			if(ll == wr_cnt) begin	
				wr_cnt <= wr_cnt + N4; 				
				$fwrite(f_out,"[%d,%d],\n", $signed(p1),$signed(p2));
		
				$display("Inference #%d: [%d, %d]",ll/N4,$signed(p1),$signed(p2));

				prediction_snn = p1;
				dummy = $fscanf(f_out_target, "%d,\n", target_prediction_snn);

					if(target_prediction_snn != prediction_snn) begin
						errors_snn_inference = errors_snn_inference + 1;
						$display("#SNN inference error detected @%d\n",ll+1);
						$display("target_inference = %d, inference = %d\n",target_prediction_snn,prediction_snn);
						if(errors_snn_inference > MAX_ERRORS) begin
						    $display("Exiting from L4 error checks\n");
						    $fclose(f_out_target);
						    $fclose(f_out);
							$fclose(f_out_bin);	
							$fclose(f_t_bin);	
						    #0.2
						    $finish;
						    
						end
					end
				
			end
		end
	end


`endif


endmodule
