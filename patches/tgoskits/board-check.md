# tgoskits 实板复测

本页用于新基线。旧版 `prebuilt/`、`build_kernel.sh` 的产物属于另一条路线。请先按[源码还原](README.md)还原所选版本，并在板级仓库另一个干净工作区应用 `loader-11m.patch`。下面所有构建步骤只操作本地文件。

## 准备 RV32 内核和私有根盘

先按[工具链](../../REPRODUCE.md)准备 RV32 musl 编译器、musl 源码、Rust 固定工具链和 `rust-objcopy`。在 `s31-kernel` 目录执行，`board` 指向已应用 loader 补丁的板级仓库。设置 `FLASH_IMAGE` 为模组版 Linux 发行包的 `flash.bin` 路径。这里需要与打包脚本匹配的 squashfs 偏移和库版本。

```bash
set -euo pipefail
board="$(cd ../StarryOS-ESP32S31 && pwd)"
export S31_DIR="$HOME/starry-esp32s31"
export RISCV32_MUSL_CROSS="$S31_DIR/toolchains/riscv32-linux-musl-cross"
export MUSL_SRC="$HOME/musl-cross-make/musl-1.2.6"
export PATH="$HOME/.cargo/bin:$RISCV32_MUSL_CROSS/bin:$PATH"
unset RUSTFLAGS
cargo xtask starry build --preset esp32s31
kernel="$PWD/target/riscv32imac-unknown-none-elf/release/starryos.bin"
test -s "$kernel"
umask 077
keys="$S31_DIR/stage3-keys"
mkdir -p "$keys" "$board/out"
test -f "$keys/ssh_test" || ssh-keygen -q -t ed25519 -N '' -f "$keys/ssh_test"
host="$keys/dropbear_ed25519_host_key"
test -f "$host" || dropbearkey -t ed25519 -f "$host"
bash "$board/tools/make_network_rootfs.sh" "$FLASH_IMAGE" "$keys/ssh_test.pub" "$host" "$board/out/network.ext2"
bash "$board/tools/make_payload.sh" "$kernel" "$board/out/network.ext2" "$board/out/tgoskits.bin"
```

根盘和载荷包含本机生成的服务器私钥，请只保留在本地。首次部署需按[双 hart 启动实验](https://github.com/XiaoZi-Li/StarryOS-ESP32S31-port/blob/main/stage2-riscv32/experiment-10-smp-hart0.md)准备匹配的 OpenSBI 与 SMP loader。保留完整备份，并确认启动日志中出现 `s31-smp-loader`、`OpenSBI v1.9` 和两个 hart。**只有已确认使用 11 MiB 窗口的 StarryOS 引导链时**，才能按打包脚本提示将载荷写入 `0x210000`，将 12 字节清单写入 `0xD0FFF4`。串口号以本机桥接器为准。勿把这两个区段直接写入 Linux 或 FreeRTOS 布局。

## 串口

使用 115200 8N1，输入以 LF 结束。每条命令等待输出和下一个提示符，保留从复位开始的串口记录。核对架构、命令结果、计数、退出状态和最后的回显。

```sh
uname -a
ls /
ps
free
cat /proc/meminfo
echo abc | grep abc
cd /tmp && echo hi > test.txt && cat test.txt
cd /
sleep 1 & p=$!; wait $p; echo bg=$?
smp_stress 300; echo SMP_RC=$?
echo AFTER_SMP
ps
```

在板级仓库执行 `python3 tools/check_s31.py --serial boot.log`。脚本检查启动标志、最终原子和锁计数、校验和、双核加速以及命令返回结果。请使用单次启动记录，包含上述两条带 `SMP` 的命令。仅出现 shell 提示符不足以证明用户程序成功。

## 有线网络

仅适用于已应用 GMAC 补丁的版本。上电前用 RJ45 直连电脑，电脑设 `192.168.1.50/24`。启动日志要先出现 YT8531 协商结果和 `eth0`。未接线时本版跳过注册，接线后请复位。

本轮验证通过的方式是在串口单独执行 `httpd -f -p 80 -h /www &`，再从电脑访问首页和状态接口。若使用旧的 19 字节文本首页根盘，CGI 会返回 404，需按上文生成包含网页和 CGI 的根盘。120 已验证 HTTP，尚未验证 SSH。双服务试验请在另一次启动执行 `/bin/start-services`，观察能否返回提示符，再执行 `ps` 检查两个进程。本轮双服务脚本曾停住超过 30 秒。若要单独测吞吐，在新一次启动的串口执行 `iperf3 -4 -s`，避免其它服务抢占内存。下面的命令在电脑上运行。使用自己创建根盘时的密钥目录。

```bash
ip=192.168.1.51
curl -fsS --noproxy '*' -m 12 -o /dev/null -w '%{http_code}\n' "http://$ip/"
curl -fsS --noproxy '*' -m 25 "http://$ip/cgi-bin/status" | python3 -m json.tool
dropbearkey -y -f "$keys/dropbear_ed25519_host_key" | awk -v host="$ip" '$1=="ssh-ed25519" {print host, $1, $2}' > "$keys/s31_known_hosts"
ssh -T -o BatchMode=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile="$keys/s31_known_hosts" -o IdentitiesOnly=yes -i "$keys/ssh_test" root@"$ip" 'echo SSH_OK; uname -a; ps'
```

确认首页返回 200，CGI 返回可解析的 JSON，两次请求之间 IRQ 和帧计数递增。SSH 需要实际收到命令的输出。测速时板子为服务端，`-R` 表示板子发送。请用同一台电脑、同一条网线、同一版客户端，保存每轮的 JSON。超时或参数不符的报告单独标记为失败。

```bash
for i in 1 2 3; do
    timeout 30 iperf3 -4 -c "$ip" -P 1 -l 8192 -t 10 -J > "rx-$i.json"
    sleep 4
    timeout 30 iperf3 -4 -c "$ip" -P 1 -l 8192 -t 10 -J -R > "tx-$i.json"
    sleep 4
done
python3 "$board/tools/check_s31.py" --rx rx-{1,2,3}.json --tx tx-{1,2,3}.json
```

脚本使用 `end.sum_received.bits_per_second`，按每个方向取中位数。千兆协商速率和 TCP 有效吞吐分开记录。
