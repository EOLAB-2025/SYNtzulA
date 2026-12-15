`default_nettype none

// the network parameters (`INPUT_SPIKE_1, `NEURON_x) are in rtl/define.v

module service_ihp_top #(
        parameter SIM = 1,

        parameter DOUBLE_CLOCK = 0, // if DOUBLE_CLOCK = 0 clk is generated from HFOSC, allowed freq are 48,24,12,6
        parameter DIVR = 4'b0000,
        parameter DIVF = 7'b1010100,
        parameter DIVQ = 3'b110,
        parameter HFOSC = "0b01" // "0b00" = 48 MHz, "0b01" = 24 MHz, "0b10" = 12 MHz, "0b11" = 6 MHz
    )
    (
        input wire  i_clk, i_rst,
        input wire  i_spi_clk, // clock of the SPI: twice the frequency of i_clk, synchronous with it
        output wire [3:0] led,
        input  wire [2:0] buttons,
        output wire o_flash_ss,
        output wire o_flash_sck,
        output wire o_flash_mosi,
        input wire  i_flash_miso,
        output wire o_txd	,
        input wire i_rxd
    );


    //////////////////////////////////////////////////////////////////////////////////
    //   ____  _     _            ____ _     _  __               ____ _____ _   _   //
    //  |  _ \| |   | |      _   / ___| |   | |/ /___           / ___| ____| \ | |  //
    //  | |_) | |   | |     (_) | |   | |   | ' // __|  _____  | |  _|  _| |  \| |  //
    //  |  __/| |___| |___   _  | |___| |___| . \\__ \ |_____| | |_| | |___| |\  |  //
    //  |_|   |_____|_____| (_)  \____|_____|_|\_\___/          \____|_____|_| \_|  //
    //                                                                              //
    //////////////////////////////////////////////////////////////////////////////////

    wire      wb_clk;
    wire      wb_rst;
    wire      spi_clk;
    wire	  rst_gfcm;
    wire      slow_clk;
    wire      gate_general;


    servant_clock_gen #(.SIM(SIM), .DOUBLE_CLOCK(DOUBLE_CLOCK), .DIVR(DIVR), .DIVF(DIVF), .DIVQ(DIVQ), .HFOSC(HFOSC))
    clock_gen(
        .i_clk      (i_clk),
        .i_rst	    (i_rst),
        .o_clk      (spi_clk),
        .o_half_clk (wb_clk),
        .o_slow_clk (slow_clk), // 10 kHz
        .o_rst      (wb_rst),
        .o_rst_gfcm (rst_gfcm),
        .bypass     (1'b0),
        .low_power_mode(1'b1)  //put gate_general if the gating is wanted -- put 1'b1 if the gating is not wanted
    );

    wire timer_clk;
    wire gate_snn;
    wire gate_serv;
    wire rst;

    wire spi_clk_g;
    wire wb_clk_snn;
    wire wb_clk_enc;
    wire wb_clk_serv;

    assign rst = wb_rst;


    `ifdef LOW_POWER
        assign spi_clk_g    = spi_clk;
        assign wb_clk_snn   = wb_clk;
        assign wb_clk_enc   = wb_clk;
        assign wb_clk_serv  = wb_clk;

        /*
        gfcm gfcm_spi( rst_gfcm, spi_clk, 1'b0, gate_spi,  spi_clk_g);
        gfcm gfcm_snn( rst_gfcm, wb_clk,  1'b0, gate_snn,  wb_clk_snn);
        gfcm gfcm_enc( rst_gfcm, wb_clk,  1'b0, gate_enc,  wb_clk_enc);
        gfcm gfcm_serv(rst_gfcm, wb_clk,  1'b0, gate_serv, wb_clk_serv);
        */

    `else
        assign spi_clk_g    = spi_clk;
        assign wb_clk_snn   = wb_clk;
        assign wb_clk_enc   = wb_clk;
        assign wb_clk_serv  = wb_clk;
    `endif

    assign timer_clk = slow_clk;


    service_ihp_chip

    service_ihp_chip(

        //.led(led),
        .buttons(buttons),

        .o_flash_ss(o_flash_ss),
        .o_flash_sck(o_flash_sck),
        .o_flash_mosi(o_flash_mosi),
        .i_flash_miso(i_flash_miso),

        .wb_clk    (i_clk  ),
        .spi_clk   (i_spi_clk),
        .wb_rst    (wb_rst ),
        .timer_clk (timer_clk),

        .o_txd(o_txd),
        .i_rxd(i_rxd)

        //.gate_general(gate_general)
        //.gate_snn       (gate_snn),
        //.gate_serv      (gate_serv),


    );



    //  The following function calculates the address width based on specified RAM depth
    function integer clogb2;
        input integer depth;
        for (clogb2=0; depth>0; clogb2=clogb2+1)
            depth = depth >> 1;
    endfunction

endmodule
