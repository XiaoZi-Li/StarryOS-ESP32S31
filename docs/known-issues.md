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

## 4. SMP 已跑通：最小 loader + 2-hart OpenSBI 下双核进内核

2026-12-12 晚起，默认镜像换成“最小 loader”这套引导链后是**双核**运行
（`smp = 2`、`Secondary CPU 1 init OK`，用户进程可被调度到 CPU 1）。产物：

- **最小 loader**（`loader-smp/`，无射频、无 ESP-Hosted）：拷贝镜像后先起
  hart 1，等 OpenSBI 在 SRAM `0x2F04FF00` 发布 warm entry，再给 hart 0 补一条
  PSRAM 的 RWX PMA 条目并跳 `_start_warm`。
- **OpenSBI** 改成 2 hart（`hart_count = 2`、`hart_index2id = {1, 0}`，hart 1 是
  boot hart），串口可见 `Platform HART Count : 2`、`Domain0 HARTs : 0x1*,0x0*`。
- **内核**开启 `smp`（`APP_FEATURES="esp32s31 smp"`），平台包实现
  `_start_secondary`，`cpu_boot` 走 SBI HSM。
- **跨核中断走 HP_SYS 的 CPU-to-CPU 源**：写另一颗 hart 的 CLIC 块会挂死总线，
  所以 IPI 改用 `ETS_CPU_INTR_FROM_CPU_0`（matrix source 65）→ CLIC 16，
  触发是写 `0x2058_6010`；内核 mmio 增加 `[0x2058_6000, 0x1000]`。
- **CLIC 每 hart 映射**：hart 1 占低位块（M `0x10800000`、S `0x10A00000`），
  hart 0 在 `+0x10000`；写反会让 S-mode 定时器中断注入到另一颗 hart。

上板踩到、（已规避的）芯片级“坑”：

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

**2026-12-12 新发现（未解决）**：双核下跑一会儿（约 2.5 秒）之后，`axtask`
里靠 sleep 等待的任务不再被唤醒——LED 心跳停在 1，`s31-eth` 任务的首条日志
不出现，shell 仍能响应串口输入。打点确认**定时器 tick 还在来**（每 100 tick
打一个点，持续不断），所以问题在 SMP 的唤醒/调度一侧，而不是硬件定时器。

- 芯片只有**一个** `mtimecmp`（`0x10004000`），但 OpenSBI 按 hart 各存一份
  定时器事件链表，并且每个 hart 都会去写这个比较器；先空下来的那颗 hart 调
  `timer_event_stop()` 会把比较器写成全 1，连另一颗 hart 的 tick 一起停掉。
  平台已改成“只有 boot hart（hart index 0）写比较器”，tick 因此不再中断，
  但唤醒仍会失效。
- 临时把 `max-cpu-num` 改回 1（单核内核 + 同一个 2-hart OpenSBI）时一切正常，
  可作为对照；单核镜像下以太网自检、shell、心跳都稳定。

下一步：怀疑 CPU 1 的 S-mode 定时器由 OpenSBI 用 CLIC 5 注入，而唤醒时要用
IPI（HP_SYS source 65 → CLIC 16），需要分别确认 CPU 1 是否真的收到 tick 与
IPI，以及 `axtask` 的定时器队列是否按 CPU 分开。

刷写：`loader-smp` 的 app 写 `0x50000`，OpenSBI 写 `0x10000`（`opensbi` 分区）。
厂商 `factory` 应用已备份在 `E:\ESP\personal_demo\s31\backup\vendor_factory_app_0x50000.bin`，
整片备份为 `s31_full_flash_20261209.bin` / `s31_linux_rc3_full_20261210.bin`。

## 5. 根文件系统是只读使用

ext2 ramdisk 支持读写，但没有 overlay；重启后所有修改丢失。

## 6. 以太网：发送时钟已接通，帧仍发不出去

阶段三接入了 GMAC 3.70a（DWMAC1000）+ YT8531：MDIO、PHY 识别、
RGMII 引脚与 100 M 链路、DMA 描述符环（内部 SRAM 一致性池）都已打通，
`DMA_CUR_RX_BUF_ADDR` 指向接收缓冲、环上 OWN 位正常。

**2026-12-12 找到并修掉的关键一处**：MAC 的发送时钟在 GPIO 矩阵里的输入
信号索引写成了 183（那是 `GMAC_PHY_RXER_PAD_IN_IDX`），真正的是
**185 = `GMAC_TX_CLK_PAD_IN_IDX`**（见 `soc/esp32s31/gpio_sig_map.h`）。
所以 TXC 焊盘在翻转、但 MAC 内部 tx_clk 从来没接上，发送状态机一直停在
“等 IFG/上一帧状态”。改成 185 后状态立刻前进：

```
改前：mac_debug=0x00000000  TFCSTS=1（等 IFG），TDES0 一直 OWN
改后：mac_debug=0x01120000  TFCSTS=2（读 TX FIFO / 等 SOP）、FIFO 非空、
      DMA_CUR_TX_BUF_ADDR 指到发送缓冲、DMA_STATUS 的 TU（发送下溢）置位
```

**仍未解决**：描述符始终不被释放（`TDES0=0xb0000000` 保持 OWN+FS+LS），
MAC 起帧后不结束，DMA 也不写回状态。已用 MMC 计数进一步定位：

```
tx timeout: tdes0=0xb0000000 dma_status=0x04260404 cur_tx=0x2f046300
            mac_debug=0x01120000 mmc_tx_frames=0 mmc_tx_underflow=0 tx_fifo_level=38
```

- `MMC_TX_FRAMECOUNT_GB = 0`、`MMC_TX_UNDERFLOW = 0`：MAC **一帧都没发出去，
  也不是下溢**，所以问题不在“DMA 喂得不够快”；
- `GMAC_DEBUG = 0x01120000`：TFCSTS=2（读 TX FIFO / 等 SOP）、TX FIFO 非空、
  MAC 发送侧在跑；
- 已排除：TTC 阈值（64/128 相同）、TX store-and-forward（`DMA_OP.TSF`，
  TX FIFO 约 3.3 KiB，够一整帧）、复位后 TX FIFO flush（`FTF`，flush 前后
  水位都是 0，说明 FIFO 里本来就没有旧数据）。

在板子上做过的两组进一步实验（都在 `kernel/src/eth.rs` 里，可复跑）：

1. **状态是否在动**：把 `GMAC_DEBUG`/`DMA_STATUS` 每 10 ms 采一次、共 8 次，
   8 个值**完全一样**（`0x01120000/0x04260404`）——发送状态机是冻结的，
   不是“慢”。所以问题不是吞吐或超时太短。
2. **RGMII TX 时钟 mux**：`CNNT_EMAC_TX_CTRL` 的 4 种组合逐个试（每次都重置
   环并 flush FIFO），结果全部 `mmc_frames=0`：

```
tx clk 180:          tx_ctrl=0x08 mac_debug=0x01120000 mmc_frames=0
tx clk pad+180:      tx_ctrl=0x09 mac_debug=0x00220000 mmc_frames=0
tx clk sel+180:      tx_ctrl=0x0c mac_debug=0x00620000 mmc_frames=0
tx clk pad+sel+180:  tx_ctrl=0x0d mac_debug=0x00620000 mmc_frames=0
```

`mac_debug` 会随 mux 变化（`CLK_SEL=1` 时 FIFO 读写控制器位都起来），说明
时钟选择确实进了 MAC、寄存器通路是通的，但发送帧计数始终不增长。

下一步建议：① 对照厂商 stmmac `stmmac_hw_setup`/`stmmac_xmit` 里我们**没有**
碰的位（尤其 `GMAC_CONTROL` 的 TSO/TSE、`DMA_CONTROL.OSF`）；② 最靠谱的是
刷一份**启用 EMAC 的厂商 Linux**（Function-CoreBoard 的 dts 才 enable
`ethernet@20350000`），用 `ethtool -d eth0` 或 `/dev/mem` 导一份寄存器做逐位
对照——目前卡点就在这层没有参照物。

**2026-12-12 晚：厂商参照物已经找到了**（在 `refs/esp32-s31-linux/linux` 里）

- 备份的 `s31_linux_rc3_full_20261210.bin` 是 **WROOM-3 模组版**
  （`Machine model: Espressif ESP32-S31-WROOM-3-N16R16V`），内核里有
  `esp32s31-dwmac`/`stmmac`，但它的 dtb（在镜像 `0x53dc00`，size `0x1a65`）
  里 `ethernet@20350000` 是 `status = "disabled"`，也没有 `phy-mode`/
  `phy-handle`/`mdio` 子节点，所以模组镜像上看不到 `eth0`。
- 权威定义在 `arch/riscv/boot/dts/espressif/esp32s31_coreboard1.dts`：
  - TX 引脚 GPIO 8..13 是**纯 IO MUX function 2**（`ESP32S31_IOMUX(pin, 2)`）
    + `bias-disable`；RX 用 `ESP32S31_IOMUX_IN(pin, 2, SIG_GMAC_RX*)`；
    MDIO 走 GPIO 矩阵（GPIO5 MDC / GPIO6 MDO / GPIO6 MDI）；
  - `phy-mode = "rgmii-id"`（RGMII 延迟在 PHY 内），`phy-handle = <&phy0>`，
    emac 下带 `mdio` 子节点，PHY 复位用 GPIO7（`reset-gpios`，低有效，
    10 ms/50 ms）；
  - **TX 时钟是 SoC 内部的 `EMAC_REF`**，设备树完全不碰矩阵信号 185。
- 据此做了一个实验（`probe_tx_clock`）：把信号 185 的
  `GPIO_FUNC_IN_SEL` 三种取值都试了——默认 `0xc0`、`0x80`（IOMUX）、
  `0x20d`（矩阵取自 pin 13），再加一帧 1500 字节的 threshold 模式发送：

```
tx clk in=default:  in185=0x000000c0 mac_debug=0x01120000 mmc_frames=0
tx clk in=iomux:    in185=0x00000080 mac_debug=0x00220000 mmc_frames=0
tx clk in=matrix13: in185=0x0000020d mac_debug=0x00220000 mmc_frames=0
big frame 1500:     cur_tx: 2f046300 ×5（25 ms 不动） mmc_frames=0
```

结论：三种路由都发不出帧；大帧下 DMA 的当前缓冲指针 25 ms 不动。驱动里
`gpio_matrix_in(13, SIG_GMAC_TX_CLK)` 已按厂商做法去掉（不再碰信号 185）。

下一轮要做的：把模组镜像的 dtb 换成 coreboard 的（补 `phy-mode`/
`phy-handle`/`mdio` + RGMII pinctrl 组），让厂商驱动在板上真正 probe，再用
`devmem` 读 `0x20350000..+0x2000` 与 `0x20359000..+0x60` 逐位对照；或者按
`br2-external/configs/coreboard1_defconfig` 直接构建 coreboard 整包。

### 2026-12-12 深夜：继续排查，并修正一个错误前提

这一轮按厂商设备树又做了几处**确实该改的修正**，同时把问题范围重新界定了：

1. **收包其实也从未成功**。以前记的“只能收不能发”不成立：链路起来后
   `MMC_RX_FRAMECOUNT_GB` 一直是 0、接收描述符的 OWN 位从不释放。所以不是
   单向故障，而是 **MAC 的帧引擎两个方向都没起来**（寄存器读写、DMA 取描述符
   都是好的）。
2. **DMA 软复位会把整个 GMAC（含 MAC）清掉**：`mac_init` 后读回
   `ctrl=0x00610000, ff=0x80000001`，`dma_init` 后变成 `ctrl=0x00000003,
   ff=0`。初始化顺序已改成「先 DMA 复位，再配 MAC」（`dma_init()` →
   `mac_init()` → `apply_link()`），MAC 配置现在能留住。
3. **`DMA_CONTROL` 的 store-and-forward 位是 bit21**（stmmac 的
   `DMA_CONTROL_TSF`），之前误写成 bit25（那是 TSO 使能）。已修正，并把
   阈值/`sf21`/`sf24`/`sf25`/`OSF` 六种模式在板上扫了一遍——全部 `mmc_frames=0`。
4. **RGMII 输入应该走矩阵取自 pin**：厂商 `esp32s31-pinctrl.h` 里
   `ESP32S31_IOMUX_IN(pin, func, sig)` / `MATRIX_IN` 的编码是 `(pin<<16) |
   (func<<11) | (1<<9) | sig`，写进信号的 `GPIO_FUNC_IN_SEL` 值是
   `0x200 | pin`；我们原来写 `0x80`（IO MUX 直连）。已改成 `0x200 | pin`。
5. **焊盘时钟是活的**：采样 `GPIO_IN`（`GPIO_BASE+0x64`）2 万次，
   TXC(GPIO13) 19991 次跳变、RXC(GPIO14) 17335 次跳变，`CNNT_TX_CTRL=0x08`、
   `RX_CTRL=0x0d`、`CNNT_EMAC_REF_CTRL=0x00001304`（MPLL/20 = 25 MHz，门开）。
   所以 CNNT 侧的时钟生成没问题。
6. **时钟门控位扫描无结果**：把 `HP_SYS_EMAC_CTRL0` 与 `CNNT_EMAC_CTRL` 里
   未置位的 bit 0..11 逐个打开再试发送，没有任何一位让 `tx/rx` 计数动起来
   （`hp=0x1`、`cnnt=0x0` 已经是全部）。
7. `GMAC_DEBUG`/`DMA_STATUS` 在 80 ms 内 8 次采样完全不变：发送状态机冻结
   （不是慢）；`DMA_STATUS` 的 TS 字段是 “Waiting for Tx FIFO”，与 MAC 的
   TFCSTS=2（等 SOP）互为死锁。

结论：CNNT 时钟、焊盘、描述符、DMA、MAC 控制寄存器都已核对到与厂商一致，
SOC 侧的差异只剩「MAC 内部 tx_clk/rx_clk 是否真的接上」这一层，而这层只能靠
厂商驱动的实测寄存器来判定。

### 2026-12-13：拿到 IDF 的 S31 EMAC 权威实现

ESP-IDF 6.1 里就有这颗芯片的完整 EMAC 驱动与寄存器模型：

- `components/esp_eth/src/mac/esp_eth_mac_esp.c`、`esp_eth_mac_esp_dma.c`、
  `esp_eth_mac_esp_gpio.c`（DMA 描述符 + GPIO/矩阵）；
- `components/esp_hal_emac/esp32s31/include/hal/emac_ll.h`（寄存器位域，
  含 `EMAC_LL_INTERFRAME_GAP_96BIT = 0`、`EMAC_LL_PREAMBLE_LENGTH_7` 等）；
- `components/esp_hal_emac/esp32s31/emac_hal.c`（初始化顺序）。

据此又修了一处并按它的做法验证：

- **描述符要链式，不是环式**：IDF 对每个 TX 描述符都置
  `TDES0.SecondAddressChained = 1`（TDES3 指向下一个描述符），RX 用
  `RDES1` 的同名位。我们原来用环模式 + `TDES3 = 0`，DMA 拿不到下一个地址。
  已改成链式（`TDES0_TCH`、`RDES3 = next`）。
  改后 `DMA_STATUS` 的状态字段随之变化，但收发计数仍为 0。
- 顺带核对：`GMAC_CONTROL` 的 IFG（bits 5:3）应该为 0（96 bit times），
  我们的值本来就是 0；PRELEN 也是默认值，不是这两个。

**下一步（明确的收尾路径）**：把 IDF 的 `emac_hal.c` 初始化序列与
`esp_eth_mac_esp_dma.c` 的收发路径逐段移植进 `kernel/src/eth.rs`——那是在
这颗芯片上跑通过的实现，比继续靠猜寄存器可靠得多。移植时重点保留它
`emac_ll_*` 的调用顺序（DMA 配置 → MAC 配置 → 描述符 → 使能 TX/RX）。

**厂商镜像路线已证否**：`s31_linux_rc3_full_20261210.bin` 是 WROOM-3 模组版，
它的内核根本没有 stmmac（`CONFIG_STMMAC_ETH` 只在
`br2-external/board/esp32s31/linux-coreboard1.fragment` 里）；而
`refs/esp32-s31-linux/linux` 是精简树（无内核 Makefile），交叉工具链又是
GCC 11（7.3.7 内核要求更高），所以「编一份 coreboard 内核取寄存器」这条路
在本机走不通。已确认 dtb 补丁能让
`/proc/device-tree/soc/ethernet@20350000/status` 变 `okay`，但驱动不在，
没有 probe。

驱动代码在 `kernel/src/eth.rs`（含回环自检与 DHCP DISCOVER 自测），
启动后由 `s31-eth` 任务打印一次摘要，不影响其它功能。

## 已修复

- **`cd` 进挂载点后重定向/执行外部命令触发 panic**（2026-12-11）：
  根因是 ESP32-S31 上存在两段空闲内存，第二段（内核 BSS 与 rootfs 之间的
  小段）被加入 slab 堆后，活动堆块会被提前当作空闲块复用，表现为
  `Arc<Mountpoint>` 被清零。修复：只使用最大空闲段，其余段跳过
  （`patches/axruntime`）。
