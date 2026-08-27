# Linux 3.0 LOOK 真实轨迹本地可行性测试

测试日期：2026-08-27（Asia/Shanghai）

## 与共享策略测试的关系

windows_verify/look_policy_test.c 直接执行内核调度器与测试共同使用的 block/look-iosched-policy.h，覆盖空队列、方向内选择、边缘反转和超期抢占。本目录进一步验证公开真实块 I/O 轨迹能够进入 Linux 3.0 客体中的 LOOK 调度器，并保存回放脚本、轨迹切片、结构化结果、原始串口日志和截图证据。

## 结论

真实块 I/O 轨迹可以在本机 QEMU 中回放到项目实现的 Linux 3.0 LOOK 调度器。两次客体运行均正常启动、从 CFQ 切换到 LOOK、完成全部 256 条回放命令并以客体退出码 0 结束。

未限速运行证明真实轨迹能够进入内核路径，但队列深度只有 1，不能观察调度选择。对虚拟盘施加 50 read IOPS 限速后，块层形成最大 8 个“已插入、未派发”的请求积压；244 次 `block_rq_insert` 和 244 次 `block_rq_issue` 全部闭合，派发序列不再等同于插入序列。因此可以确认本地真实轨迹回放方案具有可行性。

这是一项可行性测试，不是性能排名实验，不能据此声称 LOOK 优于 CFQ、deadline 或 noop。

## 数据来源

- 数据集：UMass Trace Repository `WebSearch1.spc.bz2`
- 页面：https://traces.cs.umass.edu/docs/traces/storage/
- 下载地址：https://skulddata.cs.umass.edu/traces/storage/WebSearch1.spc.bz2
- 格式说明：https://skulddata.cs.umass.edu/traces/storage/SPC-Traces.pdf
- 下载文件 SHA-256：`af0fdbd26834387c8b8ad3d5052c8a1310136a1fd3514f00f663726bd679b15a`
- 完整轨迹：1,055,448 条 I/O，跨度 3,151.312469 秒；1,055,236 次读、212 次写。

测试片段取 ASU 0 按时间顺序出现的前 256 条请求，保留 LBA、请求大小和相对到达间隔。片段全部为读请求，原始时间跨度 1.923098 秒；请求大小分布为 8 KiB × 163、16 KiB × 38、24 KiB × 14、32 KiB × 41；最大结束位置为 17,835,212,800 字节。片段文件为 `trace_slice.tsv`，SHA-256 为 `ef95d0d34666e45798caf67af1ed77d7292af1a0d26e3e1bcc8ab33b6ba6f98e`。

## 环境与方法

- 项目提交：`28c1ea12b2607f1f872bc8c599a3dfb8fbda0061`
- 客体：Linux 3.0.0 x86_64，远程 GCC 4.8.5 构建的项目内核
- 本机运行：QEMU 11.1.0，`pc-i440fx-8.2,accel=tcg`，`qemu64`，1 vCPU，512 MiB
- 设备：18 GiB 稀疏 qcow2 PIIX IDE 盘，`cache=none,aio=threads`
- 调度器：启动时 CFQ；回放前切换到 LOOK，`max_wait_ms=1000`、`front_merges=1`
- 回放：BusyBox `dd` 使用 direct I/O；每批最多并发 16 条，批内保留原始相对到达间隔，批间等待上一批完成
- 观测：Linux 3.0 debugfs 的 `block_rq_insert` 与 `block_rq_issue`

## 两次运行结果

| 运行 | QEMU 限速 | 提交命令 | insert | issue | 最大已插入未派发 | 插入/派发序列位置差异 | 客体回放用时 | 结果 |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| `look-unthrottled` | 无 | 256 | 256 | 256 | 1 | 0/256 | 2.89 s | PASS |
| `look-throttled-50iops` | 50 read IOPS | 256 | 244 | 244 | 8 | 77/244 | 4.78 s | PASS |

限速运行中，256 条用户态命令对应 244 次块请求插入与派发；从相邻扇区被组合成更大 request 的事件可以看出，部分命令在块层发生了合并。因此“77 个位置不同”仅作为本次运行中插入序列与派发序列不同的事实记录，不单独归因于 LOOK 的某一条策略。

## 证据文件

- `guest_init.sh`：客体回放与校验脚本
- `trace_slice.tsv`：256 条回放片段
- `artifacts/real-trace-initramfs.cpio.gz`：包含脚本和片段的外部 initramfs
- `raw_logs/look-unthrottled.serial.raw.log`：未限速完整串口日志
- `raw_logs/look-throttled-50iops.serial.raw.log`：50 IOPS 限速完整串口日志
- `results.json`：结果与证据哈希
- `screenshots/01_dataset_source_UMass_WebSearch1.png`：官方数据来源主截图
- `screenshots/01b_dataset_source_WebSearch1_detail.png`：数据来源局部放大截图
- `screenshots/02a_test_results_kernel_scheduler.png`：Linux 3.0 与 CFQ→LOOK 切换截图
- `screenshots/02b_test_results_counts_pass.png`：请求计数、PASS 与退出码截图
- `evidence_manifest.json`：截图、原日志、来源 URL 与 SHA-256 的对应清单

## 解释限制

1. 本实验回放真实请求特征，但回放器是 BusyBox shell/dd，不是原始应用，也不是 fio/btreplay；进程启动与批次屏障会改变精确到达过程。
2. `WebSearch1` 几乎全为读，当前片段不能代表混合读写业务。
3. QEMU TCG、PIIX IDE、稀疏盘和人为 IOPS 限速都不等同于物理机械硬盘。
4. `block_rq_issue` 表示派发，不是设备完成；本实验没有给出端到端延迟或显著性结论。
5. 若要形成答辩中的性能对照，应固定回放器后，对 LOOK、CFQ、deadline、noop 使用相同轨迹片段、限速、全新 overlay、平衡顺序和多次重复，再只报告该环境下的描述性结果。
