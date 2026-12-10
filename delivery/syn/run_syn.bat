@echo off
rem Yosys synthesis for acq_rx_top (Windows).
rem The script asserts on any inferred latch and on any check failure.
cd /d %~dp0\..
yosys syn\synth.ys
