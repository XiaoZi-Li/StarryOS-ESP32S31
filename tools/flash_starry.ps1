# Flash / back up / restore the ESP32-S31 board (Windows + esptool).
#
#   .\flash_starry.ps1 -Action backup     read the full 16 MiB flash to .\backups
#   .\flash_starry.ps1 -Action flash      write the StarryOS payload into the
#                                         fixed loader window (0x210000) and the
#                                         size/CRC manifest (0xD0FFF4)
#   .\flash_starry.ps1 -Action restore    write the latest full backup back
#   .\flash_starry.ps1 -Action erase      erase the whole flash (danger)
#
# Requires: python with esptool (`python -m esptool version` must work).
# The flash already contains the vendor ESP-IDF loader / OpenSBI / partition
# table. The payload window is read by our loader (loader-smp) with raw flash
# reads, so it is independent of the vendor 4 MiB `linux` partition. Writing
# it overwrites the vendor rootfs partition; restore from a backup to get the
# vendor Linux image back.

param(
  [ValidateSet('flash', 'backup', 'restore', 'erase')]
  [string]$Action = 'flash',
  [string]$Port = 'COM10',
  [int]$Baud = 921600,
  [string]$Python = 'python',
  [string]$Payload = (Join-Path $PSScriptRoot '..\out\StarryOS_esp32s31_payload.bin'),
  [string]$BackupDir = (Join-Path $PSScriptRoot '..\backups'),
  [string]$Backup = '',
  [int]$FlashSize = 0x1000000
)

$ErrorActionPreference = 'Stop'
$pythonModule = @('-m', 'esptool', '--chip', 'esp32s31', '-p', $Port, '-b', "$Baud")

function Invoke-Esptool {
  param([string[]]$Arguments)
  & $Python @pythonModule @Arguments
  if ($LASTEXITCODE -ne 0) { throw "esptool failed with exit code $LASTEXITCODE" }
}

& $Python -m esptool version *> $null
if ($LASTEXITCODE -ne 0) {
  throw "esptool is not available for '$Python'. Install it (pip install esptool) or pass -Python <path>."
}

switch ($Action) {
  'flash' {
    if (-not (Test-Path $Payload)) { throw "payload not found: $Payload" }
    $size = (Get-Item $Payload).Length
    if ($size -le 0x200000 -or $size -gt 0xAFF000) {
      throw ("unexpected payload size 0x{0:X}; build it with tools/make_payload.sh" -f $size)
    }

    # Always regenerate the manifest from the payload so a stale CRC cannot
    # survive an edit to the binary.
    $manifest = Join-Path $env:TEMP ("s31_manifest_{0}.bin" -f ([guid]::NewGuid().ToString('N')))
    & $Python (Join-Path $PSScriptRoot 's31_manifest.py') $Payload $manifest
    if ($LASTEXITCODE -ne 0) { throw 'failed to generate the size/CRC manifest' }

    Write-Host "writing $size bytes to the loader window (0x210000)" -ForegroundColor Cyan
    Invoke-Esptool @('write-flash', '0x210000', $Payload, '0xD0FFF4', $manifest)
    Remove-Item $manifest -Force
    Write-Host 'flash done. open the serial console at 115200 8N1 and press RESET.' -ForegroundColor Green
  }

  'backup' {
    if (-not (Test-Path $BackupDir)) { New-Item -ItemType Directory -Force $BackupDir | Out-Null }
    $stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
    $out = Join-Path $BackupDir "s31_full_flash_$stamp.bin"
    Write-Host "reading the full flash to $out" -ForegroundColor Cyan
    Invoke-Esptool @('read-flash', '0x0', ('0x{0:X}' -f $FlashSize), $out)
    $hash = (Get-FileHash $out -Algorithm SHA256).Hash
    Write-Host ("done: {0} bytes, SHA256 {1}" -f (Get-Item $out).Length, $hash) -ForegroundColor Green
  }

  'restore' {
    if (-not $Backup) {
      $latest = Get-ChildItem $BackupDir -Filter 's31_full_flash_*.bin' -ErrorAction SilentlyContinue |
                Sort-Object LastWriteTime -Descending | Select-Object -First 1
      if (-not $latest) { throw "no s31_full_flash_*.bin in $BackupDir (run -Action backup first)" }
      $Backup = $latest.FullName
    }
    Write-Host "restoring $Backup" -ForegroundColor Yellow
    Invoke-Esptool @('write-flash', '--flash-mode', 'dio', '--flash-freq', '80m', '--flash-size', '16MB', '0x0', $Backup)
    Write-Host 'restore done.' -ForegroundColor Green
  }

  'erase' {
    Write-Host 'erasing the whole flash (the board will not boot until reflashed)' -ForegroundColor Red
    Invoke-Esptool @('erase-flash')
  }
}
