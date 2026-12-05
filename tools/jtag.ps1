# JTAG through the Pico (pico\xvc-firmware: GP6 TMS, GP7 TCK, GP8 TDO, GP9 TDI) and tools\xvcd.py.
#   .\tools\jtag.ps1                     scan the chain
#   .\tools\jtag.ps1 program [file.bit]  load a bitstream into the PL over JTAG (default dist\ebaz_base.bit)
#   .\tools\jtag.ps1 reset               press the board's RESET button over JTAG (Zynq system reset)
#   .\tools\jtag.ps1 stop                stop the XVC and hardware servers
#
# Programming the PL while our Linux runs: anything touching PL registers during the reload stalls the
# CPU, so the dashboard is stopped first (telnet). Ethernet drops while the fabric is replaced.
#   .\tools\jtag.ps1 ila [mrx|mtx]      capture an Ethernet frame on the MII wires with the ILA and decode it
#                                        (needs a bitstream built with tools\build.ps1 -Ila, and some traffic)
param([ValidateSet('scan', 'program', 'reset', 'stop', 'ila')][string]$Cmd = 'scan', [string]$Bit)
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$viv  = 'C:\AMDDesignTools\2025.2\Vivado\bin'
$work = Join-Path $env:LOCALAPPDATA 'EBAZ4203\jtag'
New-Item -ItemType Directory -Force $work | Out-Null

function Get-Xvcd { Get-CimInstance Win32_Process -Filter "Name like 'python%'" | Where-Object { $_.CommandLine -match 'xvcd\.py' } }
function Stop-Servers {
    Get-Xvcd | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    Get-Process xvcd-pico, hw_server -ErrorAction SilentlyContinue | Stop-Process -Force
}
if ($Cmd -eq 'stop') { Stop-Servers; 'stopped'; return }

# Our XVC server stays up between sessions (it cleans up per connection). The old xvcd-pico.exe must
# not run at the same time: both would claim the Pico.
Get-Process xvcd-pico -ErrorAction SilentlyContinue | Stop-Process -Force
if (-not (Get-Xvcd)) {
    Start-Process -FilePath python -ArgumentList "`"$PSScriptRoot\xvcd.py`"" -WindowStyle Hidden `
        -RedirectStandardOutput "$work\xvcd.log" -RedirectStandardError "$work\xvcd.err"
    $t = Get-Date
    while (-not (Get-NetTCPConnection -LocalPort 2542 -State Listen -ErrorAction SilentlyContinue)) {
        if (((Get-Date) - $t).TotalSeconds -gt 15) { Get-Content "$work\xvcd.err" -ErrorAction SilentlyContinue; throw "xvcd.py did not start" }
        Start-Sleep -Milliseconds 300
    }
}
Get-Process hw_server -ErrorAction SilentlyContinue | Stop-Process -Force    # a fresh one per session

if ($Cmd -eq 'reset') {
    Copy-Item (Join-Path $PSScriptRoot 'jtag_cleanup.tcl') "$work\jtag_cleanup.tcl" -Force
    Push-Location $work
    try { $o = & "$viv\xsdb.bat" "$work\jtag_cleanup.tcl" reset 2>&1 } finally { Pop-Location }
    Get-Process hw_server -ErrorAction SilentlyContinue | Stop-Process -Force
    if (($o | Out-String) -match 'system reset issued') { 'JTAG reset done'; exit 0 }
    $o | Select-Object -Last 6; 'JTAG reset FAILED'; exit 1
}

Start-Process -FilePath "$viv\hw_server.bat" -ArgumentList '-s tcp::3121' -WindowStyle Hidden
Start-Sleep 6

if ($Cmd -eq 'ila') {
    $dir = if ($Bit) { $Bit } else { 'mrx' }
    $ltx = Join-Path $repo 'dist\ebaz_base.ltx'
    if (-not (Test-Path $ltx)) { throw "no dist\ebaz_base.ltx: build with tools\build.ps1 -Ila and load that bitstream" }
    Copy-Item $ltx "$work\probes.ltx" -Force
    Push-Location $work
    try {
        & "$viv\vivado.bat" -mode batch -nojournal -log ila.log -source (Join-Path $PSScriptRoot 'ila.tcl') `
            -tclargs "$work\probes.ltx".Replace('\', '/') "$work\ila.csv".Replace('\', '/') $dir |
            Select-String -Pattern '^ILA|ERROR' | ForEach-Object { $_.Line }
    } finally { Pop-Location; Get-Process hw_server -ErrorAction SilentlyContinue | Stop-Process -Force }
    if (Test-Path "$work\ila.csv") {
        Copy-Item "$work\ila.csv" (Join-Path $repo 'dist\ila.csv') -Force
        python (Join-Path $PSScriptRoot 'ila_decode.py') "$work\ila.csv" $dir
    }
    return
}

$args_ = @($Cmd)
if ($Cmd -eq 'program') {
    if (-not $Bit) { $Bit = Join-Path $repo 'dist\ebaz_base.bit' }
    # Vivado reads local paths only: stage the bitstream (and debug probes file, if any) locally
    $stage = Join-Path $work 'stage'
    New-Item -ItemType Directory -Force $stage | Out-Null
    Copy-Item $Bit "$stage\design.bit" -Force
    $args_ += "$stage\design.bit".Replace('\', '/')
    $ltx = [IO.Path]::ChangeExtension($Bit, '.ltx')
    if (Test-Path $ltx) { Copy-Item $ltx "$stage\design.ltx" -Force; $args_ += "$stage\design.ltx".Replace('\', '/') }
    try {                                    # quiet the board's PL users first
        $s = New-Object Net.Sockets.TcpClient
        if ($s.ConnectAsync('10.42.0.20', 23).Wait(1500)) {
            $w = $s.GetStream(); Start-Sleep -Milliseconds 500
            $b = [Text.Encoding]::ASCII.GetBytes("killall webdash ditherpwm pkt 2>/dev/null`n"); $w.Write($b, 0, $b.Length)
            Start-Sleep -Milliseconds 500; 'stopped PL users on the board (webdash)'
        }
        $s.Close()
    } catch { }
}
Push-Location $work
try {
    & "$viv\vivado.bat" -mode batch -nojournal -log jtag.log -source (Join-Path $PSScriptRoot 'jtag.tcl') -tclargs @args_ |
        Select-String -Pattern '^JTAG|ERROR' | ForEach-Object { $_.Line }
} finally {
    Pop-Location
    Get-Process hw_server -ErrorAction SilentlyContinue | Stop-Process -Force
}
