# drag-bench.ps1 - measures the smoothness of what is DISPLAYED while a window moves (see dragbench.cs for the method).
# Runs a matrix of tests: the window moved by code (setpos) and real title-bar drags with mouse input at different rates.
# IT MOVES YOUR MOUSE AND HOLDS THE LEFT BUTTON. Don't touch the mouse/keyboard while it runs (~15 s per test).
# Run the SAME script on Windows 10 and Windows 11, then compare-drag.ps1 on the two JSON files.
# Usage: powershell -ExecutionPolicy Bypass -File drag-bench.ps1 -Label win11 [-Seconds 12] [-Tests setpos:60,mouse:125,mouse:500,mouse:1000]
param(
    [string]$Label = "",
    [int]$Seconds = 12,
    [int]$IdleSeconds = 2,
    [int]$Speed = 1500,
    # setpos uses 1000 Hz on purpose: at ~60 Hz the update timer beats against vblank and creates fake 0/2-step frames
    [string[]]$Tests = @('setpos:1000', 'mouse:125', 'mouse:500', 'mouse:1000'),
    [string]$OutDir = (Join-Path $PSScriptRoot "results")
)
$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
Add-Type -Path (Join-Path $PSScriptRoot 'dragbench.cs') -ReferencedAssemblies System.Windows.Forms, System.Drawing
[void][DragBench]::SetProcessDPIAware()

$os = Get-CimInstance Win32_OperatingSystem
$gpu = Get-CimInstance Win32_VideoController | Select-Object -First 1
$ubr = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').UBR
$cfg = [ordered]@{
    OS = "$($os.Caption) $($os.Version).$ubr"; Build = [int]$os.BuildNumber
    GPU = $gpu.Name; GPUDriver = "$($gpu.DriverVersion)"
    Resolution = "$($gpu.CurrentHorizontalResolution)x$($gpu.CurrentVerticalResolution)@$($gpu.CurrentRefreshRate)"
    HVCI_Running = try { ((Get-CimInstance -ClassName Win32_DeviceGuard -Namespace root\Microsoft\Windows\DeviceGuard).SecurityServicesRunning -contains 2) } catch { $null }
}

$runs = @()
foreach ($t in $Tests) {
    $mode, $rate = $t -split ':'
    Write-Host "Test $t ($Seconds s) - hands off the mouse..."
    $json = [DragBench]::Run($mode, [int]$rate, $IdleSeconds, $Seconds, $Speed)
    $r = $json | ConvertFrom-Json
    if ($r.Error) { Write-Warning "$t : $($r.Error)"; continue }
    $runs += $r
    Start-Sleep -Milliseconds 800
}

$result = [ordered]@{ Label = $Label; Timestamp = (Get-Date).ToString('o'); Config = $cfg; Runs = $runs }
$lbl = if ($Label) { $Label } else { "build$($cfg.Build)" }
$file = Join-Path $OutDir ("drag_{0}_{1:yyyyMMdd_HHmmss}.json" -f $lbl, (Get-Date))
$result | ConvertTo-Json -Depth 6 | Set-Content -Encoding UTF8 $file

Write-Host "`n===== $($cfg.OS) | $($cfg.GPU) $($cfg.GPUDriver) | $($cfg.Resolution) ====="
$cols = 'VisibleHitches','HitchesPerSec','Stalls_RepeatedFrame','Stalls_WindowNotMovedYet','Stalls_MovedButNotShown','Jumps_DoubleStep',
        'DwmMissedVblanks','UnevenStepPercent','StepDeviation_P95Pct','Lag_CursorToScreen_P50Ms','Lag_CursorToScreen_P95Ms',
        'Lag_CursorToWindowMgr_P50Ms','Lag_WindowMgrToScreen_P50Ms','Capture_P99Ms','WindowNotFoundFrames'
"{0,-30}" -f 'Metric' + (($runs | ForEach-Object { "{0,14}" -f "$($_.Mode):$($_.InputRateHz)" }) -join '') | Write-Host
foreach ($c in $cols) { "{0,-30}" -f $c + (($runs | ForEach-Object { "{0,14}" -f $_.$c }) -join '') | Write-Host }
Write-Host "`nSaved: $file"
