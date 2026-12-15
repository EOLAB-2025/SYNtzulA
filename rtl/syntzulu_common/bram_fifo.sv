`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company:
// Engineer:
//
// Create Date: 03.11.2022 10:58:43
// Design Name:
// Module Name: fifo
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

module bram_fifo#(
        parameter DATA_WIDTH = 25, DEPTH = 256
    )
    (
        input clk, rst,
        input [DATA_WIDTH-1:0] DI,
        input rden, wren,
        output [DATA_WIDTH-1:0] DO,
        // Read from the processor on port B, with the network stopped. clk_rd is the port B clock:
        // on when the network is working or when the processor reads. ext_addr is relative to the
        // first word of the last layer, stored in rd_base when mark_base arrives.
        input clk_rd,
        input ext_ren,
        input [7:0] ext_addr,
        input mark_base
        `ifdef CONFIGURABILITY
                , input clear_counter
        `endif
    );

    reg [clogb2(DEPTH-1)-1:0] rd_cnt;
    reg [clogb2(DEPTH-1)-1:0] wr_cnt;

    always @(posedge clk)
        if(rst)
            rd_cnt <= 0;
    `ifdef CONFIGURABILITY
        else if(clear_counter)
            rd_cnt <= 0;
    `endif
        else if(rden)
            if(rd_cnt < DEPTH-1)
                rd_cnt <= rd_cnt + 1'b1;
            else
                rd_cnt <= 0;

    always @(posedge clk)
        if(rst)
            wr_cnt <= 0;
    `ifdef CONFIGURABILITY
        else if(clear_counter)
            wr_cnt <= 0;
    `endif
        else if(wren)
            if(wr_cnt < DEPTH-1)
                wr_cnt <= wr_cnt + 1'b1;
            else
                wr_cnt <= 0;

    // Neuron state in the 256x32 dual port macro: write on port A, read on
    // port B. The data is stored on 32 bits with sign extension; DATA_WIDTH of them are used
    // (<= 32). DEPTH must be <= 256.
    wire signed [DATA_WIDTH-1:0] di_s;
    wire signed [31:0] di_32;
    wire [31:0] do_32;
    assign di_s  = DI;
    assign di_32 = di_s;
    assign DO    = do_32[DATA_WIDTH-1:0];

    reg [7:0] rd_base;
    always @(posedge clk)
        if (rst)
            rd_base <= 0;
        else if (wren && mark_base)
            rd_base <= wr_cnt;

    // the network has priority on port B
    wire [7:0] rd_addr;
    assign rd_addr = rden ? rd_cnt : rd_base + ext_addr;

    ihp_dualport_256x32 fifo_ram
    (
        .clka(clk),
        .clkb(clk_rd),
        .addra(wr_cnt),
        .dina(di_32),
        .wea(wren),
        .addrb(rd_addr),
        .enb(rden | ext_ren),
        .doutb(do_32)
    );


    ////////////////////////////
    //  _               ____  //
    // | | ___   __ _  |___ \ //
    // | |/ _ \ / _` |   __)  //
    // | | (_) | (_| |  / __/ //
    // |_|\___/ \__, | |_____ //
    //          |___/         //
    ////////////////////////////

    //  The following function calculates the address width based on specified RAM depth
    function integer clogb2;
        input integer depth;
        for (clogb2=0; depth>0; clogb2=clogb2+1)
            depth = depth >> 1;
    endfunction

endmodule

