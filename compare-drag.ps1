# compare-drag.ps1 - side-by-side of two drag-bench.ps1 result files.
# Usage: powershell -ExecutionPolicy Bypass -File compare-drag.ps1 -A results\drag_win10_xxx.json -B results\drag_win11_xxx.json
param([Parameter(Mandatory)][string]$A, [Parameter(Mandatory)][string]$B)
$ja = Get-Content $A -Raw | ConvertFrom-Json
$jb = Get-Content $B -Raw | ConvertFrom-Json
Write-Host "A: $($ja.Config.OS) | driver $($ja.Config.GPUDriver) | HVCI $($ja.Config.HVCI_Running)"
Write-Host "B: $($jb.Config.OS) | driver $($jb.Config.GPUDriver) | HVCI $($jb.Config.HVCI_Running)"
$cols = 'HitchesPerSec','DwmMissedVblanks','Jumps_DoubleStep','Stalls_RepeatedFrame','UnevenStepPercent','Lag_CursorToScreen_P50Ms','Lag_CursorToScreen_P95Ms','Lag_CursorToWindowMgr_P50Ms'
foreach ($ra in $ja.Runs) {
    $rb = $jb.Runs | Where-Object { $_.Mode -eq $ra.Mode -and $_.InputRateHz -eq $ra.InputRateHz } | Select-Object -First 1
    if (-not $rb) { continue }
    Write-Host "`n=== $($ra.Mode) @ $($ra.InputRateHz) Hz ===" -ForegroundColor Cyan
    "{0,-30} {1,14} {2,14}" -f 'Metric', "A ($($ja.Label))", "B ($($jb.Label))" | Write-Host
    foreach ($c in $cols) { "{0,-30} {1,14} {2,14}" -f $c, $ra.$c, $rb.$c | Write-Host }
}
