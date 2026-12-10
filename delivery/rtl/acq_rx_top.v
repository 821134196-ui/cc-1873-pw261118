//-----------------------------------------------------------------------------
// acq_rx_top.v
//
// Three-channel asynchronous acquisition receiver and output scheduler.
//
//   * Each channel has its own write clock and its own independent reset
//     request; resetting one channel never disturbs the other two.
//   * Accepted samples of a healthy channel are delivered strictly in
//     channel order; sample loss is confined to the channel actually reset.
//   * Total buffering: 3 x 2**ADDR_W = 384 samples (ADDR_W = 7).
//   * Output: one valid/ready stream in the clk_s domain, one item per cycle
//     whenever any eligible channel has data and out_ready is high.
//
// Sample payload format (opaque to the DUT, defined by the testbench):
//   [31:30] channel tag   [29:22] generation   [21:0] sequence number
//-----------------------------------------------------------------------------
`default_nettype none

module acq_rx_top #(
  parameter DATA_W = 32,
  parameter ADDR_W = 7               // 128 entries per channel, 384 total
) (
  input  wire                clk_s,       // scheduler / output clock
  input  wire                rst_n,       // global async reset, active low
  input  wire [2:0]          ch_rst,      // per-channel reset requests, active high
  // acquisition side: channel i uses wr_clk[i]
  input  wire [2:0]          wr_clk,
  input  wire [2:0]          wr_valid,
  input  wire [3*DATA_W-1:0] wr_data,     // channel i at [i*DATA_W +: DATA_W]
  output wire [2:0]          wr_ready,
  // status
  output wire [2:0]          ch_active,   // channel in service (clk_s domain)
  // output stream (clk_s domain)
  output wire                out_valid,
  output wire [DATA_W-1:0]   out_data,
  output wire [1:0]          out_ch,
  input  wire                out_ready
);

  // Global reset synchronized into the scheduler domain.
  wire srst_n;
  cdc_sync #(1) u_rstn_s (
    .clk    (clk_s),
    .arst_n (rst_n),
    .d      (1'b1),
    .q      (srst_n)
  );
  wire srst = ~srst_n;

  wire [2:0]          rd_empty;
  wire [2:0]          active;
  wire [3*DATA_W-1:0] rd_data;
  wire [2:0]          rd_en;

  genvar i;
  generate
    for (i = 0; i < 3; i = i + 1) begin : g_ch
      channel_rx #(DATA_W, ADDR_W) u_ch (
        .wr_clk   (wr_clk[i]),
        .rd_clk   (clk_s),
        .rst_n    (rst_n),
        .ch_rst   (ch_rst[i]),
        .wr_valid (wr_valid[i]),
        .wr_data  (wr_data[i*DATA_W +: DATA_W]),
        .wr_ready (wr_ready[i]),
        .rd_en    (rd_en[i]),
        .rd_data  (rd_data[i*DATA_W +: DATA_W]),
        .rd_empty (rd_empty[i]),
        .ch_active(active[i])
      );
    end
  endgenerate

  assign ch_active = active;

  sched_rr #(DATA_W) u_sched (
    .clk       (clk_s),
    .srst      (srst),
    .in_active (active),
    .in_empty  (rd_empty),
    .in_data   (rd_data),
    .rd_en     (rd_en),
    .out_valid (out_valid),
    .out_data  (out_data),
    .out_ch    (out_ch),
    .out_ready (out_ready)
  );

endmodule

`default_nettype wire
