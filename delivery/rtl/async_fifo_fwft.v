//-----------------------------------------------------------------------------
// async_fifo_fwft.v
//
// Dual-clock FIFO, Gray-coded pointers, first-word-fall-through read side.
//
//   * Depth = 2**ADDR_W entries of DATA_W bits.
//   * wr_rst / rd_rst are synchronous to their own clock domains (the parent
//     module generates them with proper synchronization).  While a side is in
//     reset its pointers are held at zero.
//   * rd_data is combinationally valid whenever rd_empty == 0 (FWFT), so the
//     read side can sustain one item per clock with zero bubbles.
//   * Storage is a synchronously-written / asynchronously-read memory
//     (infers distributed RAM on FPGA, a generic $mem on Yosys; no latches).
//-----------------------------------------------------------------------------
`default_nettype none

module async_fifo_fwft #(
  parameter DATA_W = 32,
  parameter ADDR_W = 7               // 128 entries
) (
  // write domain
  input  wire              wr_clk,
  input  wire              wr_rst,   // synchronous to wr_clk, active high
  input  wire              wr_en,
  input  wire [DATA_W-1:0] wr_data,
  output wire              wr_full,
  // read domain
  input  wire              rd_clk,
  input  wire              rd_rst,   // synchronous to rd_clk, active high
  input  wire              rd_en,
  output wire [DATA_W-1:0] rd_data,
  output wire              rd_empty
);

  localparam DEPTH = (1 << ADDR_W);

  reg [DATA_W-1:0] mem [0:DEPTH-1];

  reg  [ADDR_W:0] wr_bin;
  reg  [ADDR_W:0] wr_gray;
  reg  [ADDR_W:0] rd_bin;
  reg  [ADDR_W:0] rd_gray;
  wire [ADDR_W:0] rd_gray_w;   // read pointer synchronized into write domain
  wire [ADDR_W:0] wr_gray_r;   // write pointer synchronized into read domain

  function [ADDR_W:0] b2g;
    input [ADDR_W:0] b;
    b2g = (b >> 1) ^ b;
  endfunction

  // Pointer synchronizers.  The local reset also clears the synchronized
  // copy of the remote pointer so full/empty restart from a clean state.
  cdc_sync #(ADDR_W+1) u_sync_rdptr (
    .clk    (wr_clk),
    .arst_n (~wr_rst),
    .d      (rd_gray),
    .q      (rd_gray_w)
  );

  cdc_sync #(ADDR_W+1) u_sync_wrptr (
    .clk    (rd_clk),
    .arst_n (~rd_rst),
    .d      (wr_gray),
    .q      (wr_gray_r)
  );

  wire wr_fire = wr_en & ~wr_full;
  wire rd_fire = rd_en & ~rd_empty;

  // Full: next write pointer catches the (inverted-MSB) synced read pointer.
  assign wr_full  = (b2g(wr_bin + 1'b1) ==
                     {~rd_gray_w[ADDR_W:ADDR_W-1], rd_gray_w[ADDR_W-2:0]});
  // Empty: pointers equal.
  assign rd_empty = (rd_gray == wr_gray_r);

  // FWFT head of queue.
  assign rd_data  = mem[rd_bin[ADDR_W-1:0]];

  always @(posedge wr_clk) begin
    if (wr_rst) begin
      wr_bin  <= {(ADDR_W+1){1'b0}};
      wr_gray <= {(ADDR_W+1){1'b0}};
    end else if (wr_fire) begin
      mem[wr_bin[ADDR_W-1:0]] <= wr_data;
      wr_bin                  <= wr_bin + 1'b1;
      wr_gray                 <= b2g(wr_bin + 1'b1);
    end
  end

  always @(posedge rd_clk) begin
    if (rd_rst) begin
      rd_bin  <= {(ADDR_W+1){1'b0}};
      rd_gray <= {(ADDR_W+1){1'b0}};
    end else if (rd_fire) begin
      rd_bin  <= rd_bin + 1'b1;
      rd_gray <= b2g(rd_bin + 1'b1);
    end
  end

endmodule

`default_nettype wire
