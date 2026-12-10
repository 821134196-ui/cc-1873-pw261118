//-----------------------------------------------------------------------------
// sched_rr.v
//
// Output scheduler for the three acquisition channels: round-robin
// arbitration onto a single valid/ready stream.
//
//   * Eligibility is purely per-channel: in_active & ~in_empty.  A resetting
//     channel is simply invisible to the arbiter; the grant/acknowledge of a
//     healthy channel is computed only from that channel's own flags, so a
//     reset boundary landing on the same cycle as a healthy delivery still
//     confirms the healthy channel -- and the acknowledge (rd_en) is a
//     per-channel one-hot that can never touch the resetting channel.
//   * FWFT FIFOs make the head of each queue combinationally available, so
//     the stream sustains one item per cycle whenever at least one channel
//     is eligible and out_ready is high.
//-----------------------------------------------------------------------------
`default_nettype none

module sched_rr #(
  parameter DATA_W = 32
) (
  input  wire                clk,
  input  wire                srst,        // synchronous reset, clk domain
  input  wire [2:0]          in_active,   // channel not in reset
  input  wire [2:0]          in_empty,    // channel FIFO empty
  input  wire [3*DATA_W-1:0] in_data,     // FWFT heads, channel i at [i*DATA_W +: DATA_W]
  output reg  [2:0]          rd_en,       // per-channel pop (one-hot, only on fire)
  output reg                 out_valid,
  output reg  [DATA_W-1:0]   out_data,
  output reg  [1:0]          out_ch,      // channel of out_data (observability)
  input  wire                out_ready
);

  // Round-robin base pointer: channel with top priority this cycle.
  reg [1:0] rr_ptr;

  wire [2:0] elig = in_active & ~in_empty;

  // Combinational grant: first eligible channel at/after rr_ptr (mod 3).
  reg [1:0] grant;
  reg       gval;
  always @* begin
    grant = 2'd0;
    gval  = 1'b0;
    case (rr_ptr)
      2'd0: begin
        if      (elig[0]) begin grant = 2'd0; gval = 1'b1; end
        else if (elig[1]) begin grant = 2'd1; gval = 1'b1; end
        else if (elig[2]) begin grant = 2'd2; gval = 1'b1; end
      end
      2'd1: begin
        if      (elig[1]) begin grant = 2'd1; gval = 1'b1; end
        else if (elig[2]) begin grant = 2'd2; gval = 1'b1; end
        else if (elig[0]) begin grant = 2'd0; gval = 1'b1; end
      end
      default: begin
        if      (elig[2]) begin grant = 2'd2; gval = 1'b1; end
        else if (elig[0]) begin grant = 2'd0; gval = 1'b1; end
        else if (elig[1]) begin grant = 2'd1; gval = 1'b1; end
      end
    endcase
  end

  wire fire = gval & out_ready;

  always @* begin
    out_valid = gval;
    out_ch    = grant;
    out_data  = in_data[grant*DATA_W +: DATA_W];
    rd_en     = 3'b000;
    if (fire) rd_en[grant] = 1'b1;
  end

  always @(posedge clk) begin
    if (srst) begin
      rr_ptr <= 2'd0;
    end else if (fire) begin
      rr_ptr <= (grant == 2'd2) ? 2'd0 : grant + 2'd1;
    end
  end

endmodule

`default_nettype wire
