# Run the ebaz_pl self-checking simulation with Vivado xsim. Scratch stays on a local disk.
param([string]$VivadoBin = 'C:\AMDDesignTools\2025.2\Vivado\bin')

$here = $PSScriptRoot
$work = Join-Path $env:LOCALAPPDATA 'EBAZ4203\sim'
if (Test-Path $work) { Remove-Item $work -Recurse -Force }
New-Item -ItemType Directory $work | Out-Null
Push-Location $work
try {
    $glbl = Join-Path (Split-Path $VivadoBin -Parent) 'data\verilog\src\glbl.v'
    $rtl = Get-ChildItem (Join-Path $here '..\rtl') -Filter *.v | ForEach-Object { $_.FullName }
    & "$VivadoBin\xvlog.bat" $rtl (Join-Path $here 'tb_ebaz_pl.v') $glbl | Out-Host
    & "$VivadoBin\xelab.bat" -debug off --timescale 1ns/1ps -L unisims_ver -s tb_sim work.tb_ebaz_pl work.glbl | Out-Host
    & "$VivadoBin\xsim.bat" tb_sim -runall | Select-String -Pattern '^(ok|FAIL|ALL|\d+ TEST|     |DBG|MON|ERROR|FATAL|Fatal)' | ForEach-Object { $_.Line }
} finally { Pop-Location }
