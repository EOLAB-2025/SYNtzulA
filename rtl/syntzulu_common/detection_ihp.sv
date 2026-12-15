`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: Eolab
// Engineer: Gianluca Leone
//
// Create Date: 08.11.2022 11:04:18
// Design Name: SNN-based decoder accelerator
// Module Name: layer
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

module detection_ihp # (
        parameter CHANNELS = 128,
        parameter REF_PERIOD = 16,    // MAXIMUM refractory period in samples: it sizes the counter stored in memory
        parameter DW = 15
    )
    (
        input clk, rst, en,
        input signed [DW-1:0] enhanced_data,
        input signed [DW-1:0] threshold,
        input detect,

        // runtime settings (SD_THR_GAIN and SD_REF_PERIOD registers, see accelerator_if.v).
        // They must be changed only with the encoding stopped.
        //   thr_gain   : a spike needs enhanced_data > thr_gain * threshold (1..15)
        //   ref_period : at most one spike every ref_period samples per channel (1..REF_PERIOD)
        input [3:0] thr_gain,
        input [clogb2(REF_PERIOD)-1:0] ref_period,

        output spike,
        output reg valid,

        // ref_period_mem: memory external to the module
        output [clogb2(CHANNELS-1)-1:0] ref_period_mem_addra,
        output [clogb2(CHANNELS-1)-1:0] ref_period_mem_addrb,
        output [clogb2(REF_PERIOD-1)-1:0] ref_period_mem_dina,
        output ref_period_mem_wea,
        output ref_period_mem_ena,
        output ref_period_mem_enb,
        input  [clogb2(REF_PERIOD-1)-1:0] ref_period_mem_doutb,

        // last active channel = number of channels - 1, configurable at runtime (<= CHANNELS-1)
        input [clogb2(CHANNELS-1)-1:0] last_channel
    );

    ///////////////////////////////////////////
    //      _                            _   //
    //   ___| |__   __ _ _ __  _ __   ___| | //
    //  / __| '_ \ / _` | '_ \| '_ \ / _ \ | //
    // | (__| | | | (_| | | | | | | |  __/ | //
    //  \___|_| |_|\__,_|_| |_|_| |_|\___|_| //
    //                        _              //
    //   ___ ___  _   _ _ __ | |_ ___ _ __   //
    //  / __/ _ \| | | | '_ \| __/ _ \ '__|  //
    // | (_| (_) | |_| | | | | ||  __/ |     //
    //  \___\___/ \__,_|_| |_|\__\___|_|     //
    //                                       //
    ///////////////////////////////////////////

    reg [clogb2(CHANNELS-1)-1:0] channel_cnt, r_channel_cnt;
    always @(posedge clk)
        if (rst) begin
            channel_cnt <= 0;
            r_channel_cnt <= 0;
        end
        else begin
            if(en)
                channel_cnt <= (channel_cnt == last_channel) ? 0 : channel_cnt + 1'b1;
            r_channel_cnt <= channel_cnt;
        end

    ////////////////////////////////////////////////////////////////
    //  ____       __                _                            //
    // |  _ \ ___ / _|_ __ __ _  ___| |_ ___  _ __ _   _          //
    // | |_) / _ \ |_| '__/ _` |/ __| __/ _ \| '__| | | |         //
    // |  _ <  __/  _| | | (_| | (__| || (_) | |  | |_| |         //
    // |_| \_\___|_| |_|  \__,_|\___|\__\___/|_|   \__, |         //
    //                  _           _              |___/          //
    //  _ __   ___ _ __(_) ___   __| |  _ __ ___   ___ _ __ ___   //
    // | '_ \ / _ \ '__| |/ _ \ / _` | | '_ ` _ \ / _ \ '_ ` _ \  //
    // | |_) |  __/ |  | | (_) | (_| | | | | | | |  __/ | | | | | //
    // | .__/ \___|_|  |_|\___/ \__,_| |_| |_| |_|\___|_| |_| |_| //
    // |_|                                                        //
    ////////////////////////////////////////////////////////////////

    wire [clogb2(REF_PERIOD-1)-1:0] ref_time;
    wire [clogb2(REF_PERIOD-1)-1:0] mem_data_in;

    // ref_period_mem: same signals as the original instance, brought out to the ports.
    // Only difference: enb was tied to 1'b1, now it is en.
    assign ref_period_mem_addra = r_channel_cnt;
    assign ref_period_mem_addrb = channel_cnt;
    assign ref_period_mem_dina  = mem_data_in;
    assign ref_period_mem_wea   = valid;
    assign ref_period_mem_ena   = valid;
    assign ref_period_mem_enb   = en;
    assign ref_time             = ref_period_mem_doutb;

    /////////////////////////////////////////////////
    //  ____       _            _   _              //
    // |  _ \  ___| |_ ___  ___| |_(_) ___  _ __   //
    // | | | |/ _ \ __/ _ \/ __| __| |/ _ \| '_ \  //
    // | |_| |  __/ ||  __/ (__| |_| | (_) | | | | //
    // |____/ \___|\__\___|\___|\__|_|\___/|_| |_| //
    //                                             //
    /////////////////////////////////////////////////

    // The threshold is a mean of absolute values, so it is used as an unsigned number, as in
    // the original {threshold, 2'b0} (gain fixed to 4). The comparison is unsigned.
    wire spike_internal;
    wire [DW+4-1:0] threshold_g;
    assign threshold_g = $unsigned(threshold) * thr_gain;
    assign spike_internal = (enhanced_data > threshold_g) && en && detect;

    reg r_spike_internal;
    always @(posedge clk)
        if (rst)
            r_spike_internal <= 0;
        else
            r_spike_internal <= spike_internal;

    assign spike = (ref_time == 0) && r_spike_internal;

    // feeding back the refractory period memory: after a spike the counter goes 1, 2, ...,
    // ref_period-1 and back to 0, so the channel stays silent for ref_period-1 samples.
    // ref_period = 1 disables the refractory period.
    wire [clogb2(REF_PERIOD-1)-1:0] ref_last;
    assign ref_last = ref_period - 1'b1;
    wire [clogb2(REF_PERIOD-1)-1:0] ref_time_updated;
    assign ref_time_updated = ref_time == ref_last ? 0: ref_time + 1'b1;
    assign mem_data_in = r_spike_internal || (ref_time != 0)? ref_time_updated : 0;

    always @(posedge clk)
        if (rst)
            valid <= 0;
        else
            valid <= en & detect;


    //  The following function calculates the address width based on specified RAM depth
    function integer clogb2;
        input integer depth;
        for (clogb2=0; depth>0; clogb2=clogb2+1)
            depth = depth >> 1;
    endfunction

endmodule
