# Build the Pico JTAG/console firmware (pico\xvc-firmware) and optionally flash it.
#   powershell -File pico\build-firmware.ps1            -> dist\pico\xvcPico-ebaz.uf2
#   powershell -File pico\build-firmware.ps1 -Flash     also flash it (see below)
#
# Tools are portable copies under %LOCALAPPDATA%\EBAZ4203\pico\tools (Arm GCC 14.2.rel1, CMake 3.31.12,
# Ninja 1.13.2, Pico SDK 2.3.1 + its pinned TinyUSB) and picotool 2.3.1 in Downloads\EBAZ4203\picotool.
# Flashing: the Pico is rebooted into its bootloader by opening the COM port at 1200 baud (firmware
# built from this source supports that). With older firmware, hold BOOTSEL while replugging the Pico.
# The UF2 is then copied to the RPI-RP2 drive that appears.
param([switch]$Flash, [string]$Port = 'COM4')
$ErrorActionPreference = 'Stop'

$repo  = Split-Path -Parent $PSScriptRoot
$tools = Join-Path $env:LOCALAPPDATA 'EBAZ4203\pico\tools'
$sdk   = (Get-ChildItem "$tools\pico-sdk" -Directory | Select-Object -First 1).FullName
$cmake = (Get-ChildItem "$tools\cmake" -Recurse -Filter cmake.exe | Select-Object -First 1).FullName
$picotoolDir = Join-Path $env:USERPROFILE 'Downloads\EBAZ4203\picotool\picotool'
foreach ($p in $sdk, $cmake, "$tools\ninja\ninja.exe", "$tools\arm\bin\arm-none-eabi-gcc.exe", "$picotoolDir\picotoolConfig.cmake") {
    if (-not $p -or -not (Test-Path $p)) { throw "missing tool: $p" }
}
$env:PATH = "$tools\arm\bin;$tools\ninja;$(Split-Path $cmake);$picotoolDir;$env:PATH"
$env:PICO_SDK_PATH = $sdk

$work = Join-Path $env:LOCALAPPDATA 'EBAZ4203\pico\build'
if (Test-Path $work) { Remove-Item $work -Recurse -Force }
New-Item -ItemType Directory "$work\src", "$work\out" | Out-Null
Copy-Item "$repo\pico\xvc-firmware\*" "$work\src"
& $cmake -S "$work\src" -B "$work\out" -G Ninja -DPICO_BOARD=pico -DPICO_SDK_PATH="$sdk" `
    -DPICO_TOOLCHAIN_PATH="$tools\arm" -Dpicotool_DIR="$picotoolDir" -DCMAKE_BUILD_TYPE=Release | Out-Host
if ($LASTEXITCODE) { throw "cmake configure failed" }
& $cmake --build "$work\out" | Out-Host
if ($LASTEXITCODE) { throw "build failed" }
$dist = Join-Path $repo 'dist\pico'
New-Item -ItemType Directory -Force $dist | Out-Null
Copy-Item "$work\out\xvcPico.uf2" "$dist\xvcPico-ebaz.uf2" -Force
Write-Host "built $dist\xvcPico-ebaz.uf2 ($((Get-Item "$dist\xvcPico-ebaz.uf2").Length) bytes)"

if ($Flash) {
    $drive = { Get-Volume -ErrorAction SilentlyContinue | Where-Object FileSystemLabel -eq 'RPI-RP2' | Select-Object -First 1 }
    if (-not (& $drive)) {
        Write-Host "asking $Port to reboot the Pico into its bootloader (1200 baud touch)..."
        try { $sp = New-Object System.IO.Ports.SerialPort $Port, 1200; $sp.Open(); Start-Sleep -Milliseconds 300; $sp.Close() } catch { Write-Host "  could not open ${Port}: $_" }
    }
    $t0 = Get-Date
    while (-not (& $drive) -and ((Get-Date) - $t0).TotalSeconds -lt 600) {
        if (((Get-Date) - $t0).TotalSeconds -gt 10) { Write-Host -NoNewline "`rwaiting for the RPI-RP2 drive: hold BOOTSEL on the Pico and replug its USB cable..." }
        Start-Sleep 1
    }
    $v = & $drive
    if (-not $v) { throw "no RPI-RP2 drive appeared" }
    Copy-Item "$dist\xvcPico-ebaz.uf2" "$($v.DriveLetter):\"
    Write-Host "`nflashed via $($v.DriveLetter):  the Pico reboots into the new firmware"
}
