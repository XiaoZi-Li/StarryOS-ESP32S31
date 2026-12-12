# 已知问题

阶段二启动与命令行已验证。阶段三双核网络版在追加复测中出现不限速 TCP
接收超时及心跳停顿，稳定性待排查。手动检查方法见
[阶段三离线复测手册](stage3-retest.html)（下载后在浏览器中打开）。

## 1. `free` / `/proc/meminfo` 的数值是占位值

`cat /proc/meminfo` 与 `free` 都能正常执行，但返回的是 pseudofs 的模板数据
（例如 `MemTotal` 32 GB、`free` 的 total 为 0），不是板子的真实内存。
偶发 `can't open '/proc/meminfo'`，重试通常成功；不影响系统。

## 2. `df` 在 `/proc` 上报 Bad address

pseudofs 没有实现 `statfs`，`df` 遍历到 `/proc` 时返回 EFAULT。
不影响其它命令。

## 3. 阶段三网络版使用直连静态地址

GMAC 通过 `NetDriverOps` 接入 axnet-ng 和 StarryOS 的 socket 系统调用。
电脑为 `192.168.1.50/24`，板端为 `192.168.1.51/24`。网络根盘启动
BusyBox httpd（80）与 Dropbear（22，公钥认证）。iperf3 用串口命令
`iperf3 -4 -s &` 启动。构建参数及密钥生成见 [复现步骤](../REPRODUCE.md#阶段三双核网络版)。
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

用户态进入新代码页时仍需一次取指页错误和整页 I-cache 同步。
本轮同步压测覆盖线程迁移、互斥、原子计数和 join，跨核 TLB shootdown 仍缺专项测试。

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

### 网络版的并发修复

- 普通 IPI 使用 HP_SYS 槽 0/1 与 CLIC 16，启动时 CPU0 发请求、CPU1 回应，
  真机双向各 64 次。CLIC 17 继续转发时钟节拍。定时器队列改为共用一把
  `SpinNoIrq` 锁，逐项取出到期任务，释放锁后再唤醒，允许任务跨核取消定时器。
- UART0 的源 9 与 CLIC 32 在 CPU0 一起配置，TTY 读取任务迁到 CPU1 后仍可交互。
- RV32 的 fork 路径中，用户任务入口、clone、进程作用域和文件表构造的嵌套
  栈帧合计约 69,840 字节，超过旧的 64 KiB。用户任务内核栈增至 128 KiB。
  常驻内核工作线程改用 64 KiB，给用户进程缺页分配留出 PSRAM。

## 5. 根文件系统的修改仅在本次开机生效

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
| DMA | 描述符和缓冲区使用片上 SRAM。PBL 16，关闭倍增，共用收发突发长度，32 字节增强描述符，收发阈值均为 64 字节，开启 OSF。网络版使能 RX 完成中断和正常中断汇总。 |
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
OpenSBI 补丁用法见移植仓库的 `stage2-riscv32/experiment-10-smp-hart0.md` 第十、十一节。

### 接入 TCP/IP 后的修复

切换 Linux 后曾出现 MAC 内部回环通过、外部收包为零。按同板 Linux
`motorcomm.c` 配置 YT8531 的 RGMII-ID 时序，清除 `0xA001[8]`，
将 `0xA003[13:10]` 和 `[3:0]` 均设为 13，保留低速 TX 字段。
每次初始化都读回校验，避免叠加两级 RX 延迟。

GMAC 使用通用 `dma::alloc_coherent` 从 56 KiB SRAM 池一次分配 37,632 字节。
PSRAM 的回写、失效、回写并失效接口要求按 64 字节整行传入，启动自检使用
独占行读回两组数据。GMAC 的真实 DMA 收发走 SRAM。中断矩阵源 98 路由到
CLIC 36，处理程序确认状态并唤醒网络线程，线程处理收包后再通知套接字，
10 ms 定时轮询负责重传和超时。TX 同步等待描述符释放。

### 2026-12-12 同板验收

CoreBoard-1，应用镜像 `0x3ff000` 字节，CRC32 `0x92478fe0`。网络根盘含
每块板独立的 SSH 主机密钥，重新生成镜像时 CRC 会变化。

| TCP 吞吐中位数（Mbps） | 板端接收 | 板端发送 |
|---|---:|---:|
| 双核 StarryOS | 58.03 | 45.02 |
| 同板 Linux 7.3.7（厂商单核配置） | 88.58 | 33.21 |

同一主机直连，iperf3 客户端 3.17.1，板端 3.22，IPv4、单流、8 KiB、
每方向 3 次各 10 秒，取接收端有效吞吐。StarryOS 接收低 34.5%，发送高 35.6%。
千兆为 PHY 协商速率。当前 `TCP_INFO` 返回占位数据，板端的拥塞窗口和
重传统计不可用于比较。

双核 300 轮通过，串行计算 61.982 s、并行 30.988 s，加速 2.00 倍。
压测期间 10 次 HTTP 请求正文均正确。吞吐测试后又完成 30 轮、板内 HTTP
回环和串口 sleep 测试。最终镜像通过 Dropbear 公钥登录复验，远程执行
`echo SSH_OK && uname -a` 返回 `SSH_OK` 和 `Linux starry 10.0.0 10.0.0 riscv32 GNU/Linux`。

### 追加复测：不限速 TCP 接收时出现停顿（待排查）

同一块板、同一套双核镜像和主机，按上述单流参数从板端接收方向开始，
连续三组尝试都在主机 35 秒超时前未能完成，随后 HTTP 无响应。
第一组前两次分别达到 61.22、61.86 Mbps，第三次超时。复位后的第二组
在首条接收流停顿。再次复位，先完成 300 轮压测（1.99 倍，校验
`20c29d34`）和 HTTP 10/10，随后首条接收流仍然超时。串口最后的
收发错误计数均为 0，根因未确定。上表保留此前完整测量的数据。

复位后 HTTP 200、SSH 公钥登录、30 轮短测均通过。使用
`-P 1 -l 8192 -b 10M -t 5` 限速检查时，板端接收 10.3、发送 9.92 Mbps。
如需复现停顿，提前记录串口，保留最后的心跳编号、网络计数和主机输出。
按板上 RESET 后检查启动自检，重新启动 iperf3 服务。

## 已修复

- **`cd` 进挂载点后重定向/执行外部命令触发 panic**（2026-12-11）：
  根因是 ESP32-S31 上存在两段空闲内存，第二段（内核 BSS 与 rootfs 之间的
  小段）被加入 slab 堆后，活动堆块会被提前当作空闲块复用，表现为
  `Arc<Mountpoint>` 被清零。修复：只使用最大空闲段，其余段跳过
  （`patches/axruntime`）。
