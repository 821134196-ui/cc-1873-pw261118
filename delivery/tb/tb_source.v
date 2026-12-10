//-----------------------------------------------------------------------------
// tb_source.v  (testbench only, not for synthesis)
//
// Programmable sample source for one acquisition channel.  Runs on its own
// clock, offers one sample per cycle whenever enabled (valid/ready), and
// tags every sample as {channel, generation, sequence}:
//
//   [31:30] channel tag   [29:22] generation   [21:0] sequence number
//
// The sequence number increments on every ACCEPTED sample (valid & ready)
// and keeps counting across resets.  The generation increments once per
// reset of this channel, so post-reset samples are distinguishable from
// pre-reset ("old generation") ones.
//-----------------------------------------------------------------------------
`default_nettype none

module tb_source #(
  parameter [1:0] CH = 2'd0
) (
  input  wire        clk,
  input  wire        rst_n,
  input  wire        ch_rst,    // per-channel reset request (same as DUT sees)
  input  wire        enable,    // offer samples when high
  input  wire        ready,     // DUT wr_ready
  output reg         valid,
  output reg  [31:0] data
);

  reg [21:0] seq;
  reg [7:0]  gen_v;
  reg        ch_rst_d;

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      seq      <= 22'd0;
      gen_v    <= 8'd0;
      ch_rst_d <= 1'b0;
      valid    <= 1'b0;
      data     <= {CH, 8'd0, 22'd0};
    end else begin
      ch_rst_d <= ch_rst;
      valid    <= enable;
      if (ch_rst & ~ch_rst_d) begin
        // Reset boundary: bump the generation, re-tag the pending sample.
        gen_v <= gen_v + 8'd1;
        data  <= {CH, gen_v + 8'd1, seq};
      end else if (valid & ready) begin
        seq  <= seq + 22'd1;
        data <= {CH, gen_v, seq + 22'd1};
      end
    end
  end

endmodule

`default_nettype wire
