# compare.ps1 - side-by-side diff of two dwm-bench JSON results.
# Usage: powershell -ExecutionPolicy Bypass -File compare.ps1 -A results\win10_xxx.json -B results\win11_xxx.json
param([Parameter(Mandatory)][string]$A, [Parameter(Mandatory)][string]$B)
# NB: PowerShell variables are case-insensitive - $a would alias the [string]$A param and be cast back to a string.
$ja = Get-Content $A -Raw | ConvertFrom-Json
$jb = Get-Content $B -Raw | ConvertFrom-Json

Write-Host "`n=== CONFIG DIFFERENCES (only rows that differ) ===" -ForegroundColor Cyan
foreach ($p in $ja.Config.PSObject.Properties.Name) {
    $va = ($ja.Config.$p -join '; '); $vb = ($jb.Config.$p -join '; ')
    if ($va -ne $vb) { "{0,-22} A: {1}`n{2,-22} B: {3}" -f $p, $va, '', $vb | Write-Host }
}

foreach ($ph in 'Idle','Drag') {
    Write-Host "`n=== $($ph.ToUpper()) PHASE: DWM FRAME METRICS ===" -ForegroundColor Cyan
    "{0,-24} {1,18} {2,18}" -f 'Metric', "A ($($ja.Label))", "B ($($jb.Label))" | Write-Host
    foreach ($p in $ja.$ph.PSObject.Properties.Name) {
        if ($p -in 'Phase','Start','End','Drops') { continue }
        "{0,-24} {1,18} {2,18}" -f $p, $ja.$ph.$p, $jb.$ph.$p | Write-Host
    }
}

Write-Host "`n=== PERF COUNTERS (drag phase) ===" -ForegroundColor Cyan
if ($ja.Counters.drag -and $jb.Counters.drag) {
    foreach ($p in $ja.Counters.drag.PSObject.Properties.Name) {
        "{0,-24} {1,18} {2,18}" -f $p, $ja.Counters.drag.$p, $jb.Counters.drag.$p | Write-Host
    }
}
Write-Host "`nHow to read: compare EffectiveFps, LongFrames_Over1p5x, EstLostRefreshes, FrameInterval_P99/P999/Max."
Write-Host "High DPC/Interrupt max on B  -> driver/firmware (fTPM, chipset, GPU driver)."
Write-Host "High DwmGpu_Avg on B         -> compositing cost (transparency, MPO, HAGS, VRR)."
Write-Host "Idle-phase drops on B too    -> not drag related (refresh-rate/VRR/firmware)."
