# feat(audio): add a reviewable ES8311 core for ESP32-S31

关联 Issue 是 [#3547](https://github.com/rcore-os/tgoskits/issues/3547)

## 范围

这个 PR 只加入一个独立的 `esp32s31-es8311` `no_std` crate。它提供芯片 ID 探测、初始化和稳定寄存器回读事务，以及阶段四已经实测的 16 kHz、单声道、S16_LE 固定 PCM 几何。寄存器总线通过 trait 注入，主机测试不需要开发板。

## 明确不包含

- RV32/ESP32-S31 启动、页表、串口和平台基础移植
- I2C、I2S、AHB GDMA 的板级 MMIO 绑定
- 私有 `/dev/s31pcm` 或 `/proc/s31json`
- 按 `target_arch` 改写的共享网络缓冲
- 本机模型、网关、`s31voice` 和语音助手演示
- 凭据、原始串口日志、完整镜像

## 复现

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File stage4/pr-minimal/verify.ps1
git apply --check --whitespace=error stage4/pr-minimal/tgoskits-esp32s31-es8311.patch
```

验证包括 3 个主机测试，覆盖固定 SRAM 几何、错误芯片 ID、静音时序和寄存器回读。平台适配将在基础移植归属确认后作为第二个 PR，通过已有 `rdif-audio` 和 `/dev/snd` 走统一音频路径。语音助手和板端验证工具保持第三个 PR 或演示仓库。
