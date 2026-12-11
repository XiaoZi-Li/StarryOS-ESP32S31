# 已知问题

当前镜像能满足阶段验收（上板启动 + 命令行可用），以下问题不影响主要功能，
但请知悉。

## 1. `free` / `/proc/meminfo` 的数值是占位值

`cat /proc/meminfo` 与 `free` 都能正常执行，但返回的是 pseudofs 的模板数据
（例如 `MemTotal` 32 GB、`free` 的 total 为 0），不是板子的真实内存。
偶发 `can't open '/proc/meminfo'`，重试通常成功；不影响系统。

## 2. `df` 在 `/proc` 上报 Bad address

pseudofs 没有实现 `statfs`，`df` 遍历到 `/proc` 时返回 EFAULT。
不影响其它命令。

## 3. 没有网络与 SSH

S31 的 Wi-Fi 固件跑在 hart 0，StarryOS 还没有网络驱动，也没有启用 `net-ng`
与 sshd。当前唯一的交互方式是串口控制台（115200 8N1）。

## 4. 单 hart

SMP 未启用：`max-cpu-num = 1`，只用 OpenSBI 交付的 hart 1。

## 5. 根文件系统是只读使用

ext2 ramdisk 支持读写，但没有 overlay；重启后所有修改丢失。

## 已修复

- **`cd` 进挂载点后重定向/执行外部命令触发 panic**（2026-12-11）：
  根因是 ESP32-S31 上存在两段空闲内存，第二段（内核 BSS 与 rootfs 之间的
  小段）被加入 slab 堆后，活动堆块会被提前当作空闲块复用，表现为
  `Arc<Mountpoint>` 被清零。修复：只使用最大空闲段，其余段跳过
  （`patches/axruntime`）。
