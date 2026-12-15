module weights_mem_ihp_dc_v2 #(
        parameter RAM_DEPTH = 4096,
        parameter RAM_WIDTH = 64,
        parameter INIT_FILE = ""
    )
    (
        input [11:0] addra1,
        input [15:0] dina1,
        input ena1,

        input [11:0] addra2,
        input [15:0] dina2,
        input ena2,

        input [11:0] addra3,
        input [15:0] dina3,
        input ena3,

        input [11:0] addra4,
        input [15:0] dina4,
        input ena4,

        input [11:0] addrb,
        input clk,
        input enb,
        input rst,
        input regceb,

        output reg [63:0] doutb
    );

    wire [3:0] sel_waddr;
    reg [11:0] waddr;
    reg [63:0] A_BM;
    reg [63:0] A_DIN;

    assign sel_waddr = {ena4, ena3, ena2, ena1};
    assign enw       = ena4 || ena3 || ena2 || ena1;

    always@(*) begin
        case(sel_waddr)
            4'b0001: begin waddr = addra1; A_BM = 64'h00000000FFFF0000; A_DIN = {32'h00000000, dina1, 16'h0000};     end
            4'b0010: begin waddr = addra2; A_BM = 64'h000000000000FFFF; A_DIN = {48'h000000000000, dina2};           end
            4'b0100: begin waddr = addra3; A_BM = 64'hFFFF000000000000; A_DIN = {dina3, 48'h000000000000};           end
            4'b1000: begin waddr = addra4; A_BM = 64'h0000FFFF00000000; A_DIN = {16'h0000, dina4, 32'h00000000};     end
            4'b0000: begin waddr = 0;      A_BM = 64'hFFFFFFFFFFFFFFFF; A_DIN = 0;                                   end
            default: begin waddr = 0;      A_BM = 64'hFFFFFFFFFFFFFFFF; A_DIN = 0;                                   end
        endcase
    end

    wire [10:0] A_ADDR;
    assign A_ADDR = enw ? waddr : addrb;

    assign A_MEN  = (waddr[11] && enw) || (~enw && addrb[11]);

    wire [63:0] A_DOUT_0, A_DOUT_1, doutb_tmp;

    // The data coming out of the macros belongs to the address of the previous cycle: the macro to
    // take it from must be chosen with the selection of that cycle, not with the current address.
    // Otherwise, when two consecutive reads straddle the boundary between the two macros
    // (word 2047 and word 2048), the first one comes out of the wrong macro.
    reg rd_sel;
    always @(posedge clk) rd_sel <= A_MEN;

    assign doutb_tmp = rd_sel ? A_DOUT_1 : A_DOUT_0;

    always @(posedge clk) begin
        if(rst)
            doutb <= 0;
        else
            doutb <= doutb_tmp;
    end


    RM_IHPSG13_1P_2048x64_c2_bm_bist wmem0_2047(
        .A_CLK(clk),
        .A_MEN(~A_MEN),		//Memory enable, activates memory for read/write.
        .A_WEN(enw),		//Write enable, triggers write operation to memory.
        .A_REN(enb),		//Read enable, triggers read operation from memory.
        .A_ADDR(A_ADDR),
        .A_DIN(A_DIN),
        .A_DLY(1'b0),		//Delay control, possibly for timing adjustments.
        .A_DOUT(A_DOUT_0),
        .A_BM(A_BM),

        .A_BIST_CLK(1'b0),
        .A_BIST_EN(1'b0),
        .A_BIST_MEN(1'b0),
        .A_BIST_WEN(1'b0),
        .A_BIST_REN(1'b0),
        .A_BIST_ADDR(1'b0),
        .A_BIST_DIN(1'b0),
        .A_BIST_BM(1'b0)
    );

    RM_IHPSG13_1P_2048x64_c2_bm_bist wmem2048_4095(
        .A_CLK(clk),
        .A_MEN(A_MEN),		//Memory enable, activates memory for read/write.
        .A_WEN(enw),		//Write enable, triggers write operation to memory.
        .A_REN(enb),		//Read enable, triggers read operation from memory.
        .A_ADDR(A_ADDR),
        .A_DIN(A_DIN),
        .A_DLY(1'b0),		//Delay control, possibly for timing adjustments.
        .A_DOUT(A_DOUT_1),
        .A_BM(A_BM),

        .A_BIST_CLK(1'b0),
        .A_BIST_EN(1'b0),
        .A_BIST_MEN(1'b0),
        .A_BIST_WEN(1'b0),
        .A_BIST_REN(1'b0),
        .A_BIST_ADDR(1'b0),
        .A_BIST_DIN(1'b0),
        .A_BIST_BM(1'b0)
    );


endmodule
