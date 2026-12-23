# 用同一套 RV32 用户态在 QEMU virt 验证

用新目录从[复现入口](README.md)应用 00 至 05，核对 128 的源码树。以下步骤只在独立目录进行。模拟器补丁将板级后端换成单 hart 的 virt 验证环境。物理板与模拟器使用同一个 StarryOS 文件表、管道、系统调用和内存回收实现，不能混刷产物。

## 平台差异

| 项目 | 实板 | QEMU 验证目录 |
|---|---|---|
| 处理器 | 双 hart，hart 1 启动 | 单 hart，hart 0 |
| 内核载入 | 0x50000000 | 0x80400000 |
| 受管理物理内存 | 14.5 MiB | 14.5 MiB，位于虚拟机 32 MiB 区域内 |
| 根盘 | 0x508E0000 | 0x80CE0000，同为 2172 KiB |
| 中断和串口 | S31 CLIC、UART0 | 标准 STIE、PLIC S 模式上下文、16550A |
| 程序可见性 | 厂商 SBI 指令缓存操作与跨核发布 | 单 hart 的 `fence.i` |
| 网络 | GMAC、PHY 和板端服务 | 不运行实板驱动或带密钥的根盘 |

## 独立复测

用能运行模组版 RV32IMAC + Zba/Zbb/Zbs 用户程序的 QEMU。实测版本为 11.1.4。准备一个 `userland` 目录，其中仅需该模组版的 `busybox` 和 `libc.so`。可以使用[提取工具](../../tools/extract_userland.sh)。交叉编译器目录和 `rust-objcopy` 加入当前终端的 PATH。

```bash
set -euo pipefail
board="$(cd ../StarryOS-ESP32S31 && pwd)"
test "$(git write-tree)" = ef71a711119c119e4aba72e0e862a79a1f0e0cd1
git apply --index "$board/patches/tgoskits/06-qemu-virt-only.patch"
test "$(git write-tree)" = b66998b022aa8df8803b523d3d087bf60bc453cc
export QEMU_RISCV32=qemu-system-riscv32
bash "$board/tools/qemu-rv32/run.sh" "$PWD" "$board/out/userland"
```

脚本从干净的用户态文件生成临时 ext2。PID 1 在动态 BusyBox shell 中验证系统标识、目录、重定向、排序、管道、非零退出和定时等待。命令成功后执行 `poweroff -f`。脚本检查三个标记、`Linux starry … riscv32`、虚拟机退出状态及 panic 等异常。单独看见最后一个标记仍可能是 PID 1 退出后的崩溃。

这个路径用于回归用户态。双核、CLIC、片上 DMA、RGMII 时序和 SSH 均需要实际硬件另测。
