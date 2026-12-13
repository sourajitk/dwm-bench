# dwm-bench.ps1 - repeatable window-drag benchmark measuring DWM composition pacing.
# Method: a large window is moved ~120x/s along a fixed path; after each move we call DwmFlush(), which blocks until
# DWM finishes its next composition pass. The time between DwmFlush returns = DWM frame interval (16.68 ms at 59.94 Hz).
# Intervals well above that = DWM missed a vblank = a visible dropped frame. SetWindowPos blocking time is also logged.
# Run the SAME script on Windows 10 and Windows 11, then run compare.ps1 on the two JSON files.
# Usage: powershell -ExecutionPolicy Bypass -File dwm-bench.ps1 [-Seconds 20] [-Label win10]
param(
    [int]$Seconds = 20,
    [int]$IdleSeconds = 5,
    [string]$Label = "",
    [string]$OutDir = (Join-Path $PSScriptRoot "results")
)
$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

Add-Type -AssemblyName System.Windows.Forms
Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class Native {
  [DllImport("dwmapi.dll")] public static extern int DwmFlush();
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  [DllImport("winmm.dll")] public static extern uint timeBeginPeriod(uint ms);
}
"@

[void][Native]::SetProcessDPIAware()
[void][Native]::timeBeginPeriod(1)
$tickMs = 1000.0 / [Diagnostics.Stopwatch]::Frequency

function Try-Get([scriptblock]$sb) { try { & $sb } catch { $null } }

function Get-Config {
    $os  = Get-CimInstance Win32_OperatingSystem
    $gpu = Get-CimInstance Win32_VideoController | Select-Object -First 1
    $cs  = Get-CimInstance Win32_ComputerSystem
    $ubr = Try-Get { (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').UBR }
    $dg  = Try-Get { Get-CimInstance -ClassName Win32_DeviceGuard -Namespace root\Microsoft\Windows\DeviceGuard }
    $tpm = Try-Get { Get-Tpm }
    $chipset = Try-Get {
        Get-CimInstance Win32_PnPSignedDriver | Where-Object { $_.Manufacturer -like 'Advanced Micro Devices*' -and $_.DeviceClass -eq 'SYSTEM' } |
            Select-Object -First 6 | ForEach-Object { "$($_.DeviceName) $($_.DriverVersion)" }
    }
    [ordered]@{
        OS                 = "$($os.Caption) $($os.Version).$ubr"
        Build              = [int]$os.BuildNumber
        GPU                = $gpu.Name
        GPUDriver          = "$($gpu.DriverVersion) ($($gpu.DriverDate))"
        Resolution         = "$($gpu.CurrentHorizontalResolution)x$($gpu.CurrentVerticalResolution)@$($gpu.CurrentRefreshRate)"
        HAGS_HwSchMode     = Try-Get { (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers').HwSchMode }
        VBS_Status         = Try-Get { $dg.VirtualizationBasedSecurityStatus }
        VBS_ServicesRunning= Try-Get { ($dg.SecurityServicesRunning -join ',') }
        HVCI_Registry      = Try-Get { (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard\Scenarios\HypervisorEnforcedCodeIntegrity').Enabled }
        HypervisorPresent  = $cs.HypervisorPresent
        TPM_Present        = Try-Get { $tpm.TpmPresent }
        TPM_Manufacturer   = Try-Get { $tpm.ManufacturerIdTxt }
        BIOS               = Try-Get { $b = Get-CimInstance Win32_BIOS; "$($b.SMBIOSBIOSVersion) $($b.ReleaseDate)" }
        Board              = Try-Get { $b = Get-CimInstance Win32_BaseBoard; "$($b.Manufacturer) $($b.Product)" }
        Transparency       = Try-Get { (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize').EnableTransparency }
        MinAnimate         = Try-Get { (Get-ItemProperty 'HKCU:\Control Panel\Desktop\WindowMetrics').MinAnimate }
        PowerPlan          = Try-Get { ((powercfg /getactivescheme) -replace '^.*GUID:\s*','').Trim() }
        MPO_OverlayTestMode= Try-Get { (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\Dwm').OverlayTestMode }
        DX_UserGlobalSettings = Try-Get { (Get-ItemProperty 'HKCU:\Software\Microsoft\DirectX\UserGpuPreferences').DirectXUserGlobalSettings }
        AMD_SystemDrivers  = $chipset
    }
}

$cfg = Get-Config

# ---- counters in the background (typeperf, 1 s samples) ----
$total = $IdleSeconds + $Seconds + 6
$csv = Join-Path $env:TEMP ("dwmbench_{0}.csv" -f [guid]::NewGuid())
$dwmPid = (Get-Process dwm | Select-Object -First 1).Id
$tpArgs = @('"\Processor(_Total)\% DPC Time"','"\Processor(_Total)\% Interrupt Time"','"\Processor(_Total)\% Processor Time"',
            '"\GPU Engine(*)\Utilization Percentage"','-si','1','-sc',"$total",'-o',"`"$csv`"",'-y')
$tp = Start-Process typeperf -ArgumentList $tpArgs -PassThru -WindowStyle Hidden
Start-Sleep -Seconds 2

# ---- test window (large, so 4K compositing cost is realistic) ----
$scr = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
$fw = 1600; $fh = 1000
$form = New-Object System.Windows.Forms.Form
$form.Text = 'dwm-bench (moving - do not touch)'
$form.StartPosition = 'Manual'
$form.Location = New-Object System.Drawing.Point($scr.X, $scr.Y)
$form.Size = New-Object System.Drawing.Size($fw, $fh)
$form.TopMost = $true
$form.BackColor = [System.Drawing.Color]::SteelBlue
$form.Show(); [System.Windows.Forms.Application]::DoEvents()
Start-Sleep -Milliseconds 500

function Get-Pct($sorted, [double]$p) {
    if ($sorted.Count -eq 0) { return $null }
    $i = [int][math]::Ceiling($p / 100.0 * $sorted.Count) - 1
    [math]::Round($sorted[[math]::Max(0, [math]::Min($sorted.Count - 1, $i))], 2)
}

function Invoke-Phase([string]$name, [int]$secs, [bool]$move) {
    # warm-up: measure the nominal DWM period from 30 idle flushes (median)
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $ints = New-Object 'System.Collections.Generic.List[double]'
    $setPos = New-Object 'System.Collections.Generic.List[double]'
    $drops = New-Object 'System.Collections.Generic.List[object]'
    $t0 = Get-Date
    [void][Native]::DwmFlush()
    $last = $sw.ElapsedTicks
    while ($sw.Elapsed.TotalSeconds -lt $secs) {
        if ($move) {
            $t = $sw.Elapsed.TotalSeconds
            $x = $scr.X + [int](($scr.Width - $fw) / 2 * (1 + [math]::Sin(2 * [math]::PI * $t / 2.5)))
            $y = $scr.Y + [int](($scr.Height - $fh) / 2 * (1 + [math]::Sin(2 * [math]::PI * $t / 1.7)))
            $a = $sw.ElapsedTicks
            [void][Native]::SetWindowPos($form.Handle, [IntPtr]::Zero, $x, $y, 0, 0, 0x15)
            $setPos.Add(($sw.ElapsedTicks - $a) * $tickMs)
            [System.Windows.Forms.Application]::DoEvents()
        }
        [void][Native]::DwmFlush()
        $now = $sw.ElapsedTicks
        $iv = ($now - $last) * $tickMs
        $ints.Add($iv)
        if ($iv -gt 25) { $drops.Add([ordered]@{ AtSec = [math]::Round($now * $tickMs / 1000, 3); IntervalMs = [math]::Round($iv, 2); SetPosMs = if ($move) { [math]::Round($setPos[-1], 2) } else { $null } }) }
        $last = $now
    }
    $t1 = Get-Date
    $sorted = $ints.ToArray(); [array]::Sort($sorted)
    $period = Get-Pct $sorted 50                # median interval ~= refresh period
    $long = 0; $lost = 0
    foreach ($v in $sorted) { if ($v -gt 1.5 * $period) { $long++; $lost += [int]([math]::Round($v / $period) - 1) } }
    $sp = $setPos.ToArray(); [array]::Sort($sp)
    [ordered]@{
        Phase               = $name
        Start               = $t0.ToString('o'); End = $t1.ToString('o')
        Seconds             = [math]::Round($sw.Elapsed.TotalSeconds, 2)
        Flushes             = $ints.Count
        EffectiveFps        = [math]::Round($ints.Count / $sw.Elapsed.TotalSeconds, 1)
        FrameInterval_P50Ms = $period
        FrameInterval_AvgMs = [math]::Round(($sorted | Measure-Object -Average).Average, 2)
        FrameInterval_P95Ms = Get-Pct $sorted 95
        FrameInterval_P99Ms = Get-Pct $sorted 99
        FrameInterval_P999Ms= Get-Pct $sorted 99.9
        FrameInterval_MaxMs = [math]::Round($sorted[-1], 2)
        LongFrames_Over1p5x = $long
        LongFramePercent    = [math]::Round(100.0 * $long / [math]::Max(1, $ints.Count), 2)
        EstLostRefreshes    = $lost
        SetWindowPos_P99Ms  = Get-Pct $sp 99
        SetWindowPos_MaxMs  = if ($sp.Count) { [math]::Round($sp[-1], 2) } else { $null }
        Drops               = $drops.ToArray()
    }
}

Write-Host "Idle phase ($IdleSeconds s)..."
$idle = Invoke-Phase 'idle' $IdleSeconds $false
Write-Host "Drag phase ($Seconds s) - a blue window will move around the screen. Don't touch the mouse."
$drag = Invoke-Phase 'drag' $Seconds $true
$form.Close(); $form.Dispose()

# ---- summarize counters ----
if (-not $tp.HasExited) { [void]$tp.WaitForExit(($total) * 1000) }
function Num($v) { $o = 0.0; if ([double]::TryParse($v, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$o)) { $o } else { 0.0 } }
function Mx($x) { if ($x.Count) { [math]::Round(($x | Measure-Object -Maximum).Maximum, 2) } else { $null } }
function Av($x) { if ($x.Count) { [math]::Round(($x | Measure-Object -Average).Average, 2) } else { $null } }
$counters = @{}
if (Test-Path $csv) {
    $rows = Import-Csv $csv
    if ($rows) {
        $cols = $rows[0].PSObject.Properties.Name
        $tsCol = $cols[0]
        $dwmCols = $cols | Where-Object { $_ -like "*GPU Engine*pid_${dwmPid}_*" }
        $dpcCol = $cols | Where-Object { $_ -like '*DPC Time' }
        $intCol = $cols | Where-Object { $_ -like '*Interrupt Time' }
        $cpuCol = $cols | Where-Object { $_ -like '*% Processor Time' }
        foreach ($ph in @($idle, $drag)) {
            $a = [datetime]$ph.Start; $b = [datetime]$ph.End
            $sel = $rows | Where-Object {
                $d = [datetime]::ParseExact($_.$tsCol, 'MM/dd/yyyy HH:mm:ss.fff', [Globalization.CultureInfo]::InvariantCulture)
                $d -ge $a.AddSeconds(-0.5) -and $d -le $b.AddSeconds(1)
            }
            $dpc = @($sel | ForEach-Object { Num $_.$dpcCol }); $intr = @($sel | ForEach-Object { Num $_.$intCol }); $cpu = @($sel | ForEach-Object { Num $_.$cpuCol })
            $dwmGpu = @($sel | ForEach-Object { $r = $_; ($dwmCols | ForEach-Object { Num $r.$_ } | Measure-Object -Sum).Sum })
            $counters[$ph.Phase] = [ordered]@{
                Samples = $sel.Count
                DPC_Avg = Av $dpc; DPC_Max = Mx $dpc
                Interrupt_Avg = Av $intr; Interrupt_Max = Mx $intr
                CPU_Avg = Av $cpu; CPU_Max = Mx $cpu
                DwmGpu_Avg = Av $dwmGpu; DwmGpu_Max = Mx $dwmGpu
            }
        }
    }
    Remove-Item $csv -ErrorAction SilentlyContinue
}

$result = [ordered]@{ Label = $Label; Timestamp = (Get-Date).ToString('o'); Config = $cfg; Idle = $idle; Drag = $drag; Counters = $counters }
$lbl = if ($Label) { $Label } else { "build$($cfg.Build)" }
$file = Join-Path $OutDir ("{0}_{1:yyyyMMdd_HHmmss}.json" -f $lbl, (Get-Date))
$result | ConvertTo-Json -Depth 6 | Set-Content -Encoding UTF8 $file

Write-Host "`n===== $($cfg.OS) | $($cfg.GPU) | $($cfg.Resolution) ====="
foreach ($ph in @($idle, $drag)) {
    Write-Host "--- $($ph.Phase) phase: DWM pacing ---"
    ($ph.GetEnumerator() | Where-Object { $_.Key -notin 'Start','End','Phase','Drops' } | ForEach-Object { "{0,-22} {1}" -f $_.Key, $_.Value }) -join "`n" | Write-Host
    foreach ($d in $ph.Drops) { "  drop @ {0,7}s  {1,6} ms  (SetWindowPos {2} ms)" -f $d.AtSec, $d.IntervalMs, $d.SetPosMs | Write-Host }
}
if ($counters.drag) { Write-Host "--- drag phase: perf counters ---"; ($counters.drag.GetEnumerator() | ForEach-Object { "{0,-22} {1}" -f $_.Key, $_.Value }) -join "`n" | Write-Host }
Write-Host "`nSaved: $file"
