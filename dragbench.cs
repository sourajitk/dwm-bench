// dragbench.cs - measures what is actually DISPLAYED while a window moves (C# 5, compiled by drag-bench.ps1 via Add-Type).
// Every DWM frame (DwmFlush) a 1-pixel screen row is captured (GDI BitBlt reads DWM's composed output) and the left edge
// of the SteelBlue test window is located. A smooth move at constant speed should advance by the same number of pixels
// every frame; repeated positions (stalls) or double steps (jumps) are the visible hitches the eye sees.
// Modes:  setpos = window moved by SetWindowPos from code (like dwm-bench.ps1)
//         mouse  = real drag: left button held on the title bar, cursor moved by SendInput at <rate> Hz (like a mouse's polling rate)
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Globalization;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Forms;

public static class DragBench {
    [DllImport("dwmapi.dll")] static extern int DwmFlush();
    [DllImport("dwmapi.dll")] static extern int DwmGetCompositionTimingInfo(IntPtr hwnd, ref DWM_TIMING_INFO ti);
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] static extern bool GetCursorPos(out POINT p);
    [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint f);
    [DllImport("user32.dll", SetLastError = true)] static extern uint SendInput(uint n, INPUT[] inputs, int size);
    [DllImport("user32.dll")] static extern IntPtr GetDC(IntPtr h);
    [DllImport("user32.dll")] static extern int ReleaseDC(IntPtr h, IntPtr dc);
    [DllImport("gdi32.dll")] static extern IntPtr CreateCompatibleDC(IntPtr dc);
    [DllImport("gdi32.dll")] static extern IntPtr CreateDIBSection(IntPtr dc, ref BITMAPINFO bi, uint usage, out IntPtr bits, IntPtr sec, uint off);
    [DllImport("gdi32.dll")] static extern IntPtr SelectObject(IntPtr dc, IntPtr o);
    [DllImport("gdi32.dll")] static extern bool BitBlt(IntPtr d, int x, int y, int w, int h, IntPtr s, int sx, int sy, uint rop);
    [DllImport("gdi32.dll")] static extern bool DeleteObject(IntPtr o);
    [DllImport("gdi32.dll")] static extern bool DeleteDC(IntPtr dc);
    [DllImport("winmm.dll")] static extern uint timeBeginPeriod(uint ms);
    [DllImport("winmm.dll")] static extern uint timeEndPeriod(uint ms);

    [StructLayout(LayoutKind.Sequential)] struct POINT { public int X, Y; }
    [StructLayout(LayoutKind.Sequential)] struct RECT { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] struct MOUSEINPUT { public int dx, dy; public uint mouseData, dwFlags, time; public IntPtr dwExtraInfo; }
    [StructLayout(LayoutKind.Sequential)] struct INPUT { public uint type; public MOUSEINPUT mi; }
    [StructLayout(LayoutKind.Sequential)] struct BITMAPINFOHEADER { public uint biSize; public int biWidth, biHeight; public ushort biPlanes, biBitCount; public uint biCompression, biSizeImage; public int biXPelsPerMeter, biYPelsPerMeter; public uint biClrUsed, biClrImportant; }
    [StructLayout(LayoutKind.Sequential)] struct BITMAPINFO { public BITMAPINFOHEADER h; public uint c0; }
    // dwmapi.h is pshpack1
    [StructLayout(LayoutKind.Sequential, Pack = 1)] struct DWM_TIMING_INFO {
        public uint cbSize; public uint rateRefreshNum, rateRefreshDen; public ulong qpcRefreshPeriod; public uint rateComposeNum, rateComposeDen;
        public ulong qpcVBlank, cRefresh; public uint cDXRefresh; public ulong qpcCompose, cFrame; public uint cDXPresent;
        public ulong cRefreshFrame, cFrameSubmitted; public uint cDXPresentSubmitted; public ulong cFrameConfirmed; public uint cDXPresentConfirmed;
        public ulong cRefreshConfirmed; public uint cDXRefreshConfirmed; public ulong cFramesLate; public uint cFramesOutstanding;
        public ulong cFrameDisplayed, qpcFrameDisplayed, cRefreshFrameDisplayed, cFrameComplete, qpcFrameComplete, cFramePending, qpcFramePending;
        public ulong cFramesDisplayed, cFramesComplete, cFramesPending, cFramesAvailable, cFramesDropped, cFramesMissed;
        public ulong cRefreshNextDisplayed, cRefreshNextPresented, cRefreshesDisplayed, cRefreshesPresented, cRefreshStarted;
        public ulong cPixelsReceived, cPixelsDrawn, cBuffersEmpty;
    }

    const uint MOUSEEVENTF_MOVE = 0x1, MOUSEEVENTF_LEFTDOWN = 0x2, MOUSEEVENTF_LEFTUP = 0x4, MOUSEEVENTF_ABSOLUTE = 0x8000;
    static readonly double Freq = Stopwatch.Frequency;
    static long Qpc() { return Stopwatch.GetTimestamp(); }
    static double Sec(long ticks) { return ticks / Freq; }

    static void Mouse(uint flags, int x, int y, Rectangle scr) {
        INPUT[] a = new INPUT[1];
        a[0].type = 0;
        a[0].mi.dwFlags = flags;
        if ((flags & MOUSEEVENTF_ABSOLUTE) != 0) {
            a[0].mi.dx = (int)Math.Round((x - scr.X) * 65535.0 / (scr.Width - 1));
            a[0].mi.dy = (int)Math.Round((y - scr.Y) * 65535.0 / (scr.Height - 1));
        }
        SendInput(1, a, Marshal.SizeOf(typeof(INPUT)));
    }

    static bool TimingInfo(out DWM_TIMING_INFO ti) {
        ti = new DWM_TIMING_INFO(); ti.cbSize = (uint)Marshal.SizeOf(typeof(DWM_TIMING_INFO));
        return DwmGetCompositionTimingInfo(IntPtr.Zero, ref ti) == 0;
    }

    // left edge of a run of >= 40 SteelBlue (70,130,180) pixels, or -1
    static int FindEdge(int[] px) {
        int run = 0;
        for (int i = 0; i < px.Length; i++) {
            int v = px[i], r = (v >> 16) & 255, g = (v >> 8) & 255, b = v & 255;
            if (Math.Abs(r - 70) < 20 && Math.Abs(g - 130) < 20 && Math.Abs(b - 180) < 20) { if (++run >= 40) return i - 39; }
            else run = 0;
        }
        return -1;
    }

    static double Pct(List<double> v, double p) {
        if (v.Count == 0) return double.NaN;
        double[] s = v.ToArray(); Array.Sort(s);
        int i = (int)Math.Ceiling(p / 100.0 * s.Length) - 1;
        return s[Math.Max(0, Math.Min(s.Length - 1, i))];
    }

    public static string Run(string mode, int rateHz, int idleSec, int moveSec, int speed) {
        bool mouse = mode == "mouse";
        SetProcessDPIAware();
        timeBeginPeriod(1);
        Rectangle scr = Screen.PrimaryScreen.Bounds, wa = Screen.PrimaryScreen.WorkingArea;
        int fw = 1600, fh = 1000, margin = 120;
        int y0 = wa.Y + (wa.Height - fh) / 2, xMin = wa.X + margin, range = wa.Width - fw - 2 * margin;

        Form form = null; ManualResetEvent shown = new ManualResetEvent(false);
        Thread ui = new Thread(() => {
            form = new Form();
            form.Text = "drag-bench (moving - do not touch the mouse)";
            form.StartPosition = FormStartPosition.Manual;
            form.Location = new Point(xMin, y0);
            form.Size = new Size(fw, fh);
            form.TopMost = true;
            form.BackColor = Color.SteelBlue;
            form.Shown += (s, e) => shown.Set();
            Application.Run(form);
        });
        ui.SetApartmentState(ApartmentState.STA); ui.IsBackground = true; ui.Start();
        shown.WaitOne(); Thread.Sleep(800);
        IntPtr hwnd = (IntPtr)form.Invoke(new Func<IntPtr>(() => form.Handle));
        Point co = (Point)form.Invoke(new Func<Point>(() => form.PointToScreen(Point.Empty)));
        RECT wr0; GetWindowRect(hwnd, out wr0);
        int grabX = co.X + 400, grabY = (wr0.Top + co.Y) / 2, grabDX = grabX - wr0.Left, row = co.Y + 500;

        IntPtr sdc = GetDC(IntPtr.Zero), mdc = CreateCompatibleDC(sdc);
        BITMAPINFO bi = new BITMAPINFO();
        bi.h.biSize = (uint)Marshal.SizeOf(typeof(BITMAPINFOHEADER)); bi.h.biWidth = scr.Width; bi.h.biHeight = -1; bi.h.biPlanes = 1; bi.h.biBitCount = 32;
        IntPtr bits; IntPtr dib = CreateDIBSection(sdc, ref bi, 0, out bits, IntPtr.Zero, 0);
        IntPtr oldObj = SelectObject(mdc, dib);
        int[] px = new int[scr.Width];
        Func<int> capture = () => { BitBlt(mdc, 0, 0, scr.Width, 1, sdc, scr.X, row, 0x00CC0020); Marshal.Copy(bits, px, 0, px.Length); return FindEdge(px); };

        int d0 = capture();
        if (d0 < 0) { Cleanup(form, mdc, oldObj, dib, sdc); return "{\"Error\":\"test window not found on screen capture\"}"; }
        int dispOffset = d0 - wr0.Left;

        int cap = (idleSec + moveSec + 3) * 400;
        long[] T = new long[cap]; int[] CX = new int[cap], WL = new int[cap], DX = new int[cap]; double[] capMs = new double[cap];
        int n = 0;
        bool down = false;
        DWM_TIMING_INFO tiA = new DWM_TIMING_INFO(), tiB = new DWM_TIMING_INFO(); bool tiOk = false;
        long injCount = 0; double setPosMax = 0;
        long tStart = 0, motionStart = 0, tEnd = 0;
        try {
            if (mouse) { SetCursorPos(grabX, grabY); }
            Thread.CurrentThread.Priority = ThreadPriority.Highest;
            DwmFlush();
            tStart = Qpc();
            motionStart = tStart + (long)(idleSec * Freq);
            tEnd = motionStart + (long)(moveSec * Freq);
            long injStart = motionStart;
            Thread inj = new Thread(() => {
                Thread.CurrentThread.Priority = ThreadPriority.Highest;
                while (Qpc() < injStart) Thread.Sleep(1);
                if (mouse) { Mouse(MOUSEEVENTF_LEFTDOWN, 0, 0, scr); down = true; }
                long interval = (long)(Freq / rateHz), next = Qpc();
                long t0 = next;
                while (true) {
                    long now = Qpc(); double t = Sec(now - t0);
                    if (t >= moveSec) break;
                    int left = xMin + (int)Math.Round(Tri(t, range, speed));
                    if (mouse) Mouse(MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE, left + grabDX, grabY, scr);
                    else {
                        long a = Qpc(); SetWindowPos(hwnd, IntPtr.Zero, left, wr0.Top, 0, 0, 0x15);
                        double ms = Sec(Qpc() - a) * 1000; if (ms > setPosMax) setPosMax = ms;
                    }
                    injCount++;
                    next += interval;
                    while (true) { long r = next - Qpc(); if (r <= 0) break; if (Sec(r) > 0.0015) Thread.Sleep(1); else Thread.SpinWait(30); }
                }
                if (mouse) { Mouse(MOUSEEVENTF_LEFTUP, 0, 0, scr); down = false; }
            });
            inj.IsBackground = true; inj.Start();

            bool gotA = false;
            while (n < cap) {
                // GDI screen BitBlt blocks until DWM's next composition, so it is itself the per-frame clock
                // (DwmFlush + BitBlt would wait two frames and halve the sample rate).
                long a = Qpc(); int d = capture(); long now = Qpc(); capMs[n] = Sec(now - a) * 1000;
                POINT c; GetCursorPos(out c);
                RECT r; GetWindowRect(hwnd, out r);
                T[n] = now; CX[n] = c.X; WL[n] = r.Left; DX[n] = d; n++;
                if (!gotA && now >= motionStart) { gotA = true; tiOk = TimingInfo(out tiA); }
                if (now >= tEnd + (long)(0.2 * Freq)) break;
            }
            if (tiOk) tiOk = TimingInfo(out tiB);
            inj.Join(3000);
        } finally {
            if (down) Mouse(MOUSEEVENTF_LEFTUP, 0, 0, scr);
            Cleanup(form, mdc, oldObj, dib, sdc);
            timeEndPeriod(1);
        }

        // ---------------- analysis ----------------
        List<double> idleInt = new List<double>();
        for (int i = 1; i < n; i++) if (T[i] < motionStart) idleInt.Add(Sec(T[i] - T[i - 1]) * 1000);
        double period = idleInt.Count > 10 ? Pct(idleInt, 50) : 16.667;
        double expStep = speed * period / 1000.0;
        double halfCycle = range / (double)speed;           // seconds between direction reversals

        long aFrom = motionStart + (long)(0.3 * Freq), aTo = tEnd - (long)(0.1 * Freq);
        int frames = 0, gaps = 0, stepsCounted = 0, repeats = 0, repeatsInput = 0, repeatsCompose = 0, jumps = 0, notFound = 0, uneven = 0;
        List<double> devPct = new List<double>(), lagTotal = new List<double>(), lagWm = new List<double>(), lagDwm = new List<double>();
        StringBuilder hitches = new StringBuilder(); int hitchListed = 0;
        for (int i = 1; i < n; i++) {
            if (T[i] < aFrom || T[i] > aTo) continue;
            frames++;
            double t = Sec(T[i] - motionStart), tp = Sec(T[i - 1] - motionStart);
            double dt = Sec(T[i] - T[i - 1]) * 1000;
            if (DX[i] < 0) { notFound++; continue; }
            bool nearRev = NearReversal(t, halfCycle) || NearReversal(tp, halfCycle);
            int dir = Dir(t, range, speed);
            if (!nearRev) {
                double expLeft = mouse ? (CX[i] - grabDX) : (xMin + Tri(t, range, speed));
                double onScreen = DX[i] - dispOffset;
                lagTotal.Add((expLeft - onScreen) * dir / speed * 1000.0);
                lagWm.Add((expLeft - WL[i]) * dir / speed * 1000.0);
                lagDwm.Add((WL[i] - onScreen) * dir / speed * 1000.0);
            }
            string kind = null; double step = 0;
            if (dt > 1.5 * period) { gaps++; kind = "dwm_missed_vblank"; }
            else if (DX[i - 1] >= 0 && !nearRev) {
                step = Math.Abs(DX[i] - DX[i - 1]);
                stepsCounted++;
                double dev = Math.Abs(step - expStep) / expStep * 100; devPct.Add(dev);
                if (dev > 50) uneven++;
                if (step < 0.25 * expStep) {
                    repeats++;
                    if (Math.Abs(WL[i] - WL[i - 1]) < 0.25 * expStep) { repeatsInput++; kind = "stall_window_not_moved"; }
                    else { repeatsCompose++; kind = "stall_moved_but_not_shown"; }
                } else if (step > 1.6 * expStep) { jumps++; kind = "jump"; }
            }
            if (kind != null && hitchListed < 300) {
                if (hitchListed++ > 0) hitches.Append(',');
                hitches.AppendFormat(CultureInfo.InvariantCulture, "{{\"AtSec\":{0:0.000},\"Kind\":\"{1}\",\"FrameMs\":{2:0.00},\"StepPx\":{3}}}", t, kind, dt, step);
            }
        }
        double motionSecs = Sec(aTo - aFrom);
        int hitchesTotal = repeats + jumps + gaps;
        List<double> capList = new List<double>(); for (int i = 0; i < n; i++) capList.Add(capMs[i]);

        StringBuilder sb = new StringBuilder();
        Action<string, object> F = (k, v) => {
            if (sb.Length > 1) sb.Append(',');
            string s;
            if (v == null) s = "null";
            else if (v is string) s = "\"" + ((string)v).Replace("\\", "\\\\").Replace("\"", "\\\"") + "\"";
            else if (v is double) s = double.IsNaN((double)v) ? "null" : ((double)v).ToString("0.###", CultureInfo.InvariantCulture);
            else s = Convert.ToString(v, CultureInfo.InvariantCulture);
            sb.Append('"').Append(k).Append("\":").Append(s);
        };
        sb.Append('{');
        F("Mode", mode); F("InputRateHz", rateHz); F("SpeedPxPerSec", speed); F("MotionSeconds", Math.Round(motionSecs, 2));
        F("RefreshPeriodMs", period); F("ExpectedStepPx", expStep); F("InputEventsSent", injCount);
        F("Frames", frames); F("VisibleHitches", hitchesTotal); F("HitchesPerSec", hitchesTotal / motionSecs);
        F("Stalls_RepeatedFrame", repeats); F("Stalls_WindowNotMovedYet", repeatsInput); F("Stalls_MovedButNotShown", repeatsCompose);
        F("Jumps_DoubleStep", jumps); F("DwmMissedVblanks", gaps); F("UnevenSteps_Over50pct", uneven);
        F("UnevenStepPercent", stepsCounted > 0 ? 100.0 * uneven / stepsCounted : double.NaN);
        F("StepDeviation_P50Pct", Pct(devPct, 50)); F("StepDeviation_P95Pct", Pct(devPct, 95));
        F("Lag_CursorToScreen_P50Ms", Pct(lagTotal, 50)); F("Lag_CursorToScreen_P95Ms", Pct(lagTotal, 95));
        F("Lag_CursorToWindowMgr_P50Ms", Pct(lagWm, 50)); F("Lag_WindowMgrToScreen_P50Ms", Pct(lagDwm, 50));
        F("WindowNotFoundFrames", notFound); F("Capture_P50Ms", Pct(capList, 50)); F("Capture_P99Ms", Pct(capList, 99));
        F("SetWindowPos_MaxMs", mouse ? double.NaN : setPosMax);
        if (tiOk) {
            F("Dwm_Refreshes", (double)(tiB.cRefresh - tiA.cRefresh)); F("Dwm_ComposedFrames", (double)(tiB.cFrame - tiA.cFrame));
            F("Dwm_FramesMissed", (double)(tiB.cFramesMissed - tiA.cFramesMissed)); F("Dwm_FramesDropped", (double)(tiB.cFramesDropped - tiA.cFramesDropped));
            F("Dwm_RefreshRate", tiA.rateRefreshDen != 0 ? (double)tiA.rateRefreshNum / tiA.rateRefreshDen : double.NaN);
        }
        sb.Append(",\"Hitches\":[").Append(hitches).Append("]}");
        return sb.ToString();
    }

    static double Tri(double t, int range, int speed) {
        double p = (t * speed) % (2.0 * range);
        return p <= range ? p : 2.0 * range - p;
    }
    static int Dir(double t, int range, int speed) { return ((t * speed) % (2.0 * range)) <= range ? 1 : -1; }
    static bool NearReversal(double t, double halfCycle) {
        double m = t % halfCycle; return m < 0.06 || halfCycle - m < 0.06;
    }

    static void Cleanup(Form form, IntPtr mdc, IntPtr oldObj, IntPtr dib, IntPtr sdc) {
        try { form.Invoke(new Action(() => form.Close())); } catch { }
        SelectObject(mdc, oldObj); DeleteObject(dib); DeleteDC(mdc); ReleaseDC(IntPtr.Zero, sdc);
    }
}
