# StarryOS on ESP32-S31（可复现版）

## 最新、最完整进展

请优先查看 [`stage4-complete-132`](https://github.com/XiaoZi-Li/StarryOS-ESP32S31/tree/stage4-complete-132) 分支。该分支包含阶段四 StarryOS 132、音频实板证据、USB Host/UVC 试验、完整回退说明和最新基线边界。`main` 主要保留历史 StarryOS、原厂 Linux 和早期 tgoskits 网络记录。

基线选择请先阅读 [`docs/BASELINE-BOUNDARIES.md`](docs/BASELINE-BOUNDARIES.md)，不要从 `main` 的旧 `prebuilt` 或旧刷写脚本直接复现当前 132/USB/UVC 镜像。

把 [StarryOS](https://github.com/Starry-OS/StarryOS) 移植到 **ESP32-S31-Function-CoreBoard-1**
（RV32IMAC、Sv32、16 MB PSRAM、CLIC）的**完整可复现路线**。

## 2026-12-23 · tgoskits 双服务版

**128 已在 CoreBoard-1 上完成 HTTP 状态页、公钥 SSH 登录和远程命令执行。** 30 项基础用例通过，双核 300 轮运行期间同时向板子发送 40 个 ping，全部收到应答。

1. [还原 RV32 源码](patches/tgoskits/README.md)。按固定提交和 Git 树哈希检查每步结果。
2. [构建根盘并上板](patches/tgoskits/network.md)。自备密钥，不公开带主机私钥的固件。
3. [QEMU 用户态复测](patches/tgoskits/qemu.md)。另用一份目录测试动态 BusyBox 和系统调用。
4. [实板数据与已知限制](https://github.com/XiaoZi-Li/StarryOS-ESP32S31-port/tree/main/tgoskits/128)。区分协商速率、TCP 吞吐和应用响应时间。

下文的阶段三网络成绩和阶段二预编译镜像均属于原 StarryOS 基线。两条路线使用不同的引导布局，请分别使用各自的补丁和工具。

## 阶段四完整交付 · 132

完整的阶段四设计、132 实板统计、扬声器复测、板端语音助手工具和空格键网页入口集中在 [`stage4/README.md`](stage4/README.md)。完整复现顺序见 [`stage4/REPRODUCE-COMPLETE.md`](stage4/REPRODUCE-COMPLETE.md)，交接总表见 [`docs/HANDOFF-Stage4-132.md`](docs/HANDOFF-Stage4-132.md)。上游可审查代码保持在 [PR #3554](https://github.com/rcore-os/tgoskits/pull/3554)，该 PR 只包含最小 ES8311 核心，基础移植和语音助手演示仍按交接文档拆分。

## 阶段三 · 双核网络版

**板子已经刷好时**，下载或克隆后双击 [docs/stage3-retest.html](docs/stage3-retest.html)。
在 GitHub 查看时请用 Download raw file 保存 HTML，再用浏览器打开。
手册包含可复制命令、串口日志检查、SSH 登录、压测、同板 Linux 对照与恢复。

| 目的 | 仓库与入口 |
|---|---|
| 构建、刷写、复测 | 本仓库 [StarryOS-ESP32S31](https://github.com/XiaoZi-Li/StarryOS-ESP32S31) 提供最小 loader、基础与阶段三增量补丁、网络根盘、串口及基准工具。按[阶段三构建步骤](REPRODUCE.md#阶段三双核网络版)使用 `STAGE3=1`。 |
| 阅读驱动、启动链和实验记录 | [StarryOS-ESP32S31-port](https://github.com/XiaoZi-Li/StarryOS-ESP32S31-port) 提供分模块源文件与补丁。[实验 10](https://github.com/XiaoZi-Li/StarryOS-ESP32S31-port/blob/main/stage2-riscv32/experiment-10-smp-hart0.md) 第 10.4 节说明双核引导链，第十一节记录最终版网络与 SMP 验收。 |

电脑通过 USB-C 数据线连接 UART（CP210x，115200 8N1），通过网线直连 RJ45。
电脑有线网卡为 `192.168.1.50/24`，板端为 `192.168.1.51/24`。
串口按回车进入 BusyBox。HTTP 80 和公钥 SSH 22 自动启动，iperf3 在板端用
`iperf3 -4 -s &` 启动。网络根盘、主机密钥和配套 payload 在本地生成。
SSH 登录会显示欢迎横幅，提示符为 `root@starry:~#`；`ssh root@… 'cmd'`
这种单命令方式不受影响。横幅与提示符由 `tools/rootfs/` 下的
`motd`、`profile`、`login-shell` 提供。

打开 `http://192.168.1.51/` 是板载状态页：显示开机时间、空闲内存、进程数、
收发帧/字节、网卡中断和分配器统计，每 30 秒通过 `/cgi-bin/status` 拉取一次
`/proc/s31json`（页面隐藏时暂停，也可手动刷新）。页面与 CGI 源文件在
`tools/web/`，由 `tools/make_network_rootfs.sh` 打进根盘。

**验收状态**：千兆全双工、DMA/cache 自检、双向 IPI、HTTP、SSH 和 300 轮双核压测均有真机通过记录。
不限速单流接收 67.28 Mbps、发送 45.99 Mbps（3/3 通过）；接收停顿的根因已定位到
副核 CLIC 停投，并做了缓解，但仍偶发。详见[实测与限制](docs/known-issues.md)。

## 阶段二 · 单核预编译版

下文的 `prebuilt/`、单核横幅和原厂引导链对应阶段二。复测阶段三请从上面的双核网络版入口开始。

> 验证状态（2026-12-11）：按 [REPRODUCE.md](REPRODUCE.md) 从 GitHub 全新 clone
> 上游 → 打补丁 → 从零编译 → 提取用户态 → 生成 payload → 刷入真机，
> 启动进入 BusyBox shell，`uname` / `ls` / `ps` / `cat /proc/meminfo` / `free` / `echo`
> 均可正常执行；`cd /tmp` 后用重定向创建文件、读回内容、再执行外部命令也正常，
> RGB 心跳持续，无 panic（`free` 的内存数值目前是占位值，
> 见 [known-issues](docs/known-issues.md)）。
> 该验证对应的固定版本是标签
> [`v0.1.1-bringup`](https://github.com/XiaoZi-Li/StarryOS-ESP32S31/tree/v0.1.1-bringup)。

### 启动现象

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

### 阶段二的两条使用路径

#### A. 直接刷写单核镜像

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

#### B. 从源码构建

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
  esp32s31-port.patch   对 StarryOS 2e075ac 的基础移植补丁（含本地 crate）
  esp32s31-stage3.patch 阶段三双核网络增量补丁
prebuilt/
  StarryOS_esp32s31_payload.bin          阶段二单核部署包（4 MiB）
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
  stage3-retest.html    阶段三离线手动复测手册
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
| 引导链 | 阶段二用原厂 Linux 基础固件，阶段三用原模组分区表、最小 loader 和双 hart OpenSBI |

## 已知限制

- 阶段二预编译镜像使用串口控制台。阶段三网络版默认使用静态 IPv4，串口仍可登录。
- `free` / `/proc/meminfo` 的数值是占位值，不是真实内存；
- 完整清单见 [docs/known-issues.md](docs/known-issues.md)。

## 许可与来源

- 上游 StarryOS 及其依赖遵循各自许可证；
- 本仓库不包含原厂 Linux 固件，也不分发 BusyBox 二进制（GPLv2）；
  请用 `tools/extract_userland.sh` 从你下载的原厂镜像中提取；
- 本仓库的补丁与脚本为个人移植产出，见 [NOTICE.md](NOTICE.md)。


## 2026-12-27 USB Host / UVC 试验

USB Host 时钟、UTMI PHY、CLIC IRQ 和 RV32 UVC feature 已在独立试验镜像上完成构建与实板启动验证。根端口日志达到 High-Speed。摄像头描述符和视频帧仍待把摄像头直接插到板载 USB Type-A 后复测。完整快照、回退点和限制见 [USB/UVC 试验交接](docs/USB-HOST-UVC-TRIAL-20261227.md)。


基线边界说明见 [docs/BASELINE-BOUNDARIES.md](docs/BASELINE-BOUNDARIES.md)。历史 StarryOS / 原厂路线与当前 tgoskits 128/132 路线使用不同布局和刷写工具。
