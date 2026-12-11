# prebuilt

在真机上验证过的部署包，用于不编译直接刷写。

| 文件 | 说明 |
|---|---|
| `StarryOS_esp32s31_payload.bin` | 内核（2 MiB 槽位）+ ext2 根文件系统（0x1FF000），共 0x3FF000 字节 |
| `StarryOS_esp32s31_payload.bin.manifest` | 12 字节 `'SIZE' + size + CRC32`，写到 flash `0x60FFF4` |
| `SHA256SUMS` | 校验和 |

构建来源：

- StarryOS `2e075accf4fb0aefdd1d252ebd9ccf29727d9923` + `patches/esp32s31-port.patch`
- Rust `nightly-2026-06-01`，target `riscv32imac-unknown-none-elf`
- 交叉工具链：musl-cross-make，GCC 11.2.0 + binutils 2.37
- 根文件系统：BusyBox 1.38 + musl libc，由 `tools/extract_userland.sh`
  从原厂 Linux 镜像提取后 `tools/make_rootfs.sh` 生成

验证结果（2026-12-11，ESP32-S31-Function-CoreBoard-1）：

- 上电约 3 秒进入 `/ #`
- `uname -a`、`ls /`、`cat /proc/meminfo`、`ps`、`free`、`echo` 均可正常执行
  （`free` / `meminfo` 的数值是占位值，见 `docs/known-issues.md`）
- `cd /tmp` 后用重定向创建文件、读回内容、再执行外部命令均正常
- `cd` 进 `/dev` 等其它挂载点同样正常
- RGB 心跳持续输出，无 panic

刷写：

```powershell
.\tools\flash_starry.ps1 -Action flash -Port COM10 `
  -Payload .\prebuilt\StarryOS_esp32s31_payload.bin
```
