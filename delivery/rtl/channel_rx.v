//-----------------------------------------------------------------------------
// channel_rx.v
//
// One asynchronous acquisition channel: a FWFT dual-clock FIFO plus an
// independent, fully local reset handshake.
//
// Reset model
// -----------
//   * rst_n   : global asynchronous reset (active low), synchronized into
//               both clock domains internally.
//   * ch_rst  : per-channel asynchronous reset REQUEST (active high level).
//               It is synchronized independently into the write and read
//               domains, so its assertion/deassertion may have any phase
//               with respect to either clock ("mis-phased" reset is fine).
//
//   Sequence on ch_rst:
//     1. Write domain: pointers cleared, wr_ready dropped, writes ignored.
//        When ch_rst is seen deasserted, a "reset done" toggle is flipped.
//     2. Read domain:  pointers cleared and the channel is masked from the
//        scheduler (ch_active = 0) as soon as the request is seen.  The mask
//        is held until the write side's reset-done toggle has crossed back,
//        proving both pointer sets restarted from zero.  Only then does
//        ch_active rise again.
//
//   Consequences:
//     * Samples still stored in this channel's FIFO at reset time are
//       abandoned (loss is confined to THIS channel; nothing else is
//       disturbed).  Stale memory contents are never read back: after reset
//       both pointers restart at zero and only newly written locations are
//       ever presented, so no old-generation sample can be re-delivered.
//     * rd_en is gated by ch_active inside this module as well as in the
//       scheduler, so an acknowledge aimed at a healthy channel can never
//       advance this channel's pending-delivery state while it resets.
//
//   Requirements on the driver of ch_rst:
//     * hold ch_rst high for at least 4 cycles of the slower of
//       (wr_clk, rd_clk);
//     * keep two reset requests on the same channel spaced by at least
//       ~16 cycles of the slower clock (handshake must complete).
//-----------------------------------------------------------------------------
`default_nettype none

module channel_rx #(
  parameter DATA_W = 32,
  parameter ADDR_W = 7
) (
  input  wire              wr_clk,
  input  wire              rd_clk,
  input  wire              rst_n,     // global async reset, active low
  input  wire              ch_rst,    // per-channel reset request, active high
  // write (acquisition) side
  input  wire              wr_valid,
  input  wire [DATA_W-1:0] wr_data,
  output wire              wr_ready,
  // read (scheduler) side
  input  wire              rd_en,     // pop, qualified by scheduler grant
  output wire [DATA_W-1:0] rd_data,   // FWFT head
  output wire              rd_empty,  // raw FIFO empty (read domain)
  output wire              ch_active  // channel in service (read domain)
);

  //--------------------------------------------------------------------------
  // Write-domain reset
  //--------------------------------------------------------------------------
  wire rstn_w;
  wire ch_rst_w;
  cdc_sync #(1) u_rstn_w (.clk(wr_clk), .arst_n(rst_n), .d(1'b1),   .q(rstn_w));
  cdc_sync #(1) u_crst_w (.clk(wr_clk), .arst_n(rst_n), .d(ch_rst), .q(ch_rst_w));

  wire wr_in_reset = ~rstn_w | ch_rst_w;

  // Flip a toggle each time a per-channel reset has completed in this domain.
  reg did_rst;
  reg done_tgl;
  always @(posedge wr_clk or negedge rst_n) begin
    if (!rst_n) begin
      did_rst  <= 1'b0;
      done_tgl <= 1'b0;
    end else if (!rstn_w) begin
      did_rst  <= 1'b0;
      done_tgl <= 1'b0;
    end else if (ch_rst_w) begin
      did_rst <= 1'b1;
    end else if (did_rst) begin
      did_rst  <= 1'b0;
      done_tgl <= ~done_tgl;
    end
  end

  //--------------------------------------------------------------------------
  // Read-domain reset and reset-done handshake
  //--------------------------------------------------------------------------
  wire rstn_r;
  wire ch_rst_r;
  wire tgl_r;
  cdc_sync #(1) u_rstn_r (.clk(rd_clk), .arst_n(rst_n), .d(1'b1),     .q(rstn_r));
  cdc_sync #(1) u_crst_r (.clk(rd_clk), .arst_n(rst_n), .d(ch_rst),   .q(ch_rst_r));
  cdc_sync #(1) u_tgl_r  (.clk(rd_clk), .arst_n(rst_n), .d(done_tgl), .q(tgl_r));

  // waiting: a reset was seen locally; hold the channel masked until the
  // write side's done-toggle proves the far end restarted its pointers.
  reg waiting;
  reg seen_tgl;
  always @(posedge rd_clk or negedge rst_n) begin
    if (!rst_n) begin
      waiting  <= 1'b0;
      seen_tgl <= 1'b0;
    end else if (!rstn_r) begin
      waiting  <= 1'b0;
      seen_tgl <= 1'b0;
    end else if (ch_rst_r) begin
      waiting  <= 1'b1;
      seen_tgl <= tgl_r;
    end else if (waiting && (tgl_r != seen_tgl)) begin
      waiting <= 1'b0;
    end
  end

  wire rd_in_reset = ~rstn_r | ch_rst_r;

  assign ch_active = rstn_r & ~ch_rst_r & ~waiting;

  //--------------------------------------------------------------------------
  // FIFO
  //--------------------------------------------------------------------------
  wire wr_full;
  wire fifo_empty;

  assign wr_ready = ~wr_in_reset & ~wr_full;

  // Belt and suspenders: even if the scheduler ever asserted rd_en for this
  // channel out of turn, a resetting/inactive channel must not advance its
  // pending-delivery state.
  wire fifo_rd_en = rd_en & ch_active;

  assign rd_empty = fifo_empty;

  async_fifo_fwft #(DATA_W, ADDR_W) u_fifo (
    .wr_clk  (wr_clk),
    .wr_rst  (wr_in_reset),
    .wr_en   (wr_valid & ~wr_in_reset),
    .wr_data (wr_data),
    .wr_full (wr_full),
    .rd_clk  (rd_clk),
    .rd_rst  (rd_in_reset),
    .rd_en   (fifo_rd_en),
    .rd_data (rd_data),
    .rd_empty(fifo_empty)
  );

endmodule

`default_nettype wire
