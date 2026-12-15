`default_nettype none
module servant_slow_timer_new
    #(
        parameter WIDTH = 16,
        parameter RESET_STRATEGY = "",
        parameter DIVIDER = 0
    )

    (
        input wire 	     i_clk, slow_clk,
        input wire 	     i_rst,
        output reg 	     o_irq,
        output reg 	     o_tick,   // toggles once per timer period: wake-up event for clock_gating
        input wire [31:0]    i_wb_dat,
        input wire 	     i_wb_we,
        input wire 	     i_wb_cyc,
        output reg [31:0]    o_wb_rdt
    );

    localparam HIGH = WIDTH-1-DIVIDER;

    reg [WIDTH-1:0]   mtime;
    reg [HIGH:0]      mtimecmp;

    wire [HIGH:0]     mtimeslice = mtime[WIDTH-1:DIVIDER];

    always @(mtimeslice) begin
        o_wb_rdt = 32'd0;
        o_wb_rdt[HIGH:0] = mtimeslice;
    end

    always @(posedge i_clk) begin
        if (RESET_STRATEGY != "NONE")
            if (i_rst) begin
                mtimecmp <= 0;
            end
        if (i_wb_cyc & i_wb_we) begin
            mtimecmp <= i_wb_dat[HIGH:0];
        end

    end

    // The period is mtimecmp cycles of slow_clk: mtime counts from 0 to mtimecmp-1 and wrap is
    // high in the last cycle. With mtimecmp = 1 (or 0) wrap is always high: one period per cycle.
    wire wrap;
    assign wrap = (mtimeslice + 1'b1 >= mtimecmp);

    wire wr_en;
    assign wr_en = i_wb_cyc & i_wb_we;

    always @(posedge slow_clk, posedge wr_en, posedge i_rst) begin
        if (RESET_STRATEGY != "NONE")
            if (wr_en)
                mtime <= 0;
            else if (i_rst)
                mtime <= 0;
            else if (wrap)
                mtime <= 0;
            else
                mtime <= mtime + 'd1;
    end

    // Level for the processor: high for one slow clock cycle per period. With a compare value
    // of 1 (or 0) it stays high: the processor takes the interrupt anyway, when mret enables
    // the interrupts again; the wake-up of the clocks uses o_tick, not this level.
    always @(posedge slow_clk)
        o_irq <= wrap;

    // One toggle per period, at the same edge at which o_irq rises. A toggle is seen by the
    // synchronizer of clock_gating also when the period is a single slow clock cycle.
    always @(posedge slow_clk, posedge i_rst)
        if (i_rst)
            o_tick <= 1'b0;
        else if (wrap)
            o_tick <= ~o_tick;

endmodule












