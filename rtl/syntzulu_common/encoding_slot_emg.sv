`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company:
// Engineer:
//
// Create Date: 23.02.2024
// Design Name:
// Module Name: encoding_slot_ieeg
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
//////////////////////////////////////////////////////////////////////////////////


module encoding_slot_emg
    #(
        parameter CHANNELS = 128,
        parameter DW = 8
    )
    (
        input clk, rst,
        input en,
        input signed [DW-1:0] data_in,

        output [3:0] spike_bin,
        output valid_bin,
        output active_group_out_bin,

        // handshake with the input buffer
        input  ready,
        output next,

        // last active channel = number of channels - 1, configurable at runtime (<= CHANNELS-1)
        input [clogb2(CHANNELS-1)-1:0] last_channel,

        // Memory 1 (single port, external): previous sample
        output [clogb2(CHANNELS-1)-1:0] mem1_addra,
        output [clogb2(CHANNELS-1)-1:0] mem1_addrb,
        output [DW-1:0] mem1_dina,
        output mem1_wea,
        output mem1_ena,
        output mem1_enb,
        input  [DW-1:0] mem1_doutb,

        // Memory 2 (single port, external): delta, read only
        output [clogb2(CHANNELS-1)-1:0] mem2_addrb,
        output mem2_enb,
        input  [DW-1:0] mem2_doutb
    );


    //////////////////////////////////////////////////////////////////////////////////
    //   ____       _ _                              _       _       _              //
    //  |  _ \  ___| | |_ __ _   _ __ ___   ___   __| |_   _| | __ _| |_ ___  _ __  //
    //  | | | |/ _ \ | __/ _` | | '_ ` _ \ / _ \ / _` | | | | |/ _` | __/ _ \| '__| //
    //  | |_| |  __/ | || (_| | | | | | | | (_) | (_| | |_| | | (_| | || (_) | |    //
    //  |____/ \___|_|\__\__,_| |_| |_| |_|\___/ \__,_|\__,_|_|\__,_|\__\___/|_|    //
    //                                                                              //
    //////////////////////////////////////////////////////////////////////////////////


    wire [1:0] dm_spike;
    wire pos_spike, neg_spike;
    wire dm_valid;

    delta_modulator_multichannel_ihp #(
        .CHANNELS(CHANNELS),
        .WIDTH(DW)
    )
    delta_modulator_1 (
        .clk(clk),
        .rst(rst),
        .en(en),
        .samples(data_in),
        .pos_spike(pos_spike),
        .neg_spike(neg_spike),
        .valid(dm_valid),

        .ready(ready),
        .next(next),
        .last_channel(last_channel),

        .mem1_addra(mem1_addra),
        .mem1_addrb(mem1_addrb),
        .mem1_dina(mem1_dina),
        .mem1_wea(mem1_wea),
        .mem1_ena(mem1_ena),
        .mem1_enb(mem1_enb),
        .mem1_doutb(mem1_doutb),

        .mem2_addrb(mem2_addrb),
        .mem2_enb(mem2_enb),
        .mem2_doutb(mem2_doutb)
    );

    // 2-to-4 bits
    wire ag1,ag2;
    wire [1:0] s2p_out_1, s2p_out_2;
    s2p #(.P(2)) s2p_1 ( .clk(clk), .rst(rst), .en(dm_valid), .spike_s(pos_spike),.spike_p(s2p_out_1),.valid(valid_bin), .active_group(ag1));
    s2p #(.P(2)) s2p_2 ( .clk(clk), .rst(rst), .en(dm_valid), .spike_s(neg_spike),.spike_p(s2p_out_2),.valid(), .active_group(ag2));
    assign active_group_out_bin = ag1 | ag2;
    assign spike_bin = {s2p_out_1[1],s2p_out_2[1],s2p_out_1[0],s2p_out_2[0]};

    //  The following function calculates the address width based on specified RAM depth
    function integer clogb2;
        input integer depth;
        for (clogb2=0; depth>0; clogb2=clogb2+1)
            depth = depth >> 1;
    endfunction

endmodule

