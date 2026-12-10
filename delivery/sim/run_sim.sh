#!/bin/sh
# Self-checking simulation for acq_rx_top (Icarus Verilog, Linux convenience).
set -e
cd "$(dirname "$0")/.."
mkdir -p build
iverilog -g2005 -Wall -o build/tb_acq_rx.vvp \
  rtl/cdc_sync.v rtl/async_fifo_fwft.v rtl/channel_rx.v rtl/sched_rr.v \
  rtl/acq_rx_top.v tb/tb_source.v tb/tb_acq_rx.v
vvp build/tb_acq_rx.vvp
