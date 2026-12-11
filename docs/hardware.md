# 硬件与启动链

## 开发板

| 项 | 值 |
|---|---|
| 开发板 | ESP32-S31-Function-CoreBoard-1 |
| 模组 | ESP32-S31-WROOM-3-N16R16V |
| CPU | 双核 RV32 @ 320 MHz（rv32imac，Sv32 MMU，CLIC，无 PLIC） |
| 内存 | 512 KB 内部 SRAM + 16 MB PSRAM（`0x50000000`，cached） |
| Flash | 16 MB，XIP 映射在 `0x0` |
| 串口 | UART0 `0x2038A000`，USB-C UART 口，115200 8N1 |
| 其它 | GPIO60 上的 WS2812 RGB 灯；Wi-Fi 6 / BT 5.4 由 hart 0 的固件负责 |

PSRAM 的 uncached 别名是 `0xC0000000`（DMA / pstore 使用）。

## Flash 分区（原厂，保持不变）

| 分区 | 偏移 | 大小 | 用途 |
|---|---|---|---|
| nvs | 0x009000 | 24 KB | Wi-Fi 配置 |
| phy_init | 0x00F000 | 4 KB | RF 校准 |
| opensbi | 0x010000 | 256 KB | OpenSBI 固件 |
| factory | 0x050000 | 1.75 MB | ESP-IDF loader + 无线固件 |
| **linux** | **0x210000** | **4 MB** | **StarryOS payload（本仓库唯一写入的区域）** |
| rootfs | 0x610000 | 8 MB | 原厂 squashfs（提取 BusyBox 用） |
| data | 0xE10000 | 1.94 MB | 原厂 UBIFS overlay |

`linux` 分区最后 12 字节（flash `0x60FFF4`）是 loader 读取的
`'SIZE' + image_size + CRC32` 清单。

## 启动链

```
ESP-ROM
  └─ ESP-IDF bootloader（factory 分区）
       └─ s31-linux-loader（hart 0）
            ├─ 校验 linux 分区镜像头 + SIZE/CRC32 清单
            ├─ 把镜像整块拷到 PSRAM 0x50000000
            └─ 跳 OpenSBI（opensbi 分区 → PSRAM 0x50F00000）
                 └─ OpenSBI 在 hart 1 上进入 S-mode，跳到 0x50000000
                      └─ StarryOS
```

要点：

- StarryOS 只使用 **hart 1**，逻辑 CPU 号必须传 0（per-CPU 数组只有一项）。
- 板级中断控制器是 CLIC：本地 5=timer、1=soft IPI，外部 UART 走 CLIC 32。
- S31 的 I-cache 不响应 `fence.i`，用户态可执行页处理完缺页后要调用厂商
  SBI `ICACHE_SYNC`（`a7=0x09000612, a6=4`），代码在 `kernel/src/mm/mod.rs`。
- 控制台输出走 OpenSBI DBCN；输入走 UART0 中断 + 环形缓冲。

## StarryOS 内存布局

| 区间 | 用途 |
|---|---|
| `0x50000000` 起 | 内核链接与加载地址，可用 RAM 到 `0x50E80000`（14848 KiB） |
| `0x50200000` | 根文件系统 ramdisk（`0x1FF000`） |
| `0x50E80000` | loader 的无线固件堆，保留 |
| `0x50F00000` | OpenSBI |
| MMIO | CLIC `0x10A00000`、UART0 `0x2038A000`、IO MUX/GPIO `0x20582000`、中断矩阵 `0x20585000` |

这些值对应 [patches/axplat-esp32s31/axconfig.toml](../patches/axplat-esp32s31/axconfig.toml)；
修改 `MEM` 或 rootfs 地址时两边必须一致，否则 loader 的
`memory_size` 校验或内核分配器会失败。

> 堆只使用最大的空闲段 `[0x503FF000, 0x50E80000)`。内核 BSS 与 rootfs 之间的
> 小段 `[0x5018D000, 0x50200000)` 会被跳过：把两段都加入 slab 堆时，活动堆块
> 会被提前当作空闲块复用（表现为挂载点被析构后仍然被引用）。启动日志里的
> `skip extra heap region` 就是这一步。

## payload 格式

```
0x000000  64 字节 RISC-V 镜像头（平台包 _start 前的固定头）
          0x00  jal x0, 0x40
          0x10  memory_size（u64，loader 要求 >= image_size 且 <= 0xE80000）
          0x38  "RSC\x05"（u32 0x05435352）
0x000040  内核代码
0x200000  ext2 根文件系统
0x3FF000  payload 结束
```

镜像头由 `patches/axplat-esp32s31/src/boot.rs` 的链接段提供，
`memory_size` 与 `MEM` 构建参数一致。

## 与原厂 Linux 的差异

| 项 | 原厂 Linux | StarryOS |
|---|---|---|
| 根文件系统 | squashfs + UBIFS overlay | 内嵌 ext2 ramdisk（只读使用） |
| 网络 | Wi-Fi / SSH | 无驱动、无协议栈（串口控制台） |
| CPU | 双核 SMP | 单 hart |
| 中断 | PLIC/AIA | CLIC |
