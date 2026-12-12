# 从源码复现 StarryOS on ESP32-S31

已刷双核镜像时，可直接下载并打开[阶段三手动复测手册](docs/stage3-retest.html)。
从源码构建双核网络版请先看[阶段三专节](#阶段三双核网络版)，使用其中的引导链、
增量补丁与带独立密钥的网络根盘。前 11 节记录阶段二单核版本的环境与步骤。

```
原厂 Linux 镜像 ──unsquashfs──> busybox + libc.so ──mke2fs──> rootfs.ext2 ┐
                                                                          ├─> payload.bin ──esptool──> 板子
StarryOS 2e075ac ──patch──> riscv32 内核 ──objcopy──> kernel.bin ──────────┘
```

## 0. 你需要准备

| 项 | 要求 |
|---|---|
| 开发板 | ESP32-S31-Function-CoreBoard-1（16 MB Flash + 16 MB PSRAM） |
| 串口 | USB-C 接板子的 UART 口，115200 8N1（既是控制台也是烧录口） |
| 原厂固件 | 板子里已经烧好原厂 Linux 镜像（含 ESP-IDF loader / OpenSBI / 分区表）；如果板子是空的，先按 [README](README.md) 路径 A 第 1 步刷一次 |
| 原厂镜像文件 | 用于提取 BusyBox：`esp32s31-flash.zip` 里的 `flash.bin`（annoyedmilk v1.0.0-rc3），或板子的整片 16 MB 备份 |
| 主机 | Ubuntu 22.04（WSL2 同样可行），约 5 GB 磁盘 |

> 为什么不能直接带二进制：BusyBox 与 musl libc 来自原厂固件，许可证与分发条件
> 见 [NOTICE.md](NOTICE.md)。本仓库只提供提取脚本。

## 1. 安装系统依赖

```bash
sudo apt update
sudo apt install -y build-essential git python3 e2fsprogs squashfs-tools curl
```

检查：

```bash
make --version | head -1
mke2fs -V 2>&1 | head -1
unsquashfs -version | head -1
python3 --version
```

## 2. Rust 工具链

```bash
curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh
source "$HOME/.cargo/env"

rustup toolchain install nightly-2026-06-01 --profile minimal \
       --component rust-src,llvm-tools
rustup target add riscv32imac-unknown-none-elf --toolchain nightly-2026-06-01

# 提供 make 流程用到的 rust-objcopy
cargo install cargo-binutils
```

说明：

- 上游 `rust-toolchain.toml` 固定的是 `nightly-2026-02-25`（面向 riscv64/aarch64）。
  riscv32 移植是在 **`nightly-2026-06-01`** 上编译验证的，`tools/build_kernel.sh`
  会通过 `RUSTUP_TOOLCHAIN` 覆盖上游的通道。
- `rust-objcopy` 依赖 `llvm-tools` 组件，两个都必须装。

## 3. 准备 riscv32 交叉 gcc（必需）

内核里 `lwext4_rust/build.rs` 会执行 `make musl-generic ARCH=riscv32`，并显式调用
**名为 `riscv32-linux-musl-gcc`** 的编译器（只用来编译 lwext4 的 C 源码）。
没有它，构建会在 `assertion failed: status.success()` 处失败。

用 [musl-cross-make](https://github.com/richfelker/musl-cross-make) 构建。
**必须固定 GCC 11.2.0 + binutils 2.37**：musl-cross-make 默认的 GCC 9.4
在 riscv32 上构建 `libgcc_s` 会失败（`R_RISCV_RVC_JUMP ... recompile with -fPIC`），
binutils 2.44 同样不行；下面的组合已实测通过。

```bash
git clone https://github.com/richfelker/musl-cross-make.git
cd musl-cross-make

# musl-cross-make 没有 binutils 2.37 的哈希文件，先补一个
curl -fL -o /tmp/binutils-2.37.tar.xz \
  https://ftp.gnu.org/gnu/binutils/binutils-2.37.tar.xz
echo "$(sha1sum /tmp/binutils-2.37.tar.xz | cut -d' ' -f1)  binutils-2.37.tar.xz" \
  > hashes/binutils-2.37.tar.xz.sha1

cat > config.mak <<'EOF'
TARGET = riscv32-linux-musl
OUTPUT = $(HOME)/riscv32-linux-musl-cross
GCC_VER = 11.2.0
BINUTILS_VER = 2.37
EOF

make -j"$(nproc)"
make install
```

完成后确认：

```bash
~/riscv32-linux-musl-cross/bin/riscv32-linux-musl-gcc -dumpversion   # 11.2.0
~/riscv32-linux-musl-cross/bin/riscv32-linux-musl-ld --version       # GNU ld 2.37
```

> 编译 lwext4 只要求 PATH 里有一个名为 `riscv32-linux-musl-gcc` 的
> riscv32 交叉 gcc；如果你已有其他版本，通过
> `RISCV32_MUSL_CROSS=/path/to/prefix` 指定，跳过这一步即可。

## 4. 取上游 StarryOS 并打补丁

```bash
git clone git@github.com:XiaoZi-Li/StarryOS-ESP32S31.git
cd StarryOS-ESP32S31

./tools/apply_port.sh          # clone 上游到 ./StarryOS，checkout 2e075ac，应用补丁
```

`apply_port.sh` 做三件事（也可以手动执行）：

```bash
git clone https://github.com/Starry-OS/StarryOS.git StarryOS
git -C StarryOS checkout 2e075accf4fb0aefdd1d252ebd9ccf29727d9923
git -C StarryOS apply --binary patches/esp32s31-port.patch
```

补丁内容：`patches/esp32s31-port.patch`，对上述 commit 的完整 diff，
包含板级平台包 `axplat-esp32s31`、QEMU 调试验证用的 `axplat-riscv32-qemu-virt`、
17 个本地 crate 的 riscv32 改动，以及 `make/platform.mk` 的 riscv32 分支。
commit 与补丁信息也记在 [patches/UPSTREAM.txt](patches/UPSTREAM.txt)。

## 5. 编译内核

```bash
./tools/check_env.sh     # 可选：检查依赖
./tools/build_kernel.sh
```

默认读取 `./StarryOS`，输出 `StarryOS/StarryOS_esp32s31.bin`。
等价的手工命令（了解参数含义用）：

```bash
cd StarryOS
make ARCH=riscv32 \
     MYPLAT=axplat-esp32s31 \
     PLAT_CONFIG="$PWD/patches/axplat-esp32s31/axconfig.toml" \
     APP_FEATURES=esp32s31 BUS=mmio DWARF=n MEM=14848K LTO=y LOG=info \
     build
```

- `PLAT_CONFIG` **必须是绝对路径**（make 在子目录里执行）。
- 内核会链接到 PSRAM `0x50000000`，可用内存 14848 KiB。
- 产物文件名跟随 checkout 目录名：目录叫 `StarryOS` 就是
  `StarryOS_esp32s31.bin`。
- 首次构建需要联网：make 会自动 `cargo install cargo-axplat axconfig-gen
  cargo-binutils`，并下载 crates.io 依赖。

## 6. 提取用户态（BusyBox + musl libc）

用你下载的原厂镜像（`flash.bin`）或板子的整片备份：

```bash
./tools/extract_userland.sh /path/to/flash.bin
# 默认输出 ./out/userland/{busybox, libc.so}
```

原厂根文件系统是位于 flash `0x610000` 的 squashfs，脚本用
`unsquashfs -o 0x610000` 直接提取 `bin/busybox` 与 `lib/libc.so`。

## 7. 生成根文件系统

```bash
./tools/make_rootfs.sh
# 输出 ./out/rootfs.ext2，固定 0x1FF000（2044 KiB）
```

脚本生成 ext2（1 KiB 块、128 字节 inode、无 journal），装入 BusyBox、
`/lib/libc.so`、`ld-musl-riscv32-sf.so.1` 软链和常用 applet 链接。

## 8. 拼装 payload

```bash
./tools/make_payload.sh StarryOS/StarryOS_esp32s31.bin
# 输出 ./out/StarryOS_esp32s31_payload.bin 和 .manifest
```

布局（与 loader 约定一致）：

| 偏移 | 内容 |
|---|---|
| 0x000000 | 内核 flat binary（不足 2 MiB 补零） |
| 0x200000 | ext2 根文件系统（0x1FF000） |
| 0x3FF000 | payload 结束 |
| flash 0x60FFF4 | 12 字节 manifest：`'SIZE' + size + CRC32` |

manifest 由 [tools/s31_manifest.py](tools/s31_manifest.py) 生成，
`flash_starry.ps1` 刷写前会自动重新生成，避免 CRC 过期。

## 9. 刷写

Windows（推荐，脚本会校验 payload 尺寸并生成 manifest）：

```powershell
.\tools\flash_starry.ps1 -Action backup    # 先备份整片 16 MB，随时可回退
.\tools\flash_starry.ps1 -Action flash -Port COM10
```

或者直接用 esptool：

```powershell
python -m esptool --chip esp32s31 -p COM10 -b 921600 write-flash `
  0x210000 out\StarryOS_esp32s31_payload.bin `
  0x60FFF4 out\StarryOS_esp32s31_payload.bin.manifest
```

只覆盖 `linux` 分区（4 MiB @ `0x210000`），loader / OpenSBI / 分区表保持原厂不动。

## 10. 验证

串口 115200 8N1，按 RESET（或重新上电）。Windows 上可以直接抓日志：

```powershell
.\tools\serial_probe.ps1 -Reset -Seconds 20 -Log out\boot.log
```

应看到（节选）：

```
OpenSBI v1.0.0-rc3
Platform Name : ESP32-S31
Domain0 Next Address : 0x50000000
...
====================================================
  StarryOS on ESP32-S31  (riscv32 / Sv32)
  ...
====================================================
Welcome to Starry OS on ESP32-S31 (riscv32, single hart)!
/ #
```

然后在 shell 里执行命令（脚本可以自动发命令并抓回显）：

```powershell
.\tools\serial_probe.ps1 -Reset -CommandLine "uname -a; ls /; ps; free"
```

预期结果：

```
/ # uname -a
Linux starry 10.0.0 10.0.0 riscv32 GNU/Linux
/ # ps
PID   USER     COMMAND
    7 root     {busybox} /bin/sh
   13 root     {busybox} ps
```

## 11. 回退原厂 Linux

```powershell
.\tools\flash_starry.ps1 -Action restore
```

写回步骤 9 备份的整片镜像，板子恢复成原厂 Linux（SSH 也会回来）。

## 阶段三双核网络版

在 WSL 的板端仓库根目录执行。使用上文工具链和模组版 `flash.bin`，
另需 `openssh-client` 和 `dropbear-bin`。先按移植仓库
`stage2-riscv32/experiment-10-smp-hart0.md` 第九、十节准备最小 loader 和
双 hart OpenSBI。以下步骤使用原模组分区表，内核分区位于 `0x210000`。

```bash
export S31_DIR="$HOME/starry-esp32s31"
export RISCV32_MUSL_CROSS="$HOME/riscv32-linux-musl-cross"
export MUSL_SRC="$HOME/musl-cross-make/musl-1.2.6"
mkdir -p "$S31_DIR"
STAGE3=1 bash tools/apply_port.sh "$S31_DIR/StarryOS"
keys="$S31_DIR/stage3-keys"
mkdir -m 700 -p "$keys"
test -f "$keys/ssh_test" || ssh-keygen -q -t ed25519 -N '' -f "$keys/ssh_test"
test -f "$keys/dropbear_ed25519_host_key" || dropbearkey -t ed25519 -f "$keys/dropbear_ed25519_host_key"
bash tools/make_network_rootfs.sh /path/to/flash.bin "$keys/ssh_test.pub" "$keys/dropbear_ed25519_host_key"
ROOTFS="$PWD/out/network.ext2" bash tools/buildpayload.sh
```

按实际安装位置设置工具链和 musl 源码路径。脚本从 musl 的 `crt/Scrt1.c`
重建 RV32 软浮点入口，链接厂商 libc。板端仅放入客户端公钥及 Dropbear
主机密钥，根盘和 payload 含主机私钥，保存在本地 `out/`。启动时将压缩的
Dropbear 解到 `/tmp`，自动启动 HTTP 和仅允许公钥的 SSH。

在 Windows 运行 `./tools/flash_starry.ps1 -Action flash -Port COM10`。
电脑网卡配置为 `192.168.1.50/24`，板端默认为 `192.168.1.51/24`，
可在构建时设置 `S31_IP` 与 `S31_GW`。串口执行 `iperf3 -4 -s &`，
再从 WSL 运行下列命令。首次连接可用 `dropbearkey -y -f "$keys/dropbear_ed25519_host_key"`
核对主机指纹。

```bash
curl --noproxy '*' -i http://192.168.1.51/
ssh -o IdentitiesOnly=yes -i "$keys/ssh_test" root@192.168.1.51 'uname -a'
iperf3 -4 -c 192.168.1.51 -P 1 -l 8192 -t 10
iperf3 -4 -c 192.168.1.51 -P 1 -l 8192 -t 10 -R
```

在板端运行 `smp_stress 30`，检查 `PASS`、`checksum=89bec11a` 和加速比。
与同板 Linux 比较时使用相同主机和命令。Linux 基准构建使用原版 Linux
7.3.7 源码、厂商 BSP `ffb044cd73e9`、`riscv64-linux-gnu-gcc`、bison 和 flex。
以下路径应位于 WSL 的 Linux 文件系统。基准内核内置 initramfs，开机启动 iperf3。

```bash
export LINUX_SRC="$S31_DIR/linux-7.3.7"
export S31_BSP="$S31_DIR/refs/esp32-s31-linux"
export S31_USERLAND="$S31_DIR/stage3-vendor"
unsquashfs -o 6356992 -d "$S31_USERLAND" /path/to/flash.bin bin/busybox lib/libc.so \
    lib/libatomic.so.1.2.0 usr/bin/iperf3 usr/lib/libiperf.so.0.0.0
bash tools/build_linux_baseline.sh
cp "$S31_DIR/stage3-linux/build/arch/riscv/boot/Image" out/Linux-baseline.bin
```

先备份，再在 Windows 用 `./tools/flash_starry.ps1 -Action flash -Payload out/Linux-baseline.bin`
切换内核，测完用 `./tools/flash_starry.ps1 -Action flash` 恢复双核 StarryOS。

## 附：常见失败

见 [docs/troubleshooting.md](docs/troubleshooting.md)。已复现验证的环境与已知问题
见 [docs/known-issues.md](docs/known-issues.md)。
