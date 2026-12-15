`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company:
// Engineer:
//
// Create Date: 10.11.2022 18:17:57
// Design Name:
// Module Name: encoding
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


module encoding_slot
    #(
        parameter BYPASS = 0,
        parameter CHANNELS = 128,        // MAXIMUM number of channels: spike detection up to CHANNELS,
        // delta modulation up to CHANNELS/2 (each channel produces 2 spikes)
        parameter ORDER = 2,
        parameter WINDOW = 8192,
        parameter REF_PERIOD = 16,       // MAXIMUM refractory period of the spike detection, in samples
        parameter MAX_BIN = 16,          // MAXIMUM samples per bin of the spike detection
        parameter SD_DW = 16,            // bits per sample in spike detection
        parameter DM_DW = 8,             // bits per sample in delta modulation
        parameter MEM2_INIT_FILE = "./sim/mem/emg/delta.txt"   // simulation only: initial contents of Memory 2
    )
    (
        input clk, rst,
        input en,
        input signed [15:0] data_in,
        input detect,

        output reg [3:0] spike_bin,
        output reg valid_bin,
        output reg active_group_out_bin,

        input inference_done,

        output wire [15:0] o_sample_mem_dat,
        input wire [clogb2(CHANNELS-1)-1:0] i_sample_mem_adr,
        input wire       i_sample_mem_rd_en,
        input wire i_sample_mem_wr_en,
        input wire [15:0] i_sample_mem_dat,

        input wire bypass,
        input wire enb_debug,

        output wire input_buffer_valid,

        // encoding selection: 0 = delta modulation, 1 = spike detection.
        // It must be changed only with the encoding stopped (no sample being processed).
        input wire enc_sel,

        // number of active channels, multiple of 4: from 4 to CHANNELS in spike detection,
        // from 4 to CHANNELS/2 in delta modulation.
        // It must be changed only with the encoding stopped.
        input wire [clogb2(CHANNELS)-1:0] n_channels,

        // spike detection settings, written by the firmware (SD_THR_GAIN, SD_REF_PERIOD,
        // SD_BIN_SIZE registers). They must be changed only with the encoding stopped.
        input wire [3:0] sd_thr_gain,                        // threshold gain, 1..15
        input wire [clogb2(REF_PERIOD)-1:0] sd_ref_period,   // refractory period in samples, 1..REF_PERIOD
        input wire [clogb2(MAX_BIN)-1:0] sd_bin_size,        // samples per bin, 1..MAX_BIN

        // permission to turn on the network clock when the input buffer starts
        // delivering a sample:
        //   - delta modulation and bypass: always, each sample produces an inference
        //   - spike detection: only on the last sample of the binning window, the only one
        //     after which the spikes go to the network. On the other samples only the
        //     encoding works and the network stays off.
        output wire snn_wake,

        // encoding activity, for the gating of its clock (Syntzulu.sv):
        //   enc_ready  = the input buffer is full and is delivering the sample
        //   enc_active = there is a data item being delivered or a spike on the output
        output wire enc_ready,
        output wire enc_active
    );

    localparam ADDR_W = clogb2(CHANNELS-1);
    localparam DM_CHANNELS = CHANNELS/2;                                      // hardware maximum of the delta modulation
    localparam DM_ADDR_W   = clogb2(DM_CHANNELS-1);
    localparam MEM1_W = 2*SD_DW;                                              // worst case: SD filter
    localparam MEM2_W = 2*SD_DW + clogb2(WINDOW-1) + clogb2(REF_PERIOD-1);       // worst case: {REF_PERIOD, NEX_THR, THR}

    // last active channel, distributed to input buffer and encoding
    wire [ADDR_W-1:0] last_channel;
    assign last_channel = n_channels - 1'b1;

    wire signed [15:0] data_out_buffer;   // 16 bits; at 8 bits the sample is sign-extended
    wire input_buffer_ready;
    wire input_buffer_next;

    input_buffer
    #(

        .CHANNELS(CHANNELS)
    )
    input_buffer_i
    (
        .clk(clk), .rst(rst),
        .en(en),
        .data_in(data_in),

        .valid(input_buffer_valid),
        .data_out(data_out_buffer),

        .external_access_en(i_sample_mem_rd_en),
        .external_addr(i_sample_mem_adr),
        .external_data_out(o_sample_mem_dat),
        .external_access_wren(i_sample_mem_wr_en),
        .external_data_in(i_sample_mem_dat),

        .enb_debug(enb_debug),

        .ready(input_buffer_ready),
        .next(input_buffer_next),

        .last_channel(last_channel),

        // 16-bit samples when spike detection is selected, 8-bit otherwise
        .wide(enc_sel)
    );

    wire [3:0] spike_bin_int;
    wire valid_bin_int;
    wire active_group_out_bin_int;

    ///////////////////////////////////////////////////////////////////////
    // Encoding selection.
    // Only the selected encoding sees ready and en: the other one stays idle and
    // cannot access the memories. In bypass the samples come out in bursts
    // as in the original and neither of the two encodings works.
    ///////////////////////////////////////////////////////////////////////

    wire bypass_on;
    assign bypass_on = BYPASS ? 1'b0 : bypass;

    wire dm_sel, sd_sel;
    assign dm_sel = !enc_sel && !bypass_on;
    assign sd_sel =  enc_sel && !bypass_on;

    wire dm_next, sd_next;
    assign enc_ready  = input_buffer_ready;
    assign enc_active = input_buffer_ready | input_buffer_valid | valid_bin_int | valid_bin;

    assign input_buffer_next = bypass_on ? 1'b1 : (enc_sel ? sd_next : dm_next);

    wire [3:0] spike_bin_dm, spike_bin_sd;
    wire valid_bin_dm, valid_bin_sd;
    wire sd_last_step;
    wire active_group_out_bin_dm, active_group_out_bin_sd;

    assign spike_bin_int            = enc_sel ? spike_bin_sd            : spike_bin_dm;
    assign valid_bin_int            = enc_sel ? valid_bin_sd            : valid_bin_dm;
    assign active_group_out_bin_int = enc_sel ? active_group_out_bin_sd : active_group_out_bin_dm;

    // memory ports of the two encodings
    wire [DM_ADDR_W-1:0] dm_mem1_addra, dm_mem1_addrb, dm_mem2_addrb;
    wire [DM_DW-1:0]  dm_mem1_dina;
    wire dm_mem1_wea, dm_mem1_ena, dm_mem1_enb, dm_mem2_enb;

    wire [ADDR_W-1:0] sd_mem1_addra, sd_mem1_addrb, sd_mem2_addra, sd_mem2_addrb;
    wire [MEM1_W-1:0] sd_mem1_dina;
    wire [MEM2_W-1:0] sd_mem2_dina;
    wire sd_mem1_wea, sd_mem1_ena, sd_mem1_enb, sd_mem2_wea, sd_mem2_ena, sd_mem2_enb;

    // outputs of the two shared memories
    wire [MEM1_W-1:0] mem1_doutb;
    wire [MEM2_W-1:0] mem2_doutb;

    //////////////////////////////////////////////////
    //   _____                     _ _              //
    //  | ____|_ __   ___ ___   __| (_)_ __   __ _  //
    //  |  _| | '_ \ / __/ _ \ / _` | | '_ \ / _` | //
    //  | |___| | | | (_| (_) | (_| | | | | | (_| | //
    //  |_____|_| |_|\___\___/ \__,_|_|_| |_|\__, | //
    //                                       |___/  //
    //   ____  _       _     _ _____ _____ ____     //
    //  / ___|| | ___ | |_  (_) ____| ____/ ___|    //
    //  \___ \| |/ _ \| __| | |  _| |  _|| |  _     //
    //   ___) | | (_) | |_  | | |___| |__| |_| |    //
    //  |____/|_|\___/ \__| |_|_____|_____\____|    //
    //                                              //
    //////////////////////////////////////////////////

    encoding_slot_ieeg #(
        .CHANNELS(CHANNELS),
        .ORDER(ORDER),
        .WINDOW(WINDOW),
        .REF_PERIOD(REF_PERIOD),
        .MAX_BIN(MAX_BIN),
        .DW(SD_DW)
    )
    encoding_slot_ieeg_i
    (
        clk, rst,
        input_buffer_valid && sd_sel,
        data_out_buffer[SD_DW-1:0],
        detect,

        sd_thr_gain,
        sd_ref_period,
        sd_bin_size,

        spike_bin_sd,
        valid_bin_sd,
        active_group_out_bin_sd,

        input_buffer_ready && sd_sel,
        sd_next,

        last_channel,

        sd_mem1_addra,
        sd_mem1_addrb,
        sd_mem1_dina,
        sd_mem1_wea,
        sd_mem1_ena,
        sd_mem1_enb,
        mem1_doutb,

        sd_mem2_addra,
        sd_mem2_addrb,
        sd_mem2_dina,
        sd_mem2_wea,
        sd_mem2_ena,
        sd_mem2_enb,
        mem2_doutb,

        sd_last_step
    );

    assign snn_wake = sd_sel ? sd_last_step : 1'b1;

    encoding_slot_emg #(
        .CHANNELS(DM_CHANNELS),
        .DW(DM_DW)
    )
    encoding_slot_emg_i
    (
        clk, rst,
        input_buffer_valid && dm_sel,
        data_out_buffer[DM_DW-1:0],

        spike_bin_dm,
        valid_bin_dm,
        active_group_out_bin_dm,

        input_buffer_ready && dm_sel,
        dm_next,

        last_channel[DM_ADDR_W-1:0],

        dm_mem1_addra,
        dm_mem1_addrb,
        dm_mem1_dina,
        dm_mem1_wea,
        dm_mem1_ena,
        dm_mem1_enb,
        mem1_doutb[DM_DW-1:0],

        dm_mem2_addrb,
        dm_mem2_enb,
        mem2_doutb[DM_DW-1:0]
    );

    ///////////////////////////////////////////////////////////////////////
    // IHP single port memories, shared between the two encodings
    //
    //                      delta modulation        spike detection
    //   mem1  (macro 48)   previous sample         filter values               (2*SD_DW bits)
    //   mem2  (macro 64)   delta (read only)       {REF_PERIOD, NEX_THR, THR}  (2*SD_DW + 17 bits)
    //
    // The widest word (mem2) fits in the 64-bit macro and the filter one in the
    // 48-bit macro: with SD_DW = 16, 32 bits are needed in mem1 (<= 48) and 49 bits in mem2 (<= 64).
    // The delta modulation uses only the low DM_DW bits of the two words.
    // The instances are named after the macro (mem48, mem64): they are the same two physical
    // blocks as before, so the placement does not change.
    //
    // One word per channel. The routing follows enc_sel: the non-selected
    // encoding does not reach the memories.
    ///////////////////////////////////////////////////////////////////////

    // adaptation to the fixed widths of the macros (8-bit address, 48/64-bit data)
    wire [7:0]  mem1_addra_8, mem1_addrb_8, mem2_addra_8, mem2_addrb_8;
    wire [47:0] mem1_dina_48, mem1_doutb_48;
    wire [63:0] mem2_dina_64, mem2_doutb_64;
    wire mem1_wea, mem1_ena, mem1_enb;
    wire mem2_wea, mem2_ena, mem2_enb;

    assign mem1_addra_8 = enc_sel ? sd_mem1_addra : dm_mem1_addra;
    assign mem1_addrb_8 = enc_sel ? sd_mem1_addrb : dm_mem1_addrb;
    assign mem1_dina_48 = enc_sel ? sd_mem1_dina  : dm_mem1_dina;
    assign mem1_wea     = enc_sel ? sd_mem1_wea   : dm_mem1_wea;
    assign mem1_ena     = enc_sel ? sd_mem1_ena   : dm_mem1_ena;
    assign mem1_enb     = enc_sel ? sd_mem1_enb   : dm_mem1_enb;
    assign mem1_doutb   = mem1_doutb_48[MEM1_W-1:0];

    assign mem2_addra_8 = enc_sel ? sd_mem2_addra : {ADDR_W{1'b0}};
    assign mem2_addrb_8 = enc_sel ? sd_mem2_addrb : dm_mem2_addrb;
    assign mem2_dina_64 = enc_sel ? sd_mem2_dina  : {MEM2_W{1'b0}};
    assign mem2_wea     = enc_sel ? sd_mem2_wea   : 1'b0;
    assign mem2_ena     = enc_sel ? sd_mem2_ena   : 1'b0;
    assign mem2_enb     = enc_sel ? sd_mem2_enb   : dm_mem2_enb;
    assign mem2_doutb   = mem2_doutb_64[MEM2_W-1:0];

    ihp_single_port_256x48
    #(
        .RAM_WIDTH(48),
        .RAM_DEPTH(CHANNELS),
        .RAM_PERFORMANCE("LOW_LATENCY"),
        .INIT_FILE("")
    )
    mem48
    (
        .addra(mem1_addra_8),
        .addrb(mem1_addrb_8),
        .dina(mem1_dina_48),
        .clk(clk),
        .wea(mem1_wea),
        .ena(mem1_ena),
        .enb(mem1_enb),
        .rst(rst),
        .regceb(1'b1),

        .doutb(mem1_doutb_48)
    );

    ihp_single_port_256x64
    #(
        .RAM_WIDTH(64),
        .RAM_DEPTH(CHANNELS),
        .RAM_PERFORMANCE("LOW_LATENCY"),
        .INIT_FILE(MEM2_INIT_FILE)
    )
    mem64
    (
        .addra(mem2_addra_8),
        .addrb(mem2_addrb_8),
        .dina(mem2_dina_64),
        .clk(clk),
        .wea(mem2_wea),
        .ena(mem2_ena),
        .enb(mem2_enb),
        .rst(rst),
        .regceb(1'b1),

        .doutb(mem2_doutb_64)
    );

    ///////////////////////////////////////////
    //    ______   ______   _    ____ ____   //
    //   | __ ) \ / /  _ \ / \  / ___/ ___|  //
    //   |  _ \\ V /| |_) / _ \ \___ \___ \  //
    //   | |_) || | |  __/ ___ \ ___) |__) | //
    //   |____/ |_| |_| /_/   \_\____/____/  //
    //                                       //
    ///////////////////////////////////////////

    generate
        if(BYPASS)
            always @(posedge clk)
                begin
                    spike_bin <= spike_bin_int;
                    valid_bin <= valid_bin_int;
                    active_group_out_bin <= active_group_out_bin_int;
                end
        else
            always @(posedge clk)
                if(bypass)
                    begin
                        spike_bin <= data_out_buffer[3:0];
                        valid_bin <= input_buffer_valid;
                        active_group_out_bin <= |data_out_buffer[3:0];
                    end
                else
                    begin
                        spike_bin <= spike_bin_int;
                        valid_bin <= valid_bin_int;
                        active_group_out_bin <= active_group_out_bin_int;
                    end
    endgenerate

    //  The following function calculates the address width based on specified RAM depth
    function integer clogb2;
        input integer depth;
        for (clogb2=0; depth>0; clogb2=clogb2+1)
            depth = depth >> 1;
    endfunction

endmodule
