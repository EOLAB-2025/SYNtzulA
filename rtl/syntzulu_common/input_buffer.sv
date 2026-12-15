`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company:
//
// Create Date: 26.01.2024 15:32
// Design Name:
// Module Name: input_buffer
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


module input_buffer
    #(

        parameter CHANNELS = 128      // maximum number of channels (at 16 bits: one word per channel)
    )
    (
        input clk, rst,
        input en,
        input signed [15:0] data_in,

        output reg valid,
        output signed [15:0] data_out,

        input external_access_en,
        input [clogb2(CHANNELS-1)-1:0] external_addr,
        output signed [15:0] external_data_out,
        input external_access_wren,
        input signed [15:0] external_data_in,

        input enb_debug,

        // handshake with the encoding:
        //   ready = the buffer is full and still has samples to deliver
        //   next  = request for a sample; the sample comes out in the next
        //           cycle, with valid high for one cycle
        // With next tied to 1 the behavior is the original one (burst).
        output ready,
        input next,

        // last active channel = number of channels - 1, configurable at runtime (<= CHANNELS-1)
        input [clogb2(CHANNELS-1)-1:0] last_channel,

        // sample width, chosen at runtime (it must be changed only with the buffer empty):
        //   0 = 8 bits : each 16-bit word contains two channels (delta modulation)
        //   1 = 16 bits: each word contains one channel (spike detection)
        input wide
    );

    localparam CHANNELS_INT = CHANNELS;   // buffer words: one per channel in the 16-bit case

    reg [clogb2(CHANNELS_INT-1)-1:0] pointer;

    // last word of the buffer in use (at 8 bits each word contains two channels)
    wire [clogb2(CHANNELS_INT-1)-1:0] last_word;
    assign last_word = wide ? last_channel : (last_channel >> 1);
    reg read_flag;

    // at 8 bits it selects which of the two channels of the word comes out; at 16 bits it stays at 1,
    // so the pointer advances by one word for each delivered sample
    reg byte_sel;
    always @(posedge clk)
        if (rst || wide)
            byte_sel <= 0;
        else if (read_flag && next)
            byte_sel <= ~byte_sel;

    wire slow_stream_out;
    assign slow_stream_out = wide ? 1'b1 : byte_sel;

    wire [15:0] data_in_mux;
    assign data_in_mux = external_access_wren ? external_data_in : data_in;

    wire wr_en;
    assign wr_en = en | external_access_wren;

    wire [15:0] mem_out;

    ihp_single_port_256x48 #(
        .RAM_WIDTH(16),
        .RAM_DEPTH(CHANNELS_INT),
        .RAM_PERFORMANCE("LOW_LATENCY"),
        .INIT_FILE("")
    )
    buffer (
        .addra(adr),
        .addrb(adr),
        .dina(data_in_mux),
        .clk(clk),
        .wea(wr_en),
        .ena(wr_en),
        .enb(enb_debug),
        .rst(rst),
        .regceb(1'b1),
        .doutb(mem_out)
    );

    wire [clogb2(CHANNELS_INT-1)-1:0] adr;
    assign adr = external_access_en | external_access_wren ? external_addr : pointer;

    always @(posedge clk)
        if(rst)
            pointer <= 0;
        else if(wr_en)
            if(pointer != last_word)
                pointer <= pointer + 1'b1;
            else
                pointer <= 0;
            else if(read_flag && slow_stream_out && next)// if !wr_en
                if(pointer != last_word)
                    pointer <= pointer + 1'b1;
                else
                    pointer <= 0;

    always @(posedge clk)
        if(rst)
            read_flag <= 1'b0;
        else if(wr_en && pointer == last_word)
            read_flag <= 1'b1;
        else if(read_flag && slow_stream_out && pointer == last_word && next)
            read_flag <= 1'b0;

    always @(posedge clk)
        if(rst)
            valid <= 0;
        else
            valid <= read_flag && next;

    assign ready = read_flag;

    // at 8 bits the channel comes out sign-extended to 16 bits
    wire [7:0] byte_out;
    assign byte_out = slow_stream_out ? mem_out[15:8] : mem_out[7:0];
    assign data_out = wide ? mem_out : {{8{byte_out[7]}}, byte_out};

    assign external_data_out = mem_out;

    //  The following function calculates the address width based on specified RAM depth
    function integer clogb2;
        input integer depth;
        for (clogb2=0; depth>0; clogb2=clogb2+1)
            depth = depth >> 1;
    endfunction

endmodule
