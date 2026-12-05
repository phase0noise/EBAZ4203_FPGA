# EBAZ4203 development front door. Every task in one place; each one calls the real script.
#
#   .\dev.ps1 doctor                 check every tool, driver and connection this setup needs
#   .\dev.ps1 sim                    simulate the PL block (self-checking, ~5 min)
#   .\dev.ps1 build [-Ila]           build the bitstream (~25 min; refuses one that misses timing)
#   .\dev.ps1 apps                   compile the board programs and the boot images (kernel, tree, initramfs)
#   .\dev.ps1 boot                   load bitstream + our Linux into the board's RAM (no button needed)
#   .\dev.ps1 test                   hardware regression test (~2 min, needs our Linux running)
#   .\dev.ps1 all                    sim, build, apps, boot, test
#   .\dev.ps1 sh "cmd" ["cmd"...]     run commands on the board's Linux
#   .\dev.ps1 run <app> [args]       compile apps\<app>.c, send it to the board, run it
#   .\dev.ps1 jtag scan|program|reset|ila [mrx|mtx|node]|stop
#   .\dev.ps1 stream [args]          watch the telemetry stream the FPGA sends (tools\fpgastream.py)
#   .\dev.ps1 regs id|read|write|watch|rtt ...   FPGA registers over UDP, without the CPU
#   .\dev.ps1 pico [-Flash]          rebuild (and flash) the Pico console/JTAG firmware
#   .\dev.ps1 backup                 read-only copy of the board's NAND into backup\
#
# Docs: README.md, docs\workflow.md. Nothing here writes the board's flash.
param([Parameter(Position = 0)][string]$Task = 'help', [Parameter(ValueFromRemainingArguments = $true)][string[]]$Rest)
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$py = 'python'
function Invoke-Py { & $py @args; if ($LASTEXITCODE) { throw "failed: $args" } }
function Invoke-Ps([string]$script, [string[]]$a) {
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $script @a
    if ($LASTEXITCODE) { throw "failed: $script $a" }
}

function Test-Doctor {
    $fail = 0
    function Say([bool]$ok, [string]$what, [string]$hint = '', [switch]$Optional) {
        $tag = if ($ok) { 'ok  ' } elseif ($Optional) { 'warn' } else { 'MISS' }
        Write-Host ("{0}  {1,-44} {2}" -f $tag, $what, $(if (-not $ok) { $hint } else { '' }))
        if (-not $ok -and -not $Optional) { $script:fail++ }
    }
    $viv = 'C:\AMDDesignTools\2025.2\Vivado\bin'
    Say (Test-Path "$viv\vivado.bat") 'Vivado 2025.2' "install Vivado ML 2025.2 (Standard is enough) at C:\AMDDesignTools"
    Say (Test-Path "$viv\xsdb.bat") 'xsdb (JTAG reset)' 'part of Vivado 2025.2'
    $pyv = (& $py --version 2>&1) -join ''
    Say ($pyv -match 'Python 3') "python ($pyv)" 'install Python 3'
    foreach ($m in 'serial', 'fdt', 'usb', 'libusb_package') {
        & $py -c "import $m" 2>$null; Say ($LASTEXITCODE -eq 0) "python module $m" "python -m pip install --user -r tools\requirements.txt"
    }
    $zig = Join-Path $env:LOCALAPPDATA 'EBAZ4203\toolchain\zig'
    Say (Test-Path $zig) 'Zig (ARM C compiler for board programs)' 'downloads itself on the first .\dev.ps1 apps' -Optional
    $pt = Join-Path $env:LOCALAPPDATA 'EBAZ4203\pico\tools'
    Say (Test-Path "$pt\arm\bin\arm-none-eabi-gcc.exe") 'Pico firmware toolchain' 'only for .\dev.ps1 pico: see pico\build-firmware.ps1' -Optional
    $ports = [System.IO.Ports.SerialPort]::GetPortNames()
    Say ($ports -contains 'COM4') 'console COM4 (Pico bridge)' "found: $($ports -join ', ')"
    $usb = Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue | Where-Object { $_.InstanceId -match 'VID_2E8A&PID_000A&MI_03' }
    Say ($usb -and $usb.Status -eq 'OK') 'Pico JTAG interface (libusbK driver)' 'install the libusbK driver for interface 3 with Zadig' -Optional
    $ip = Get-NetIPAddress -IPAddress 10.42.0.10 -ErrorAction SilentlyContinue
    Say ([bool]$ip) 'VM address 10.42.0.10 on the board link' 'give the NIC cabled to the board 10.42.0.10/24'
    $fw = Get-NetFirewallRule -Enabled True -Direction Inbound -Action Allow -ErrorAction SilentlyContinue | Get-NetFirewallPortFilter |
        Where-Object { $_.Protocol -eq 'UDP' -and $_.LocalPort -eq '69' }
    Say ([bool]$fw) 'firewall: inbound UDP 69 (TFTP)' "admin: New-NetFirewallRule -DisplayName 'EBAZ TFTP' -Direction Inbound -Action Allow -Protocol UDP -LocalPort 69 -RemoteAddress 10.42.0.20"
    Say (Test-Path (Join-Path $root 'backup')) 'NAND backup in backup\' '.\dev.ps1 backup (read-only), keep it somewhere safe' -Optional
    $up = Test-Connection 10.42.0.20 -Count 1 -Quiet
    Say $up 'board running our Linux (10.42.0.20)' '.\dev.ps1 boot' -Optional
    if ($fail) { Write-Host "`n$fail required item(s) missing"; exit 1 } else { Write-Host "`nready" }
}

switch ($Task) {
    'doctor' { Test-Doctor }
    'sim'    { Invoke-Ps "$root\platform\sim\run_sim.ps1" @() }
    'build'  { Invoke-Ps "$root\tools\build.ps1" $Rest }
    'apps'   { Invoke-Py "$root\linux\make_boot.py" }
    'boot'   { Invoke-Py "$root\tools\ebaz.py" boot @Rest }
    'test'   { Invoke-Py "$root\tools\regress.py" }
    'all'    { & $PSCommandPath sim; & $PSCommandPath build @Rest; & $PSCommandPath apps; & $PSCommandPath boot; & $PSCommandPath test }
    'sh'     { Invoke-Py "$root\tools\ebaz.py" sh @Rest }
    'run'    { Invoke-Py "$root\tools\ebaz.py" run @Rest }
    'jtag'   { Invoke-Ps "$root\tools\jtag.ps1" $Rest }
    'stream' { Invoke-Py "$root\tools\fpgastream.py" @Rest }
    'regs'   { Invoke-Py "$root\tools\fpgaregs.py" @Rest }
    'pico'   { Invoke-Ps "$root\pico\build-firmware.ps1" $Rest }
    'backup' { Invoke-Py "$root\tools\ebaz.py" backup @Rest }
    default  { Get-Content $PSCommandPath | Select-Object -Skip 1 -First 18 | ForEach-Object { $_ -replace '^# ?', '' } }
}
