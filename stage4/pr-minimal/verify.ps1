$ErrorActionPreference = 'Stop'
$manifest = Join-Path $PSScriptRoot 'esp32s31-es8311/Cargo.toml'
cargo +stable test --manifest-path $manifest --offline
rustup run stable rustfmt --check (Join-Path $PSScriptRoot 'esp32s31-es8311/src/lib.rs')
Write-Output 'stage4 minimal slice: PASS'
