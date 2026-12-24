# 阶段四三层拆分

| 层 | 当前材料 | 依赖和边界 | 交付状态 |
| --- | --- | --- | --- |
| 基础移植 | `tgoskits-esp32s31` 的 `esp32s31-riscv32` 分支、132 构建记录和 `stage4/tgoskits-132.patch` | 负责 RV32、S31 启动、内存、串口、网络平台。需要维护者先确认归属和基线，不能再混入音频 PR | 保留本地验证材料，未向上游创建新 PR |
| 音频驱动 | `stage4/pr-minimal/tgoskits-esp32s31-es8311.patch` | 只负责 ES8311 寄存器合同和固定 PCM 几何。平台 I2C、I2S、GDMA 绑定留给基础确认后的第二个 PR，并接入 `rdif-audio` 和 `/dev/snd` | 最小候选已通过 3 个离线主机测试和 `git apply --check` |
| 语音助手 | `stage4/s31voice.c`、`stage4/gateway.py`、`stage4/Voice.cmd` | 负责板端演示、直连 PC 网关和本地模型。保留为验证工具或第三个 PR，不进入驱动核心 | 132 提示音数字链路和 TX 排空已确认，真人问答仍未验收 |

这样拆分后，任何一个 PR 都能单独说明构建输入、测试入口和未覆盖的硬件边界。`#3546` 继续保持 Draft，不能把它当作三层中的任意一层。
