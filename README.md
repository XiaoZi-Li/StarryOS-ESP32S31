# StarryOS on ESP32-S31（可复现版）

把 [StarryOS](https://github.com/Starry-OS/StarryOS) 移植到 **ESP32-S31-Function-CoreBoard-1**
（RV32IMAC、Sv32、16 MB PSRAM、CLIC）的**完整可复现路线**。

本仓库只保留“能复现成功”的最小必要内容，不记录开发过程；过程记录与逐日实验见
[StarryOS-ESP32S31-port](https://github.com/XiaoZi-Li/StarryOS-ESP32S31-port)。

**阶段三双核网络版**使用最小 loader、双 hart OpenSBI 和本地生成的根盘，
支持 GMAC 千兆网口、HTTP、密钥 SSH、iperf3 和 pthread 压测。
构建与联调见 [阶段三复现](REPRODUCE.md#阶段三双核网络版)。

> 验证状态（2026-12-11）：按 [REPRODUCE.md](REPRODUCE.md) 从 GitHub 全新 clone
> 上游 → 打补丁 → 从零编译 → 提取用户态 → 生成 payload → 刷入真机，
> 启动进入 BusyBox shell，`uname` / `ls` / `ps` / `cat /proc/meminfo` / `free` / `echo`
> 均可正常执行；`cd /tmp` 后用重定向创建文件、读回内容、再执行外部命令也正常，
> RGB 心跳持续，无 panic（`free` 的内存数值目前是占位值，
> 见 [known-issues](docs/known-issues.md)）。
> 该验证对应的固定版本是标签
> [`v0.1.1-bringup`](https://github.com/XiaoZi-Li/StarryOS-ESP32S31/tree/v0.1.1-bringup)。

## 你会得到什么

上电后串口（115200 8N1）出现：

```
StarryOS on ESP32-S31  (riscv32 / Sv32)
port bring-up OK: loader -> OpenSBI -> S-mode
...
Welcome to Starry OS on ESP32-S31 (riscv32, single hart)!
/ #
```

在 shell 里可以跑板上自带的 BusyBox applet：

```
/ # uname -a
Linux starry 10.0.0 10.0.0 riscv32 GNU/Linux
/ # ps
PID   USER     COMMAND
    7 root     {busybox} /bin/sh
   13 root     {busybox} ps
```

## 两条使用路径

### A. 只想跑起来（推荐）

1. **刷一次原厂 Linux 基础固件**（提供 ESP loader、OpenSBI、分区表）：
   从 [annoyedmilk/esp32-s31-linux releases](https://github.com/annoyedmilk/esp32-s31-linux/releases)
   下载 `esp32s31-flash.zip`，解压后：

   ```powershell
   # 先备份整片 16 MB（回退用）
   python -m esptool --chip esp32s31 -p COM10 -b 921600 read-flash 0x0 0x1000000 s31_vendor_backup.bin
   # 刷入原厂 Linux
   python -m esptool --chip esp32s31 -p COM10 -b 921600 write-flash 0x0 flash.bin
   ```

2. **刷 StarryOS payload**：仓库 `prebuilt/` 里有一份在真机上验证过的包：

   ```powershell
   .\tools\flash_starry.ps1 -Action flash -Port COM10 `
     -Payload .\prebuilt\StarryOS_esp32s31_payload.bin
   ```

   `flash_starry.ps1` 会按 payload 重新生成 manifest，一并写到 `0x60FFF4`。

3. 打开串口（115200 8N1），看到 `/ #` 即成功。

> 基础固件只需要刷一次；之后每次更新 StarryOS 只覆盖 `0x210000` 处的 linux 分区。
> 原厂 Linux 整片备份可用阶段一脚本随时回退。

### B. 从源码构建

见 [REPRODUCE.md](REPRODUCE.md)。核心就是三步：

```bash
git clone https://github.com/Starry-OS/StarryOS.git
git -C StarryOS checkout 2e075accf4fb0aefdd1d252ebd9ccf29727d9923
git -C StarryOS apply /path/to/patches/esp32s31-port.patch
```

然后 `tools/build_kernel.sh` → `tools/extract_userland.sh` → `tools/make_rootfs.sh` →
`tools/make_payload.sh`。

## 仓库结构

```
patches/
  esp32s31-port.patch   对 StarryOS 2e075ac 的完整移植补丁（含本地 crate）
prebuilt/
  StarryOS_esp32s31_payload.bin          真机验证过的部署包（4 MiB）
  StarryOS_esp32s31_payload.bin.manifest 12 字节 SIZE/CRC32 清单
tools/
  apply_port.sh         克隆上游并应用补丁
  check_env.sh          检查构建依赖
  build_kernel.sh       编译内核（riscv32imac-unknown-none-elf）
  extract_userland.sh   从原厂整片镜像提取 busybox / libc.so
  make_rootfs.sh        生成 2 MiB ext2 根文件系统
  make_payload.sh       拼 payload + CRC32 清单
  flash_starry.ps1      Windows 一键刷写（linux 分区）
  serial_probe.ps1      串口复位与日志采集
docs/
  hardware.md           板子、串口、内存布局
  known-issues.md       已知问题与限制
  troubleshooting.md    常见故障排查
```

## 硬件要求

| 项 | 值 |
|---|---|
| 开发板 | ESP32-S31-Function-CoreBoard-1 |
| 模组 | ESP32-S31-WROOM-3-N16R16V（16 MB Flash + 16 MB PSRAM） |
| 串口 | CP210x，115200 8N1（也是烧录口） |
| 前置固件 | 原厂 Linux 镜像（含 loader / OpenSBI / 分区表） |

## 已知限制

- 阶段二预编译镜像使用串口控制台。阶段三网络版默认使用静态 IPv4，串口仍可登录。
- `free` / `/proc/meminfo` 的数值是占位值，不是真实内存；
- 完整清单见 [docs/known-issues.md](docs/known-issues.md)。

## 许可与来源

- 上游 StarryOS 及其依赖遵循各自许可证；
- 本仓库不包含原厂 Linux 固件，也不分发 BusyBox 二进制（GPLv2）；
  请用 `tools/extract_userland.sh` 从你下载的原厂镜像中提取；
- 本仓库的补丁与脚本为个人移植产出，见 [NOTICE.md](NOTICE.md)。
