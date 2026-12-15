module weights_mem_ihp_qc_v4 #(
        parameter RAM_DEPTH = 4096,
        parameter RAM_WIDTH = 32,
        parameter INIT_FILE = ""
    )
    (
        input [11:0] addra,
        input [15:0] dina,
        input ena1,
        input ena2,
        input ena3,
        input ena4,

        input [11:0] addrb,
        input clk,
        input enb,
        input rst,
        input regceb,

        output reg [127:0] doutb
    );

    //wire [31:0] doutb_tmp;
    wire A_MEN;
    wire A_WEN;
    wire A_REN;
    wire [9:0] A_ADDR;
    reg  [63:0] A_BM;
    reg  [63:0] A_DIN;


    always@(*) begin
        casex({ena1, ena2, ena3, ena4})
            4'b1000: begin A_BM = 64'hFFFF000000000000; A_DIN = { dina, {48{1'bx}} };             end
            4'b0100: begin A_BM = 64'h0000FFFF00000000; A_DIN = { {16{1'bx}}, dina, {32{1'bx}} }; end
            4'b0010: begin A_BM = 64'h00000000FFFF0000; A_DIN = { {32{1'bx}}, dina, {16{1'bx}} }; end
            4'b0001: begin A_BM = 64'h000000000000FFFF; A_DIN = { {48{1'bx}}, dina };             end
            default: begin A_BM = 64'h0000000000000000; A_DIN = {64{1'bx}} ;                      end
        endcase
    end

    assign A_ADDR = wen ? addra : addrb;

    assign wen    = (ena1 || ena2 || ena3 || ena4 );

    assign A_WEN_0  = ~addra[11] && ~addra[10] && wen;
    assign A_WEN_1  = ~addra[11] &&  addra[10] && wen;
    assign A_WEN_2  =  addra[11] && ~addra[10] && wen;
    assign A_WEN_3  =  addra[11] &&  addra[10] && wen;

    assign A_REN_0 =  ~addrb[10];
    assign A_REN_1 =   addrb[10];

    assign A_MEN_0 =   A_WEN_0 || A_REN_0;
    assign A_MEN_1 =   A_WEN_1 || A_REN_1;
    assign A_MEN_2 =   A_WEN_2 || A_REN_0;
    assign A_MEN_3 =   A_WEN_3 || A_REN_1;

    wire [63:0] A_DOUT_0, A_DOUT_1, A_DOUT_2, A_DOUT_3;
    wire [127:0] A_DOUT;



    RM_IHPSG13_1P_1024x64_c2_bm_bist mem12_0_1024(
        .A_CLK(clk),
        .A_MEN(A_MEN_0),		//Memory enable, activates memory for read/write.
        .A_WEN(A_WEN_0),		//Write enable, triggers write operation to memory.
        .A_REN(A_REN_0),		//Read enable, triggers read operation from memory.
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


    RM_IHPSG13_1P_1024x64_c2_bm_bist mem12_1024_2048(
        .A_CLK(clk),
        .A_MEN(A_MEN_1),		//Memory enable, activates memory for read/write.
        .A_WEN(A_WEN_1),		//Write enable, triggers write operation to memory.
        .A_REN(A_REN_1),		//Read enable, triggers read operation from memory.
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

    RM_IHPSG13_1P_1024x64_c2_bm_bist mem34_0_1024(
        .A_CLK(clk),
        .A_MEN(A_MEN_2),		//Memory enable, activates memory for read/write.
        .A_WEN(A_WEN_2),		//Write enable, triggers write operation to memory.
        .A_REN(A_REN_0),		//Read enable, triggers read operation from memory.
        .A_ADDR(A_ADDR),
        .A_DIN(A_DIN),
        .A_DLY(1'b0),		//Delay control, possibly for timing adjustments.
        .A_DOUT(A_DOUT_2),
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

    RM_IHPSG13_1P_1024x64_c2_bm_bist mem34_1024_2048(
        .A_CLK(clk),
        .A_MEN(A_MEN_3),		//Memory enable, activates memory for read/write.
        .A_WEN(A_WEN_3),		//Write enable, triggers write operation to memory.
        .A_REN(A_REN_1),		//Read enable, triggers read operation from memory.
        .A_ADDR(A_ADDR),
        .A_DIN(A_DIN),
        .A_DLY(1'b0),		//Delay control, possibly for timing adjustments.
        .A_DOUT(A_DOUT_3),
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


    // same fix as the dual core wrapper: the pair of macros to take the data from is
    // the one read in the previous cycle (boundary at word 1024)
    reg rd_sel;
    always @(posedge clk) rd_sel <= A_REN_0;

    assign A_DOUT = rd_sel ? {A_DOUT_0, A_DOUT_2} : {A_DOUT_1, A_DOUT_3};


    always@(posedge clk) begin
        if(rst)
            doutb <= 0;
        else
            doutb <= A_DOUT;
    end



endmodule
