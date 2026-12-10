# 常见问题排查

## 构建

### `MYPLAT=axplat-esp32s31 is not a valid platform package name`

`PLAT_CONFIG` 传的是相对路径，make 切到 `make/` 子目录后找不到。
用绝对路径：

```bash
PLAT_CONFIG="$PWD/patches/axplat-esp32s31/axconfig.toml"
```

`tools/build_kernel.sh` 已经处理好。另一个常见原因是 checkout 目录名不是
`StarryOS`，但脚本默认去 `$REPO/StarryOS` 找；用 `STARRYOS_DIR` 指定实际路径。

### `error[E0463]: can't find crate for core` / target not installed

```bash
rustup target add riscv32imac-unknown-none-elf --toolchain nightly-2026-06-01
```

### `lwext4_rust ... assertion failed: status.success()`

`build.rs` 执行 `make musl-generic` 失败，几乎都是找不到
`riscv32-linux-musl-gcc`。按 [REPRODUCE.md](../REPRODUCE.md) 第 3 步准备工具链，
或

```bash
RISCV32_MUSL_CROSS=/path/to/riscv32-linux-musl-cross ./tools/build_kernel.sh
```

### `rust-objcopy: Could not find tool: objcopy`

当前被选中的 toolchain 没装 `llvm-tools`：

```bash
rustup component add llvm-tools --toolchain nightly-2026-06-01
```

### 编译到一半报 nightly 版本相关错误

确认实际参与编译的是 `nightly-2026-06-01`：

```bash
RUSTUP_TOOLCHAIN=nightly-2026-06-01 rustc --version
```

上游 `rust-toolchain.toml` 固定的是 `nightly-2026-02-25`，本移植用它编译会失败；
`tools/build_kernel.sh` 通过 `RUSTUP_TOOLCHAIN` 覆盖。

## 刷写

### `No module named esptool`

```bash
python -m pip install esptool
```

或给 `flash_starry.ps1` 传 `-Python` 指向装有 esptool 的解释器
（例如 Espressif 的 Python 环境）。

### `could not open port COM10`

串口被串口助手 / 上一个 `serial_probe.ps1` 占用。关掉占用程序；必要时拔插 USB。

### 刷完起不来，loader 打印 CRC / magic 错误

manifest 与 payload 不匹配。用脚本刷写（会按 payload 重新生成 manifest）：

```powershell
.\tools\flash_starry.ps1 -Action flash
```

手工刷写时必须同时写 payload（`0x210000`）和 manifest（`0x60FFF4`）。
另外注意 `linux` 分区只有 4 MiB，payload 超过 `0x3FF000` 会被截断。

### 刷写后串口无输出

1. 确认波特率 115200 8N1，按了 RESET；
2. 确认刷的是 UART 口（不是 USB-OTG 口）；
3. 确认板子里还有原厂 loader / OpenSBI / 分区表（本仓库只覆盖 `linux` 分区）；
4. `.\tools\flash_starry.ps1 -Action restore` 回退原厂镜像验证硬件。

## 启动

### 卡在 `Domain0 Next Address : 0x50000000` 之后没有输出

多半是内核在早期就挂了：

- 内核构建时的 `MEM` 与 `axconfig.toml` 不一致；
- 内核镜像超过 2 MiB（`make_payload.sh` 会报错）；
- 用了旧的内核 + 旧的 rootfs 组合，先按 REPRODUCE 全量重建。

### 到了 `Enter user space` 但没有 `Welcome` / `/ #`

根文件系统有问题：

- `out/rootfs.ext2` 必须是 **0x1FF000** 字节（`make_rootfs.sh` 固定）；
- BusyBox 与 libc 必须来自同一份原厂镜像（`extract_userland.sh`）；
- `ld-musl-riscv32-sf.so.1` 软链必须指向 `libc.so`。

### `/hello` 正常但 shell 命令“卡住”

确认内核是最终版本（console 走 OpenSBI DBCN、Sv32 页表深拷贝）。
这些修复都在 `patches/esp32s31-port.patch` 里；如果你只应用了部分补丁，
会出现 fork 后 UART 失联或随机 Page Fault。

## 运行

### `cd /tmp` 后重定向创建文件 → panic

已知问题，见 [known-issues.md](known-issues.md) 第 1 节。避免在挂载点目录里
使用重定向。

### `free` 报 `can't open '/proc/meminfo'`

偶发，重试即可；`cat /proc/meminfo` 正常。
