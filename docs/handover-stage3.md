# 阶段三交接文档：ESP32-S31 上的 StarryOS 移植（以太网收尾 + 双核唤醒）

> 交接时间：2026-12-13
> 交接状态：**阶段三除以太网外全部完成**；以太网已定位到"MAC 帧引擎不起帧"，
> 参照实现已找到（ESP-IDF 的 S31 EMAC 驱动），下一步是移植它。
> 接手前请先通读第 0、1、7 节，再按第 8 节的动作清单动手。

---

## 0. 三十秒摘要

- 板子：ESP32-S31-Function-CoreBoard-1（模组 ESP32-S31-WROOM-3-N16R16V，16 MB flash / 16 MB PSRAM），串口 COM10。
- 引导链：ROM → 2nd stage → **我们的最小 loader**（`loader-smp/`，无射频）→ **2-hart OpenSBI** → **StarryOS（`smp = 2`）**。
- 已跑通：双核进内核（`Secondary CPU 1 init OK`）、用户态 shell、DMA/cache 支撑、串口交互。
- 未完成：
  1. **以太网收发全挂**（GMAC 3.70a + YT8531；此前"只能收"的记录是错的，收也从未成功）。
  2. **双核下 `axtask` 睡眠任务约 2.5 秒后不再被唤醒**（tick 仍在来；单核镜像稳定）。
- 方向：以太网别再靠猜寄存器——**照抄 ESP-IDF 的 `esp_hal_emac/esp32s31` + `esp_eth_mac_esp_dma.c`**，那是这颗芯片上跑通过的实现。

---

## 1. 环境与路径（先记住这些）

### 1.1 工作区（Windows）

```
e:\Study\Study\Code\Rust\OPEN_SOURCE_OS_TRAINING_CAMP\
├─ StarryOS-ESP32S31\        # 板端仓库：loader、产物、工具、文档
│   ├─ loader-smp\           # 最小 loader（ESP-IDF 6.1 工程）
│   ├─ out\                  # StarryOS_esp32s31_payload.bin(+manifest)、serial.log
│   ├─ tools\flash_starry.ps1、serial_probe.ps1、build_kernel.sh、s31_manifest.py
│   └─ docs\known-issues.md  # ★必读：第 4 条=SMP，第 6 条=以太网
└─ starryos-esp32s31-port\   # 移植笔记 + 补丁仓库
    └─ stage2-riscv32\
        ├─ experiment-01..10-*.md   # ★实验十 = SMP 全过程
        └─ patches\board-bringup\   # opensbi-smp.patch、opensbi-core-smp.patch 等
```

- 两个仓库都推到了 GitHub：`XiaoZi-Li/StarryOS-ESP32S31`、`XiaoZi-Li/StarryOS-ESP32S31-port`。
- **注意**：内核源码（含以太网驱动）只存在于 WSL，不在上面两个仓库里！见 8.0。

### 1.2 WSL（Ubuntu-22.04，用户名 ljorjin）

```
~/starry-esp32s31/StarryOS/                  # ★内核源码树（非公开仓库）
~/starry-esp32s31/opensbi-build/src/         # OpenSBI 核心的【副本】，构建用它
~/starry-esp32s31/opensbi-build/out/platform/esp32s31/firmware/fw_jump.bin
~/starry-esp32s31/refs/esp32-s31-linux/      # ★厂商参考树（linux/opensbi/bootloader/docs/br2-external）
~/riscv32-linux-musl-cross-test/bin/         # riscv32 musl 交叉工具链（GCC 11，编不了厂商内核）
```

- 内核补丁以"目录覆盖"方式生效：`~/starry-esp32s31/StarryOS/patches/axplat-esp32s31/`、`patches/axruntime/`。
- **OpenSBI 的坑**：平台目录直接用 `refs/.../opensbi/platform/esp32s31/platform.c`（改了立即生效）；但**核心**（`lib/sbi/*`）构建读的是 `opensbi-build/src`，改 `refs/.../external/opensbi` 后必须 `cp` 过去，否则白跑。
- 临时脚本目录 `C:\Users\26213\AppData\Local\Temp\s31\`（**Temp 会被清理，见 8.0**）：
  `buildpayload.sh`、`build_opensbi3.sh`、`sync_repo.sh`、`restore_smp.sh`、`restore_baseline.sh`、
  `patch_timer_*.py`、`edt.py`（FDT 读写工具）、`make_coreboard_eth.py`（改厂商镜像 dtb+CRC）。

---

## 2. 板上布局、引导链与地址

### 2.1 分区（擦写偏移）

```
0x000000  2nd stage bootloader（厂商/IDF）
0x010000  opensbi   （fw_jump.bin，0x30000 窗口）
0x050000  factory   （= 我们的 s31-smp-loader.bin）
0x210000  linux     （StarryOS payload，≤ 0x400000）
0x60FFF4  manifest  （12 字节：'SIZE' + size + crc32，属于 linux 分区末尾）
0x610000  rootfs（厂商布局，我们不用）
```

### 2.2 引导链

```
ROM → 2nd stage → s31-smp-loader（hart 0，无射频、无 ESP-Hosted）
  1. 开 APM、关看门狗、开 TRNG
  2. 从 flash 拷 opensbi(0x30000) 到 0x50F00000、kernel 到 0x50000000，校验 manifest CRC
  3. 给 hart 1 设 PMA 后跳 0x50F00000（它是 OpenSBI 的 cold boot hart）
  4. 轮询 SRAM 0x2F04FF00 握手字（magic 0x534D5031，含 warm_entry）
  5. 给 hart 0 补 PSRAM 的 RWX PMA 条目，再跳 warm_entry（a0=0,a1=0）
OpenSBI（hart_count=2、hart_index2id={1,0}）
  → hart 1 进 S-mode 跑内核（logical CPU 0）
  → hart 0 在 HSM 里等，内核用 sbi_hart_start(0, _start_secondary, stack) 拉起（logical CPU 1）
```

要点：
- **CPU 编号是反的**：hart 1 = CPU 0（boot hart），hart 0 = CPU 1。`_start_secondary` 里 `cpu_id = 1 - hartid`。
- 内核固定地址：kernel 载入 0x50000000；rootfs ramdisk 在 0x50200000（0x1ff000）；PSRAM 未缓存别名 = 物理 + 0x70000000。
- SRAM 交接字：`0x2F04FF00`；CLIC 每 hart 块：hart 1 占低位（M 0x10800000 / S 0x10A00000），hart 0 在 +0x10000；中断矩阵每 hart：`0x20585000 + hartid*0x800`；跨核 IPI 走 HP_SYS source 65（写 `0x20586010`）→ CLIC 16。

### 2.3 刷写与串口

```powershell
# 每次新开的 shell 先做这一步（提供 esptool）
$env:IDF_TOOLS_PATH='C:\Espressif'
$env:IDF_PYTHON_ENV_PATH='C:\Espressif\python_env\idf6.1_py3.11_env'
. E:\ESP\v6.1.1\esp-idf\export.ps1 | Out-Null

# OpenSBI + loader（两段一起，减少一次重启）
python -m esptool --chip esp32s31 -p COM10 -b 921600 write-flash `
  0x10000 "\\wsl$\Ubuntu-22.04\home\ljorjin\starry-esp32s31\opensbi-build\out\platform\esp32s31\firmware\fw_jump.bin" `
  0x50000 "e:\Study\Study\Code\Rust\OPEN_SOURCE_OS_TRAINING_CAMP\StarryOS-ESP32S31\loader-smp\build\s31-smp-loader.bin"

# payload（同时写 0x210000 与 0x60FFF4 的 manifest）
& "e:\Study\Study\Code\Rust\OPEN_SOURCE_OS_TRAINING_CAMP\StarryOS-ESP32S31\tools\flash_starry.ps1" -Action flash

# 抓串口（-Reset 会复位板子；日志固定写到 out\serial.log）
powershell -ExecutionPolicy Bypass -File "e:\...\StarryOS-ESP32S31\tools\serial_probe.ps1" `
  -Port COM10 -Reset -Seconds 25 [-CommandLine "uname -a; ls /"]
```

正常启动应看到：`smp = 2` → `Secondary CPU 1 started.` → `Secondary CPU 1 init OK.` →
`Enter user space: ip=0x406ab78` → `Welcome to Starry OS ...` → `/ #` 并可执行 `uname -a`。

厂商备份（可整片恢复）：`E:\ESP\personal_demo\s31\backup\`
`vendor_factory_app_0x50000.bin`、`s31_full_flash_20261209.bin`、`s31_linux_rc3_full_20261210.bin`。

---

## 3. 构建流程

```bash
# 1) 内核 + payload（必须带 smp，否则 axplat-esp32s31 缺 cpu_boot 编译不过）
wsl bash -lc "export APP_FEATURES='esp32s31 smp'; bash /mnt/c/Users/26213/AppData/Local/Temp/s31/buildpayload.sh"
# 产物：~/starry-esp32s31/StarryOS/StarryOS_esp32s31_payload.bin(+.manifest)

# 2) 最小 loader（IDF）
#   PowerShell + 已 export.ps1:
idf.py -C "e:\...\StarryOS-ESP32S31\loader-smp" build
# 产物：loader-smp\build\s31-smp-loader.bin

# 3) OpenSBI
wsl bash /mnt/c/Users/26213/AppData/Local/Temp/s31/build_opensbi3.sh

# 4) 把改动同步进移植仓库（重生成两个 OpenSBI 补丁 + 拷 axplat 源码/axconfig）
wsl bash /mnt/c/Users/26213/AppData/Local/Temp/s31/sync_repo.sh
```

- `max-cpu-num` 在 `~/starry-esp32s31/StarryOS/patches/axplat-esp32s31/axconfig.toml`：
  `2` = 双核（板子默认），`1` = 单核内核（调以太网时必须用它，原因见 6.1）。
- 改动 `max-cpu-num` 后只需重编 payload 并 `flash_starry.ps1 -Action flash`。

---

## 4. 已完成（无需重做）

| 项 | 状态 |
|---|---|
| 阶段一：厂商 Linux 上板、Wi-Fi/日志等 | 完成（历史记录在 `starryos-esp32s31-port/stage1-linux/`） |
| 阶段二：StarryOS 跑上 S31（Sv32、ext2 ramdisk、syscall 兼容、串口 shell） | 完成（实验 01–09） |
| 阶段三 DMA/cache | 完成（SBI 厂商缓存扩展；用户态取指页错误后做 I-cache 同步） |
| 阶段三 双核 | 完成（2-hart OpenSBI + 最小 loader + `smp = 2`，用户进程可调度到 CPU 1） |
| 阶段三 千兆以太网 | **未完成**（链路、MDIO、PHY 识别、DMA 描述符都通；MAC 不起帧） |

双核期间修掉的三个根因（都在 `docs/known-issues.md` 第 4 条）：hart 0 缺 PSRAM PMA 条目、
SBI 缓存扩展的锁放在射频共享内存、HSM 等待用 `wfi`。另：芯片只有**一个** `mtimecmp`，
平台已改成只由 boot hart 写比较器——**不要退回"两个 hart 都写"**（会让 tick 整体停掉）。

---

## 5. 未完成 1：以太网（主要任务）

### 5.1 现状与代码位置

- 驱动：`~/starry-esp32s31/StarryOS/kernel/src/eth.rs`（约 1200 行，含自检与诊断探针）。
- 启动时由 `eth_task`（`eth::spawn()`，`src/main.rs`）在用户态起来后跑：链路 → 回环自检 → 每 3 秒发 DHCP DISCOVER。
- 硬件：GMAC 3.70a（DWMAC1000 兼容，`GMAC_VERSION=0x00001037`）+ YT8531（PHY 地址 0，id1=0x4f51 id2=0xe91b），链路 100 Mbps 全双工可协商成功。

### 5.2 现在能确认的事实（都有板上实测）

1. **收发两个方向都没有成功过**：`MMC_RX_FRAMECOUNT_GB`、`MMC_TX_FRAMECOUNT_GB` 恒为 0；
   RX 描述符 OWN 位从不释放。以前 known-issues 里"只能收"的说法是错的。
2. DMA 能取描述符：`DMA_CUR_RX_BUF_ADDR` 指到接收缓冲、`DMA_CUR_TX_BUF_ADDR` 指到发送缓冲。
3. 发送状态机**冻结**：`GMAC_DEBUG`/`DMA_STATUS` 连续 8 次（80 ms）采样完全相同，
   `GMAC_DEBUG = 0x01120000` 表示 TFCSTS=2（读 TX FIFO / 等 SOP）、TX FIFO 非空、
   发送侧控制器在跑；`DMA_STATUS` 的 TS 字段 = "Waiting for Tx FIFO"。
4. **CNNT 侧的时钟是活的**：采样 `GPIO_IN`（`GPIO_BASE+0x64`）2 万次，
   TXC(GPIO13) 19991 次跳变、RXC(GPIO14) 17335 次跳变；
   `CNNT_TX_CTRL=0x08`、`RX_CTRL=0x0d`、`EMAC_REF_CTRL=0x00001304`（MPLL/20=25 MHz，门开）。
5. **已扫过的组合，全部 0 帧**（别再重复）：
   - `CNNT_EMAC_TX_CTRL` 4 种 mux（0x08 / 0x09 / 0x0c / 0x0d）；
   - 矩阵信号 185（GMAC_TX_CLK_PAD_IN）三种路由：默认 0xc0、0x80(IOMUX)、0x20d(矩阵取 pin13)；
   - `DMA_CONTROL` 六种发送模式：阈值、`sf21`、`sf24`、`sf25`、`OSF`、`sf21+OSF`；
   - `TTC` = 64 与 128；
   - 复位后 `FTF` flush（flush 前后 FIFO 水位都是 0，说明没有旧数据）；
   - `HP_SYS_EMAC_CTRL0`(0x205870c8) 与 `CNNT_EMAC_CTRL`(0x2035903c) 里所有未置位 bit 0..11 逐个打开重试；
   - 发 1500 字节帧（threshold 模式），`cur_tx` 25 ms 不动。

### 5.3 已经改对的地方（保留，别回退）

1. **初始化顺序**：DMA 软复位会把整个 GMAC（含 MAC 侧）清掉
   （实测 `mac_init` 后 `ctrl=0x00610000, ff=0x80000001`，`dma_init` 后 `ctrl=0x00000003, ff=0`）。
   顺序必须是 `dma_init()` → `mac_init()` → `apply_link()`。
2. **`DMA_CONTROL` 的 store-and-forward 是 bit21**（不是 bit25，bit25 是 TSO 使能）。
3. **描述符用链式**：ESP-IDF 对每个 TX 描述符置 `TDES0.SecondAddressChained=1`（bit24），
   TDES3 = 下一个描述符物理地址；RX 用 `RDES1` bit14 + RDES3 同理。已实现。
4. **RGMII 输入路由**：厂商绑定 `ESP32S31_IOMUX_IN/MATRIX_IN` 编码是
   `(pin<<16)|(func<<11)|(1<<9)|sig`，写进信号 `GPIO_FUNC_IN_SEL` 的值是 **`0x200 | pin`**；
   原来写 `0x80`（IO MUX 直连）是错的，已改。
5. `SIG_GMAC_TX_CLK` 的矩阵回环已按厂商做法**去掉**（厂商设备树根本不碰信号 185）。

### 5.4 关键寄存器与引脚（省得再查）

```
EMAC_BASE  0x20350000   GMAC_CONTROL 0x00 / FRAME_FILTER 0x04 / MII_ADDR 0x10 / MII_DATA 0x14
                        GMAC_VERSION 0x20 / GMAC_DEBUG 0x24 / INT_MASK 0x3c / ADDR0 0x40,0x44
            +0x0700     MMC 块：CONTROL 0x700、TX_FRAMECOUNT_GB 0x718、TX_UNDERFLOW 0x748、RX_FRAMECOUNT_GB 0x784
            +0x1000     DMA 块：BUS_MODE 0x1000、XMT_POLL 0x1004、RCV_BASE 0x100c、TX_BASE 0x1010、
                        STATUS 0x1014、CONTROL 0x1018、CUR_TX_BUF 0x1050、CUR_RX_BUF 0x1054、HW_FEATURE 0x1058
CNNT_BASE  0x20359000   EMAC_CTRL(复位 bit1) 0x3c、REF_CTRL(mux[1:0]/div[15:8]/gate bit2) 0x40、
                        RMII_PAD_CTRL 0x44、RMII_CTRL 0x48、RX_CTRL 0x4c、TX_CTRL 0x50、GMAC_CTRL0 0x60
HP_SYS_CLKRST 0x20587000 + 0xc8 = EMAC_CTRL0（emac-sys 门控 bit0）
CNNT_IO_MUX_CTRL 0x205883f4（bit1 = 把 GPIO13..19 交给 GMAC）
GPIO / IO_MUX 基址 0x20583000 / 0x20582000；GPIO_IN = GPIO_BASE + 0x64；GPIO_FUNC_IN_SEL = GPIO_BASE + 0x2f4
```

引脚（来自厂商 `esp32s31_coreboard1.dts`，权威）：
TXD0..3 = GPIO8..11，TX_CTL = 12，**TXC = 13**，RXC = 14，RX_CTL = 15，RXD3..0 = 16..19（全部 IO MUX func 2，`bias-disable`）；
MDC = GPIO5（矩阵）、MDIO = GPIO6（矩阵出 + 入）、PHY 复位 = GPIO7（低有效，10 ms/50 ms）。
矩阵信号号（`soc/esp32s31/include/soc/gpio_sig_map.h`）：RXDV 178、RXD0..3 179..182、
**RXER 183（不是 TX 时钟！）**、RX_CLK 184、**TX_CLK_PAD_IN 185**、MDI 107、MDC 108、MDO 109。

### 5.5 下一步（明确、可执行）

**照抄 ESP-IDF（6.1）里这颗芯片的 EMAC 实现**，路径：
```
E:\ESP\v6.1.1\esp-idf\components\esp_eth\src\mac\esp_eth_mac_esp.c        # MAC 主流程
E:\ESP\v6.1.1\esp-idf\components\esp_eth\src\mac\esp_eth_mac_esp_dma.c    # 描述符 + 收发（★结构体在本文件顶部）
E:\ESP\v6.1.1\esp-idf\components\esp_eth\src\mac\esp_eth_mac_esp_gpio.c   # 引脚/矩阵
E:\ESP\v6.1.1\esp-idf\components\esp_hal_emac\esp32s31\include\hal\emac_ll.h  # 寄存器位域 + 所有 emac_ll_* helper
E:\ESP\v6.1.1\esp-idf\components\esp_hal_emac\esp32s31\emac_hal.c         # 初始化顺序（★重点）
```
做法建议：
1. 先读 `emac_hal.c` 的 `emac_hal_init()`，把它的调用顺序抄成一张表（DMA 配置 → MAC 配置 → 描述符 → 使能 TX/RX）。
2. 用 `emac_ll.h` 里的位域名逐个核对我们的 `wr()` 值（尤其 `dmabusmode` / `dmaopmode` / `gmacconfig` 的每个字段）。
3. 把 `esp_eth_mac_esp_dma.c` 的 TX 提交流程（TDES0 组装、doorbell、OWN 轮询）与我们的 `start_tx()`/`wait_tx()` 对齐。
4. 每改一处就上板验证一次，判据只有两个：`MMC_TX_FRAMECOUNT_GB > 0` 或 回环自检打印 `loopback OK`。
5. 注意 IDF 的 DMA 描述符结构体定义在 `esp_eth_mac_esp_dma.c` 顶部（`EMAC_LL_TX_DMA_DESC_T` 之类），
   位域位置以它为准，不要凭 DWMAC 手册猜。

**已验证走不通的路线（别再花时间）**：
- 刷厂商镜像取寄存器：`s31_linux_rc3_full_20261210.bin` 是 WROOM-3 **模组版**，其内核没有
  `CONFIG_STMMAC_ETH`（该选项只在 `br2-external/board/esp32s31/linux-coreboard1.fragment`），
  所以 `eth0` 永远不出现（dtb 里改成 `okay` 也没用，`dmesg` 里没有驱动）。
- 自己编厂商 coreboard 内核：`refs/esp32-s31-linux/linux` 是**精简树**（无内核 Makefile），
  本机交叉工具链只有 GCC 11，而厂商内核是 7.3.7。做不到。
- 已备好的工具（如果以后要再动厂商镜像）：`/tmp/s31/edt.py`（FDT 解析/序列化）、
  `/tmp/s31/make_coreboard_eth.py`（改 dtb + **重算 `0x60FFF4` 的 manifest CRC**，
  厂商 loader 会校验，漏了就是 `kernel image CRC mismatch`）。

---

## 6. 未完成 2：双核下睡眠任务不再唤醒

### 6.1 现象

`max-cpu-num = 2` 时，启动约 2.5 秒后：

- LED 心跳停在 `heartbeat 1`；`s31-eth` 任务的首条日志不出现；但串口 shell 仍能响应输入。
- 打点确认**定时器 tick 仍在来**（每 100 tick 打一个点，持续不断）。
- 把 `max-cpu-num` 改成 1（单核内核 + 同一个 2-hart OpenSBI），一切正常——**这也是调以太网时必须用单核的原因**（否则 eth 任务根本跑不起来，看不到日志）。

### 6.2 已做的分析

- 芯片只有**一个** `mtimecmp`（`0x10004000`，4 字节，不是每 hart 一个）。
  OpenSBI 按 hart 各存一份定时器事件链表，每颗 hart 都去写这个比较器；
  哪颗 hart 先空下来就会调 `timer_event_stop()` 把比较器写成全 1，把另一颗的 tick 一起停掉。
  平台已改成**只有 boot hart（hart index 0）写比较器**（`esp32s31_timer_event_start/stop` 里加了 `current_hartindex() != 0` 直接返回），tick 因此不再中断。
- 但唤醒仍失效。怀疑方向：
  1. CPU 1（hart 0）的 S-mode 定时器注入：OpenSBI 用 CLIC 5 写 hart 0 的 S 块（`0x10b00000 + 0x1000 + 4*5`），需要确认这条是否真的送达；
  2. IPI 路径：HP_SYS source 65（写 `0x20586010`）→ CLIC 16；
  3. `axtask` 的定时器队列是否按 CPU 分开、唤醒时用的 IPI 是否发出。
- **不要重复的弯路**：曾试过"每颗 hart 都记录自己的 deadline、由 boot hart 统一写最小值"的复用器，
  上板后**在 `Primary CPU 0 init OK` 处直接硬停**（console 卡在半行）。当前保留的是
  "只有 boot hart 写、其余 hart 的 start/stop 直接返回"这个版本——它至少让 tick 活着。

### 6.3 相关文件

```
~/starry-esp32s31/StarryOS/patches/axplat-esp32s31/src/irq.rs     # init_percpu、handle()、send_ipi、CLIC/矩阵
~/starry-esp32s31/StarryOS/patches/axplat-esp32s31/src/boot.rs    # _start_secondary、init_mmu
~/starry-esp32s31/StarryOS/patches/axplat-esp32s31/src/power.rs   # cpu_boot（sbi_rt::hart_start）
~/starry-esp32s31/StarryOS/patches/axruntime/src/mp.rs            # start_secondary_cpus、ENTERED_CPUS
~/starry-esp32s31/StarryOS/patches/axplat-esp32s31/axconfig.toml  # max-cpu-num、ipi-irq、timer-irq、mmio 列表
refs/esp32-s31-linux/opensbi/platform/esp32s31/platform.c         # 平台侧计时器/缓存/IPI/CLIC
```

---

## 7. 已知的芯片级坑（都踩过，别再踩）

1. **锁定 PMP 对 M 模式生效**：IDF 默认 `CONFIG_ESP_SYSTEM_MEMPROT` 会用锁定的 RW（无 X）PMP 盖住 PSRAM，hart 0 能读写但不能取指。loader 里必须 `# CONFIG_ESP_SYSTEM_MEMPROT is not set`。
2. **PMA 是每 hart 的**：hart 0 的 IDF PMA 不覆盖 PSRAM，OpenSBI 的 `pma_init` 只在 cold boot 跑，所以最小 loader 必须显式给 hart 0 补 `PMA_ENTRY_SET_NAPOT(3, PSRAM…)`（`loader-smp/main/main.c: prepare_hart0_pma`）。
3. **跨 hart 写 CLIC 会挂总线**：IPI 只能用 HP_SYS 的 CPU-to-CPU 源。
4. **CLIC 每 hart 偏移 +0x10000**：hart 1 是低位块（M 0x10800000 / S 0x10A00000）。
5. **`fence.i` 不失效 I-cache**：要经 SBI 厂商缓存扩展（EID `0x09000612`）做同步；该扩展的锁**不能**放在射频共享内存（`0x2F05xxxx` 在无射频时访问会挂），已搬进固件内存。
6. **D-cache 不跨核共享**：交接前 boot hart 要整 cache 回写；`esp32s31_apm_init()` 只能在 cold boot 跑。
7. **APM 区域边界**：某区域下方最后一个字属于该区域（`0x2FFFC` 那个字的坑）。
8. 缓存回写有勘误，**要跑两遍**；同步引擎不会把 size 向上取整到 cache line（地址/长度都要对齐）。
9. DMA 突发到 PSRAM 超过 16 beats 会报 MSPI 错误并停 hart 0（GMAC 用 PBL 16、不要 x8）。

---

## 8. 接手后的动作清单（按顺序）

### 8.0 先把"只存在于 WSL"的东西归档（第一件事，5 分钟）

内核树不在任何仓库里，**尤其 `kernel/src/eth.rs` 是我们自己写的**。建议立刻：

```bash
# WSL 里执行：把关键自定义文件拷进移植仓库
cp ~/starry-esp32s31/StarryOS/kernel/src/eth.rs \
   /mnt/e/Study/Study/Code/Rust/OPEN_SOURCE_OS_TRAINING_CAMP/starryos-esp32s31-port/stage2-riscv32/patches/board-bringup/kernel/src/
# 另外把这几个"一次性脚本"从 Temp 挪进仓库 StarryOS-ESP32S31/tools/：
#   buildpayload.sh build_opensbi3.sh sync_repo.sh edt.py make_coreboard_eth.py s31_manifest.py
```
然后提交两个仓库（PowerShell 里 `git`，WSL 的 git 没配身份）。

### 8.1 恢复/确认基线

```bash
# 确认板子是阶段三默认配置（双核）
#   axconfig.toml: max-cpu-num = 2；重编 payload 并 flash
powershell tools\serial_probe.ps1 -Port COM10 -Reset -Seconds 15
# 期望：smp = 2 / Secondary CPU 1 init OK / Welcome / / #
```

### 8.2 调以太网（建议先用单核跑通，再回双核）

1. `sed -i 's/^max-cpu-num = 2/max-cpu-num = 1/' ~/starry-esp32s31/StarryOS/patches/axplat-esp32s31/axconfig.toml`
2. `wsl bash …/buildpayload.sh` + `flash_starry.ps1 -Action flash` + 抓 20 s 串口。
   期望看到 `[s31-eth]` 系列的链路、`mmc before/after`、`tx mode …`、`loopback FAILED/OK`。
3. 按 5.5 移植 IDF 实现，每轮只改一处，判据是 `MMC_TX_FRAMECOUNT_GB > 0` 或 `loopback OK`。
4. 通了之后把 `max-cpu-num` 改回 2，重编刷写，确认双核下也通。
5. `eth.rs` 里现有的探针（`probe_pad_clock` / `probe_tx_mode` / `probe_clock_gates` / `probe_tx_clock`）
   是排障用的，跑通后可以删掉或加开关。

### 8.3 再修双核唤醒（可选顺序，见 6.3）

判据：`max-cpu-num = 2` 时 LED 心跳持续增长、`s31-eth` 能打印日志、`shell` 里
`sleep 1; echo ok` 能返回。

### 8.4 收尾规范（本项目惯例）

- 里程碑要更新两个文档：`StarryOS-ESP32S31/docs/known-issues.md`（第 4/6 条）、
  `starryos-esp32s31-port/stage2-riscv32/experiment-10-smp-hart0.md`。
- 跑 `sync_repo.sh` 重生成 OpenSBI 补丁，再提交两个仓库并 push。
- 提交前先把"只有换行符变化"的噪音文件 `git checkout` 掉（`stage1-linux/logs/*` 常见）。
- 板子留在默认配置（双核 + 最小 loader + 2-hart OpenSBI），别留在调试配置上。

---

## 9. 关键文件索引

| 作用 | 路径 |
|---|---|
| 以太网驱动（★主战场） | `~/starry-esp32s31/StarryOS/kernel/src/eth.rs` |
| 最小 loader | `StarryOS-ESP32S31/loader-smp/main/main.c`（含 `prepare_hart0_pma`） |
| OpenSBI 平台 | `refs/esp32-s31-linux/opensbi/platform/esp32s31/platform.c` |
| OpenSBI 核心补丁 | `refs/.../external/opensbi/lib/sbi/sbi_hsm.c`、`sbi_ipi.c`、`sbi_timer.c`、`sbi_init.c` |
| 平台包（axplat） | `~/.../StarryOS/patches/axplat-esp32s31/src/{irq,boot,power,time,console}.rs` + `axconfig.toml` |
| 双核启动 | `~/.../StarryOS/patches/axruntime/src/mp.rs` |
| 用户态入口循环 | `~/.../StarryOS/kernel/src/task/user.rs`（含取指页错误的 I-cache 同步） |
| 问题清单（★先读） | `StarryOS-ESP32S31/docs/known-issues.md` 第 4、6 条 |
| SMP 全过程记录 | `starryos-esp32s31-port/stage2-riscv32/experiment-10-smp-hart0.md` |
| 厂商参照（dts/驱动/配置） | `refs/esp32-s31-linux/{linux,br2-external,docs}` |
| IDF 的 S31 EMAC 实现（★新参照） | `E:\ESP\v6.1.1\esp-idf\components\{esp_eth,esp_hal_emac}\…`（见 5.5） |

---

## 10. 一句话给接手的人

双核与 DMA 已经稳了；以太网的坑**不在时钟、不在引脚、不在描述符格式**，
而是 MAC 的帧引擎在拿到 FIFO 数据后不起帧——手上已经有这颗芯片
**在片上跑通过的实现（ESP-IDF）**，把它的 `emac_hal.c` 初始化序列和
`esp_eth_mac_esp_dma.c` 的收发路径照搬进 `eth.rs`，是当前最靠谱的路。
