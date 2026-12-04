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

   // System clock. CLK_HALF_NS is the half period in ns: the Makefile passes it from CLK_MHZ
   // (default 22.5 MHz -> 22.222 ns). The UART timings below follow it.
`ifndef CLK_HALF_NS
  `define CLK_HALF_NS 22.222
`endif
   localparam real CLK_NS = 2.0 * `CLK_HALF_NS;

   // SPI clock: twice the frequency of wb_clk and synchronous with it. Both clocks come from the
   // same quarter period and change in the same simulation step, so every rising edge of wb_clk
   // falls on a rising edge of spi_clk and the two never drift apart.
   localparam real CLK_QUARTER_NS = `CLK_HALF_NS / 2.0;
   reg spi_clk = 1'b1;
   always begin
      #(CLK_QUARTER_NS) spi_clk <= 1'b0;
      #(CLK_QUARTER_NS) spi_clk <= 1'b1; wb_clk <= !wb_clk;
   end
   
   initial #62 wb_rst <= 1'b0;




	reg i_Rx_Serial;
	reg clk;
	wire ready_next; // must be connected to your uart_decoder
	reg rst_ready_next;

  integer fd;
  reg [7:0] byte;
  integer code;
  integer byte_n=0;
  integer fw_bytes;
  reg [15:0] fw_words;

  // fast boot (-D SKIP_BOOT): paths of the processor RAM and of the end-of-boot register,
  // in the RTL and in the netlist (where the hierarchical names are escaped identifiers)
  integer    boot_k;
  reg [31:0] boot_word;
`ifdef PS
  `define TB_BOOT_RAM    servant_sim_i.service_ihp_top.service_ihp_chip.\service_ihp.servant.ram.sevant_ram.ram .i_SRAM_1P_behavioral_bm_bist.memory
  `define TB_FINISH_BOOT servant_sim_i.service_ihp_top.service_ihp_chip.\service_ihp.acc_top.aif.finish_boot 
`else
  `define TB_BOOT_RAM    servant_sim_i.service_ihp_top.service_ihp_chip.service_ihp.servant.ram.sevant_ram.ram.i_SRAM_1P_behavioral_bm_bist.memory
  `define TB_FINISH_BOOT servant_sim_i.service_ihp_top.service_ihp_chip.service_ihp.acc_top.aif.finish_boot
`endif

  // ==========================================================================
  //  MEMORY 2 PRELOAD (netlist simulations only)
  //
  //  Memory 2 of the encoding holds the deltas (delta modulation) or the initial thresholds
  //  (spike detection). In the RTL simulation the file is a parameter of the encoding slot
  //  (MEM2_INIT_FILE). The netlists have no parameters, so here the file is loaded straight
  //  into the memory model: the netlist is compiled exactly as OpenROAD wrote it.
  //  MEM2_INIT is the file name, passed by the Makefile for the selected application.
  //  #1: after the memory model has cleared itself at time 0, with the reset still active.
  //  The words not present in the file stay at 0.
  // ==========================================================================
`ifdef PS
  `ifdef MEM2_INIT
  initial begin
    #1;
    $readmemh(`MEM2_INIT, servant_sim_i.service_ihp_top.service_ihp_chip.\service_ihp.mosquito.encoding_slot_i.mem64.single_port .i_SRAM_1P_behavioral_bm_bist.memory);
    $display("Memory 2 of the encoding preloaded from %s", `MEM2_INIT);
  end
  `else
  initial $display("WARNING: MEM2_INIT not defined, Memory 2 of the encoding starts at 0");
  `endif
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

		// code size in 32-bit words, derived from exe_ROM.txt
		// (one byte per line), so it follows the firmware when it is recompiled
		fw_bytes = 0;
		fd = $fopen("firmware/build/exe_ROM.txt", "r");
		if (fd == 0) begin
			$display("Error: cannot open 'exe_ROM.txt'");
		end
		while (!$feof(fd)) begin
			code = $fscanf(fd, "%h\n", byte);
			if (code == 1) fw_bytes = fw_bytes + 1;
		end
		$fclose(fd);
		fw_words = fw_bytes / 4;
		$display("firmware: %0d bytes, %0d words", fw_bytes, fw_words);

`ifdef SKIP_BOOT
		// Fast boot (simulation only): the firmware is written directly into the processor
		// RAM and the chip starts as if the upload via UART had already finished.
		// The bootloader in ROM is not executed, so this mode does not verify it.
		//   - word k of the RAM = 4 consecutive bytes of exe_ROM.txt, the first one in the most
		//     significant byte: it is the order in which the bootloader assembles them
		//   - finish_boot forced to 1: the processor reads the RAM instead of the boot ROM
		#1;   // after the initial clearing of the memory model, before the end of the reset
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
		$display("SKIP_BOOT: %0d words written directly into RAM, upload via UART skipped", boot_k);
`else
		//send the code size: high byte, then low byte
		@(posedge ready_next);
		send_uart_byte(fw_words[15:8]);

		@(posedge ready_next);
		send_uart_byte(fw_words[7:0]);

		// Open the file
		fd = $fopen("firmware/build/exe_ROM.txt", "r");
		if (fd == 0) begin
			$display("Error: cannot open 'exe_ROM.txt'");
		end

		while (!$feof(fd)) begin
			code = $fscanf(fd, "%h\n", byte); // reads one hexadecimal byte
			if (code == 1) begin
				// Wait for the ready signal
				@(posedge ready_next); // waits for ready_next to go high
				
				send_uart_byte(byte);
				byte_n = byte_n + 1;
				$display("sending %d\n", byte_n);
			end
		end
`endif


	end
 
        // time of one bit towards the chip (receiver cycles per bit * clock period in ns)
        // and baud of the decoder of the bytes transmitted by the chip: they must match the values
        // of accelerator_top.v, which change with FAST_UART.
        // The chip counts clock cycles (its dividers are computed for 22.2 MHz), so the real baud
        // scales with the clock: TX_BAUD is the one seen on the pin with the clock of this testbench.
`ifdef FAST_UART
        localparam integer RX_TICKS = 11;
        localparam integer TX_TICKS = 11;
`else
        localparam integer RX_TICKS = 87;
        localparam integer TX_TICKS = 22222222 / `UART_TX_BAUD;   // pTicksPerBit of SerialTransmitter
`endif
        parameter real    BIT_TIME = RX_TICKS * CLK_NS;
        parameter integer TX_BAUD  = 1.0e9 / (TX_TICKS * CLK_NS);
 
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
      .spi_clk(spi_clk),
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
	// +power: the VCD is only needed for the power estimation, so only the interval
	// that contains the selected windows is recorded (see "POWER WINDOWS" further below)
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

	// potentials of the first two output neurons, at the hardware precision (rtl/define.v)
	wire signed [`POTENTIAL_WIDTH-1:0] p1;
	wire signed [`POTENTIAL_WIDTH-1:0] p2;
	wire valid_snn;
	wire [31:0] N4;
	
`ifndef QUAD_CORE	
	assign N4        = servant_sim_i.service_ihp_top.NEURON_4/2;
`else
	assign N4        = servant_sim_i.service_ihp_top.NEURON_4/4;
`endif

	// One pulse per updated group of neurons of the last layer. It is an internal signal of the
	// network, kept in the netlists by a keep attribute (snn_lp.sv): the chip has no pad for it.
`ifdef PS
	assign valid_snn = servant_sim_i.service_ihp_top.service_ihp_chip.\service_ihp.mosquito.snn_lp_i.output_buffer_wr_en ;
`else
	assign valid_snn = servant_sim_i.service_ihp_top.service_ihp_chip.service_ihp.mosquito.snn_lp_i.output_buffer_wr_en;
`endif

`ifndef PS	
	assign p1        = servant_sim_i.service_ihp_top.service_ihp_chip.service_ihp.p1;
	assign p2        = servant_sim_i.service_ihp_top.service_ihp_chip.service_ihp.p2;
`else
	// On the netlists the names p1/p2 are not reliable: they are combinational nets and disappear
	// when the buffers are removed or rebuilt (REMOVE_ABC_BUFFERS, OpenROAD optimizations).
	// So the output of the potential register (integrator.comparator_in) is read instead, which
	// keeps its name in every netlist. In the last layer the neuron does not generate spikes, so
	// that register coincides with the potential written into the output buffer.
	// p1 = neuron of the first core (layer_lp_l1_i), p2 = neuron of the second one (layer_lp_l2_i).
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
	//  POWER WINDOWS : start_inference / end_inference / start_idle / end_idle
	//
	//  Instants to give to Genus (read_vcd -start_time/-end_time) to estimate the power
	//  over two intervals. The probes exist with the same name in the RTL, in the synthesis
	//  netlist and in the final one (chip pins, top-level nets, pins of a macro):
	//
	//    INFERENCE  from the first enable that reaches the SNN, i.e. the first group of spikes
	//               that the encoding delivers to it (valid_bin, registered output of the
	//               encoding connected to the en input of the network), to when the last group
	//               of neurons of the output layer has been written (N4-th pulse of
	//               output_buffer_wr_en of the network).
	//               It is the work of the network alone: it does NOT include the reading of the sample
	//               from the flash, the encoding of the sample (in iEEG: of the samples of the step,
	//               the spikes come out after the last one) nor the sending of the result on the UART.
	//    IDLE       clock stopped: gate_general = 0, i.e. the general clock gating is active
	//               (the sEMG firmware activates it after every inference, the timer removes it).
	//               The iEEG firmware asks for it at every sample; the general clock stops only
	//               when no inference is running.
	//    SPI        reading of the sample from the flash: chip select low, the last read
	//               before the selected inference.
	//    UART       sending of the result of the selected inference: from the first start bit
	//               to the end of the last byte.
	//    ACTIVE     for reference, the whole period with the clock on between two idles
	//               (inference + sending on the UART).
	//
	//  Sampling is done on the testbench wb_clk, which is never stopped.
	//
	//  +window=N  which occurrence to report (default 2: the first inference includes the
	//             loading of the weights and is not representative)
	//  +power     records in the VCD only the interval of the selected windows and ends the
	//             simulation as soon as both have been measured
	// ==========================================================================
	parameter POWER_WINDOW_FILE = {"sim/results/",`PATH,"/power_windows.txt"};

	// 1 = general clock on. On the netlists the general_off register of
	// clock_gating.v is read: the gate_general wire has no loads and synthesis removes it.
`ifdef PS
	wire gate_general_probe = ~servant_sim_i.service_ihp_top.service_ihp_chip.\service_ihp.clock_gating_i.general_off ;
`else
	wire gate_general_probe = servant_sim_i.service_ihp_top.service_ihp_chip.gate_general;
`endif
	// first enable to the SNN = valid_bin of the encoding (a flip-flop: the name stays in the netlists)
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

	wire spi_ss_probe = servant_sim_i.SPI_SS;   // chip select of the flash, active low
	localparam real UART_BIT_NS = 1.0e9 / TX_BAUD;
	real start_spi = -1.0, end_spi = -1.0, start_uart = -1.0, end_uart = -1.0;
	real t_ss_fall = -1.0, t_ss_rise = -1.0;

	// ---- REAL TIME CHECK ----
	// Two conditions, both needed:
	//
	//   1. The inference must end before the encoding sends the spikes of the next step to the
	//      network (next burst of valid_bin). An inference may last longer than a timer period:
	//      the following samples are loaded and encoded while the network works, and this is
	//      not a violation. It is one when valid_bin goes high for a sample loaded after the
	//      start of the inference while the inference is still running.
	//        rt_overlap : inferences still running when the spikes of the next step arrived
	//
	//   2. One sample per timer period. If the processor does not finish its work before the
	//      next timer edge, the system sleeps a whole extra period and a sample is loaded late.
	//      Measured on the loads of the samples (falling edges of the chip select of the flash),
	//      from the first inference on, so that the loading of the weights is left out.
	//        rt_min / rt_max : shortest / longest interval between two sample loads; the
	//                          shortest is the timer period, unless every sample misses it
	//                          (compare it with the period expected from TIME and TIMER_KHZ)
	//        rt_miss         : intervals longer than 1.5 times the shortest one seen so far
	real t_load_prev = -1.0, rt_dt = 0.0, rt_min = -1.0, rt_max = -1.0;
	integer rt_n = 0, rt_miss = 0, rt_overlap = 0;
	reg  rt_overlap_seen = 1'b0;
	reg  ss_q = 1'b1, uart_done = 1'b0;

	// UART: one byte lasts 10 bits from the falling edge of the start bit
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
			$display("#[POWER     t=%0.3f ns  VCD recording start]", $realtime);
		end
	endtask

	always @(posedge wb_clk) begin
		gate_q <= gate_general_probe;

		// ---- SPI: chip select low; the last read before the selected inference is the one that counts ----
		ss_q <= spi_ss_probe;
		if (ss_q === 1'b1 && spi_ss_probe === 1'b0) begin
			t_ss_fall = $realtime;
			// real time check 2: interval since the previous sample load
			if (infer_n > 0 || infer_open) begin
				if (t_load_prev >= 0.0) begin
					rt_dt = $realtime - t_load_prev;
					rt_n  = rt_n + 1;
					if (rt_min < 0.0 || rt_dt < rt_min) rt_min = rt_dt;
					if (rt_dt > rt_max) rt_max = rt_dt;
					if (rt_dt > 1.5 * rt_min) begin
						rt_miss = rt_miss + 1;
						$display("#[REAL TIME VIOLATED: sample loaded %0.3f us after the previous one, the timer period is %0.3f us  (late sample #%0d)]",
						         rt_dt / 1000.0, rt_min / 1000.0, rt_miss);
					end
				end
				t_load_prev = $realtime;
			end
			if (infer_n + 1 == window_sel && !infer_open) pw_dump_on;
		end
		if (ss_q === 1'b0 && spi_ss_probe === 1'b1) begin
			t_ss_rise = $realtime;
			if (start_spi >= 0.0 && end_spi < 0.0) end_spi = $realtime;
		end
		// the UART window closes when the system stops or an inference starts again
		if (start_uart >= 0.0 && ((gate_q === 1'b1 && gate_general_probe === 1'b0) || (!infer_open && snn_en_probe === 1'b1)))
			uart_done = 1'b1;

		// ---- IDLE: clock stopped, delimited by the edges of gate_general ----
		if (gate_q === 1'b1 && gate_general_probe === 1'b0) begin
			t_idle_open = $realtime;
			idle_open   = 1'b1;
			// the selected idle is the first one after the selected inference (same period)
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
				// The window ends one clock cycle before this sample: the gate is seen open one
				// cycle after it opens, and the first edge of the general clock falls exactly on
				// this instant. Ending here would put that edge inside the idle window.
				$display("#[IDLE      #%0d  start=%0.3f ns  end=%0.3f ns  dur=%0.3f ns]", idle_n, t_idle_open, $realtime - CLK_NS, $realtime - CLK_NS - t_idle_open);
				if (idle_sel) begin start_idle = t_idle_open; end_idle = $realtime - CLK_NS; end
			end
		end

		// real time check 1: spikes of a sample loaded after the start of the inference reach the
		// network while the inference is still running
		if (infer_open && snn_en_probe === 1'b1 && t_ss_fall > t_infer_open && !rt_overlap_seen) begin
			rt_overlap_seen = 1'b1;
			rt_overlap      = rt_overlap + 1;
			$display("#[REAL TIME VIOLATED: the spikes of the next step reached the network %0.3f us after the start of inference #%0d, which was still running  (overlap #%0d)]",
			         ($realtime - t_infer_open) / 1000.0, infer_n + 1, rt_overlap);
		end

		// ---- INFERENCE: first enable to the SNN -> outputs written ----
		if (!infer_open && snn_en_probe === 1'b1) begin
			t_infer_open = $realtime;
			infer_open   = 1'b1;
			rt_overlap_seen = 1'b0;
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
				if (rt_n > 0)
					$display("#[REAL TIME %s  samples=%0d  timer period=%0.3f us  longest interval=%0.3f us  late samples=%0d  overlapped inferences=%0d]", (rt_miss == 0 && rt_overlap == 0) ? "OK" : "VIOLATED", rt_n + 1, rt_min / 1000.0, rt_max / 1000.0, rt_miss, rt_overlap);
				if (infer_n == window_sel) begin start_inference = t_infer_open; end_inference = $realtime; end
			end
		end

		// ---- with +power: ends when the selected windows have been measured ----
		// (if after the selected inference the clock is never stopped, as in iEEG,
		//  it ends at the end of the next inference: the idle does not exist)
		if (power_mode && start_inference >= 0.0 && (start_idle >= 0.0 || (infer_n > window_sel && idle_n == 0 && !idle_open))) begin
			report_power_windows;
			// no $dumpoff: it would write the reals as NaN, which Genus does not accept
			$finish;
		end
	end

	task report_power_windows;
		begin
			$display("");
			$display("=== POWER WINDOWS (occurrence #%0d) ===", window_sel);
			if (start_inference < 0.0) $display("inference = n/a   (complete inferences seen: %0d)", infer_n);
			else $display("start_inference = %0.3f ns   end_inference = %0.3f ns   duration %0.3f ns", start_inference, end_inference, end_inference - start_inference);
			if (start_idle < 0.0) $display("idle      = n/a   (idle windows seen: %0d: does the firmware use the clock gating?)", idle_n);
			else $display("start_idle      = %0.3f ns   end_idle      = %0.3f ns   duration %0.3f ns", start_idle, end_idle, end_idle - start_idle);
			if (start_spi >= 0.0 && end_spi >= 0.0) $display("start_spi       = %0.3f ns   end_spi       = %0.3f ns   duration %0.3f ns", start_spi, end_spi, end_spi - start_spi);
			else $display("spi       = n/a");
			if (start_uart >= 0.0) $display("start_uart      = %0.3f ns   end_uart      = %0.3f ns   duration %0.3f ns", start_uart, end_uart, end_uart - start_uart);
			else $display("uart      = n/a");
			if (start_active >= 0.0) $display("start_active    = %0.3f ns   end_active    = %0.3f ns   duration %0.3f ns", start_active, end_active, end_active - start_active);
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
				$display("written to %0s", POWER_WINDOW_FILE);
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
