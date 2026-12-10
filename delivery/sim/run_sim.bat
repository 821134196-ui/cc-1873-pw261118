@echo off
rem Self-checking simulation for acq_rx_top (Icarus Verilog, Windows).
rem Run from anywhere: sim\run_sim.bat
cd /d %~dp0\..
if not exist build mkdir build
iverilog -g2005 -Wall -o build\tb_acq_rx.vvp rtl\cdc_sync.v rtl\async_fifo_fwft.v rtl\channel_rx.v rtl\sched_rr.v rtl\acq_rx_top.v tb\tb_source.v tb\tb_acq_rx.v
if errorlevel 1 exit /b 1
vvp build\tb_acq_rx.vvp
rem Waveform (VCD) is written to tb_acq_rx.vcd; view with: gtkwave tb_acq_rx.vcd
