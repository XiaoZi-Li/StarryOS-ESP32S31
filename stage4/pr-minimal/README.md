# Stage 4 minimal upstream slice

This directory is a small, reproducible PR candidate for Issue [#3547](https://github.com/rcore-os/tgoskits/issues/3547). It is based on upstream `dev` at `c105516e` and keeps the three layers separate.

The complete layer map is in [SPLIT.md](SPLIT.md).

## This slice

`esp32s31-es8311` contains only the ES8311 register transaction contract and the fixed 16 kHz mono PCM/DMA geometry. It uses an injected register bus, has host-side tests, and does not depend on the private RV32 base port.

The slice deliberately excludes platform MMIO/I2C/GDMA binding, `/dev/s31pcm`, `/proc/s31json`, RV32 TCP policy, vendored crates, and the PC voice-assistant gateway. Those belong to later PRs with separate owners and validation.

## Reproduce

The isolated harness has no external dependency and can run with the local
Cargo cache completely offline. The eventual platform adapter will translate
this fixed configuration to the repository's `rdif-audio::Config`.

```powershell
cargo +stable test --manifest-path stage4/pr-minimal/esp32s31-es8311/Cargo.toml --offline
rustup run stable rustfmt --check stage4/pr-minimal/esp32s31-es8311/src/lib.rs
```

When the slice is copied into a clean tgoskits checkout, add the crate under the existing `drivers/audio` members and run `cargo test -p esp32s31-es8311`.

## Follow-up order

1. Submit the RV32/ESP32-S31 foundation separately after maintainers confirm its ownership and base revision.
2. Bind this codec core to S31 I2C, I2S, and GDMA through `rdif-audio` and the existing `/dev/snd` path.
3. Keep `s31voice` and the direct-link local gateway as a board validation/demo repository, with no credentials or raw logs in the driver PR.
