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

## 3. 没有网络与 SSH

S31 的 Wi-Fi 固件跑在 hart 0，StarryOS 还没有网络驱动，也没有启用 `net-ng`
与 sshd。当前唯一的交互方式是串口控制台（115200 8N1）。

## 4. SMP 进行中：hart 0 已进 OpenSBI，但还不能被内核启动

默认镜像仍是厂商 loader（Wi-Fi/蓝牙/Thread 固件跑 hart 0，只有 hart 1 给 Linux）。
2026-12-11 的 SMP 实验走另一套引导链，产物在 `loader-smp/`：

- **最小 loader**（无射频、无 ESP-Hosted）：拷贝镜像后先起 hart 1，等 OpenSBI
  在 SRAM `0x2F04FF00` 发布 warm entry，再让 hart 0 跳 `_start_warm`。
- **OpenSBI** 改成 2 hart（`hart_count = 2`、`hart_index2id = {1, 0}`，hart 1 是
  boot hart）。串口可见 `Platform HART Count : 2`、`Domain0 HARTs : 0x1*,0x0*`。
- **双 hart 已进内核**（2026-12-12）：`smp = 2`，hart 0 作为 logical CPU 1 完成
  percpu、MM、调度器初始化（`Secondary CPU 1 init OK`），内核继续进入用户态。
  平台包实现了 `_start_secondary`，`cpu_boot` 走 SBI HSM。
- **跨核中断走 HP_SYS 的 CPU-to-CPU 源**：写另一颗 hart 的 CLIC 块会挂死总线，
  所以 IPI 改用 `ETS_CPU_INTR_FROM_CPU_0`（matrix source 65）→ CLIC 16，
  触发是写 `0x2058_6010`；内核 mmio 增加 `[0x2058_6000, 0x1000]`。
- **未解决（M4）**：带最小 loader 时，进入用户态后 init 的第一条输出不出现、
  心跳停；换成厂商 loader（`0x50000` 备份）同一个内核就能正常进 shell。
  已隔离：与 OpenSBI、hart 0 是否进 OpenSBI、内核 SMP 改动、启动时序均无关，
  是**最小 loader 少了厂商 loader 的某项初始化**。线索：用户 init 入口
  `ip=0x406ab78` 在 flash XIP 窗口，首位嫌疑是 flash/cache 初始化差异。
  板子当前恢复为可用配置（厂商 loader + 2-hart OpenSBI + 单核 payload）。
- **CLIC 每 hart 映射**：hart 1 占低位块（M `0x10800000`、S `0x10A00000`），
  hart 0 在 `+0x10000`；写反会让 S-mode 定时器中断注入到另一颗 hart。

上板踩到、（已规避的）两颗芯片级“坑”：

- **锁定 PMP 对 M 模式生效**。IDF 默认 `CONFIG_ESP_SYSTEM_MEMPROT` 会用一条
  锁定的 RW（无 X）PMP 条目盖住 `[0x50000000, 0x52000000)`，hart 0 能读写
  PSRAM 却不能从 PSRAM 取指（`mcause = 1`，MEPC = 跳转目标）。loader 必须
  `# CONFIG_ESP_SYSTEM_MEMPROT is not set`。
- **D-cache 不跨核共享**。交接前 boot hart 要整 cache 回写，否则 hart 0 看不到
  `coldboot_done` 和握手字；另外 `esp32s31_apm_init()` 写的是全局 APM 寄存器，
  不能在 warm boot 重跑（被 APM 拦下的访问返回 0，正在取指的 hart 1 会执行到
  全 0 而卡死）。

刷写：`loader-smp` 的 app 写 `0x50000`，OpenSBI 写 `0x10000`（`opensbi` 分区）。
厂商 `factory` 应用已备份在 `E:\ESP\personal_demo\s31\backup\vendor_factory_app_0x50000.bin`，
整片备份为 `s31_full_flash_20261209.bin` / `s31_linux_rc3_full_20261210.bin`。

## 5. 根文件系统是只读使用

ext2 ramdisk 支持读写，但没有 overlay；重启后所有修改丢失。

## 6. 以太网只能收、不能发（阶段三已挂起）

阶段三接入了 GMAC 3.70a（DWMAC1000）+ YT8531：MDIO、PHY 识别、
RGMII 引脚与 100 M 链路、DMA 描述符环（内部 SRAM 一致性池）都已打通，
`DMA_CUR_RX_BUF_ADDR` 指向接收缓冲、环上 OWN 位正常。

但 **MAC 的发送引擎不启动**：描述符被 DMA 取走、TX FIFO 里也有数据
（`GMAC_DEBUG.TXFSTS=1`），MAC 却停在 “等 IFG/上一帧状态”
（`TFCSTS=1`），MMC 发送计数不增长。已排除：

- 描述符格式（增强/ATDS、环模式 END_RING、物理地址 vs 虚拟地址）；
- 阈值模式与 store-and-forward、1000/100/10 M 三种 MAC 速率；
- `CNNT_EMAC_TX_CTRL`/`RX_CTRL` 的 16 种时钟 mux 组合、REF 时钟的
  MPLL/CPLL/APLL 三个源；
- `CNNT_GMAC_CTRL0` bit6..8 的全部组合、IO MUX/GPIO 矩阵/CNNT pad
  选择（已与厂商 pinctrl 驱动逐项核对一致）。

引脚上 TXC/RXC 都在翻转，flush TX FIFO 能清空，说明 FIFO 时钟域活着，
缺的是 MAC 内部 tx_clk/IFG 通路。后续若要继续，建议先在厂商 Linux 上
用 `ethtool -d eth0` 导出寄存器做逐位对照（现有厂商镜像 EMAC 未启用，
需要 coreboard 内核 + 模块版 rootfs 的组合镜像）。

驱动代码保留在 `kernel/src/eth.rs`（含回环自检与 DHCP DISCOVER 自测），
当前每次启动会打印一次失败摘要，不影响其它功能。

## 已修复

- **`cd` 进挂载点后重定向/执行外部命令触发 panic**（2026-12-11）：
  根因是 ESP32-S31 上存在两段空闲内存，第二段（内核 BSS 与 rootfs 之间的
  小段）被加入 slab 堆后，活动堆块会被提前当作空闲块复用，表现为
  `Arc<Mountpoint>` 被清零。修复：只使用最大空闲段，其余段跳过
  （`patches/axruntime`）。
