# tgoskits 双服务版复现

适用于 ESP32-S31-Function-CoreBoard-1，16 MiB Flash、16 MiB PSRAM。以 [120 源码树](README.md) 为起点。这里只在新的工作区还原，不要求向任何远端推送。用例和失败情况见[实板开发记录](https://github.com/XiaoZi-Li/StarryOS-ESP32S31-port/tree/main/tgoskits)。

![128 实板监测页的三次连续在线采样](monitor.png)

[手机宽度实测截图](monitor-mobile.png) · 截图在导出 CSV 后暂停，显示的是板端实际返回的数据。

## 构建

准备 Linux 或 WSL、交叉编译器、仓库固定的 Rust 工具链、`rust-objcopy`、`e2fsprogs` 和带 BusyBox、musl 的模组版 Linux 镜像。按[早期步骤](board-check.md)生成自己私有的 `out/network.ext2`，其中要包含 `/bin/dropbear.gz`、`/www/cgi-bin/status` 及本机生成的密钥。以下假定板级仓库和 `s31-kernel` 同级。先在还原好的 120 工作区执行。

```bash
set -euo pipefail
board="$(cd ../StarryOS-ESP32S31 && pwd)"
p="$board/patches/tgoskits"
(cd "$p" && sha256sum -c SHA256SUMS)
test "$(git write-tree)" = baf437def6b51165920d2bce19ae3cd5f34aca1a
git apply --index "$p/04-memory-125.patch"
test "$(git write-tree)" = 0b2e91b9082865b2ff92eb1b3e9a7fdccc63a3dd
git apply --index "$p/05-pipes.patch"
test "$(git write-tree)" = ef71a711119c119e4aba72e0e862a79a1f0e0cd1
export PATH="$HOME/.cargo/bin:$HOME/starry-esp32s31/toolchains/riscv32-linux-musl-cross/bin:$PATH"
unset RUSTFLAGS
CARGO_PROFILE_RELEASE_OPT_LEVEL=z cargo xtask starry build --preset esp32s31
kernel="$PWD/target/riscv32imac-unknown-none-elf/release/starryos.bin"
umask 077
bash "$board/tools/tgoskits_rootfs.sh" "$board/out/network.ext2" "$board/out/tgoskits.ext2"
bash "$board/tools/tgoskits_payload.sh" "$kernel" "$board/out/tgoskits.ext2" "$board/out/tgoskits.bin"
```

转换工具要求新的输出路径，保留输入根盘。它将 Dropbear 放入 ext2，写入双服务启动脚本与直连主机表，并补齐四个 BusyBox 链接。工具会读回安装的文件并检查文件系统。生成的镜像含服务器私钥，必须留在本机。不要公开分发根盘、载荷、整片备份、私钥或原始串口记录。

## 地址核对

| 项目 | 120、121 | 直装服务版 |
|---|---:|---:|
| 内核起始 | 0x50000000 | 0x50000000 |
| 根盘相对偏移 | 0x900000 | 0x8E0000 |
| 根盘物理起点 | 0x50900000 | 0x508E0000 |
| 根盘长度 | 2044 KiB | 2172 KiB |
| 载荷长度 | 0xAFF000 | 0xAFF000 |

只适用于已核对的双 hart OpenSBI 和 **11 MiB 整段复制** 的 SMP loader。保留原系统可恢复备份。Flash 仍从 `0x210000` 写入载荷，`0xD0FFF4` 写 12 字节清单。以实际串口替换打包器示例中的端口。旧 loader 打印的根盘地址是固定字符串，请核对 **内核** 挂载日志 `paddr=0x508e0000 size=0x21f000`。不能把这些地址套用到原厂 Linux、FreeRTOS、旧 4 MiB loader 或旧版 prebuilt 镜像。

## 冷启动与多轮验收

直连网线并配置电脑 `192.168.1.50/24`，随后复位。串口 115200 8N1，输入用 LF。板端 `/etc/init` 启动两个服务后进入 shell。请勿重复执行旧根盘的启动脚本。浏览器打开 [板端状态页](http://192.168.1.51/)，可以手动采样、暂停和导出最近 120 条计数。每 30 秒自动采样一次，切换到后台后暂停。图表速率根据两个采样点之间的以太网帧字节差计算，包含网页本身的流量。它和 iperf3 有效载荷吞吐使用不同口径。

在电脑上使用生成根盘时的本机密钥。使用 OpenSSH 客户端和 Python 3。下文从自己的服务器密钥导出公钥建立独立的主机校验记录。工具要求主机身份匹配、客户端公钥认证、远程 `uname` 和 `ps` 输出完整、CGI 两次返回有效 JSON，且收发与中断在增长。每轮只存汇总字段，第一次失败就退出。请给每次测试选择新文件名。

```bash
keys="$HOME/starry-esp32s31/stage3-keys"
dropbearkey -y -f "$keys/dropbear_ed25519_host_key" |
    awk '$1=="ssh-ed25519"{print "192.168.1.51", $1, $2}' > "$keys/s31_known_hosts"
python3 "$board/tools/s31_services.py" --rounds 3 --key "$keys/ssh_test" --known-hosts "$keys/s31_known_hosts" --out "$board/out/services.jsonl"
```

[30 条基础命令](../../tools/s31_cases.json)依次验证进程、退出状态、文件、管道及 BusyBox 工具，写入的是板端 `/tmp`。使用 `--port` 将复位指定开发板，串口记录只存本机。仅检查已有文件时省略 `--port`。

```bash
python3 "$board/tools/s31_cases.py" "$board/out/board.log" --port /dev/ttyUSB0
python3 "$board/tools/s31_cases.py" "$board/out/board.log" --linux /path/to/same-cases-linux.log
```

在有串口的主机上安装 `pyserial`，无需本机执行 SSH 即可完成串口用例。

串口压测使用 [300 轮流程](board-check.md)。进行独立吞吐测试时先在串口确认其他服务的状态，执行 `iperf3 -4 -s` 并等到服务端显示监听成功。客户端每次都要等上一轮结束。模拟器和真实网口的结论分开记录。
