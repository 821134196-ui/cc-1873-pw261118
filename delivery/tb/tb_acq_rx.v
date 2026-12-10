//-----------------------------------------------------------------------------
// tb_acq_rx.v  (testbench only, not for synthesis)
//
// Self-checking testbench for acq_rx_top.
//
//   * Three acquisition channels on three independent, phase-offset clocks
//     (7 ns / 11 ns / 5 ns) plus a 10 ns scheduler clock.
//   * Sources tag every sample {channel, generation, sequence}; the
//     testbench records every ACCEPTED sample (valid & ready on the DUT
//     pins) and checks everything the DUT delivers against that record:
//       - healthy channels: exact in-order delivery, zero loss, zero
//         duplication, zero reordering;
//       - reset channel:    one contiguous block of old-generation samples
//                           may be dropped (size bounded by FIFO depth +
//                           pipeline); nothing else may be lost, and no
//                           old-generation sample may appear after the
//                           channel recovers;
//       - any delivery from an inactive (resetting) channel is an error;
//       - per-channel backlog never exceeds 128, total never exceeds 384.
//   * Throughput: on every clk_s cycle where both healthy channels carry a
//     backlog and out_ready is high, out_valid must be high (one item per
//     cycle) -- including throughout the other channel's reset episode and
//     on its recovery cycle.
//   * Scenarios (marked by `scen` for waveform review):
//       1 free run / fill, 2 short backpressure, 3 all-FIFOs-full,
//       4 mis-phased reset of a FULL channel 2, 5 recovery,
//       6 second mis-phased reset of channel 2 (handshake re-arm),
//       7 extra backpressure, 8 drain, 9 done.
//-----------------------------------------------------------------------------
`timescale 1ns/1ps
`default_nettype none

module tb_acq_rx;

  localparam         DATA_W     = 32;
  localparam integer MAXACC     = 8192;   // accepted-sample record per channel
  localparam integer MARGIN     = 8;      // backlog margin for throughput qual
  localparam integer FIFO_DEPTH = 128;    // per channel; 3*128 = 384 total
  localparam integer DROP_MAX   = FIFO_DEPTH + 8;

  //--------------------------------------------------------------------------
  // Clocks: four independent domains, arbitrary phases
  //--------------------------------------------------------------------------
  reg clk_s;
  reg wr_clk0, wr_clk1, wr_clk2;
  initial begin clk_s   = 1'b0;        forever #5.0 clk_s   = ~clk_s;   end // 100 MHz
  initial begin wr_clk0 = 1'b0; #1.3;  forever #3.5 wr_clk0 = ~wr_clk0; end // ~143 MHz
  initial begin wr_clk1 = 1'b0; #2.1;  forever #5.5 wr_clk1 = ~wr_clk1; end // ~91 MHz
  initial begin wr_clk2 = 1'b0; #0.7;  forever #2.5 wr_clk2 = ~wr_clk2; end // 200 MHz

  //--------------------------------------------------------------------------
  // DUT signals
  //--------------------------------------------------------------------------
  reg         rst_n;
  reg  [2:0]  ch_rst;
  wire [2:0]  wr_clk   = {wr_clk2, wr_clk1, wr_clk0};
  wire [2:0]  wr_valid;
  wire [95:0] wr_data;
  wire [2:0]  wr_ready;
  wire [2:0]  ch_active;
  wire        out_valid;
  wire [31:0] out_data;
  wire [1:0]  out_ch;
  reg         out_ready;
  reg         src_enable;
  reg  [7:0]  scen;          // scenario marker for waveform review

  acq_rx_top #(.DATA_W(DATA_W), .ADDR_W(7)) dut (
    .clk_s     (clk_s),
    .rst_n     (rst_n),
    .ch_rst    (ch_rst),
    .wr_clk    (wr_clk),
    .wr_valid  (wr_valid),
    .wr_data   (wr_data),
    .wr_ready  (wr_ready),
    .ch_active (ch_active),
    .out_valid (out_valid),
    .out_data  (out_data),
    .out_ch    (out_ch),
    .out_ready (out_ready)
  );

  tb_source #(.CH(2'd0)) src0 (
    .clk(wr_clk0), .rst_n(rst_n), .ch_rst(ch_rst[0]), .enable(src_enable),
    .ready(wr_ready[0]), .valid(wr_valid[0]), .data(wr_data[31:0])
  );
  tb_source #(.CH(2'd1)) src1 (
    .clk(wr_clk1), .rst_n(rst_n), .ch_rst(ch_rst[1]), .enable(src_enable),
    .ready(wr_ready[1]), .valid(wr_valid[1]), .data(wr_data[63:32])
  );
  tb_source #(.CH(2'd2)) src2 (
    .clk(wr_clk2), .rst_n(rst_n), .ch_rst(ch_rst[2]), .enable(src_enable),
    .ready(wr_ready[2]), .valid(wr_valid[2]), .data(wr_data[95:64])
  );

  //--------------------------------------------------------------------------
  // Record of accepted samples (observed on the DUT pins, per write clock)
  //--------------------------------------------------------------------------
  reg [31:0] acc_mem [0:3*MAXACC-1];
  integer acc_cnt [0:2];

  always @(posedge wr_clk0)
    if (rst_n && wr_valid[0] && wr_ready[0]) begin
      acc_mem[0*MAXACC + acc_cnt[0]] <= wr_data[31:0];
      acc_cnt[0]                     <= acc_cnt[0] + 1;
    end
  always @(posedge wr_clk1)
    if (rst_n && wr_valid[1] && wr_ready[1]) begin
      acc_mem[1*MAXACC + acc_cnt[1]] <= wr_data[63:32];
      acc_cnt[1]                     <= acc_cnt[1] + 1;
    end
  always @(posedge wr_clk2)
    if (rst_n && wr_valid[2] && wr_ready[2]) begin
      acc_mem[2*MAXACC + acc_cnt[2]] <= wr_data[95:64];
      acc_cnt[2]                     <= acc_cnt[2] + 1;
    end

  //--------------------------------------------------------------------------
  // Checker state
  //--------------------------------------------------------------------------
  integer del_cnt     [0:2];
  integer dropped_cnt [0:2];
  integer fire_cnt    [0:2];
  reg [7:0] last_gen  [0:2];
  reg [2:0] skip_pend;    // reset episode pending resolution, per channel
  reg [2:0] inact_seen;   // channel observed inactive during its episode
  integer errors;
  integer qual_cycles, qual_fires, tp_fails;
  reg all_full_seen, recov_pending, recov_checked;
  reg ch_active2_d;

  task error;
    input [8*120-1:0] msg;
    begin
      errors = errors + 1;
      $display("[%0t] ERROR: %0s", $time, msg);
    end
  endtask

  // Check one delivered sample against the accepted record.
  task check_delivery;
    input [31:0] p;
    integer c, k, j, skipped;
    reg found, may_skip;
    begin
      c = p[31:30];
      if (c > 2) begin
        error("payload channel tag out of range");
      end else begin
        if (out_ch !== c[1:0])
          error("out_ch does not match payload channel tag");
        if (!ch_active[c])
          error("sample delivered from a channel that is in reset");
        if (p[29:22] < last_gen[c])
          error("old-generation sample re-delivered after recovery");
        last_gen[c] = p[29:22];
        fire_cnt[c] = fire_cnt[c] + 1;

        // A reset episode may only be "resolved" (by a bounded drop or by
        // proving nothing was dropped) after the channel went inactive and
        // came back.  Before that, deliveries must match exactly.
        may_skip = skip_pend[c] & inact_seen[c] & ch_active[c];

        if (p === acc_mem[c*MAXACC + del_cnt[c]]) begin
          del_cnt[c] = del_cnt[c] + 1;
          if (may_skip) begin
            skip_pend[c]  = 1'b0;
            inact_seen[c] = 1'b0;
            $display("[%0t] INFO: ch%0d reset invalidated 0 samples", $time, c);
          end
        end else if (!may_skip) begin
          error("healthy-channel order/loss violation");
          $display("        ch%0d: expected %08x, got %08x (del_idx %0d)",
                   c, acc_mem[c*MAXACC + del_cnt[c]], p, del_cnt[c]);
        end else begin
          // Locate the delivered sample ahead in the accepted record; the
          // skipped entries are exactly the reset-invalidated block.
          k = del_cnt[c]; found = 1'b0;
          while ((k < acc_cnt[c]) && !found) begin
            if (acc_mem[c*MAXACC + k] === p) found = 1'b1;
            else k = k + 1;
          end
          if (!found) begin
            error("delivered sample was never accepted (replay or corruption)");
          end else begin
            skipped = k - del_cnt[c];
            if ((skipped < 1) || (skipped > DROP_MAX))
              error("reset invalidation scope out of bounds");
            for (j = del_cnt[c]; j < k; j = j + 1)
              if (acc_mem[c*MAXACC + j][29:22] >= p[29:22])
                error("invalidated sample is not old-generation");
            dropped_cnt[c] = dropped_cnt[c] + skipped;
            del_cnt[c]     = k + 1;
            skip_pend[c]   = 1'b0;
            inact_seen[c]  = 1'b0;
            $display("[%0t] INFO: ch%0d reset invalidated %0d samples (scope ok)",
                     $time, c, skipped);
          end
        end
      end
    end
  endtask

  //--------------------------------------------------------------------------
  // clk_s-domain checks
  //--------------------------------------------------------------------------
  always @(posedge clk_s) begin
    // 1. delivery check
    if (out_valid && out_ready) check_delivery(out_data);

    // 2. track inactivity during a reset episode
    if (skip_pend[0] && !ch_active[0]) inact_seen[0] = 1'b1;
    if (skip_pend[1] && !ch_active[1]) inact_seen[1] = 1'b1;
    if (skip_pend[2] && !ch_active[2]) inact_seen[2] = 1'b1;

    // 3. throughput: both healthy channels backlogged + downstream ready
    //    => must deliver this cycle (one item per cycle)
    if (out_ready &&
        ((acc_cnt[0] - del_cnt[0]) > MARGIN) &&
        ((acc_cnt[1] - del_cnt[1]) > MARGIN)) begin
      qual_cycles = qual_cycles + 1;
      if (!out_valid) begin
        tp_fails = tp_fails + 1;
        error("throughput bubble with healthy backlog and out_ready high");
      end else begin
        qual_fires = qual_fires + 1;
      end
    end

    // 4. storage bounds: 128 per channel, 384 total.  Occupancy =
    //    accepted - delivered - dropped = acc_cnt - del_cnt (del_cnt is the
    //    consumed accepted-record index: delivered + dropped).  While a
    //    reset episode is unresolved the drop size is not yet known, so
    //    that channel is excluded from the check meanwhile.
    if (!skip_pend[0] && ((acc_cnt[0] - del_cnt[0]) > FIFO_DEPTH))
      error("ch0 backlog exceeds 128");
    if (!skip_pend[1] && ((acc_cnt[1] - del_cnt[1]) > FIFO_DEPTH))
      error("ch1 backlog exceeds 128");
    if (!skip_pend[2] && ((acc_cnt[2] - del_cnt[2]) > FIFO_DEPTH))
      error("ch2 backlog exceeds 128");
    if ((skip_pend == 3'b000) &&
        ((acc_cnt[0] - del_cnt[0]) + (acc_cnt[1] - del_cnt[1]) +
         (acc_cnt[2] - del_cnt[2])) > 3*FIFO_DEPTH)
      error("total backlog exceeds 384");

    // 5. all-FIFOs-full observation (wr_ready low == FIFO full, per channel)
    if (!wr_ready[0] && !wr_ready[1] && !wr_ready[2])
      all_full_seen = 1'b1;

    // 6. recovery cycle of channel 2: healthy throughput must hold
    if (recov_pending && !ch_active2_d && ch_active[2]) begin
      recov_checked = 1'b1;
      recov_pending = 1'b0;
      $display("[%0t] INFO: ch2 recovered (ch_active rose)", $time);
      if (out_ready &&
          ((acc_cnt[0] - del_cnt[0]) > MARGIN) &&
          ((acc_cnt[1] - del_cnt[1]) > MARGIN) && !out_valid)
        error("healthy throughput stalled on the ch2 recovery cycle");
    end
    ch_active2_d = ch_active[2];
  end

  //--------------------------------------------------------------------------
  // Stimulus
  //--------------------------------------------------------------------------
  initial begin
    errors        = 0;
    qual_cycles   = 0;  qual_fires   = 0;  tp_fails = 0;
    acc_cnt[0]    = 0;  acc_cnt[1]   = 0;  acc_cnt[2] = 0;
    del_cnt[0]    = 0;  del_cnt[1]   = 0;  del_cnt[2] = 0;
    dropped_cnt[0]= 0;  dropped_cnt[1]= 0; dropped_cnt[2] = 0;
    fire_cnt[0]   = 0;  fire_cnt[1]  = 0;  fire_cnt[2] = 0;
    last_gen[0]   = 0;  last_gen[1]  = 0;  last_gen[2] = 0;
    skip_pend     = 3'b000;
    inact_seen    = 3'b000;
    all_full_seen = 1'b0;
    recov_pending = 1'b0;
    recov_checked = 1'b0;
    ch_active2_d  = 1'b0;
    scen          = 8'd0;

    rst_n      = 1'b0;
    ch_rst     = 3'b000;
    out_ready  = 1'b1;
    src_enable = 1'b0;

    // mis-phased global reset release
    #(137.4);
    rst_n = 1'b1;
    #(200.0);

    // 1: free run, FIFOs fill
    scen = 8'd1;
    src_enable = 1'b1;
    #(3000.0);

    // 2: short backpressure (~6 clk_s cycles, mis-phased)
    scen = 8'd2;
    #(1.7);  out_ready = 1'b0;
    #(63.2); out_ready = 1'b1;
    #(1000.0);

    // 3: all FIFOs full (output blocked while sources keep offering)
    scen = 8'd3;
    out_ready = 1'b0;
    #(2000.0);
    out_ready = 1'b1;
    #(1000.0);

    // 4: mis-phased reset of channel 2 while it is FULL; channels 0/1 keep
    //    streaming continuously.  Reset edges fall on arbitrary phases of
    //    every clock in the system.
    scen = 8'd4;
    wait (wr_ready[2] === 1'b0);   // channel 2 FIFO full ("loaded")
    #(2.37);
    ch_rst[2]    = 1'b1;
    skip_pend[2] = 1'b1;
    #(173.9);
    ch_rst[2]    = 1'b0;
    recov_pending = 1'b1;

    // 5: recovery; healthy channels must stream through the whole episode
    scen = 8'd5;
    #(3000.0);

    // 6: second mis-phased reset of channel 2 (different phase and hold
    //    time) -- proves the reset handshake re-arms; generation bumps again
    scen = 8'd6;
    wait (wr_ready[2] === 1'b0);
    #(4.91);
    ch_rst[2]    = 1'b1;
    skip_pend[2] = 1'b1;
    #(121.3);
    ch_rst[2]    = 1'b0;
    recov_pending = 1'b1;
    #(1500.0);

    // 7: extra short backpressure drops
    scen = 8'd7;
    #(0.9);  out_ready = 1'b0;
    #(25.4); out_ready = 1'b1;
    #(1000.0);

    // 8: stop sources and drain
    scen = 8'd8;
    src_enable = 1'b0;
    #(6000.0);

    scen = 8'd9;
    final_report;
    $finish;
  end

  //--------------------------------------------------------------------------
  // Final report
  //--------------------------------------------------------------------------
  task final_report;
    begin
      $display("--------------------------------------------------------");
      $display("ch0: accepted %0d  delivered %0d  dropped %0d",
               acc_cnt[0], fire_cnt[0], dropped_cnt[0]);
      $display("ch1: accepted %0d  delivered %0d  dropped %0d",
               acc_cnt[1], fire_cnt[1], dropped_cnt[1]);
      $display("ch2: accepted %0d  delivered %0d  dropped %0d",
               acc_cnt[2], fire_cnt[2], dropped_cnt[2]);
      $display("accepted-record indices consumed: %0d / %0d / %0d",
               del_cnt[0], del_cnt[1], del_cnt[2]);
      $display("throughput: %0d/%0d qualified cycles delivered, %0d failures",
               qual_fires, qual_cycles, tp_fails);

      // Every accepted sample must be accounted for: consumed index reaches
      // the accepted count on every channel (delivered + dropped = accepted).
      if (del_cnt[0] != acc_cnt[0]) error("ch0: delivered + dropped != accepted");
      if (del_cnt[1] != acc_cnt[1]) error("ch1: delivered + dropped != accepted");
      if (del_cnt[2] != acc_cnt[2]) error("ch2: delivered + dropped != accepted");
      // Healthy channels: nothing may be dropped, everything delivered.
      if (dropped_cnt[0] != 0) error("ch0 lost samples but was never reset");
      if (dropped_cnt[1] != 0) error("ch1 lost samples but was never reset");
      if (fire_cnt[0] != acc_cnt[0])
        error("ch0 (healthy, never reset): delivered != accepted");
      if (fire_cnt[1] != acc_cnt[1])
        error("ch1 (healthy, never reset): delivered != accepted");
      // Reset channel: loss confined to bounded old-generation blocks
      // (each episode's scope is checked inline when the skip resolves).
      if (dropped_cnt[2] == 0)
        error("ch2 reset invalidated nothing (expected a non-empty scope)");
      if (!all_full_seen)  error("all-FIFOs-full scenario was not reached");
      if (!recov_checked)  error("ch2 recovery cycle was not observed");
      if (qual_cycles < 1000) error("too few qualified throughput cycles");
      if (qual_fires != qual_cycles)
        error("qualified throughput below one item per cycle");

      if (errors == 0) begin
        $display("TEST PASSED: order, invalidation scope and throughput all OK");
        $display("--------------------------------------------------------");
      end else begin
        $display("TEST FAILED: %0d error(s)", errors);
        $display("--------------------------------------------------------");
      end
    end
  endtask

  //--------------------------------------------------------------------------
  // Watchdog
  //--------------------------------------------------------------------------
  initial begin
    #500000.0;
    $display("[%0t] FATAL: simulation timeout", $time);
    errors = errors + 1;
    $finish;
  end

  //--------------------------------------------------------------------------
  // Waveform dump (scenario marker `scen` included)
  //--------------------------------------------------------------------------
  initial begin
    $dumpfile("tb_acq_rx.vcd");
    $dumpvars(0, tb_acq_rx);
  end

endmodule

`default_nettype wire
