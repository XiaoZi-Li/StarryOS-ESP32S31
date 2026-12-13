# 阶段二基础测例同板对照（2026-12-13）

任务书要求“完整基础测例集在板子上运行，结果与板上 Linux 一致”。本页记录同一块
ESP32-S31 上 StarryOS 与板上 Linux 7.3.7 执行同一组基础命令的逐项结果、差异和
复现方法。

## 测例来源与口径

- 训练营官方 StarryOS 测例位于 tgoskits 的 `test-suit/starryos/`，按 QEMU/板级
  wrapper 组织，板级配置面向 OrangePi 等 64 位板卡，没有 ESP32-S31 配置。
- 因此本页用“基础命令 + shell 语义”这一可移植子集作为同板对照口径：28 条
  BusyBox/shell 用例，直接对应官方用例中 `system` 一组所覆盖的用户态能力
  （文件读写、重定向、管道、fork/exec、退出码、信号、/proc）。
- 用例清单：`out/stage2_cmds.txt`（每行一条，带 `@@Txx` 标记）。
- 串口驱动：`out/stage2_run.ps1`，逐条发送并落盘，命令间隔 2.5 s。
  间隔不能过小：0.9 s 连续灌入会在第 17 条附近把控制台灌死（见 known-issues 第 7 条）。

## 运行记录（真机）

| 系统 | 镜像 | 日志 |
|---|---|---|
| StarryOS 双核网络版 | `out/fix-20261213-092738.bin`（CRC32 `0x6a8ca8a7`） | `out/stage2b-starry-20261213-094*.log` |
| 板上 Linux 7.3.7 基准 | `out/Linux-baseline.bin` | `out/stage2-linux-20261213-094459.log` |

## 逐项结果

“Linux 基准”一列用的是厂商单核设备树 + 内置 initramfs 的 iperf 基准镜像，
其 BusyBox 只带少量 applet（`ls`/`cat`/`uname`/`free`/`ps` 等），这是测例集
对照的主要限制，见文末。

| 用例 | StarryOS | Linux 基准 | 结论 |
|---|---|---|---|
| T01 `uname -s` | `Linux` | `Linux` | 一致 |
| T02 `ls /` | bin etc lost+found root sys www … | bin dev init lib proc sys tmp usr | 根盘不同，均正常 |
| T03 `cat /www/index.html` | 输出首页 | No such file | 根盘不同 |
| T04 `echo hello > /tmp/a.txt; cat` | `hello` | `hello` | 一致 |
| T05 `mkdir -p /tmp/d1; cd; pwd` | `mkdir: can't create directory '/': Invalid argument`，随后 cd 失败 | applet 缺失，cd 失败 | **StarryOS 缺陷**（见下） |
| T06 `cp` + `cmp` | cp 成功，`cmp` 缺失 | 两个 applet 都缺失 | 依赖 BusyBox 构建 |
| T07 `mv` + `ls /tmp` | 成功 | applet 缺失 | StarryOS 通过 |
| T08 `rm` + `test -e` | 输出 `GONE` | applet 缺失，`GONE` | StarryOS 通过 |
| T09 `printf … ; sort` | `a b c` | applet 缺失 | StarryOS 通过 |
| T10 `grep b` | `b` | applet 缺失 | StarryOS 通过 |
| T11 `wc -l` | `3 /tmp/s.txt` | applet 缺失 | StarryOS 通过 |
| T12 `head -n 1` | 首页首行 | applet 缺失 | StarryOS 通过 |
| T13 `sh -c 'exit 7'` | `RC_NONZERO` | `RC_NONZERO` | 一致 |
| T14 `false` | `FALSE_RC` | `FALSE_RC` | 一致 |
| T15 `true` | `TRUE_OK` | `TRUE_OK` | 一致 |
| T16 变量/赋值语义 | `value=42` | `value=42` | 一致 |
| T17 `for` 循环 | 3 行 `item` | 3 行 `item` | 一致 |
| T18 `ps \| head -n 3` | **无输出** | head 缺失 | **待查**（单独 `ps` 正常） |
| T19 `free` | 模板数值（total 0） | 真实数值 13188 KiB | 已知占位，见 known-issues 1 |
| T20 `head -n 3 /proc/meminfo` | 模板数值 | head 缺失 | 已知占位 |
| T21 `uname -a` | `Linux starry 10.0.0 …` | `Linux (none) 7.3.7 …` | 预期不同 |
| T22 `ls /bin \| wc -l` | `81` | wc 缺失 | StarryOS 通过 |
| T23 `echo abc \| tr a-z A-Z` | `tr: not found` | `tr: not found` | 一致（都缺） |
| T24 `date` | `Thu Jan 1 00:01:06 UTC 1970` | applet 缺失 | StarryOS 可执行，无 RTC |
| T25 `echo test \| md5sum` | 无输出 | applet 缺失 | **待查** |
| T26 `cat \| grep \| wc` | `1` | applet 缺失 | StarryOS 通过 |
| T27 `(cd /tmp; pwd)` | `/tmp` | `/tmp` | 一致 |
| T28 `seq 1 5` | `seq: not found` | `seq: not found` | 一致（都缺） |
| T29 `awk 'BEGIN{print 6*7}'` | `42` | applet 缺失 | StarryOS 通过 |
| T30 `sed -n 1p` | `b` | applet 缺失 | StarryOS 通过 |

## 明确结论

1. 凡基准镜像里也存在的 applet，行为与 Linux 一致：重定向、管道、fork/exec、
   `&&`/`||`、退出码、子 shell、循环、`test` 全部通过。
2. StarryOS 侧新暴露 3 个问题：
   - `mkdir -p <绝对路径>`：busybox 先对 `/` 调用 `mkdir("/")`，期望 `EEXIST`，
     StarryOS 返回 `EINVAL`，导致 `-p` 直接失败。属于 VFS/系统调用语义差异。
   - `ps | head -n 3` 无输出（单独 `ps` 正常），怀疑管道写端缓冲/关闭时序问题。
   - `echo test | md5sum` 无输出，需复跑确认是 applet 缺失还是管道问题。
3. 同板 Linux 逐字对照尚不完整：基准 initramfs 只带 iperf 所需的最小 applet。
   要满足“完整基础测例集与 Linux 一致”，需要重做一个带**同一份 BusyBox** 的
   Linux 根盘（ext2/U 盘或更大的 initramfs），再跑同一 `out/stage2_cmds.txt`。
   该步骤不改 StarryOS，只换 Linux 镜像，脚本已经就绪。
4. `free`、`/proc/meminfo`、`date` 的差异是已知占位/无 RTC，已在
   [known-issues.md](known-issues.md) 记录，不作为测例失败。
