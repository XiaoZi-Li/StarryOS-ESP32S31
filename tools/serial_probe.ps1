# Capture the ESP32-S31 serial console and optionally send shell commands.
#
#   .\serial_probe.ps1 -Reset -Seconds 20 -Log boot.log
#   .\serial_probe.ps1 -Reset -CommandLine "/hello; uname -a; ls /bin; ps"
#
# -Reset pulses RTS to reboot the board so the log starts at ESP-ROM.
# Commands are sent with CR, one per -IntervalMs.

param(
  [string]$Port = 'COM10',
  [int]$Baud = 115200,
  [string]$Log = (Join-Path $PSScriptRoot '..\out\serial.log'),
  [switch]$Reset,
  [int]$Seconds = 20,
  [string[]]$Commands = @(),
  [string]$CommandLine = '',
  [int]$BootWaitMs = 9000,
  [int]$IntervalMs = 1500,
  [int]$TailMs = 3000
)

if ($CommandLine -ne '') {
  $Commands = $CommandLine.Split(';')
}

$logDir = Split-Path -Parent $Log
if ($logDir -and -not (Test-Path $logDir)) { New-Item -ItemType Directory -Force $logDir | Out-Null }

$serial = New-Object System.IO.Ports.SerialPort($Port, $Baud, 'None', 8, 'One')
$serial.ReadTimeout = 200
try { $serial.Open() } catch { throw "cannot open ${Port}: $($_.Exception.Message)" }

$writer = New-Object System.IO.StreamWriter($Log, $false, [Text.Encoding]::UTF8)
$writer.AutoFlush = $true

function Pump([int]$Ms) {
  $sw = [Diagnostics.Stopwatch]::StartNew()
  while ($sw.ElapsedMilliseconds -lt $Ms) {
    $chunk = $serial.ReadExisting()
    if ($chunk.Length -gt 0) {
      Write-Host -NoNewline $chunk
      $writer.Write($chunk)
    } else {
      Start-Sleep -Milliseconds 30
    }
  }
}

if ($Reset) {
  $serial.DtrEnable = $false
  $serial.RtsEnable = $true
  Start-Sleep -Milliseconds 200
  $serial.RtsEnable = $false
}

if ($Commands.Count -eq 0) {
  Pump ($Seconds * 1000)
} else {
  Pump $BootWaitMs
  foreach ($cmd in $Commands) {
    Write-Host "`n--- sending: $cmd" -ForegroundColor Yellow
    $writer.Write("`n--- sending: $cmd`n")
    $serial.Write("$cmd`r")
    Pump $IntervalMs
  }
  Pump $TailMs
}

$writer.Close()
$serial.Close()
Write-Host "`nlog written to $Log" -ForegroundColor Green
