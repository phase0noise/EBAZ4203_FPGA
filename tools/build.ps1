# Build the platform bitstream. Vivado scratch stays on a local disk, never the UNC share.
#   .\tools\build.ps1                 -> dist\ebaz_base.bit
param([string]$Vivado = 'C:\AMDDesignTools\2025.2\Vivado\bin\vivado.bat', [switch]$Ila)

$repo  = Split-Path -Parent $PSScriptRoot
$stage = Join-Path $env:LOCALAPPDATA 'EBAZ4203\platform-build'
$dist  = Join-Path $repo 'dist'

if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
New-Item -ItemType Directory -Force $stage, "$stage\work", $dist | Out-Null
Copy-Item (Join-Path $repo 'platform') "$stage\platform" -Recurse

Push-Location "$stage\work"
try {
    & $Vivado -mode batch -source "$stage\platform\build.tcl" -tclargs "$stage\out" $(if ($Ila) { 'ila' } else { 'noila' }) `
        -log "$stage\vivado.log" -journal "$stage\vivado.jou" -notrace
    $ok = $LASTEXITCODE -eq 0 -and (Test-Path "$stage\out\ebaz_base.bit")
} finally { Pop-Location }

Copy-Item "$stage\vivado.log" $dist -Force -ErrorAction SilentlyContinue
if (-not $ok) { Write-Error "Vivado build failed; see $stage\vivado.log"; exit 1 }
if (-not $Ila) { Remove-Item "$dist\ebaz_base.ltx" -ErrorAction SilentlyContinue }
Copy-Item "$stage\out\*" $dist -Force
Write-Host "Built: $dist\ebaz_base.bit"
