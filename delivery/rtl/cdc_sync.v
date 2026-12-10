//-----------------------------------------------------------------------------
// cdc_sync.v
//
// 2-flop synchronizer for clock-domain crossing of single bits or Gray-coded
// buses.  Asynchronous clear (active low); deassertion of arst_n is naturally
// synchronized by the two-flop chain.
//
// For multi-bit use, only Gray-coded (one-bit-change) values may be passed.
//-----------------------------------------------------------------------------
`default_nettype none

module cdc_sync #(
  parameter WIDTH = 1
) (
  input  wire             clk,
  input  wire             arst_n,   // asynchronous clear, active low
  input  wire [WIDTH-1:0] d,
  output wire [WIDTH-1:0] q
);

  reg [WIDTH-1:0] s1;
  reg [WIDTH-1:0] s2;

  always @(posedge clk or negedge arst_n) begin
    if (!arst_n) begin
      s1 <= {WIDTH{1'b0}};
      s2 <= {WIDTH{1'b0}};
    end else begin
      s1 <= d;
      s2 <= s1;
    end
  end

  assign q = s2;

endmodule

`default_nettype wire
