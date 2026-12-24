# 阶段四完整复现链

这份手册把前三阶段的可用性、阶段四音频、语音助手和回退边界串成一条
可核对的流程。目标是让接手者先证明原有 HTTP、SSH、SMP 能力仍在，再
进入音频和问答验收。

## 1. 固定输入

- 开发板为 ESP32-S31 Function-CoreBoard-1，UART 为 115200 8N1，默认 COM6。
- 电脑直连网口 `192.168.1.50/24`，板端为 `192.168.1.51/24`。
- StarryOS 132 全片 SHA-256 为
  `0c1bd5ced9d9ace5c24527df9a12fd7c0f8fe6e25059a72f997616190c516d19`。
- 阶段四固定格式为 16 kHz、单声道、S16_LE。板端用户程序为 `/bin/s31voice`。
- 原始整片、私钥、主机密钥和串口原始日志不进入仓库。根盘中的厂商
  BusyBox/musl 需从合法的原厂镜像或本机整片备份提取。

## 2. 先复现前三阶段同时可用

板子启动后先完成以下门槛，任何一项失败都停止音频验收：

```powershell
curl.exe --noproxy "*" -i http://192.168.1.51/
curl.exe --noproxy "*" http://192.168.1.51/cgi-bin/status
ssh -o IdentitiesOnly=yes root@192.168.1.51 "echo STAGE3_SSH_OK; uname -a; ps"
```

串口执行 `smp_stress 30`，要求 `PASS`、校验和 `89bec11a`，并检查 HTTP
和 SSH 在压力测试后仍可访问。132 已通过 5 轮 HTTP/SSH 并发音频测试和
30 轮双核测试，交接统计见 `../docs/HANDOFF-Stage4-132.md`。

## 3. 复现音频硬件链路

扬声器断电后接到 J9。保持 132，不为试音重新刷写。关闭其它 COM6 占用者，
从本目录运行：

```powershell
python -B -X utf8 board.py probe
python -B -X utf8 board.py test
python -B -X utf8 board.py tone
```

判定条件是芯片 ID `8311`、数字回环 76,000 个样本零差异、录音样本有变化、
TX DMA 完成且 FIFO 空闲。提示音要以实际 J9 听感确认。五轮统计和历史失败
样本见 `results.json` 与 `../docs/HANDOFF-Stage4-132.md`。

## 4. 复现本地语音助手

本机使用隔离直连网口和本地模型，不使用云端账号。首次网页启动会预热
SenseVoice、Qwen3.5 和中文 TTS。完成前三阶段门槛后：

```powershell
Web.cmd
```

打开 `http://127.0.0.1:15932/`，按空格触发板端 `s31voice ask`，对着板载
麦克风说短问题，回答从 J9 播放。板子负责录音和播放，PC 只做本地识别、
模型回答和语音合成。也可以用 `Voice.cmd demo` 做确定性合成问答。

网页服务会保持模型、网关和 COM6 会话，后续问答不会重复启动模型或复位板子。
当前问答是单轮模式，每轮完成后等待下一次空格。

## 5. 更换电脑和模型

网页里的配置面板可以修改 COM 口、ASR 模型目录、Python 环境、TTS 峰值、
VAD 阈值和模型提供方。默认配置见 `config.example.json`。实际配置写入
Windows `%LOCALAPPDATA%\S31Voice\config.json`，不会进入 Git。

模型提供方可以选择本机 Ollama 或 OpenAI 兼容接口。选择后者时只在本机
配置中填写 API key，网关只把识别后的文本发送到该接口，不上传原始 PCM。
VAD 目前是 PC 侧能量检测和静音裁剪，按键说话仍由网页触发板端录音。

板端轻量 ASR/TTS 是后续独立适配项。当前 132 的稳定链路继续使用板端音频
I/O、PC 本地识别/推理/合成，避免把未经实测的模型运行时混入已验收流程。

## 5. 可靠性与回退

- 源码还原顺序是前三阶段补丁 00 至 05，再应用 08、09、10 阶段四补丁。
- 每个阶段都以 `git write-tree`、构建日志、板端返回值和同板 Linux 对照为证据。
- 132 全片由统一管理器保存加密快照。需要切换时优先使用
  `E:\ESP\S31\s31.cmd starryos` 预览，确认摘要后才加 `--write`。
- 需要回退时使用历史快照前缀，例如
  `E:\ESP\S31\s31.cmd restore 3e6dd25a88682db5 --write`。不要混刷不同布局。

完整阶段四交接与 PR 拆分说明分别见 `../docs/HANDOFF-Stage4-132.md`、
`pr-minimal/SPLIT.md` 和上游 [PR #3554](https://github.com/rcore-os/tgoskits/pull/3554)。
