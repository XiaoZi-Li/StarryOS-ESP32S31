# ESP32-S31 语音助手试用

## 找喇叭和插座

两个 USB-C 口朝下、网口朝右。左上角印有 **SPK** 的白色座子是 **J9**，见下图 **15 号**。找 **4 Ω、3 W 无源小喇叭**，带 **1.25 mm 间距的两针插头**，核对插头壳体和卡扣。断电后插入，喇叭两线接功放两路输出，不要将其中一根接板上地线。[乐鑫用户指南](https://docs.espressif.com/projects/esp-dev-kits/zh_CN/latest/esp32s31/esp32-s31-function-coreboard-1/user_guide.html) · [原理图第 3 页](https://dl.espressif.com/schematics/esp32-s31-function-coreboard-1-schematics.pdf#page=3)

![官方实物图，15 号白色 Speaker Output Port](../docs/s31-front.png)

## 试音顺序

保留 132，无需切换固件。关闭其他占用 COM6 的监视器，接好 USB-UART 线。问答需要先接直连网线，PC 为 192.168.1.50/24，板子为 192.168.1.51。上电后等 12 秒。双击 [Voice.cmd](Voice.cmd)，每次执行一项。

扬声器接入 J9 后，可以先运行 `Voice.cmd tone`。最近一次 132 实板复测返回 `VOICE tone PASS rc=0`，但响度和失真仍需人工听音确认。语音助手回答的本地 TTS 峰值已从 12000 调整到 24000，约增加 6 dB，板端固件保持 132。

## 空格键网页入口

已增加本地网页入口 [Web.cmd](Web.cmd) 和 [webapp.py](webapp.py)。启动后打开 `http://127.0.0.1:15932/`，按空格会触发板端 `s31voice ask`。板子负责麦克风录音和 J9 扬声器播放，电脑本地运行 SenseVoice、Qwen3.5 和中文 TTS。页面本身不申请浏览器麦克风权限，也不连接云端。

网页服务启动时预热一次 Ollama、SenseVoice 和串口会话，后续空格不会重新启动模型或复位板子。页面按下空格后会等待板端启动倒计时，再对着板载麦克风说一句短问题。每轮问答最多运行 130 秒，同一时间只允许一轮。

网页的“配置电脑、板端和模型”面板可以修改串口、ASR 模型目录、Python 环境、TTS 峰值、VAD 和模型提供方。默认使用本机 Ollama，也支持 OpenAI 兼容接口。API key 只保存在 `%LOCALAPPDATA%\S31Voice\config.json`，示例配置见 `config.example.json`，不会提交到仓库。修改配置后重启 `Web.cmd`。

| 编号 | 串口程序 | 如何验证 |
|---|---|---|
| 1 | s31voice tone | 听两种音调。初始音量较低 |
| 2 | s31voice echo | 倒计时结束后，对着板载麦克风说两秒话，听回放有无卡顿或失真 |
| 3 | s31voice demo | 板子经网线请求演示。PC 合成并识别“中国的首都是哪里？”，本地模型回答后，板子播放中文答案 |
| 4 | s31voice ask | 看到“现在说话”后，在两秒内问一个短问题。首次预热可能需要几分钟 |
| 5 | s31voice probe | 期望读到 id=8311 |
| 6 | s31voice test | 逐样本数字回环、麦克风采样、原样回放 |

也可以在本目录运行 `Voice.cmd tone`、`Voice.cmd echo`、`Voice.cmd demo`、`Voice.cmd ask`。设备 TX 发送完成且 FIFO 空闲后才回传 DONE，实际响度和音质需听音确认。单独使用串口命令时，demo 和 ask 需要先启动 PC 网关。

## 运行环境

Windows 入口用本机 ESP-IDF Python 3.11 和统一管理器识别 USB 串口。PC 复用 HuiLun_Robot Python 3.10 环境、SenseVoice int8、中文系统语音和本地 qwen3.5:latest。用 S31_PYTHON、S31_ASR 可指定路径。模型由 PC 上的 Ollama 提供，板端通过有线 TCP 使用服务，无需云账户或 API 密钥。

网关只绑定直连网口，接收板子单次请求，默认只收合成演示请求。选 4 时启用真实语音识别，录音只在内存中处理。真实问题和答案不写网关日志。问句最多 2 秒，回答最多 6 秒。当前为单次问答，没有持续监听、唤醒词或多轮记忆。仅在隔离直连环境使用。

## 开发和复测

[硬件和测试设计](DESIGN.md) · [五轮统计](results.json) · [实板交接](../docs/HANDOFF-Stage4-132.md) · [132 对 128 补丁](tgoskits-132.patch)

上游拆分的最小候选见 [stage4/pr-minimal](pr-minimal/README.md)。它只验证 ES8311 配置和固定 PCM 几何，不代表平台绑定或语音助手已经进入上游。

WSL 源码在 `~/s31-audio/tgoskits`，基准是本地 fdcca266。补丁已应用，无需重复操作。StarryOS 和 Linux 运行同一个 [s31voice.c](s31voice.c) 编译产物。自动复测从交接区根目录执行。使用新的输出文件名。

```powershell
$py = 'C:\Espressif\python_env\idf6.1_py3.11_env\Scripts\python.exe'
Start-Process -WindowStyle Hidden -FilePath $py -ArgumentList '-B -X utf8 stage4/batch.py logs/stage4/retest.jsonl --rounds 5' -RedirectStandardOutput 'logs/stage4/retest.out' -RedirectStandardError 'logs/stage4/retest.err'
```

复核用 `python stage4/summarize.py 5 logs/stage4/retest.jsonl`。脚本检查有效轮数、录音摘要、样本数、DMA 状态、时序、回环误差和返回值。保留失败轮次。

## 本机重新构建

从交接区根目录用 WSL 执行。依赖 128 的私有根盘、已安装的 RV32 soft-float musl、Rust 工具链和原 BSP。每次使用新的输出目录名。以下命令只构建镜像。

```bash
bash stage4/app.sh
bash stage4/build.sh 132-rebuild
# 仅当还没有独立的 Linux 源码树时执行下一行。
LINUX_BUILD_DIR=$HOME/s31-audio/linux JOBS=5 bash StarryOS-ESP32S31-publish-1223/tools/build_linux_baseline.sh
bash stage4/linux.sh linux-rebuild
```

app.sh 写入独立根盘、回读比对并检查文件系统。build.sh 使用 `cargo xtask starry build --preset esp32s31`。linux.sh 将相同的 Rust 驱动逻辑编成独立目标文件，接入 Linux 的 miscdevice 和共享 SRAM。切换操作系统时按统一管理器的整片流程进行，不混用两套系统的载荷和引导链。
