# NOTICE

本仓库只包含移植补丁、脚本和文档。**不包含**任何原厂固件、内核二进制、
BusyBox 或 musl libc 的二进制发行物。

## 上游与第三方代码

补丁 `patches/esp32s31-port.patch` 中的代码来自以下项目及其依赖，
各自保留原有许可证：

| 组件 | 来源 | 许可证 |
|---|---|---|
| StarryOS 内核与 `src/` | https://github.com/Starry-OS/StarryOS（commit `2e075ac`） | Apache-2.0 |
| `patches/axcpu`、`axhal`、`axruntime`、`axtask`、`axsync`、`axdriver` 等 | ArceOS 生态 crate，经本地修改 | Apache-2.0 |
| `patches/page_table_multiarch`、`page_table_entry` | ArceOS 生态 crate，经本地修改 | Apache-2.0 |
| `patches/lwext4_rust` | https://github.com/arceos-org/lwext4_rust，内含 lwext4 C 库 | **GPL-2.0**（见目录内 `LICENSE.GPLv2`） |
| `patches/axplat-esp32s31`、`axplat-riscv32-qemu-virt` | 本移植新增 | 随 StarryOS，Apache-2.0 |

`patches/lwext4_rust` 含 GPL-2.0 代码。如果你再分发包含该目录的源码或二进制，
需要同时满足 GPL-2.0 的条款。

## 不随仓库分发的二进制

| 二进制 | 来源 | 许可证 | 获取方式 |
|---|---|---|---|
| `busybox` | 原厂 ESP32-S31 Linux 固件 | GPL-2.0 | 用 `tools/extract_userland.sh` 从你下载的原厂镜像提取 |
| `libc.so`（musl） | 同上 | MIT | 同上 |
| ESP-IDF loader / OpenSBI / 分区表 | 原厂固件或 annoyedmilk 的发行版 | 各自许可证 | 见 README 路径 A |
| `OpenSBI` | https://github.com/riscv-software-src/opensbi | BSD-2-Clause | 由原厂固件提供 |

## 参考

- annoyedmilk/esp32-s31-linux：https://github.com/annoyedmilk/esp32-s31-linux
- StarryOS：https://github.com/Starry-OS/StarryOS
- musl-cross-make：https://github.com/richfelker/musl-cross-make
- esptool：https://github.com/espressif/esptool
