# 已知问题

当前镜像能满足阶段验收（上板启动 + 命令行可用），以下问题不影响主要功能，
但请知悉。

## 1. `free` / `/proc/meminfo` 的数值是占位值

`cat /proc/meminfo` 与 `free` 都能正常执行，但返回的是 pseudofs 的模板数据
（例如 `MemTotal` 32 GB、`free` 的 total 为 0），不是板子的真实内存。
偶发 `can't open '/proc/meminfo'`，重试通常成功；不影响系统。

## 2. `df` 在 `/proc` 上报 Bad address

pseudofs 没有实现 `statfs`，`df` 遍历到 `/proc` 时返回 EFAULT。
不影响其它命令。

## 3. 有线以太网已通过帧收发自检，交互仍用串口

阶段三的 `s31-eth` 任务直接轮询 GMAC，发送 DHCP DISCOVER 并检查收到的帧。
本次直连电脑的测试中没有收到 DHCP 回复。IP 租约、`net-ng` 和 sshd 尚未接入。
最小 loader 将 hart 0 交给 StarryOS，Wi-Fi 固件未启动。串口为 115200 8N1。

## 4. 双核启动与睡眠唤醒已通过真机验证

2026-12-12 晚起，默认镜像换成“最小 loader”这套引导链后是**双核**运行
（`smp = 2`、`Secondary CPU 1 init OK`，用户进程可被调度到 CPU 1）。产物：

- **最小 loader**（`loader-smp/`，无射频、无 ESP-Hosted）：拷贝镜像后先起
  hart 1，等 OpenSBI 在 SRAM `0x2F04FF00` 发布 warm entry，再给 hart 0 补一条
  PSRAM 的 RWX PMA 条目并跳 `_start_warm`。
- **OpenSBI** 改成 2 hart（`hart_count = 2`、`hart_index2id = {1, 0}`，hart 1 是
  boot hart），串口可见 `Platform HART Count : 2`、`Domain0 HARTs : 0x1*,0x0*`。
- **内核**开启 `smp`（`APP_FEATURES="esp32s31 smp"`），平台包实现
  `_start_secondary`，`cpu_boot` 走 SBI HSM。
- **CLIC 本地窗口**。两颗 hart 都从 M `0x10800000`、S `0x10A00000`
  访问自己的控制器。`+0x10000` 指向对端，跨 hart 写可能挂总线。
  OpenSBI 在 timer 设备的 `warm_init` 中逐核设置 `cliccfg`、中断阈值和外部输入的 S 模式委托。
- **中断矩阵**按物理 hart 编号选择 `0x20585000 + hartid * 0x800`。
  普通 IPI 为每个目标 hart 分配独立的 HP_SYS 源 65 / 66，接到各自的 CLIC 16。
  CPU 1 的调度 tick 单独使用源 67 和 CLIC 17。

### 启动时的芯片约束

- **hart 0 的 PMA 没有 PSRAM 条目**。IDF 固件的 PMA 只覆盖内部 SRAM/flash，
  OpenSBI 的 `esp32s31_pma_init()` 又只在 cold boot hart 上跑，于是 warm boot
  的 hart 0 一取指就挂（没有任何打印，`hart_start` 却返回成功）。最小 loader
  要自己补 `PMA_ENTRY_SET_NAPOT(3, PSRAM...)`（`loader-smp/main/main.c`）。
- **SBI 缓存扩展的锁不能在射频共享内存里**。取指页错误后的 I-cache 同步走
  厂商扩展 `0x09000612`，平台原来的自旋锁在 `ESP_SHM`（`0x2F05xxxx`）：
  有射频时可访问，最小 loader 不启动射频时访问会挂住，表现为“进用户态后
  静默”。锁已搬到固件自身内存。
- **HSM 等待不能用 `wfi`**。去掉跨 hart CLIC 写之后没有中断能唤醒它，`wfi()`
  会一直睡；warm boot 路径改为忙等（`sbi_hsm_read_state()` 走 PSRAM 非缓存
  别名）。
- **锁定 PMP 对 M 模式生效**。IDF 默认 `CONFIG_ESP_SYSTEM_MEMPROT` 会用一条
  锁定的 RW（无 X）PMP 条目盖住 `[0x50000000, 0x52000000)`，hart 0 能读写
  PSRAM 却不能从 PSRAM 取指（`mcause = 1`，MEPC = 跳转目标）。loader 必须
  `# CONFIG_ESP_SYSTEM_MEMPROT is not set`。
- **D-cache 不跨核共享**。交接前 boot hart 要整 cache 回写，否则 hart 0 看不到
  `coldboot_done` 和握手字；另外 `esp32s31_apm_init()` 写的是全局 APM 寄存器，
  不能在 warm boot 重跑（被 APM 拦下的访问返回 0，正在取指的 hart 1 会执行到
  全 0 而卡死）。

遗留：用户态每进一个新代码页都要走一次取指页错误 + 整页 I-cache 同步，命令
能跑但偏慢；TLB shootdown 还没在真机上压过。

### 睡眠任务停在 heartbeat 1 的原因与修复（2026-12-12）

旧版双核在约 2.5 秒后停止唤醒睡眠任务，串口仍可交互。单核对照能持续运行。
`axtask/src/future/time.rs` 的 `TIMER_RUNTIME` 按 CPU 保存，`on_timer_tick`
只处理本核的到期队列。原先只有 CPU 0 有持续 tick，迁到 CPU 1 后再睡眠的任务会滞留。

1. 全芯片共享一个 `mtimecmp`。仅 CPU 0（hart 1）调用 SBI 定时器，OpenSBI 的
   start/stop 也只允许 hart index 0 写比较器。
2. CPU 0 处理 CLIC 5 时置位 `0x20586018`。CPU 1（hart 0）响应 CLIC 17，
   清除该电平源，调用相同的定时器回调，处理自己的睡眠队列。
3. 320 MHz 时钟用 8 tick = 25 ns 的商余换算，避免原先先乘再除在
   约 57.6 秒时发生 `u64` 溢出。

COM10 上复测两核均完成初始化，心跳超过 300，`s31-eth` 持续收发。
运行超过 150 秒后连续三次 `sleep 1 && echo ok` 均成功，进程日志显示两颗 CPU 都参与执行。

刷写：`loader-smp` 的 app 写 `0x50000`，OpenSBI 写 `0x10000`（`opensbi` 分区）。
厂商 `factory` 应用已备份在 `E:\ESP\personal_demo\s31\backup\vendor_factory_app_0x50000.bin`，
整片备份为 `s31_full_flash_20261209.bin` / `s31_linux_rc3_full_20261210.bin`。

## 5. 根文件系统是只读使用

ext2 ramdisk 支持读写，但没有 overlay；重启后所有修改丢失。

## 6. 千兆以太网已通过回环和外部收发测试（2026-12-12）

CoreBoard-1 上的 GMAC 3.70a 与 YT8531 协商到 **1000 Mbps 全双工**。
单核、双核均打印 `loopback OK: 64 bytes, full frame matches`。
回环要求 TX 完成、RX 首尾标志和错误位正常，去掉 4 字节 FCS 后逐字节匹配整帧。
关闭回环后，板端收到了直连电脑的 ARP、IPv4 帧。一次 15 秒对照中，
板端完成 5 次 301 字节的 DISCOVER，电脑网卡的接收广播计数增加 5，
接收字节增加 1505，接收错误增加 0。

### 逐项对照结果

| 项目 | 修复及实测 |
|---|---|
| MAC 使能 | S31 的 `GMAC_CONFIG[1:0]` 选择前导码，RE/TE 在 bit 2/3。修正使能并停用会重置 DMA 的扫描探针后，TX 首次完成，RX 有 CRC 错误。 |
| 描述符 | TX 的 `SecondAddressChained` 在 TDES0 bit 20，bit 24 控制 CRC 替换。RX 的 RDES1 bit 14 表示链式。回收时保留 RDES3 指向下一项，最后一项指回首项。 |
| PHY 速率 | 原先读取的是本端能力位，误配为 100 Mbps。读取 YT8531 寄存器 `0x11` 的链路、解析完成、速率与双工字段后，TX 参考时钟切至 125 MHz，回环和外部 RX 通过。 |
| DMA | 描述符和缓冲区使用片上 SRAM。PBL 16，关闭倍增，共用收发突发长度，32 字节增强描述符，收发阈值均为 64 字节，开启 OSF。轮询模式保持 DMA 中断关闭。 |
| 诊断 | `DMA_HW_FEATURE=0x1b056727` 的 MMCSEL（bit 11）为 0。原先读取的 `+0x700`、`+0x718`、`+0x784` 属于 PTP。已移除这些误导性计数和运行中改写门控、描述符的探针。 |

### ESP-IDF 6.1.1 对照顺序

| 步骤 | IDF 入口 | StarryOS 的 `kernel/src/eth.rs` |
|---|---|---|
| 1 | `emac_hal_reset` | `reset` 等待 SWR 清零，超时结束初始化。复位也会清空 MAC 寄存器。 |
| 2 | `emac_hal_init_mac_default` | `mac_init` 设置 MAC、过滤器和站点地址。 |
| 3 | `emac_hal_init_dma_default` | `dma_init` 等待 TX FIFO 刷新，设置阈值、总线和增强描述符模式。 |
| 4 | 协商回调、`emac_esp_dma_reset` | `apply_link` 设置时钟与速率，`start` 建立收发链和物理基址，清除挂起状态。 |
| 5 | `emac_hal_start` | 依次单独写 MAC TE → DMA ST → DMA SR → MAC RE。千兆链路读回 `bus=0x02001080 op=0x00002006 mac=0x00000c0c`。 |
| 6 | `esp_eth_mac_esp_dma.c` | 先确认 CPU 拥有 TX 描述符，写缓冲区和长度，再交出 OWN，写 poll demand。用 `fence iorw, iorw` 排序 SRAM 与设备访问。 |

本机 IDF 的公共 HAL 在 `components/esp_hal_emac/emac_hal.c`，描述符定义在
`components/esp_hal_emac/include/hal/emac_hal.h`。S31 位域见
`components/soc/esp32s31/register/soc/gmac_reg.h`。内核源码覆盖路径与
OpenSBI 补丁用法见移植仓库的 `stage2-riscv32/experiment-10-smp-hart0.md` 第十节。

## 已修复

- **`cd` 进挂载点后重定向/执行外部命令触发 panic**（2026-12-11）：
  根因是 ESP32-S31 上存在两段空闲内存，第二段（内核 BSS 与 rootfs 之间的
  小段）被加入 slab 堆后，活动堆块会被提前当作空闲块复用，表现为
  `Arc<Mountpoint>` 被清零。修复：只使用最大空闲段，其余段跳过
  （`patches/axruntime`）。
