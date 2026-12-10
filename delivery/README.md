# 三通道异步采集接收与输出调度（acq_rx_top）

可综合的跨域接收器 + 输出调度器。三条异步采集通道各自独立复位，输出流一直运行；
复位一路不会清空另外两路，复位通道恢复后不会补发旧代样本。

## 关键性质

| 性质 | 实现 |
|---|---|
| 各通道独立复位 | 每通道独立的 FIFO 与复位握手逻辑，复位请求按通道隔离 |
| 丢失只归到受影响通道 | 复位仅废弃该通道 FIFO 内已接受未交付的样本；健康通道逐项保序交付、零丢失 |
| 恢复后不补发旧代样本 | 复位时读写两侧指针都清零并完成跨域握手；恢复后只交付复位后新写入的样本 |
| 复位边界撞上健康交付 | 调度器按 `in_active` 逐通道屏蔽，`rd_en` 为逐通道独热确认；`channel_rx` 内部再用 `ch_active` 门控一次，复位通道的待交付状态不会被误推进 |
| 一拍一项 | FWFT（队首直通）FIFO + 组合授权，健康端有数据且 `out_ready=1` 时每拍交付一项 |
| 合计最多 384 项 | 3 通道 × 128 项（`ADDR_W=7`），结构性上限，testbench 动态复核 |
| Yosys 无锁存器 | `syn/synth.ys` 内含 `check -assert` 与 `select -assert-none t:$dlatch t:$adlatch t:$dlatchsr` |

## 样本格式（testbench 约定，DUT 视为透明负载）

```
[31:30] 通道标签    [29:22] 代次(generation)    [21:0] 递增序号
```

源端每接受一项序号加 1（跨复位连续计数）；每复位一次代次加 1。
校验全部以实际接收到的序号与代次为准，不需要采集板或外部数据。

## 目录

```
rtl/cdc_sync.v         双触发器同步器（单比特 / Gray 总线）
rtl/async_fifo_fwft.v  Gray 指针双时钟 FIFO，FWFT，128 项
rtl/channel_rx.v       单通道：FIFO + 独立复位握手（复位完成 toggle 回握）
rtl/sched_rr.v         三通道轮询输出调度器
rtl/acq_rx_top.v       顶层：3 通道 + 调度器
tb/tb_source.v         样本源（通道标签+代次+递增序号）
tb/tb_acq_rx.v         自检 testbench（四组独立时钟，错相复位/背压/全满）
sim/run_sim.bat        Windows 仿真命令（Icarus Verilog）
sim/run_sim.sh         Linux 仿真命令（同上，便于本地复跑）
syn/synth.ys           Yosys 综合脚本（含无锁存器断言）
syn/run_syn.bat        Windows 综合命令
```

## 复位协议（对 ch_rst 驱动方的约束）

- `ch_rst[i]` 为异步电平、高有效，任意相位 assert/deassert 均可（内部按域同步）；
  需保持高电平 ≥ 较慢一侧时钟（`wr_clk[i]` 与 `clk_s` 中较慢者）的 4 个周期；
- 同一通道两次复位请求间隔 ≥ 约 16 个较慢时钟周期（让复位握手完成）；
- 复位生效期间该通道已接受未交付的样本被废弃（失效范围 ≤ FIFO 深度 + 流水线级数）。

## Windows 下的仿真与综合

仿真（Icarus Verilog）：

```bat
sim\run_sim.bat
rem 或手动：
iverilog -g2005 -Wall -o build\tb_acq_rx.vvp rtl\cdc_sync.v rtl\async_fifo_fwft.v rtl\channel_rx.v rtl\sched_rr.v rtl\acq_rx_top.v tb\tb_source.v tb\tb_acq_rx.v
vvp build\tb_acq_rx.vvp
```

结尾打印 `TEST PASSED` / `TEST FAILED`，并生成 `tb_acq_rx.vcd`：

```bat
gtkwave tb_acq_rx.vcd
```

综合（Yosys）：

```bat
syn\run_syn.bat
rem 或： yosys syn\synth.ys
```

脚本内 `check -assert` 与 `select -assert-none t:$dlatch t:$adlatch t:$dlatchsr`
任一失败都会以非零码退出。

## 波形复验（tb_acq_rx.vcd 中的 scen 标记）

| scen | 场景 | 约略时刻 |
|---|---|---|
| 1 | 自由运行 / FIFO 填充 | 0.34 µs 起 |
| 2 | 短时背压（约 6 拍 `out_ready=0`） | 3.34 µs |
| 3 | 全满（三路 FIFO 全部写满） | 4.40 µs |
| 4 | 错相复位：ch2 满载时任意相位 assert/deassert | 7.40 µs |
| 5 | ch2 恢复（健康双端持续推满中检查吞吐与失效范围） | 7.58 µs 起 |
| 6 | 第二次错相复位 ch2（验证复位握手可重复武装） | 10.56 µs |
| 7 | 额外短时背压 | 12.21 µs |
| 8 | 停源排空 | 12.71 µs 起 |

## testbench 断言摘要

- 健康通道：交付序列与接受记录逐项相等（保序、零丢失、零重复、零错通道）；
- 复位通道：只允许一段连续的旧代样本失效（长度 ≤ 128+8），恢复后不得再出现旧代样本；
- 任何来自复位中通道的交付即错误；
- 健康双端均有积压且 `out_ready=1` 的每一拍 `out_valid` 必须为 1（含复位全程与恢复那一拍）；
- 每通道积压 ≤ 128、合计 ≤ 384 动态复核；
- 终检：各通道 已交付+已失效 == 已接受；全满、恢复边沿等场景必须真实出现。

## 本机验证状态（Linux, 2026-12-11）

- 仿真：Icarus Verilog 11.0 —— **TEST PASSED**
  - ch0/ch1（健康端）：各 492 项接受 = 交付，0 丢失；
  - ch2：接受 728、交付 475、两次复位分别失效 126 / 127 项（均在界限内），恢复后无旧代样本；
  - 吞吐：1420/1420 个合格周期全部一拍一项，0 失败（覆盖复位全程与恢复拍）。
- 综合：Yosys 0.23 —— `synth` 通过，`check -assert` 通过，网表无 `$dlatch/$adlatch/$dlatchsr`。
- 故障注入自检（临时变异，未并入交付）：
  - FIFO 不清指针（模拟"恢复后补发旧代"）→ testbench 判 FAIL；
  - 一路复位清空全部通道（模拟"健康端被误清"）→ testbench 判 FAIL（4311 个错误）。
- 未验证项：本机无 GTKWave（波形未在本机目检，VCD 由仿真正常生成）；本机无 Verilator（未做 Verilator  lint/仿真）；Windows 下的命令未在 Windows 上实测（命令本身与平台无关）。
