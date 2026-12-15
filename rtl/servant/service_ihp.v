`default_nettype none

// the network parameters (`INPUT_SPIKE_1, `NEURON_x) are in rtl/define.v

module service_ihp #(
        // network parameters, from rtl/define.v
        parameter INPUT_SPIKE_1 = `INPUT_SPIKE_1,
        parameter NEURON_1 = `NEURON_1,
        parameter NEURON_2 = `NEURON_2,
        parameter NEURON_3 = `NEURON_3,
        parameter NEURON_4 = `NEURON_4,

        parameter WIDTH = `POTENTIAL_WIDTH,   // bits of the membrane potential
        parameter MAX_NEURONS = `MAX_NEURONS,     // largest layer
        parameter MAX_SYNAPSES = `MAX_SYNAPSES,   // largest number of inputs of a layer

        parameter memfile = "firmware/build/exe.hex"
    )
    (
        output wire [3:0] led,
        input  wire [2:0] buttons,
        output wire o_flash_ss,
        output wire o_flash_sck,
        output wire o_flash_mosi,
        input wire  i_flash_miso,
        output wire o_txd,

        //inputs of servant_clk_gen
        input wire wb_clk,
        input wire spi_clk,  // clock of the SPI: twice the frequency of wb_clk, synchronous with it
        input wire wb_rst,

        output wire gate_general, gate_snn,
        input  wire timer_clk,

        output signed [WIDTH-1:0] p1, p2,
        input enb_debug,

        input i_uart_rx

    );



    //////////////////////////////////////////////////////////////////////////////////////
    //   ____  _____ ______     ___    _   _ _____                                      //
    //  / ___|| ____|  _ \ \   / / \  | \ | |_   _|                                     //
    //  \___ \|  _| | |_) \ \ / / _ \ |  \| | | |                                       //
    //   ___) | |___|  _ < \ V / ___ \| |\  | | |                                       //
    //  |____/|_____|_| \_\ \_/_/   \_\_| \_| |_|                                       //
    //   ____  _____ ______     __  ____  ___ ____   ______     __  ____         ____   //
    //  / ___|| ____|  _ \ \   / / |  _ \|_ _/ ___| / ___\ \   / / / ___|  ___  / ___|  //
    //  \___ \|  _| | |_) \ \ / /  | |_) || |\___ \| |    \ \ / /  \___ \ / _ \| |      //
    //   ___) | |___|  _ < \ V /   |  _ < | | ___) | |___  \ V /    ___) | (_) | |___   //
    //  |____/|_____|_| \_\ \_/    |_| \_\___|____/ \____|  \_/    |____/ \___/ \____|  //
    //                                                                                  //
    //////////////////////////////////////////////////////////////////////////////////////

    wire [31:0] wb_acc_adr;
    wire [31:0] wb_acc_dat;
    wire        wb_acc_we;
    wire        wb_acc_cyc;
    wire [31:0] wb_acc_rdt;
    wire 	  	wb_acc_ack;

    wire        acc_snn_valid;
    wire output_buffer_ren;
    wire [7:0] output_buffer_addr;
    wire [31:0] output_buffer_out;
    wire [31:0] acc_snn_adr_w1;
    wire [31:0] acc_snn_adr_w2;
    wire [31:0] acc_snn_adr_w3;
    wire [31:0] acc_snn_adr_w4;
    wire [ 4:0] acc_snn_we;
    wire [15:0] acc_snn_dat;
    wire [clogb2(MAX_SYNAPSES)-1:0] snn_input_channels;
    wire [clogb2(MAX_NEURONS)-1:0] neuron_1, neuron_2, neuron_3, neuron_4;
    wire [2:0] layers;
    wire [ 7:0] uart_byte;
    wire [ 3:0] sel;
    wire        uart_tx_go;
    wire        uart_tx_done;
    wire [7:0] o_spike_mem_dat;
    wire [7:0] i_spike_mem_adr;
    wire [1:0] i_spike_mem_rd_en;
    wire [1:0] i_spike_mem_wr_en;
    wire [3:0] i_spike_mem_dat;
    wire [15:0] o_sample_mem_dat;
    wire [7:0] i_sample_mem_adr;
    wire       i_sample_mem_rd_en;
    wire        i_sample_mem_wr_en;
    wire [15:0] i_sample_mem_dat;
    wire encoding_bypass;
    wire encoding_sel;
    wire [3:0] sd_thr_gain;
    wire [4:0] sd_ref_period, sd_bin_size;
    wire neuron_reset_sub;
    wire [13:0] reg_voltage_decay_1, reg_voltage_decay_2, reg_voltage_decay_3, reg_voltage_decay_4;
    wire [WIDTH-1:0] reg_threshold_1, reg_threshold_2, reg_threshold_3, reg_threshold_4;
    wire [clogb2(MAX_SYNAPSES)-1:0] encoding_channels;
    // wire gate_spi, gate_snn, gate_enc, gate_general;
    wire gate_spi, gate_enc;
    wire timer_irq, timer_tick;


    //BOOT
    wire finish_boot;
    wire [63:0] boot_ram_data;
    wire [12:0] boot_ram_addr;
    wire boot_ram_wren;
    wire rst_processor;

    // Clock of the processor only (serv, its registers, RAM, ROM, GPIO, timer register).
    // It stops when the firmware requests it with GATE_CPU and restarts when the inference is ready:
    // see "CPU SLEEP" in accelerator_if.v. It also stops as soon as the firmware asks for the
    // general turn-off (GATE_GENERAL), while the general clock stays on until the
    // sample has been encoded, and restarts on the rising edge of the timer.
    // Accelerator, SPI and UART stay on wb_clk.
    // Clock gating: all the gates and their rules are in clock_gating.v.
    // wb_clk is the clock from the pad, never stopped: only that block uses it.
    // spi_clk is the second clock from the pad, at twice the frequency of wb_clk: after its gate
    // (clk_spi) it drives only the SPI master and its control, see spi_acc_control.v.



    wire clk_gen, wb_clk_serv, clk_snn, clk_enc, clk_pmem, clk_spi;
    wire general_off_req, general_woke, cpu_sleep_req, enc_on_req, inference_ready;
    wire snn_start, snn_done, enc_ready, enc_active;
    wire cpu_sleep;

    clock_gating clock_gating_i (
        .clk(wb_clk), .spi_clk(spi_clk), .rst(wb_rst), .timer_tick(timer_tick),
        .general_off_req(general_off_req), .cpu_sleep_req(cpu_sleep_req), .bus_free(~wb_acc_cyc), .enc_on_req(enc_on_req),
        .inference_ready(inference_ready),
        .snn_start(snn_start), .snn_done(snn_done),
        .enc_ready(enc_ready), .enc_active(enc_active),
        .pmem_rd(output_buffer_ren),
        .sample_mem_access(i_sample_mem_rd_en | i_sample_mem_wr_en),
        .clk_gen(clk_gen), .clk_serv(wb_clk_serv), .clk_snn(clk_snn), .clk_enc(clk_enc), .clk_pmem(clk_pmem), .clk_spi(clk_spi),
        .general_on(gate_general), .general_woke(general_woke), .cpu_sleep(cpu_sleep)
    );


    servant #(
        .memfile (memfile)
    )

    servant(
        .wb_clk (wb_clk_serv),
        .timer_clk(timer_clk),
        .wb_rst (wb_rst || rst_processor),

        .led      (led),
        .buttons(buttons),
        .timer_irq(timer_irq),
        .timer_tick(timer_tick),

        .o_wb_acc_adr   (wb_acc_adr),
        .o_wb_acc_dat   (wb_acc_dat),
        .o_wb_acc_we    (wb_acc_we),
        .o_wb_acc_cyc   (wb_acc_cyc),
        .i_wb_acc_rdt   (wb_acc_rdt),
        .i_wb_acc_ack   (wb_acc_ack),

        .enb_debug(enb_debug),

        .finish_boot(finish_boot),
        .boot_ram_data(boot_ram_data),
        .boot_ram_addr(boot_ram_addr),
        .boot_ram_wren(boot_ram_wren)
    );

    ////////////////////////////////////////////////////////////////////////////////////////////////////
    //   ____  _   _ ____    ___ _   _ _____ _____ ____   ____ ___  _   _ _   _ _____ ____ _____      //
    //  | __ )| | | / ___|  |_ _| \ | |_   _| ____|  _ \ / ___/ _ \| \ | | \ | | ____/ ___|_   _|     //
    //  |  _ \| | | \___ \   | ||  \| | | | |  _| | |_) | |  | | | |  \| |  \| |  _|| |     | |       //
    //  | |_) | |_| |___) |  | || |\  | | | | |___|  _ <| |__| |_| | |\  | |\  | |__| |___  | |       //
    //  |____/ \___/|____/  |___|_| \_| |_| |_____|_| \_\\____\___/|_| \_|_| \_|_____\____| |_|       //
    //    __ _           _           _        __                                                      //
    //   / _| | __ _ ___| |__       (_)_ __  / _| ___ _ __ ___ _ __   ___ ___                         //
    //  | |_| |/ _` / __| '_ \      | | '_ \| |_ / _ \ '__/ _ \ '_ \ / __/ _ \                        //
    //  |  _| | (_| \__ \ | | |  _  | | | | |  _|  __/ | |  __/ | | | (_|  __/  _                     //
    //  |_| |_|\__,_|___/_| |_| ( ) |_|_| |_|_|  \___|_|  \___|_| |_|\___\___| ( )                    //
    //                          |/ _                      _ _                  |/                     //
    //   ___  __ _ _ __ ___  _ __ | | ___       ___ _ __ (_) | _____   _ __ ___   ___ _ __ ___  ___   //
    //  / __|/ _` | '_ ` _ \| '_ \| |/ _ \     / __| '_ \| | |/ / _ \ | '_ ` _ \ / _ \ '_ ` _ \/ __|  //
    //  \__ \ (_| | | | | | | |_) | |  __/  _  \__ \ |_) | |   <  __/ | | | | | |  __/ | | | | \__ \  //
    //  |___/\__,_|_| |_| |_| .__/|_|\___| ( ) |___/ .__/|_|_|\_\___| |_| |_| |_|\___|_| |_| |_|___/  //
    //                      |_|            |/      |_|                                                //
    // 																								  //
    ////////////////////////////////////////////////////////////////////////////////////////////////////

    accelerator_top #(.MAX_NEURONS(MAX_NEURONS), .MAX_SYNAPSES(MAX_SYNAPSES), .POTENTIAL_WIDTH(WIDTH), .DOUBLE_CLOCK(1))
    acc_top(

        .wb_clk(clk_gen),
        .spi_clk(clk_spi),
        .wb_rst(wb_rst),

        .i_cpu_adr(wb_acc_adr),
        .i_cpu_dat(wb_acc_dat),
        .i_cpu_we(wb_acc_we),
        .i_cpu_cyc(wb_acc_cyc),
        .o_cpu_rdt(wb_acc_rdt),
        .o_cpu_ack(wb_acc_ack),

        .o_flash_sck(o_flash_sck),
        .o_flash_mosi(o_flash_mosi),
        .o_flash_ss(o_flash_ss),
        .i_flash_miso(i_flash_miso),

        .i_snn_valid(acc_snn_valid),
        .output_buffer_ren(output_buffer_ren),
        .output_buffer_addr(output_buffer_addr),
        .output_buffer_out(output_buffer_out),
        .o_snn_adr_w1(acc_snn_adr_w1),
        .o_snn_adr_w2(acc_snn_adr_w2),
        .o_snn_adr_w3(acc_snn_adr_w3),
        .o_snn_adr_w4(acc_snn_adr_w4),
        .o_snn_we(acc_snn_we),
        .o_snn_dat(acc_snn_dat),
        .snn_input_channels(snn_input_channels),
        .neuron_1(neuron_1), .neuron_2(neuron_2), .neuron_3(neuron_3), .neuron_4(neuron_4),
        .layers(layers),
        .o_txd(o_txd),
        .i_spike_mem_dat(o_spike_mem_dat),
        .o_spike_mem_adr(i_spike_mem_adr),
        .o_spike_mem_rd_en(i_spike_mem_rd_en),
        .o_spike_mem_wr_en(i_spike_mem_wr_en),
        .o_spike_mem_dat(i_spike_mem_dat),
        .i_sample_mem_dat(o_sample_mem_dat),
        .o_sample_mem_adr(i_sample_mem_adr),
        .o_sample_mem_rd_en(i_sample_mem_rd_en),
        .o_sample_mem_wr_en(i_sample_mem_wr_en),
        .o_sample_mem_dat(i_sample_mem_dat),
        .o_encoding_bypass(encoding_bypass),
        .o_encoding_sel(encoding_sel),
        .o_sd_thr_gain(sd_thr_gain), .o_sd_ref_period(sd_ref_period), .o_sd_bin_size(sd_bin_size),
        .o_neuron_reset_sub(neuron_reset_sub),
        .o_voltage_decay_1(reg_voltage_decay_1), .o_voltage_decay_2(reg_voltage_decay_2), .o_voltage_decay_3(reg_voltage_decay_3), .o_voltage_decay_4(reg_voltage_decay_4),
        .o_threshold_1(reg_threshold_1), .o_threshold_2(reg_threshold_2), .o_threshold_3(reg_threshold_3), .o_threshold_4(reg_threshold_4),
        .o_encoding_channels(encoding_channels),
        .gate_spi(gate_spi), .gate_snn(gate_snn), .gate_enc(gate_enc),
        .general_off_req(general_off_req), .general_woke(general_woke), .cpu_sleep_req(cpu_sleep_req), .enc_on_req(enc_on_req), .inference_ready(inference_ready), .uart_rx(i_uart_rx),

        .finish_boot(finish_boot), .boot_ram_data(boot_ram_data), .boot_ram_addr(boot_ram_addr), .boot_ram_wren(boot_ram_wren), .rst_processor(rst_processor)
    );



    ///////////////////////////////////////////////////////////////////////////////////////
    //   ____              _             _                                               //
    //  / ___| _   _ _ __ | |_ _____   _| |_   _   _                                     //
    //  \___ \| | | | '_ \| __|_  / | | | | | | | (_)                                    //
    //   ___) | |_| | | | | |_ / /| |_| | | |_| |  _                                     //
    //  |____/ \__, |_| |_|\__/___|\__,_|_|\__,_| (_)                                    //
    //   __  __|___/                  _ _                  _ _ _                         //
    //  |  \/  | ___  ___  __ _ _   _(_) |_ ___           | (_) | _____                  //
    //  | |\/| |/ _ \/ __|/ _` | | | | | __/ _ \   _____  | | | |/ / _ \                 //
    //  | |  | | (_) \__ \ (_| | |_| | | || (_) | |_____| | | |   <  __/                 //
    //  |_|  |_|\___/|___/\__, |\__,_|_|\__\___/          |_|_|_|\_\___|                 //
    //                       |_|                                                         //
    //   _____ _       _     _                                   ____ ___ __  __ ____    //
    //  | ____(_) __ _| |__ | |_          __      ____ _ _   _  / ___|_ _|  \/  |  _ \   //
    //  |  _| | |/ _` | '_ \| __|  _____  \ \ /\ / / _` | | | | \___ \| || |\/| | | | |  //
    //  | |___| | (_| | | | | |_  |_____|  \ V  V / (_| | |_| |  ___) | || |  | | |_| |  //
    //  |_____|_|\__, |_| |_|\__|           \_/\_/ \__,_|\__, | |____/___|_|  |_|____/   //
    //           |___/                                   |___/                           //
    //   ____  _   _ _   _                                                               //
    //  / ___|| \ | | \ | |  _ __  _ __ ___   ___ ___  ___ ___  ___  _ __                //
    //  \___ \|  \| |  \| | | '_ \| '__/ _ \ / __/ _ \/ __/ __|/ _ \| '__|               //
    //   ___) | |\  | |\  | | |_) | | | (_) | (_|  __/\__ \__ \ (_) | |                  //
    //  |____/|_| \_|_| \_| | .__/|_|  \___/ \___\___||___/___/\___/|_|                  //
    //                      |_|                                                          //
    // 																					 //
    ///////////////////////////////////////////////////////////////////////////////////////

    // network sizes from rtl/define.v;
    // decay and thresholds come only from the registers, written by the firmware
    Syntzulu #(
        .WIDTH(WIDTH),
        .MAX_SYNAPSES(MAX_SYNAPSES),
        .MAX_NEURONS(MAX_NEURONS),
        .INPUT_SPIKE_1(INPUT_SPIKE_1),
        .NEURON_1(NEURON_1), .NEURON_2(NEURON_2), .NEURON_3(NEURON_3), .NEURON_4(NEURON_4)
    )

    mosquito
    (
        .clk_snn    (clk_snn),
        .clk_enc    (clk_enc),
        .clk_pot_rd (clk_pmem),
        .rst        (wb_rst),

        .en         (acc_snn_we[4]),
        .snn_start  (snn_start),
        .snn_done   (snn_done),
        .enc_ready  (enc_ready),
        .enc_active (enc_active),
        .data_in    (acc_snn_dat),
        .detect     (1'b1),

        .encoding_bypass(1'b0),
        .encoding_sel(encoding_sel),
        .sd_thr_gain(sd_thr_gain), .sd_ref_period(sd_ref_period), .sd_bin_size(sd_bin_size),
        .neuron_reset_sub(neuron_reset_sub),
        .voltage_decay_1(reg_voltage_decay_1), .voltage_decay_2(reg_voltage_decay_2), .voltage_decay_3(reg_voltage_decay_3), .voltage_decay_4(reg_voltage_decay_4),
        .threshold_1(reg_threshold_1), .threshold_2(reg_threshold_2), .threshold_3(reg_threshold_3), .threshold_4(reg_threshold_4),
        .encoding_channels(encoding_channels),

        .valid  (acc_snn_valid),

        .weight_mem_L1_wren     ({8{acc_snn_we[0]}}),
        .weight_mem_L1_wr_addr  (acc_snn_adr_w1),
        .weight_mem_L1_data_in  (acc_snn_dat),
        .weight_mem_L1_ena      (acc_snn_we[0]),

        .weight_mem_L2_wren     ({8{acc_snn_we[1]}}),
        .weight_mem_L2_wr_addr  (acc_snn_adr_w2),
        .weight_mem_L2_data_in  (acc_snn_dat),
        .weight_mem_L2_ena      (acc_snn_we[1]),

        .weight_mem_L3_wren     ({8{acc_snn_we[2]}}),
        .weight_mem_L3_wr_addr  (acc_snn_adr_w3),
        .weight_mem_L3_data_in  (acc_snn_dat),
        .weight_mem_L3_ena      (acc_snn_we[2]),

        .weight_mem_L4_wren     ({8{acc_snn_we[3]}}),
        .weight_mem_L4_wr_addr  (acc_snn_adr_w4),
        .weight_mem_L4_data_in  (acc_snn_dat),
        .weight_mem_L4_ena      (acc_snn_we[3]),

        // ACCESSIBILITY
        .o_spike_mem_dat(o_spike_mem_dat),
        .i_spike_mem_adr(i_spike_mem_adr),
        .i_spike_mem_rd_en(i_spike_mem_rd_en),
        .i_spike_mem_wr_en(i_spike_mem_wr_en),
        .i_spike_mem_dat(i_spike_mem_dat),
        .o_sample_mem_dat(o_sample_mem_dat),
        .i_sample_mem_adr(i_sample_mem_adr),
        .i_sample_mem_rd_en(i_sample_mem_rd_en),
        .i_sample_mem_wr_en(i_sample_mem_wr_en),
        .i_sample_mem_dat(i_sample_mem_dat),

        // CONFIGURABILITY
        .snn_input_channels(snn_input_channels),
        .neuron_1(neuron_1), .neuron_2(neuron_2), .neuron_3(neuron_3), .neuron_4(neuron_4),
        .layers(layers),

        // OUTPUT BUFFER ACCESS

        .output_buffer_ren(output_buffer_ren),
        .output_buffer_addr(output_buffer_addr),
        .output_buffer_out(output_buffer_out),

        .p1(p1),
        .p2(p2),

        .enb_debug(enb_debug)
    );


    //  The following function calculates the address width based on specified RAM depth
    function integer clogb2;
        input integer depth;
        for (clogb2=0; depth>0; clogb2=clogb2+1)
            depth = depth >> 1;
    endfunction

endmodule
