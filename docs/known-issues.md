# 已知问题

当前镜像能满足阶段验收（上板启动 + 命令行可用），以下问题不影响主要功能，
但请知悉。

## 1. `cd` 进挂载点后重定向会触发内核 panic

复现：

```
/ # cd /tmp
/tmp # echo hi > t.txt
```

现象：文件不会创建，子进程退出时内核在 `Arc<Mountpoint>::drop_slow` 里
空指针写，触发 Supervisor Page Fault，随后系统不可用。

已经确认：

- `chdir` 解析出的 Location 本身是有效的（mountpoint dev=4，指针正常）；
- panic 时被析构的 `Mountpoint` 字段是垃圾值（dev=0、root=0x8）；
- 临时钉住 mountpoint（`mem::forget`）不能避免。

因此问题更可能在 `FsContext` 的克隆 / 进程退出回收路径，而不是普通挂载点释放。
**规避方式**：不要在 shell 里 `cd` 到挂载点（`/tmp` 等）后再用重定向创建文件；
cwd 保持在 `/` 时一切正常。需要写临时文件时用绝对路径，并先确认当前目录是 `/`。

## 2. `free` / `/proc/meminfo` 的数值是占位值

`cat /proc/meminfo` 与 `free` 都能正常执行，但返回的是 pseudofs 的模板数据
（例如 `MemTotal` 32 GB、`free` 的 total 为 0），不是板子的真实内存。
偶发 `can't open '/proc/meminfo'`，重试通常成功；不影响系统。

## 3. `df` 在 `/proc` 上报 Bad address

pseudofs 没有实现 `statfs`，`df` 遍历到 `/proc` 时返回 EFAULT。
不影响其它命令。

## 4. 没有网络与 SSH

S31 的 Wi-Fi 固件跑在 hart 0，StarryOS 还没有网络驱动，也没有启用 `net-ng`
与 sshd。当前唯一的交互方式是串口控制台（115200 8N1）。

## 5. 单 hart

SMP 未启用：`max-cpu-num = 1`，只用 OpenSBI 交付的 hart 1。

## 6. 根文件系统是只读使用

ext2 ramdisk 支持读写，但没有 overlay；重启后所有修改丢失。
