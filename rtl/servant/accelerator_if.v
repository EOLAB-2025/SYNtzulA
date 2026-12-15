`default_nettype none

// the network parameters (`INPUT_SPIKE_1, `NEURON_x) are in rtl/define.v

module accelerator_if #(
        parameter WEIGHT_DEPTH_12 = 8192,
        parameter WEIGHT_DEPTH_34 = 8192,
        parameter CHANNELS = 16,
        parameter MAX_NEURONS = 128,
        parameter MAX_SYNAPSES = 128,
        parameter POTENTIAL_WIDTH = 32      // bits of the membrane potential (16..32)
    )
    (
        input wire 		   i_wb_clk,
        input wire		   i_wb_rst,

        //from servant_mux, when i_wb_adr[31:30] == 2'b01
        input wire 	[31:0] i_wb_adr,
        input wire 	[31:0] i_wb_dat,
        input wire 		   i_wb_we,
        input wire 		   i_wb_cyc,
        output reg 	[31:0] o_wb_rdt,
        output 		   o_wb_ack,

        // snn
        input wire		   i_snn_valid,
        output output_buffer_ren,
        output [7:0] output_buffer_addr,
        input [31:0] output_buffer_out,
        output wire [31:0] o_snn_adr_w1,
        output wire [31:0] o_snn_adr_w2,
        output wire [31:0] o_snn_adr_w3,
        output wire [31:0] o_snn_adr_w4,
        output wire [ 4:0] o_snn_we,
        output wire [15:0] o_snn_dat,
        output reg  [clogb2(MAX_SYNAPSES)-1:0] snn_input_channels,
        output reg  [clogb2(MAX_NEURONS)-1:0] neuron_1, neuron_2, neuron_3, neuron_4,
        /*neuron_5, neuron_6, neuron_7, neuron_8,*/
        output reg  [2:0] layers,

        // spi
        input  wire [ 7:0] i_spi_dat,
        output wire [23:0] o_spi_adr,
        output wire [31:0] o_spi_siz,

        // ctrl
        input wire		   i_ctrl_clr,
        input wire		   i_ctrl_load1,
        input wire		   i_ctrl_load2,
        input wire 		   i_ctrl_set0,
        input wire		   i_ctrl_snn_we,
        output wire		   o_ctrl_start,

        // uart
        input wire		   i_uart_ready,
        output reg           [ 7:0] o_uart_data,
        output reg		   o_uart_send,
        output reg		   o_uart_wren,
        output reg 		   o_uart_hp,

        //spike mem 1 & 2
        input wire [7:0] i_spike_mem_dat,
        output wire [7:0] o_spike_mem_adr,
        output wire [1:0] o_spike_mem_rd_en,
        output wire [1:0] o_spike_mem_wr_en,
        output wire [3:0] o_spike_mem_dat,

        // sample mem
        input wire [15:0]  i_sample_mem_dat,
        output wire [7:0]  o_sample_mem_adr,
        output wire        o_sample_mem_rd_en,
        output wire        o_sample_mem_wr_en,
        output wire [15:0] o_sample_mem_dat,

        // encoding bypass
        output reg o_encoding_bypass,

        // encoding select: 0 = delta modulation (reset value), 1 = spike detection
        output reg o_encoding_sel,

        // spike detection settings. Reset values: the ones of the previous fixed hardware.
        // The hardware maxima (16 samples) are REF_PERIOD and MAX_BIN in Syntzulu.sv.
        output reg [3:0] o_sd_thr_gain,      // SD_THR_GAIN_ADDR   (0x40630000): threshold gain, 1..15 (reset 4)
        output reg [4:0] o_sd_ref_period,    // SD_REF_PERIOD_ADDR (0x40640000): refractory period in samples, 1..16 (reset 10)
        output reg [4:0] o_sd_bin_size,      // SD_BIN_SIZE_ADDR   (0x40650000): samples per bin, 1..16 (reset 10)

        // reset of the membrane potential after a spike, NEURON_RESET_ADDR (0x407B0000):
        // 0 = back to zero (reset value), 1 = the threshold is subtracted
        output reg o_neuron_reset_sub,

        // decay and threshold of the neurons, one per layer
        output reg [13:0] o_voltage_decay_1, o_voltage_decay_2, o_voltage_decay_3, o_voltage_decay_4,
        output reg [POTENTIAL_WIDTH-1:0] o_threshold_1, o_threshold_2, o_threshold_3, o_threshold_4,

        // number of active channels of the encoding, written by the firmware. Reset value: CHANNELS (16).
        // The hardware maximum is INPUT_SPIKE_1 in spike detection, INPUT_SPIKE_1/2 in delta modulation.
        output reg [clogb2(MAX_SYNAPSES)-1:0] o_encoding_channels,

        // gate clocks
        output reg gate_spi, gate_snn, gate_enc,
        // towards clock_gating.v (see "Clock gating requests")
        output wire general_off_req,
        input  wire general_woke,
        output wire cpu_sleep_req,
        output wire enc_on_req,
        output wire inference_ready,

        output enable_next_debug,

        //RX UART
        output wire consumed,
        input  wire RX_FULL,
        input  wire [7:0] RX_BYTE,

        //BOOT
        output reg finish_boot,
        output reg [63:0] boot_ram_data,
        output reg [12:0] boot_ram_addr,
        output wire boot_ram_wren,
        output wire rst_processor

    );

    assign enable_next_debug = enable_next ;

    reg [ 7:0] data1, data2;
    reg [23:0] spi_address;
    reg [31:0] snn_address;
    reg [31:0] spi_read_size;
    reg [ 4:0] snn_write_enable;
    reg 	   spi_start;
    reg		   enable_next;
    reg		   uart_send_next;

    wire [31:0] snn_adr;

    reg gate_general_int;

    /*
     initial gate_spi = 0;
     initial gate_snn = 0;
     initial gate_enc = 0;

     initial gate_general_int = 0;
     initial snn_valid_rst = 0;
     initial o_uart_hp = 0;
     initial o_uart_data = 0;
    */

    ///////////////////////////////////////////////////////////////////////
    // Clock gating requests: the rules and the gates are in clock_gating.v.
    //   GATE_CPU (bit 5)  stops the processor; the request starts only when the bus is free
    //                     (write completed) and clears itself when the inference is ready
    //   GATE_ENC (bit 2)  turns on the encoding: pulse, lasts as long as the write
    //   GATE_GENERAL (bit 4) turns everything off until the next timer; the request is cleared
    //                     on wake-up (general_woke)
    ///////////////////////////////////////////////////////////////////////
    reg snn_valid, snn_valid_rst;	// inference ready flag and its clearing (logic further below)
    reg gate_cpu_req;
    reg enc_on_req_r;

    assign inference_ready = snn_valid;
    assign cpu_sleep_req   = gate_cpu_req && !i_wb_cyc;
    assign enc_on_req      = enc_on_req_r;
    assign general_off_req = gate_general_int;

    // bram read requires an extra clock cycle (sample mem) or two (spike mem)
    // => ack is delayed by 2 c.c if spike mems are accessed, and by 1 c.c. otherwise
    reg o_wb_ack_int, o_wb_ack_d, o_wb_ack_dd;
    reg [7:0] i_wb_adr_d;
    always @(posedge i_wb_clk) begin
        o_wb_ack_int <= 1'b0;
        o_wb_ack_d <= o_wb_ack_int;
        o_wb_ack_dd <= o_wb_ack_d;
        i_wb_adr_d <= i_wb_adr[27:20];
        spi_start <= enable_next;


        if (i_wb_cyc & !o_wb_ack & !o_wb_ack_d & !o_wb_ack_dd)
            o_wb_ack_int <= 1'b1;

        if (i_wb_rst) begin
            o_wb_ack_int <= 1'b0;
            o_wb_ack_d <= 1'b0;
            o_wb_ack_dd <= 1'b0;
            i_wb_adr_d <= 0;


            //added later

            spi_start <= 0;

            gate_spi  <= 0;
            gate_snn  <= 0;
            gate_enc  <= 0;
            //gate_general_int <= 0;
            //snn_valid_rst    <= 0;
            o_uart_hp        <= 0;
            //o_uart_data      <= 0;
        end
    end

    assign o_wb_ack = (i_wb_adr_d == 8'h03 | i_wb_adr_d == 8'h04 | i_wb_adr_d == 8'h05 | i_wb_adr_d == 8'h01) ? o_wb_ack_d : o_wb_ack_int ;

    assign o_snn_adr_w1 = snn_adr;
    assign o_snn_adr_w2 = snn_adr;
    assign o_snn_adr_w3 = snn_adr;
    assign o_snn_adr_w4 = snn_adr;



    always @(posedge i_wb_clk) begin
        if(i_wb_rst)
            snn_valid <= 0;
        else if(i_snn_valid)
            snn_valid <= i_snn_valid;
        else if(snn_valid_rst)
            snn_valid <= 0;
    end

    assign o_snn_dat		= {data1, data2};
    assign o_spi_adr		= spi_address;
    assign o_spi_siz		= {spi_read_size, 3'b000}; // convert from bytes to bits
    assign o_ctrl_start		= spi_start;
    assign o_snn_we		= snn_write_enable;


    always @(posedge i_wb_clk)
        if(i_wb_rst)
            o_uart_wren <= 0;
        else
            o_uart_wren <= (i_wb_adr[27:16] == 12'h021) && (i_wb_cyc & i_wb_we & o_wb_ack); // && o_uart_hp

    `ifdef ACCESSIBILITY
        `ifdef SIM initial $display("ACCESSIBILITY IS DEFINED"); `endif

        assign o_spike_mem_adr       =  i_wb_adr[8:2];
        assign o_spike_mem_rd_en[0]  = (i_wb_adr[27:20] == 8'h03) && (i_wb_cyc); // spike mem 1
        assign o_spike_mem_rd_en[1]  = (i_wb_adr[27:20] == 8'h04) && (i_wb_cyc); // spike mem 2
        assign o_spike_mem_wr_en[0]  = (i_wb_adr[27:20] == 8'h03) && (i_wb_cyc && i_wb_we); // spike mem 1
        assign o_spike_mem_wr_en[1]  = (i_wb_adr[27:20] == 8'h04) && (i_wb_cyc && i_wb_we); // spike mem 2
        assign o_spike_mem_dat       =  i_wb_dat[3:0];

        assign o_sample_mem_adr    =  i_wb_adr[8:2];
        assign o_sample_mem_rd_en  = (i_wb_adr[27:20] == 8'h05) && (i_wb_cyc); // sample mem
        assign o_sample_mem_wr_en  = (i_wb_adr[27:20] == 8'h05) && (i_wb_cyc && i_wb_we);
        assign o_sample_mem_dat    =  i_wb_dat[15:0];

        assign output_buffer_addr =   i_wb_adr[9:2];
        assign output_buffer_ren  =  (i_wb_adr[27:16] == 12'h010) && (i_wb_cyc); // output buffer mem
    `else
        assign o_spike_mem_rd_en  = 0;
        assign o_spike_mem_wr_en  = 0;
        assign o_sample_mem_rd_en = 0;
        assign o_sample_mem_wr_en = 0;
    `endif

    assign consumed      = (i_wb_adr[27:16] == 12'h101)  &&  i_wb_cyc;
    assign boot_ram_wren = (i_wb_adr[31:16] == 16'h4400) && (i_wb_cyc && i_wb_we);
    assign rst_processor = (i_wb_adr[31:16] == 16'h4200) && (i_wb_cyc && i_wb_we);

    always @(posedge i_wb_clk) begin

        if (i_wb_rst) begin
            o_uart_data      <= 0;
            snn_valid_rst    <= 0;
            gate_cpu_req     <= 0;
            gate_general_int <= 0;
            finish_boot      <= 0;
            o_encoding_sel   <= 0;
            o_encoding_channels <= CHANNELS;
            o_sd_thr_gain    <= 4'd4;
            o_sd_ref_period  <= 5'd10;
            o_sd_bin_size    <= 5'd10;
            o_neuron_reset_sub <= 1'b0;
            snn_input_channels  <= `INPUT_SPIKE_1;
            // decay and thresholds: no value in the config, the firmware writes them before the first inference
            o_voltage_decay_1 <= 14'd0;
            o_threshold_1     <= 0;
            o_voltage_decay_2 <= 14'd0;
            o_threshold_2     <= 0;
            o_voltage_decay_3 <= 14'd0;
            o_threshold_3     <= 0;
            o_voltage_decay_4 <= 14'd0;
            o_threshold_4     <= 0;
            `ifdef CONFIGURABILITY
                neuron_1 <= `NEURON_1;
                neuron_2 <= `NEURON_2;
                neuron_3 <= `NEURON_3;
                neuron_4 <= `NEURON_4;
                layers   <= 3'd4;
            `endif
        end

        enc_on_req_r <= 1'b0;   // pulse: it is valid only during the write
        case (i_wb_adr[27:20])
            //////// SPI ///////
            8'h00: begin
                case (i_wb_adr[19:16])
                    4'h0: begin	o_wb_rdt <= {8'h0, spi_address};
                        if (i_wb_we & i_wb_cyc) begin
                            spi_address <= i_wb_dat;
                        end
                    end
                    4'h1: begin								// snn address
                        o_wb_rdt <= snn_address;
                        if (i_wb_we & i_wb_cyc) begin
                            snn_address <= i_wb_dat;
                        end
                    end
                    4'h2: begin								// spi read size
                        o_wb_rdt <= spi_read_size;
                        if (i_wb_we & i_wb_cyc) begin
                            spi_read_size <= i_wb_dat;
                        end
                    end
                    4'h3: begin
                        o_wb_rdt <= {31'h0, spi_start};		// spi start
                    end
                endcase
            end
            //////// OUTPUT BUFFER ///////
            8'h01: begin
                case (i_wb_adr[19:16])

                    4'h0: begin							// v
                        o_wb_rdt <= output_buffer_out;
                    end
                    /*
                    4'h1: begin							// f1
                     o_wb_rdt <= {16'h0, i_snn_f1};
                    end
                    4'h2: begin							// f2
                     o_wb_rdt <= {16'h0, i_snn_f2};
                    end
                    4'h3: begin							// f3
                     o_wb_rdt <= {16'h0, i_snn_f3};
                    end
                    4'h4: begin							// f4
                     o_wb_rdt <= {16'h0, i_snn_f4};
                    end
                    */
                    4'hf: begin							// valid inference
                        o_wb_rdt <= {16'h0, snn_valid};
                    end
                    4'he: begin							// valid inference reset
                        o_wb_rdt <= {31'b0, snn_valid_rst};
                        if (i_wb_cyc & o_wb_ack) begin
                            snn_valid_rst <= i_wb_dat[0];
                        end
                    end
                endcase
            end
            ///////////////////////////////////////////////////////////////////////
            `ifndef UART_HP //////// UART ///////
                ///////////////////////////////////////////////////////////////////////
                8'h02: begin
                    case (i_wb_adr[19:16])
                        4'h0: begin										// o_uart_data
                            o_wb_rdt <= {24'h0, o_uart_data};
                            if (i_wb_cyc & i_wb_we) begin
                                o_uart_data <= i_wb_dat;
                            end
                        end
                        4'h1: begin
                            o_wb_rdt <= {31'h0, o_uart_send};			// i_uart_send
                        end
                        4'h2: begin
                            o_wb_rdt <= {31'h0, i_uart_ready};			// i_uart_ready
                        end
                        4'h3: begin										// o_uart_hp high performance
                            o_wb_rdt <= {31'h0, o_uart_hp};
                            if (i_wb_cyc & i_wb_we) begin
                                o_uart_hp <= i_wb_dat[0];
                            end
                        end
                    endcase
                end

            `endif

            ///////////////////////////////////////////////////////////////////////
            ///////////////////////////////////////////////////////////////////////

            ///////////////////////////////////////////////////////////////////////
            `ifdef ACCESSIBILITY
                ///////////////////////////////////////////////////////////////////////

                8'h03: begin									// spike_mem_1
                    o_wb_rdt <= {28'b0,i_spike_mem_dat[3:0]};
                end
                8'h04: begin
                    o_wb_rdt <= {28'b0,i_spike_mem_dat[7:4]};   // spike_mem_2
                end
                8'h05: begin
                    o_wb_rdt <= {16'b0,i_sample_mem_dat};       // sample_mem
                end

                //////// ENCODING SETTINGS ///////
                8'h06: begin
                    case (i_wb_adr[19:16])
                        4'h0: begin
                            if (i_wb_cyc & i_wb_we) 			// encoding bypass
                                o_encoding_bypass <= i_wb_dat[0];
                        end
                        4'h1: begin
                            o_wb_rdt <= {31'h0, o_encoding_sel};
                            if (i_wb_cyc & i_wb_we) 			// encoding select
                                o_encoding_sel <= i_wb_dat[0];
                        end
                        4'h2: begin
                            o_wb_rdt <= {{(32-clogb2(MAX_SYNAPSES)){1'b0}}, o_encoding_channels};
                            if (i_wb_cyc & i_wb_we) 			// encoding channels
                                o_encoding_channels <= i_wb_dat[clogb2(MAX_SYNAPSES)-1:0];
                        end
                        4'h3: begin
                            o_wb_rdt <= {28'h0, o_sd_thr_gain};
                            if (i_wb_cyc & i_wb_we) 			// spike detection: threshold gain
                                o_sd_thr_gain <= i_wb_dat[3:0];
                        end
                        4'h4: begin
                            o_wb_rdt <= {27'h0, o_sd_ref_period};
                            if (i_wb_cyc & i_wb_we) 			// spike detection: refractory period
                                o_sd_ref_period <= i_wb_dat[4:0];
                        end
                        4'h5: begin
                            o_wb_rdt <= {27'h0, o_sd_bin_size};
                            if (i_wb_cyc & i_wb_we) 			// spike detection: samples per bin
                                o_sd_bin_size <= i_wb_dat[4:0];
                        end
                    endcase
                end

            `endif

            ///////////////////////////////////////////////////////////////////////
            ///////////////////////////////////////////////////////////////////////

            //////// SNN SETTINGS ///////
            // Network topology. Reset values: the hardware maxima of rtl/define.v.
            // Maximums: MAX_SYNAPSES inputs, MAX_NEURONS neurons per layer, 4 layers.
            8'h07: begin
                case (i_wb_adr[19:16])
                    4'h0: begin									// inputs of the network
                        o_wb_rdt <= {{(32-clogb2(MAX_SYNAPSES)){1'b0}}, snn_input_channels};
                        if (i_wb_cyc & i_wb_we)
                            snn_input_channels <= i_wb_dat[clogb2(MAX_SYNAPSES)-1:0];
                    end
                    `ifdef CONFIGURABILITY
                        4'h1: begin									// neurons of layer 1
                            o_wb_rdt <= {{(32-clogb2(MAX_NEURONS)){1'b0}}, neuron_1};
                            if (i_wb_cyc & i_wb_we)
                                neuron_1 <= i_wb_dat[clogb2(MAX_NEURONS)-1:0];
                        end
                        4'h2: begin									// neurons of layer 2
                            o_wb_rdt <= {{(32-clogb2(MAX_NEURONS)){1'b0}}, neuron_2};
                            if (i_wb_cyc & i_wb_we)
                                neuron_2 <= i_wb_dat[clogb2(MAX_NEURONS)-1:0];
                        end
                        4'h3: begin									// neurons of layer 3
                            o_wb_rdt <= {{(32-clogb2(MAX_NEURONS)){1'b0}}, neuron_3};
                            if (i_wb_cyc & i_wb_we)
                                neuron_3 <= i_wb_dat[clogb2(MAX_NEURONS)-1:0];
                        end
                        4'h4: begin									// neurons of layer 4
                            o_wb_rdt <= {{(32-clogb2(MAX_NEURONS)){1'b0}}, neuron_4};
                            if (i_wb_cyc & i_wb_we)
                                neuron_4 <= i_wb_dat[clogb2(MAX_NEURONS)-1:0];
                        end

                        4'h9: begin									// number of layers
                            o_wb_rdt <= {29'h0, layers};
                            if (i_wb_cyc & i_wb_we)
                                layers <= i_wb_dat[2:0];
                        end
                    `endif
                    4'hA: begin									// bits of the potential (read only)
                        o_wb_rdt <= POTENTIAL_WIDTH;
                    end
                    4'hB: begin									// reset of the neuron after a spike
                        o_wb_rdt <= {31'h0, o_neuron_reset_sub};
                        if (i_wb_cyc & i_wb_we)
                            o_neuron_reset_sub <= i_wb_dat[0];
                    end
                endcase
            end

            ///////////////////////////////////////////////////////////////////////
            ///////////////////////////////////////////////////////////////////////

            ///////////////////////////////////////////////////////////////////////
            `ifdef LOW_POWER
                ///////////////////////////////////////////////////////////////////////

                //////// GATE CLOCK ///////
                8'h08: begin
                    o_wb_rdt <= {26'b0, gate_cpu_req, gate_general_int, 1'b0, gate_enc, gate_snn, gate_spi};
                    if (i_wb_cyc & i_wb_we) begin
                        gate_spi <= i_wb_dat[0];
                        gate_snn <= i_wb_dat[1];
                        gate_enc <= i_wb_dat[2];
                        enc_on_req_r <= i_wb_dat[2];	// GATE_ENC
                        gate_general_int <= i_wb_dat[4];
                        gate_cpu_req     <= i_wb_dat[5];	// GATE_CPU: see "CPU SLEEP"
                    end
                end
            `endif

            //////// NEURON SETTINGS ///////
            // Decay and threshold of each layer. Reset values: zero, they must be written by the firmware.
            //   decay     : 14-bit multiplier, V = (V * decay) >> 12 + input   (4096 = no decay)
            //   threshold : signed, POTENTIAL_WIDTH bits. The written value (32 bits) is saturated
            //               to the precision of the potential: for the output layer, which must not
            //               generate spikes, the firmware writes 0x7FFFFFFF at any precision
            8'h09: begin
                case (i_wb_adr[19:16])
                    4'h0: begin									// decay of layer 1
                        o_wb_rdt <= {18'h0, o_voltage_decay_1};
                        if (i_wb_cyc & i_wb_we)
                            o_voltage_decay_1 <= i_wb_dat[13:0];
                    end
                    4'h1: begin									// decay of layer 2
                        o_wb_rdt <= {18'h0, o_voltage_decay_2};
                        if (i_wb_cyc & i_wb_we)
                            o_voltage_decay_2 <= i_wb_dat[13:0];
                    end
                    4'h2: begin									// decay of layer 3
                        o_wb_rdt <= {18'h0, o_voltage_decay_3};
                        if (i_wb_cyc & i_wb_we)
                            o_voltage_decay_3 <= i_wb_dat[13:0];
                    end
                    4'h3: begin									// decay of layer 4
                        o_wb_rdt <= {18'h0, o_voltage_decay_4};
                        if (i_wb_cyc & i_wb_we)
                            o_voltage_decay_4 <= i_wb_dat[13:0];
                    end
                    4'h4: begin									// threshold of layer 1
                        o_wb_rdt <= $signed(o_threshold_1);
                        if (i_wb_cyc & i_wb_we)
                            o_threshold_1 <= sat_thr(i_wb_dat);
                    end
                    4'h5: begin									// threshold of layer 2
                        o_wb_rdt <= $signed(o_threshold_2);
                        if (i_wb_cyc & i_wb_we)
                            o_threshold_2 <= sat_thr(i_wb_dat);
                    end
                    4'h6: begin									// threshold of layer 3
                        o_wb_rdt <= $signed(o_threshold_3);
                        if (i_wb_cyc & i_wb_we)
                            o_threshold_3 <= sat_thr(i_wb_dat);
                    end
                    4'h7: begin									// threshold of layer 4
                        o_wb_rdt <= $signed(o_threshold_4);
                        if (i_wb_cyc & i_wb_we)
                            o_threshold_4 <= sat_thr(i_wb_dat);
                    end
                endcase
            end

            //////// UART RX ///////
            8'h10: begin
                case (i_wb_adr[19:16])

                    // bit check full buffer
                    4'h0: o_wb_rdt <= {31'h0, RX_FULL};

                    // RX buffer
                    4'h1: o_wb_rdt <= {24'h0, RX_BYTE};

                endcase
            end



            //////// BOOT ///////
            8'h20: begin
                if (i_wb_cyc & i_wb_we) begin
                    finish_boot <= i_wb_dat[0];
                end
            end

            //////// RAM ///////
            8'h40: begin
                if (i_wb_cyc & i_wb_we) begin
                    boot_ram_addr <= i_wb_adr[12:2];
                    boot_ram_data <= i_wb_dat;
                end
            end



            ///////////////////////////////////////////////////////////////////////
            ///////////////////////////////////////////////////////////////////////

            default: begin
                o_wb_rdt <= 32'h0;
            end

        endcase

        // the requests are cleared on wake-up (priority over the write)
        if (snn_valid)
            gate_cpu_req <= 1'b0;
        if (general_woke)
            gate_general_int <= 1'b0;

        if (i_ctrl_load1) begin						// load data1
            data1 <= i_spi_dat;
        end

        if (i_ctrl_load2) 							// load data2
            data2 <= i_spi_dat;



        o_uart_send <= uart_send_next;

    end

    always @(*) begin
        if (i_ctrl_set0) begin							// reset spi_start
            enable_next = 0;
        end
        else if (i_wb_adr[27:16] == 12'h003 && i_wb_we && i_wb_cyc) begin
            enable_next = i_wb_dat[0];
        end
        else begin
            enable_next = spi_start;
        end

        if (i_wb_adr[27:16] == 12'h021 && i_wb_we && i_wb_cyc) begin
            uart_send_next = i_wb_dat;
        end
        else begin
            uart_send_next = 0;
        end
    end

    // combinatorial logic for write enables and addresses for snn
    always @(*) begin
        if (i_ctrl_snn_we) begin
            case (snn_address)
                1: begin
                    snn_write_enable = 5'b00001;
                end
                2: begin
                    snn_write_enable = 5'b00010;
                end
                3: begin
                    snn_write_enable = 5'b00100;
                end
                4: begin
                    snn_write_enable = 5'b01000;
                end
                5: begin
                    snn_write_enable = 5'b10000;
                end
                default: begin
                    snn_write_enable = 5'b00000;
                end
            endcase
        end
        else begin
            snn_write_enable = 5'b00000;
        end
    end

    snn_addr_counter #(
        .DEPTH(max3(WEIGHT_DEPTH_12, WEIGHT_DEPTH_34, CHANNELS))
    )
    snn_addr_counter
    (
        .clk	(i_wb_clk),
        .rst	(i_wb_rst),
        .clr	(i_ctrl_clr),
        .inc	(i_ctrl_snn_we),
        .addr	(snn_adr)
    );

    // threshold written by the firmware (32 bits signed) saturated to POTENTIAL_WIDTH bits signed
    function [POTENTIAL_WIDTH-1:0] sat_thr;
        input [31:0] x;
        reg signed [32:0] xs, vmax, vmin;
        begin
            xs   = {x[31], x};
            vmax = (33'sd1 <<< (POTENTIAL_WIDTH-1)) - 33'sd1;
            vmin = -(33'sd1 <<< (POTENTIAL_WIDTH-1));
            if (xs > vmax)      sat_thr = vmax[POTENTIAL_WIDTH-1:0];
            else if (xs < vmin) sat_thr = vmin[POTENTIAL_WIDTH-1:0];
            else                sat_thr = x[POTENTIAL_WIDTH-1:0];
        end
    endfunction

    //  The following function calculates the address width based on specified RAM depth
    function integer clogb2;
        input integer depth;
        for (clogb2=0; depth>0; clogb2=clogb2+1)
            depth = depth >> 1;
    endfunction

    function integer max3;
        input integer a,b,c;
        if (a>b)
            if (a>c)
                max3 = a;
            else
                max3 = c;
            else if (b>c)
                max3 = b;
            else
                max3 = c;
    endfunction

endmodule
