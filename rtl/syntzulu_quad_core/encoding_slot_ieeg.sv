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
// 
//////////////////////////////////////////////////////////////////////////////////


module encoding_slot_ieeg
#(
    parameter CHANNELS = 128,
    parameter ORDER = 2,
    parameter WINDOW = 8192,
    parameter REF_PERIOD = 10,
    parameter DW = 15
)
(
    input clk, rst,
    input en,
    input signed [DW-1:0] data_in,
    input detect,
    
    output [3:0] spike_bin,
    output valid_bin,
    output active_group_out_bin,

    // handshake con l'input buffer
    input  ready,
    output next,

    // ultimo canale attivo = numero di canali - 1, configurabile a runtime (<= CHANNELS-1)
    input [clogb2(CHANNELS-1)-1:0] last_channel,

    // Memoria 1 (single port, esterna): valori del filtro
    output [clogb2(CHANNELS-1)-1:0] mem1_addra,
    output [clogb2(CHANNELS-1)-1:0] mem1_addrb,
    output [2*DW-1:0] mem1_dina,
    output mem1_wea,
    output mem1_ena,
    output mem1_enb,
    input  [2*DW-1:0] mem1_doutb,

    // Memoria 2 (single port, esterna): {REF_PERIOD, NEX_THR, THR}
    output [clogb2(CHANNELS-1)-1:0] mem2_addra,
    output [clogb2(CHANNELS-1)-1:0] mem2_addrb,
    output [2*DW + clogb2(WINDOW-1) + clogb2(REF_PERIOD-1) - 1:0] mem2_dina,
    output mem2_wea,
    output mem2_ena,
    output mem2_enb,
    input  [2*DW + clogb2(WINDOW-1) + clogb2(REF_PERIOD-1) - 1:0] mem2_doutb,

    // alto durante l'ultimo campione della finestra di binning (vedi spike_binning)
    output last_step
    );

 localparam SPIKE  = 4;

//////////////////////////////////////////////
//  ____        _ _                         //
// / ___| _ __ (_) | _____                  //
// \___ \| '_ \| | |/ / _ \                 //
//  ___) | |_) | |   <  __/                 //
// |____/| .__/|_|_|\_\___|                 //
//  ____ |_|   _            _               //
// |  _ \  ___| |_ ___  ___| |_ ___  _ __   //
// | | | |/ _ \ __/ _ \/ __| __/ _ \| '__|  //
// | |_| |  __/ ||  __/ (__| || (_) | |     //
// |____/ \___|\__\___|\___|\__\___/|_|     //
//                                          //
//////////////////////////////////////////////                                        
    
 wire [SPIKE-1:0] spike_sd;
 wire valid_sd;
 wire active_group_sd;

 spike_detector_ihp #(
    .CHANNELS(CHANNELS),
    .ORDER(ORDER),
    .WINDOW(WINDOW),
    .REF_PERIOD(REF_PERIOD),
    .DW(DW)
)
spike_detector_i
(
    clk, rst,
    en,
    data_in,

    spike_sd,
    valid_sd,
    active_group_sd,
    detect,

    ready,
    next,

    mem1_addra,
    mem1_addrb,
    mem1_dina,
    mem1_wea,
    mem1_ena,
    mem1_enb,
    mem1_doutb,

    mem2_addra,
    mem2_addrb,
    mem2_dina,
    mem2_wea,
    mem2_ena,
    mem2_enb,
    mem2_doutb,

    last_channel
    );

/////////////////////////////////////////
//  ____        _ _                    //
// / ___| _ __ (_) | _____             //
// \___ \| '_ \| | |/ / _ \            //
//  ___) | |_) | |   <  __/            //
// |____/| .__/|_|_|\_\___|            //
//       |_|                           //
//  _     _             _              //
// | |__ (_)_ __  _ __ (_)_ __   __ _  //
// | '_ \| | '_ \| '_ \| | '_ \ / _` | //
// | |_) | | | | | | | | | | | | (_| | //
// |_.__/|_|_| |_|_| |_|_|_| |_|\__, | //
//                              |___/  //
/////////////////////////////////////////

spike_binning
#(
    .CHANNELS(CHANNELS),
    .SPIKE(SPIKE)
)
spike_binning_i
    (
    clk, rst,
    valid_sd,
    spike_sd,
    active_group_sd,
    
    spike_bin,
    valid_bin,
    active_group_out_bin,

    last_channel[clogb2(CHANNELS-1)-1:2],    // ultimo gruppo da 4 canali

    last_step
    );

//  The following function calculates the address width based on specified RAM depth
function integer clogb2;
  input integer depth;
    for (clogb2=0; depth>0; clogb2=clogb2+1)
      depth = depth >> 1;
endfunction

endmodule
