`default_nettype none
module accelerator_top #(
	parameter WEIGHT_DEPTH_12 = 8192,
	parameter WEIGHT_DEPTH_34 = 8192,
	parameter CHANNELS = 16,
	parameter MAX_NEURONS = 128,
	parameter MAX_SYNAPSES = 128,
	parameter POTENTIAL_WIDTH = 32,
	parameter DOUBLE_CLOCK = 0,
	parameter UART_QUEUE = 16
)
(
	// cpu
	input  wire         wb_clk,
	input  wire         spi_clk,
	input  wire         wb_rst,
	input  wire [31:0]  i_cpu_adr,
	input  wire [31:0]  i_cpu_dat,
	input  wire         i_cpu_we,
	input  wire         i_cpu_cyc,
	output wire [31:0]  o_cpu_rdt,
	output  wire        o_cpu_ack,

	// flash
	output wire         o_flash_sck,
	output wire         o_flash_mosi,
	output wire         o_flash_ss,
	input  wire         i_flash_miso,

	// snn
	input wire         i_snn_valid,
	output             output_buffer_ren,
	output       [7:0] output_buffer_addr,
	input       [31:0] output_buffer_out,
	output wire [31:0] o_snn_adr_w1,
	output wire [31:0] o_snn_adr_w2,
	output wire [31:0] o_snn_adr_w3,
	output wire [31:0] o_snn_adr_w4,
	output wire [ 4:0] o_snn_we,
	output wire [15:0] o_snn_dat,
	output wire [clogb2(MAX_SYNAPSES)-1:0] snn_input_channels, 
	output wire [clogb2(MAX_NEURONS)-1:0] neuron_1, neuron_2, neuron_3, neuron_4, 
	output wire [2:0] layers,

	// uart
	output wire         o_txd,

	//spike mem 1 & 2
	input  wire [7:0] i_spike_mem_dat,
	output wire [7:0] o_spike_mem_adr,
	output wire [1:0] o_spike_mem_rd_en,
	output wire [1:0] o_spike_mem_wr_en,
	output wire [3:0] o_spike_mem_dat,

	// sample mem
	input wire  [15:0] i_sample_mem_dat,	
	output wire  [7:0] o_sample_mem_adr,
	output wire        o_sample_mem_rd_en, 
	output wire        o_sample_mem_wr_en,
	output wire [15:0] o_sample_mem_dat,

	output wire o_encoding_bypass,
	output wire o_encoding_sel,
	output wire [3:0] o_sd_thr_gain,
	output wire [4:0] o_sd_ref_period, o_sd_bin_size,
	output wire o_neuron_reset_sub,
	output wire [13:0] o_voltage_decay_1, o_voltage_decay_2, o_voltage_decay_3, o_voltage_decay_4,
	output wire [POTENTIAL_WIDTH-1:0] o_threshold_1, o_threshold_2, o_threshold_3, o_threshold_4,
	output wire [clogb2(MAX_SYNAPSES)-1:0] o_encoding_channels,

	// gate clocks
	output wire gate_spi, gate_snn, gate_enc, gate_serv, 
	output wire general_off_req,
	input  wire general_woke,
	output wire cpu_sleep_req,
	output wire enc_on_req,
	output wire inference_ready,
	
	input uart_rx,

	//BOOT
	output wire finish_boot,
	output wire [63:0] boot_ram_data,
	output wire [12:0] boot_ram_addr,
	output wire boot_ram_wren,
	output wire rst_processor

    );
    
    wire [23:0] spi_if_adr;
    wire [31:0] spi_if_size;
    wire [ 7:0] spi_if_dat;
    wire        ctrl_if_start;
    wire        ctrl_if_clr;
    wire        ctrl_if_load1;
    wire        ctrl_if_load2;
    wire        ctrl_if_set0;
    wire        ctrl_if_snn_we;
    wire        ctrl_spi_valid;
    wire        ctrl_spi_end;
    wire        ctrl_spi_enable;
    wire        ctrl_spi_read_ack;
    wire        uart_if_ready;
    wire [ 7:0] uart_if_data;
    wire        uart_if_send;
	wire        uart_wren;
	wire 		o_uart_hp;

    wire [7:0] RX_BYTE;
    wire consumed;
    wire RX_FULL;

`ifdef PS_ACC_TOP

	
	//initial begin $deposit(ctrl_if_load1, 1'b1); end 
	//initial begin $deposit(ctrl_if_load2, 1'b1); end 

    accelerator_if_ps aif_ps(
	.i_wb_clk       (wb_clk),
	.i_wb_rst       (wb_rst),

	.i_wb_adr       (i_cpu_adr),
	.i_wb_dat       (i_cpu_dat),
	.i_wb_we        (i_cpu_we),
	.i_wb_cyc       (i_cpu_cyc),
	
	.o_wb_rdt       (o_cpu_rdt),
	.o_wb_ack	(o_cpu_ack),

	.i_snn_valid    (i_snn_valid),
	.output_buffer_ren(output_buffer_ren),
	.output_buffer_addr(output_buffer_addr),
	.output_buffer_out(output_buffer_out), 
	
	.o_snn_adr_w1   (o_snn_adr_w1),
	.o_snn_adr_w2   (o_snn_adr_w2),
	.o_snn_adr_w3   (o_snn_adr_w3),
	.o_snn_adr_w4   (o_snn_adr_w4),
	
	.o_snn_we       (o_snn_we),        
	.o_snn_dat      (o_snn_dat),
	.snn_input_channels(snn_input_channels), 
	.neuron_1(neuron_1), .neuron_2(neuron_2), .neuron_3(neuron_3), .neuron_4(neuron_4), 
	.layers(layers),

	.i_spi_dat      (spi_if_dat),
	.o_spi_adr      (spi_if_adr),
	.o_spi_siz      (spi_if_size),

	.i_ctrl_clr     (ctrl_if_clr),
	.i_ctrl_load1   (ctrl_if_load1),
	.i_ctrl_load2   (ctrl_if_load2),
	.i_ctrl_set0    (ctrl_if_set0),
	.i_ctrl_snn_we  (ctrl_if_snn_we),
	.o_ctrl_start   (ctrl_if_start),

	.i_uart_ready   (uart_if_ready),
	.o_uart_data    (uart_if_data),
	.o_uart_send    (uart_if_send),
	.o_uart_wren    (uart_wren),
	.o_uart_hp		(o_uart_hp),

	//spike mem 1 & 2
	.i_spike_mem_dat(i_spike_mem_dat),
	.o_spike_mem_adr(o_spike_mem_adr),
	.o_spike_mem_rd_en(o_spike_mem_rd_en),
	.o_spike_mem_wr_en(o_spike_mem_wr_en),
	.o_spike_mem_dat(o_spike_mem_dat),
	// sample mem
	.i_sample_mem_dat(i_sample_mem_dat),	
	.o_sample_mem_adr(o_sample_mem_adr),
	.o_sample_mem_rd_en(o_sample_mem_rd_en),
	.o_sample_mem_wr_en(o_sample_mem_wr_en),
	.o_sample_mem_dat(o_sample_mem_dat),

	.o_encoding_bypass(o_encoding_bypass),

	.gate_spi(gate_spi), .gate_snn(gate_snn), .gate_enc(gate_enc), .gate_serv(gate_serv), 
	.general_off_req(general_off_req), .general_woke(general_woke), .cpu_sleep_req(cpu_sleep_req), .enc_on_req(enc_on_req), .inference_ready(inference_ready),
	
	.consumed(consumed), .RX_FULL(RX_FULL), .RX_BYTE(RX_BYTE),	
	.finish_boot(finish_boot), .boot_ram_data(boot_ram_data), .boot_ram_addr(boot_ram_addr), .boot_ram_wren(boot_ram_wren), .rst_processor(rst_processor)
    );

`else 

    accelerator_if #(
	.WEIGHT_DEPTH_12(WEIGHT_DEPTH_12),
	.WEIGHT_DEPTH_34(WEIGHT_DEPTH_34),
	.CHANNELS       (CHANNELS),
	.MAX_NEURONS	(MAX_NEURONS),
	.MAX_SYNAPSES   (MAX_SYNAPSES),
	.POTENTIAL_WIDTH(POTENTIAL_WIDTH)
    )
    aif(
	.i_wb_clk       (wb_clk),
	.i_wb_rst       (wb_rst),

	.i_wb_adr       (i_cpu_adr),
	.i_wb_dat       (i_cpu_dat),
	.i_wb_we        (i_cpu_we),
	.i_wb_cyc       (i_cpu_cyc),
	.o_wb_rdt       (o_cpu_rdt),
	.o_wb_ack		(o_cpu_ack),

	.i_snn_valid    (i_snn_valid),
	.output_buffer_ren(output_buffer_ren),
	.output_buffer_addr(output_buffer_addr),
	.output_buffer_out(output_buffer_out), 
	.o_snn_adr_w1   (o_snn_adr_w1),
	.o_snn_adr_w2   (o_snn_adr_w2),
	.o_snn_adr_w3   (o_snn_adr_w3),
	.o_snn_adr_w4   (o_snn_adr_w4),
	.o_snn_we       (o_snn_we),        
	.o_snn_dat      (o_snn_dat),
	.snn_input_channels(snn_input_channels), 
	.neuron_1(neuron_1), .neuron_2(neuron_2), .neuron_3(neuron_3), .neuron_4(neuron_4), 
	.layers(layers),

	.i_spi_dat      (spi_if_dat),
	.o_spi_adr      (spi_if_adr),
	.o_spi_siz      (spi_if_size),

	.i_ctrl_clr     (ctrl_if_clr),
	.i_ctrl_load1   (ctrl_if_load1),
	.i_ctrl_load2   (ctrl_if_load2),
	.i_ctrl_set0    (ctrl_if_set0),
	.i_ctrl_snn_we  (ctrl_if_snn_we),
	.o_ctrl_start   (ctrl_if_start),

	.i_uart_ready   (uart_if_ready),
	.o_uart_data    (uart_if_data),
	.o_uart_send    (uart_if_send),
	.o_uart_wren    (uart_wren),
	.o_uart_hp		(o_uart_hp),

	//spike mem 1 & 2
	.i_spike_mem_dat(i_spike_mem_dat),
	.o_spike_mem_adr(o_spike_mem_adr),
	.o_spike_mem_rd_en(o_spike_mem_rd_en),
	.o_spike_mem_wr_en(o_spike_mem_wr_en),
	.o_spike_mem_dat(o_spike_mem_dat),
	// sample mem
	.i_sample_mem_dat(i_sample_mem_dat),	
	.o_sample_mem_adr(o_sample_mem_adr),
	.o_sample_mem_rd_en(o_sample_mem_rd_en),
	.o_sample_mem_wr_en(o_sample_mem_wr_en),
	.o_sample_mem_dat(o_sample_mem_dat),

	.o_encoding_bypass(o_encoding_bypass),
	.o_encoding_sel(o_encoding_sel),
	.o_sd_thr_gain(o_sd_thr_gain), .o_sd_ref_period(o_sd_ref_period), .o_sd_bin_size(o_sd_bin_size),
	.o_neuron_reset_sub(o_neuron_reset_sub),
	.o_voltage_decay_1(o_voltage_decay_1), .o_voltage_decay_2(o_voltage_decay_2), .o_voltage_decay_3(o_voltage_decay_3), .o_voltage_decay_4(o_voltage_decay_4),
	.o_threshold_1(o_threshold_1), .o_threshold_2(o_threshold_2), .o_threshold_3(o_threshold_3), .o_threshold_4(o_threshold_4),
	.o_encoding_channels(o_encoding_channels),

	.gate_spi(gate_spi), .gate_snn(gate_snn), .gate_enc(gate_enc), .gate_serv(gate_serv), 
	.general_off_req(general_off_req), .general_woke(general_woke), .cpu_sleep_req(cpu_sleep_req), .enc_on_req(enc_on_req), .inference_ready(inference_ready),
	
	
	.consumed(consumed), .RX_FULL(RX_FULL), .RX_BYTE(RX_BYTE),	
	.finish_boot(finish_boot), .boot_ram_data(boot_ram_data), .boot_ram_addr(boot_ram_addr), .boot_ram_wren(boot_ram_wren), .rst_processor(rst_processor)
    );
 

`endif      
   
    
`ifdef PS_ACC_TOP  

//initial begin $deposit(ctrl_if_start, 1'b0); end 


    spi_acc_control_ps sac_ps(
        .wb_clk(spi_clk),
        .wb_rst(wb_rst),
        .i_if_start     (ctrl_if_start),
        .i_spi_valid    (ctrl_spi_valid),
        .i_spi_end      (ctrl_spi_end),
	.o_spi_en       (ctrl_spi_enable),
	.o_spi_read_ack (ctrl_spi_read_ack),
	.o_if_snn_we    (ctrl_if_snn_we),
	.o_if_clr       (ctrl_if_clr),
	.o_if_load1     (ctrl_if_load1),
	.o_if_load2     (ctrl_if_load2),
	.o_if_set0      (ctrl_if_set0)
    );

`else


    spi_acc_control #(.DOUBLE_CLOCK(DOUBLE_CLOCK)) sac(
        .wb_clk(spi_clk),
        .wb_rst(wb_rst),
        .i_if_start     (ctrl_if_start),
        .o_if_clr       (ctrl_if_clr),
        .o_if_load1     (ctrl_if_load1),
        .o_if_load2     (ctrl_if_load2),
        .o_if_set0      (ctrl_if_set0),
        .i_spi_valid    (ctrl_spi_valid),
        .i_spi_end      (ctrl_spi_end),
        .o_spi_en       (ctrl_spi_enable),
        .o_spi_read_ack (ctrl_spi_read_ack),
        .o_if_snn_we    (ctrl_if_snn_we)
    );


`endif

`ifdef PS_ACC_TOP 

    spi_master_ps spi_ps(
        .clk                (spi_clk),
        .reset              (wb_rst),
        .SPI_SCK            (o_flash_sck),
        .SPI_SS             (o_flash_ss),
        .SPI_MOSI           (o_flash_mosi),
        .SPI_MISO           (i_flash_miso),
        .en                 (ctrl_spi_enable),
        .addr               (spi_if_adr),
        .valid              (ctrl_spi_valid),
        .end_transaction    (ctrl_spi_end),
        .rd_ack             (ctrl_spi_read_ack),
        .rd_data            (spi_if_dat),
        .words_to_read      (spi_if_size),
        .read_req           (1'b1),
        .wr_data            (8'b0)
    );

`else

    spi_master spi(
        .clk                (spi_clk),
        .reset              (wb_rst),
        .SPI_SCK            (o_flash_sck),
        .SPI_SS             (o_flash_ss),
        .SPI_MOSI           (o_flash_mosi),
        .SPI_MISO           (i_flash_miso),
        .en                 (ctrl_spi_enable),
        .addr               (spi_if_adr),
        .valid              (ctrl_spi_valid),
        .end_transaction    (ctrl_spi_end),
        .rd_ack             (ctrl_spi_read_ack),
        .rd_data            (spi_if_dat),
        .words_to_read      (spi_if_size),
        .read_req           (1'b1),
        .wr_data            (8'b0)
    );


`endif

//////// UART ///////	
	// Velocita' della UART. Valori del chip: trasmissione a `UART_TX_BAUD (rtl/define.v), ricezione
	// a 87 cicli per bit.
	// Con FAST_UART (solo simulazione, passato dal Makefile) entrambe vanno a 11 cicli per bit,
	// cioe' circa 2 Mbaud con il clock a 22 MHz: il caricamento del firmware e l'invio dei
	// risultati durano molto meno. Il testbench usa lo stesso define per i suoi tempi.
`ifdef FAST_UART
	localparam UART_TX_BAUD = 2020202;      // 22222222 / 11: exactly 11 cycles per bit
	localparam UART_RX_CLKS_PER_BIT = 11;
`else
	localparam UART_TX_BAUD = `UART_TX_BAUD;
	localparam UART_RX_CLKS_PER_BIT = 87;
`endif
	
	wire uart_tx_go, uart_tx_go_hp;
	wire [7:0] uart_byte, uart_byte_hp;
	wire [clogb2(UART_QUEUE-1)-1:0] sel;
	wire hp_tx_start;

	assign hp_tx_start = uart_wren & o_uart_hp;

`ifdef PS_ACC_TOP  

	fsm_uart_tx_ps
	fsm_uart_tx_ps
		(
		.clk(wb_clk),
		.rst(wb_rst),
		.i_start(hp_tx_start),
		.i_continue(uart_if_ready),
		.o_sel(sel),
		.o_valid(uart_tx_go_hp)
		);

`else

	fsm_uart_tx #( .N(UART_QUEUE)) 
	fsm_uart_tx_i
		(
		.clk(wb_clk),
		.rst(wb_rst),
		.i_start(hp_tx_start),
		.i_continue(uart_if_ready),
		.o_sel(sel),
		.o_valid(uart_tx_go_hp)
		);
`endif

	assign uart_byte_hp =  (sel == 0)? output_buffer_out[7:0] : 
                           (sel == 1)? output_buffer_out[15:8]:
                           (sel == 2)? output_buffer_out[23:16] : 
                        	     	   output_buffer_out[31:24];
		
	assign uart_byte = o_uart_hp ? uart_byte_hp : uart_if_data;
	assign uart_tx_go = o_uart_hp ? uart_tx_go_hp : uart_wren;
	
`ifdef PS_ACC_TOP  
wire uart_if_ready_debug, o_txd_debug;

	SerialTransmitter_ps
	uart_transmitter_ps(
		.iClock (wb_clk),
		.iData  (uart_byte),
		.iSend  (uart_tx_go),
		.oReady (uart_if_ready),
		.oTxd   (o_txd),
		.iReset (wb_rst)
		); 
		

`else

	SerialTransmitter #(.pClockFrequency(22222222), .pBaudRate(UART_TX_BAUD))
	uart_transmitter(
		.iClock (wb_clk),
		.iData  (uart_byte),
		.iSend  (uart_tx_go),
		.oReady (uart_if_ready),
		.oTxd   (o_txd),
		.iReset (wb_rst)
		); 

`endif


	SerialReceiver #(.CLKS_PER_BIT(UART_RX_CLKS_PER_BIT)) uart_receiver 
	(
	   .i_Clock(wb_clk),
	   .i_Rst(wb_rst),
	   .consumed(consumed),
	   .i_Rx_Serial(uart_rx),
	   .o_Rx_DV_reg(RX_FULL),
	   .o_Rx_Byte(RX_BYTE)
	);






	//  The following function calculates the address width based on specified RAM depth
	function integer clogb2;
	  input integer depth;
		for (clogb2=0; depth>0; clogb2=clogb2+1)
		  depth = depth >> 1;
	endfunction 
    
endmodule



















