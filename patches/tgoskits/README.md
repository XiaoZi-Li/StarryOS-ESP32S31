# ESP32-S31 · tgoskits 源码还原

**推荐复现 128 双服务版。** 在全新的源码目录按顺序应用 00 至 05。还原到 120 后，转到[双服务版构建与实板验收](network.md)。06 只用于独立的 [QEMU 验证目录](qemu.md)，请勿将它应用到准备烧录的源码上。

| 目标 | 在哪个仓库应用 | 文件 |
|---|---|---|
| 12 月 18 日的 RV32 基础移植 | tgoskits 上游固定版本 | [00-rv32-base.patch.gz](00-rv32-base.patch.gz) |
| 116 默认串口中断、进程退出、定时与用户栈 | 上一步的源码 | [01-shell-116.patch](01-shell-116.patch) |
| 117 双核可执行页同步 | 116 源码 | [02-icache-117.patch](02-icache-117.patch) |
| 120 DMA、GMAC、网络配置与板端计数 | 117 源码 | [03-gmac.patch](03-gmac.patch) |
| 125 RV32 栈、直装服务根盘、内存回收和观测 | 120 源码 | [04-memory-125.patch](04-memory-125.patch) |
| 128 文件描述符表和管道 | 125 源码 | [05-pipes.patch](05-pipes.patch) |
| 可选单核 RV32 virt 验证 | 128 的另一个副本 | [06-qemu-virt-only.patch](06-qemu-virt-only.patch) |
| 可选宿主检查清理 | 128 或 QEMU 源码 | [07-axbuild.patch](07-axbuild.patch) |
| 配套的 11 MiB 加载窗口 | 本板级仓库，单独应用 | [loader-11m.patch](loader-11m.patch) |

## 还原 116

在 Linux 或 WSL 下，从本仓库根目录运行。请使用全新的 `../s31-kernel` 目录。
基础补丁包含移植所用的本地依赖和各自的许可文件，已用 gzip 压缩。无需其他个人分支。

```bash
set -euo pipefail
patches="$PWD/patches/tgoskits"
(cd "$patches" && sha256sum -c SHA256SUMS)
base=e6d8b09a1760546b62490251bef758a941602e5c
mkdir ../s31-kernel
cd ../s31-kernel
git init -q
git fetch --depth=1 https://github.com/rcore-os/tgoskits.git "$base"
git checkout --detach "$base"
gzip -dc "$patches/00-rv32-base.patch.gz" | git apply --index --binary --whitespace=nowarn -
git apply --index "$patches/01-shell-116.patch"
test "$(git write-tree)" = 6b3b9815d030eda9e114daa914fae67f1680ebb7
echo '116 source verified'
```

补丁应用后，改动都在 Git 暂存区，HEAD 仍指向[上游提交](https://github.com/rcore-os/tgoskits/commit/e6d8b09a1760546b62490251bef758a941602e5c)。
`git write-tree` 检查整个暂存区的内容和文件模式。归档时已按顺序应用补丁，并逐版核对源码树。

## 还原 117 并验证双核

仅在上一段成功后、同一终端的 `s31-kernel` 目录中执行。保留 116 时跳过本段。

```bash
git apply --index "$patches/02-icache-117.patch"
test "$(git write-tree)" = ed9c2c62f2539910895285784a756531a00af67a
echo '117 source verified'
```

116 和 117 的原始构建均使用 `rust-toolchain.toml` 固定的 `nightly-2026-11-13`、RV32 交叉工具链和
`cargo starry build --preset esp32s31`。预设启用双核，内核输出为
`target/riscv32imac-unknown-none-elf/release/starryos.bin`。源码树校验不需要编译。

## 从 117 还原 120

在上面的同一终端继续。03 是相对 117 的完整增量，包含网络驱动、DMA、板端状态和 RV32 TCP 内存调整。118、119 的中间调试版本无需应用。

```bash
git apply --index "$patches/03-gmac.patch"
test "$(git write-tree)" = baf437def6b51165920d2bce19ae3cd5f34aca1a
echo '120 source verified'
```

[实板构建与验收](board-check.md)提供 RV32 内核、网络根盘、串口压测、HTTP、SSH 和双向 iperf3 的操作与判定方式。源码树校验通过仅说明文件还原一致。

## 从 120 还原 128

接下来的两份补丁需要和扩容后的 2172 KiB 根盘一起使用。请继续执行[双服务版完整步骤](network.md)。下文保留早期布局供复现 116 至 120。

## 可选的宿主检查补丁

07 仅删除构建预设中多余的默认值展开。生成固件所用的源码哈希不含这一步。若要运行 Clippy，请先完成上面所选路线的源码树核对，再执行 `git apply --index "$patches/07-axbuild.patch"`。没有更改运行时参数。

## 早期板级配套

在本板级仓库的独立干净副本中应用 `loader-11m.patch`。补丁以
[`32e4df3`](https://github.com/XiaoZi-Li/StarryOS-ESP32S31/commit/32e4df340ca54afd92fd0ea2d989e72959383769)
为基准，涉及 `loader-smp/main/`、`tools/make_payload.sh` 和 `tools/flash_starry.ps1`。
下列命令只修改源码，不访问串口。

```bash
git apply --check patches/tgoskits/loader-11m.patch
git apply patches/tgoskits/loader-11m.patch
```

| 布局 | 参数 |
|---|---|
| Flash 读取窗口 | 从 `0x210000` 到 `0xD10000`，右端不含在内 |
| 内核槽 | `0x900000` 字节，末尾补零 |
| ext2 根盘 | 紧接内核槽，长度 `0x1FF000` |
| payload | 长度 `0xAFF000`，共 11,530,240 字节 |
| SIZE 清单 | `0xD0FFF4` 起 12 字节，含标识、长度和 CRC32 |

**请勿混刷。** 这套布局依赖配套的双核 OpenSBI 和 S31 SMP loader，写入窗口会覆盖原厂 Linux 根盘区域。
使用旧版 `prebuilt/` 或原厂 4 MiB 分区工具时不要套用此补丁。固件整片、根盘、密钥和本机日志均不随源码分发。

原实验的 payload CRC32 为 116 `0x7664AA27`、117 `0x3E38E8A6`。根盘内容或构建环境变化会改变校验值。
详见[移植记录、串口回归和 SIGILL 复现](https://github.com/XiaoZi-Li/StarryOS-ESP32S31-port/tree/main/tgoskits)。

## 阶段四音频与本地语音助手（132）

在 128 源码树上按顺序应用 08、09、10。08 接入 ESP32-S31 Function-CoreBoard-1 的 ES8311/I2S/GDMA 录放音和 `/dev/s31pcm`。09 限制 RV32 TCP 缓冲并让被动连接分配失败可恢复。10 加入阶段四设计说明。板端证据见 [`docs/HANDOFF-Stage4-132.md`](../../docs/HANDOFF-Stage4-132.md)。

| 目标 | 文件 |
|---|---|
| ES8311 音频、StarryOS 设备和板级 MMIO | [08-stage4-audio.patch](08-stage4-audio.patch) |
| RV32 低内存 TCP 连接保护 | [09-stage4-memory.patch](09-stage4-memory.patch) |
| 阶段四设计文档 | [10-stage4-docs.patch](10-stage4-docs.patch) |

132 在同板 Linux 对照下完成五轮录音、回放和 76,000 样本数字回环，回环差异为 0。J9 扬声器已在后续复测接入，提示音两次均返回 `VOICE tone PASS rc=0`，并由用户确认听到第二次提示音。完整网页入口和最新边界见 [`stage4/README.md`](../../stage4/README.md)。
