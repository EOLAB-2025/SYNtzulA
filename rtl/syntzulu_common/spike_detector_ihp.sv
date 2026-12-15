`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company:
// Engineer:
//
// Create Date: 10.11.2022 15:01:08
// Design Name:
// Module Name: spike_detector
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


module spike_detector_ihp #(
        parameter CHANNELS = 128,
        parameter ORDER = 2,
        parameter WINDOW = 8192,
        parameter REF_PERIOD = 16,       // MAXIMUM refractory period in samples (see detection_ihp)
        parameter DW = 15
    )

    (
        input clk, rst,
        input en,
        input signed [DW-1:0] data_in,

        output [3:0] spike,
        output valid,
        output active_group,
        input detect,

        // runtime settings of the detection (see detection_ihp)
        input [3:0] thr_gain,
        input [clogb2(REF_PERIOD)-1:0] ref_period,

        // handshake with the sample source (input buffer):
        //   ready = at least one sample is available
        //   next  = request for a sample; the source answers in the next
        //           cycle with en = 1 and data_in valid for one cycle
        input  ready,
        output next,

        // Memory 1 (single port): filter values, one word per channel
        output [clogb2(CHANNELS-1)-1:0] mem1_addra,   // write address
        output [clogb2(CHANNELS-1)-1:0] mem1_addrb,   // read address
        output [2*DW-1:0] mem1_dina,
        output mem1_wea,
        output mem1_ena,
        output mem1_enb,
        input  [2*DW-1:0] mem1_doutb,

        // Memory 2 (single port): {REF_PERIOD, NEX_THR, THR}, one word per channel
        output [clogb2(CHANNELS-1)-1:0] mem2_addra,   // write address
        output [clogb2(CHANNELS-1)-1:0] mem2_addrb,   // read address
        output [2*DW + clogb2(WINDOW-1) + clogb2(REF_PERIOD-1) - 1:0] mem2_dina,
        output mem2_wea,
        output mem2_ena,
        output mem2_enb,
        input  [2*DW + clogb2(WINDOW-1) + clogb2(REF_PERIOD-1) - 1:0] mem2_doutb,

        // last active channel = number of channels - 1, configurable at runtime (<= CHANNELS-1)
        input [clogb2(CHANNELS-1)-1:0] last_channel
    );

    localparam ADDR_W = clogb2(CHANNELS-1);
    localparam THR_W  = DW;                         // THR
    localparam NEX_W  = DW + clogb2(WINDOW-1);      // NEX_THR
    localparam REF_W  = clogb2(REF_PERIOD-1);       // REF_PERIOD

    ////////////////////////////////////////////////////
    // Handshake: one sample at a time.
    // The next sample is requested only after the current one has
    // completed its write into Memory 2 (last access of the pipeline).
    ////////////////////////////////////////////////////

    reg busy;
    assign next = ready && !busy;

    always @(posedge clk)
        if (rst)
            busy <= 0;
        else if (next)
            busy <= 1;
        else if (mem2_wea)
            busy <= 0;

    ////////////////////////////////////////////////////
    //  __  __                                        //
    // |  \/  | ___  __ _ _ __                        //
    // | |\/| |/ _ \/ _` | '_ \                       //
    // | |  | |  __/ (_| | | | |                      //
    // |_|  |_|\___|\__,_|_| |_|                      //
    //  ____                           _              //
    // |  _ \ ___ _ __ ___   _____   _(_)_ __   __ _  //
    // | |_) / _ \ '_ ` _ \ / _ \ \ / / | '_ \ / _` | //
    // |  _ <  __/ | | | | | (_) \ V /| | | | | (_| | //
    // |_| \_\___|_| |_| |_|\___/ \_/ |_|_| |_|\__, | //
    //  _____ _ _ _                            |___/  //
    // |  ___(_) | |_ ___ _ __                        //
    // | |_  | | | __/ _ \ '__|                       //
    // |  _| | | | ||  __/ |                          //
    // |_|   |_|_|\__\___|_|                          //
    //                                                //
    ////////////////////////////////////////////////////

    wire signed [DW-1:0] enhanced_data;
    wire valid_mean_removing_filter;

    mean_removing_filter_ihp #(
        .CHANNELS(CHANNELS),
        .ORDER(ORDER),
        .DW(DW)
    )
    mean_removing_filter_i
    (
        clk,
        rst,
        en,
        data_in,
        enhanced_data,
        valid_mean_removing_filter,

        // Memory 1: direct connection, read and write already fall in different cycles
        mem1_addra,
        mem1_addrb,
        mem1_dina,
        mem1_wea,
        mem1_ena,
        mem1_enb,
        mem1_doutb,

        last_channel
    );

    ////////////////////////////////////////////////////
    //  _   _                   _           _     _   //
    // | |_| |__  _ __ ___  ___| |__   ___ | | __| |  //
    // | __| '_ \| '__/ _ \/ __| '_ \ / _ \| |/ _` |  //
    // | |_| | | | | |  __/\__ \ | | | (_) | | (_| |  //
    //  \__|_| |_|_|  \___||___/_| |_|\___/|_|\__,_|  //
    //                                                //
    ////////////////////////////////////////////////////

    wire signed [DW-1:0] threshold;
    wire threshold_ready;

    wire [ADDR_W-1:0] thr_mem_addra, thr_mem_addrb;
    wire thr_mem_wea, thr_mem_ena, thr_mem_enb;
    wire [THR_W-1:0] threshold_mem_dina, threshold_mem_doutb;
    wire [NEX_W-1:0] new_threshold_mem_dina, new_threshold_mem_doutb;

    threshold_ihp # (
        .CHANNELS(CHANNELS),
        .WINDOW(WINDOW),
        .DW(DW)
    )
    threshold_i
    (
        clk, rst, valid_mean_removing_filter,
        enhanced_data,

        threshold,
        threshold_ready,

        thr_mem_addra,
        thr_mem_addrb,
        thr_mem_wea,
        thr_mem_ena,
        thr_mem_enb,
        threshold_mem_dina,
        threshold_mem_doutb,
        new_threshold_mem_dina,
        new_threshold_mem_doutb,

        last_channel
    );

    // to be sinchronous with threshold and threshold_ready
    reg signed [DW-1:0] r_enhanced_data;
    always @(posedge clk)
        if(rst)
            r_enhanced_data <= 0;
        else
            r_enhanced_data <= enhanced_data;

    /////////////////////////////////////////////////
    //  ____       _            _   _              //
    // |  _ \  ___| |_ ___  ___| |_(_) ___  _ __   //
    // | | | |/ _ \ __/ _ \/ __| __| |/ _ \| '_ \  //
    // | |_| |  __/ ||  __/ (__| |_| | (_) | | | | //
    // |____/ \___|\__\___|\___|\__|_|\___/|_| |_| //
    //                                             //
    /////////////////////////////////////////////////

    wire s_spike; // serial spike
    wire detection_valid;

    wire [ADDR_W-1:0] ref_period_mem_addra, ref_period_mem_addrb;
    wire ref_period_mem_wea, ref_period_mem_ena, ref_period_mem_enb;
    wire [REF_W-1:0] ref_period_mem_dina, ref_period_mem_doutb;

    detection_ihp # (
        .CHANNELS(CHANNELS),
        .REF_PERIOD(REF_PERIOD),
        .DW(DW)
    )
    detector_i
    (
        clk, rst, threshold_ready,
        r_enhanced_data,
        threshold,
        detect,

        thr_gain,
        ref_period,

        s_spike,
        detection_valid,

        ref_period_mem_addra,
        ref_period_mem_addrb,
        ref_period_mem_dina,
        ref_period_mem_wea,
        ref_period_mem_ena,
        ref_period_mem_enb,
        ref_period_mem_doutb,

        last_channel
    );

    ////////////////////////////////////////////////////
    // Memory 2: THR, NEX_THR and REF_PERIOD in the same word.
    //
    // For each channel (T = cycle in which the channel enters the threshold stage):
    //   T   : one read of the whole word
    //   T+1 : the THR and NEX_THR that were read are used; the new values are ready and
    //         are held in a register
    //   T+2 : the REF_PERIOD that was read is used; the new REF_PERIOD is ready too,
    //         so a single write of the whole word
    //
    // Between T and T+2 there are no other reads, so the memory output stays
    // still on the word read at T.
    ////////////////////////////////////////////////////

    // read: address and strobe of the threshold stage
    assign mem2_addrb = thr_mem_addrb;
    assign mem2_enb   = thr_mem_enb;

    assign {ref_period_mem_doutb, new_threshold_mem_doutb, threshold_mem_doutb} = mem2_doutb;

    // new THR and NEX_THR held until REF_PERIOD is ready too
    reg [THR_W-1:0] threshold_mem_dina_r;
    reg [NEX_W-1:0] new_threshold_mem_dina_r;
    reg mem2_wr;

    always @(posedge clk)
        if (rst)
            mem2_wr <= 0;
        else
            mem2_wr <= thr_mem_wea;

    always @(posedge clk)
        if (thr_mem_wea) begin
            threshold_mem_dina_r     <= threshold_mem_dina;
            new_threshold_mem_dina_r <= new_threshold_mem_dina;
        end

    // single write. If the detection does not write (detect = 0) REF_PERIOD is
    // written back as it was, as in the original where ref_period_mem stayed unchanged.
    assign mem2_addra = ref_period_mem_addra;
    assign mem2_wea   = mem2_wr;
    assign mem2_ena   = mem2_wr;
    assign mem2_dina  = {ref_period_mem_wea ? ref_period_mem_dina : ref_period_mem_doutb,
    new_threshold_mem_dina_r,
    threshold_mem_dina_r};

    ////////////////////////////////////////
    //                _       _           //
    //  ___  ___ _ __(_) __ _| |          //
    // / __|/ _ \ '__| |/ _` | |          //
    // \__ \  __/ |  | | (_| | |          //
    // |___/\___|_|  |_|\__,_|_|          //
    //            ____                    //
    //           |___ \                   //
    //             __) |                  //
    //            / __/                   //
    //           |_____|      _ _      _  //
    //  _ __   __ _ _ __ __ _| | | ___| | //
    // | '_ \ / _` | '__/ _` | | |/ _ \ | //
    // | |_) | (_| | | | (_| | | |  __/ | //
    // | .__/ \__,_|_|  \__,_|_|_|\___|_| //
    // |_|                                //
    //                                    //
    ////////////////////////////////////////

    s2p #(4) s2p_i (clk, rst, detection_valid, s_spike, spike, valid, active_group);

    //  The following function calculates the address width based on specified RAM depth
    function integer clogb2;
        input integer depth;
        for (clogb2=0; depth>0; clogb2=clogb2+1)
            depth = depth >> 1;
    endfunction


endmodule









