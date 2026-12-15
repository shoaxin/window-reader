# 窗口阅读（独立版）
#
# 双击「窗口阅读.lnk」打开一个独立窗口：读取屏幕上其他窗口的文字（截图 +
# Windows 自带 OCR），并把文字连同你的问题发给 OpenAI 兼容的模型接口。
# 不依赖 DeepSeek Harness，也不需要安装任何第三方组件。
#
# 用法：  窗口阅读.lnk              正常打开
#         app.ps1 -Test           无界面自检：读当前前台窗口并打印识别结果
#         app.ps1 -ReadHwnd 12345 读取指定窗口句柄
param(
    [switch]$Test,
    [switch]$SmokeUi,
    [long]$ReadHwnd = 0,
    [string]$RegionTest = '',
    [switch]$SelectRegion,
    [string]$SimulateRect = '',
    [switch]$ToastTest,
    [switch]$AnswerTest,
    [switch]$AutoAnswerTest,
    [switch]$HotkeyTest,
    [switch]$FrameTest,
    [switch]$EnvTest,
    [switch]$EnvDialogTest
)

$ErrorActionPreference = 'Stop'
$script:PlainRun = -not ($SmokeUi -or $Test -or $ToastTest -or $SelectRegion -or $RegionTest -or $AutoAnswerTest -or $FrameTest -or $AnswerTest -or $HotkeyTest -or $EnvTest -or $EnvDialogTest) -and $ReadHwnd -le 0

# --------------------------------------------------------------------------
# 原生能力：窗口枚举、抓图、OCR
# --------------------------------------------------------------------------

Add-Type -AssemblyName System.Drawing
try { Add-Type -AssemblyName System.Runtime.WindowsRuntime } catch { }

Add-Type @"
using System;
using System.Runtime.InteropServices;
using System.Text;

public class ReaderNative {
    [StructLayout(LayoutKind.Sequential)]
    public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }

    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hwnd);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr hwnd, StringBuilder text, int max);
    [DllImport("user32.dll")] public static extern int GetWindowTextLength(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hwnd, out RECT rect);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
    [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr hwnd, IntPtr hdc, uint flags);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool AttachThreadInput(uint idAttach, uint idAttachTo, bool attach);
    [DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc callback, IntPtr extra);
    public delegate bool EnumWindowsProc(IntPtr hwnd, IntPtr extra);
    [DllImport("user32.dll")] public static extern bool RegisterHotKey(IntPtr hwnd, int id, uint modifiers, uint key);
    [DllImport("user32.dll")] public static extern int GetSystemMetrics(int index);
    [DllImport("user32.dll")] public static extern uint GetDpiForSystem();
    [DllImport("user32.dll")] public static extern short GetAsyncKeyState(int key);
    [DllImport("user32.dll", EntryPoint = "GetWindowLong")] public static extern int GetWindowLong(IntPtr hwnd, int index);
    [DllImport("user32.dll", EntryPoint = "SetWindowLong")] public static extern int SetWindowLong(IntPtr hwnd, int index, int value);
    [DllImport("user32.dll")] public static extern bool SetWindowDisplayAffinity(IntPtr hwnd, uint affinity);
    [DllImport("gdi32.dll")] public static extern bool DeleteObject(IntPtr handle);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr hwnd, System.Text.StringBuilder name, int max);
    [DllImport("user32.dll", CharSet = CharSet.Unicode, EntryPoint = "GetWindowTextW")] public static extern int GetWindowTextW(IntPtr hwnd, System.Text.StringBuilder text, int max);

    /** 找一个活着的「窗口阅读」主窗口（用于判断是否真的已经有实例在跑）。 */
    public static IntPtr FindReaderInstance() {
        IntPtr found = IntPtr.Zero;
        EnumWindows(delegate (IntPtr h, IntPtr l) {
            if (!IsWindowVisible(h)) return true;
            int len = GetWindowTextLength(h);
            if (len <= 0) return true;
            var sb = new System.Text.StringBuilder(len + 2);
            GetWindowTextW(h, sb, sb.Capacity);
            if (sb.ToString() != "窗口阅读") return true;
            var cn = new System.Text.StringBuilder(64);
            GetClassName(h, cn, 64);
            if (!cn.ToString().StartsWith("HwndWrapper")) return true;
            // 排除早期测试残留的僵尸窗口（进程已退出、只剩一个很小的句柄）
            RECT rc;
            if (!GetWindowRect(h, out rc)) return true;
            if ((rc.Right - rc.Left) < 240 || (rc.Bottom - rc.Top) < 240) return true;
            found = h;
            return false;
        }, IntPtr.Zero);
        return found;
    }

    public const int SM_XVIRTUALSCREEN = 76;
    public const int SM_YVIRTUALSCREEN = 77;
    public const int SM_CXVIRTUALSCREEN = 78;
    public const int SM_CYVIRTUALSCREEN = 79;
    [DllImport("user32.dll")] public static extern bool UnregisterHotKey(IntPtr hwnd, int id);
    [DllImport("dwmapi.dll")] public static extern int DwmGetWindowAttribute(IntPtr hwnd, int attribute, out RECT rect, int size);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr OpenProcess(uint access, bool inherit, uint pid);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] public static extern bool QueryFullProcessImageName(IntPtr handle, uint flags, StringBuilder name, ref int size);
    [DllImport("kernel32.dll")] public static extern bool CloseHandle(IntPtr handle);

    public const int DWMWA_EXTENDED_FRAME_BOUNDS = 9;
    public const uint PW_RENDERFULLCONTENT = 2;

    /** 物理像素的窗口矩形（DWM 边界优先）。 */
    public static RECT Bounds(IntPtr hwnd) {
        RECT rect;
        int hr = DwmGetWindowAttribute(hwnd, DWMWA_EXTENDED_FRAME_BOUNDS, out rect, Marshal.SizeOf(typeof(RECT)));
        if (hr == 0 && (rect.Right - rect.Left) > 0 && (rect.Bottom - rect.Top) > 0) return rect;
        GetWindowRect(hwnd, out rect);
        return rect;
    }

    public static string ProcessName(uint pid) {
        if (pid == 0) return "";
        IntPtr handle = OpenProcess(0x1000, false, pid);
        if (handle == IntPtr.Zero) return "";
        try {
            StringBuilder buffer = new StringBuilder(1024);
            int size = buffer.Capacity;
            if (!QueryFullProcessImageName(handle, 0, buffer, ref size)) return "";
            string path = buffer.ToString(0, size);
            int slash = path.LastIndexOf('\\');
            string file = slash >= 0 ? path.Substring(slash + 1) : path;
            int dot = file.LastIndexOf('.');
            return dot > 0 ? file.Substring(0, dot) : file;
        } finally {
            CloseHandle(handle);
        }
    }

    /** 可见的顶层窗口，每行 "<hwnd>\t<标题>"；最小化的标题前加 U+0002 标记。 */
    public static string[] ListWindows() {
        var rows = new System.Collections.Generic.List<string>();
        EnumWindows(delegate(IntPtr hwnd, IntPtr extra) {
            if (!IsWindowVisible(hwnd)) return true;
            if (GetWindowTextLength(hwnd) <= 0) return true;
            var sb = new StringBuilder(512);
            GetWindowText(hwnd, sb, 512);
            string title = sb.ToString();
            if (string.IsNullOrWhiteSpace(title)) return true;
            // 持续识别时的选区遮罩不属于可读窗口，别出现在窗口列表里
            if (title == "窗口阅读选区遮罩") return true;
            rows.Add(((long)hwnd).ToString() + "\t" + (IsIconic(hwnd) ? "\u0002" : "") + title);
            return true;
        }, IntPtr.Zero);
        return rows.ToArray();
    }
}
"@

[void][ReaderNative]::SetProcessDPIAware()

# OCR 预处理：灰度化 + 深色自动反相 + 四周留白。
# 实验数据：原图直接识别与仅灰度基本持平，深色图灰度后更稳；
# 加强对比度反而丢字，所以这里 contrast 固定 1.0。
Add-Type -ReferencedAssemblies System.Drawing @"
using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;

public class OcrPrep {
    public static Bitmap Prepare(Bitmap src, float contrast, int pad) {
        int w = src.Width, h = src.Height;
        var rect = new Rectangle(0, 0, w, h);
        byte[] buf;
        int stride;
        using (var copy = new Bitmap(w, h, PixelFormat.Format32bppArgb)) {
            using (var g = Graphics.FromImage(copy)) g.DrawImage(src, 0, 0, w, h);
            var data = copy.LockBits(rect, ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
            stride = data.Stride;
            buf = new byte[stride * h];
            Marshal.Copy(data.Scan0, buf, 0, buf.Length);
            copy.UnlockBits(data);
        }

        double sum = 0; int n = 0;
        for (int y = 0; y < h; y += 2) {
            for (int x = 0; x < w; x += 2) {
                int i = y * stride + x * 4;
                sum += (0.114 * buf[i] + 0.587 * buf[i + 1] + 0.299 * buf[i + 2]) / 255.0;
                n++;
            }
        }
        double mean = n > 0 ? sum / n : 1.0;
        bool invert = mean < 0.45;

        for (int y = 0; y < h; y++) {
            for (int x = 0; x < w; x++) {
                int i = y * stride + x * 4;
                double b = buf[i] / 255.0, g = buf[i + 1] / 255.0, r = buf[i + 2] / 255.0;
                double lum = 0.299 * r + 0.587 * g + 0.114 * b;
                double v = contrast * (lum - 0.5) + 0.5;
                if (invert) v = 1.0 - v;
                byte o = (byte)Math.Max(0, Math.Min(255, Math.Round(v * 255)));
                buf[i] = o; buf[i + 1] = o; buf[i + 2] = o; buf[i + 3] = 255;
            }
        }

        var outp = new Bitmap(w + pad * 2, h + pad * 2, PixelFormat.Format32bppArgb);
        using (var g = Graphics.FromImage(outp)) {
            g.Clear(invert ? Color.Black : Color.White);
            using (var layer = new Bitmap(w, h, PixelFormat.Format32bppArgb)) {
                var d2 = layer.LockBits(rect, ImageLockMode.WriteOnly, PixelFormat.Format32bppArgb);
                for (int y = 0; y < h; y++) {
                    Marshal.Copy(buf, y * stride, IntPtr.Add(d2.Scan0, y * d2.Stride), w * 4);
                }
                layer.UnlockBits(d2);
                g.DrawImageUnscaled(layer, pad, pad);
            }
        }
        return outp;
    }
}
"@

$script:asTask = $null

function Initialize-WinRt {
    $null = [Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType = WindowsRuntime]
    $null = [Windows.Globalization.Language, Windows.Foundation, ContentType = WindowsRuntime]
    $null = [Windows.Graphics.Imaging.BitmapDecoder, Windows.Foundation, ContentType = WindowsRuntime]
    $null = [Windows.Storage.StorageFile, Windows.Foundation, ContentType = WindowsRuntime]
    $null = [Windows.Storage.FileAccessMode, Windows.Foundation, ContentType = WindowsRuntime]
}

<#
  把抓到的图变成"最适合 OCR 的样子"：按需缩放（默认原分辨率）→ 灰度/深色反相/留边。
  调用约定：会消费并释放 Source，返回一张新的位图。

  为什么默认不缩放：实测把 2560 宽的截图压到 1800 后，小字号直接崩字
  （"窗口阅读"会变成"向囗阅蔭"），而原分辨率能读对。
#>
function New-OcrReadableBitmap {
    param(
        [Parameter(Mandatory = $true)][System.Drawing.Bitmap]$Source,
        [int]$MaxWidth = 0
    )

    $w = $Source.Width
    $h = $Source.Height
    $scale = 1.0

    if ($MaxWidth -gt 0 -and $w -gt $MaxWidth) {
        # 用户显式配置了上限，按上限缩
        $scale = $MaxWidth / $w
    } elseif ($MaxWidth -le 0 -and $w -lt 900) {
        # 窗口很窄时放大一点，小字号更容易识别
        $scale = [Math]::Min(2.0, 1400.0 / $w)
    }

    # 引擎对单边尺寸有硬上限，超了必须缩
    $limit = 0
    try {
        Initialize-WinRt
        $limit = [Windows.Media.Ocr.OcrEngine]::MaxImageDimension
    } catch { $limit = 0 }
    if ($limit -gt 0 -and ($w * $scale) -gt ($limit - 24)) {
        $scale = [Math]::Min($scale, ($limit - 24) / $w)
    }

    $work = $Source
    if ([Math]::Abs($scale - 1.0) -ge 0.001) {
        $tw = [Math]::Max(1, [int][Math]::Round($w * $scale))
        $th = [Math]::Max(1, [int][Math]::Round($h * $scale))
        $scaled = New-Object System.Drawing.Bitmap $tw, $th
        $graphics = [System.Drawing.Graphics]::FromImage($scaled)
        $graphics.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $graphics.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
        $graphics.DrawImage($Source, 0, 0, $tw, $th)
        $graphics.Dispose()
        $work = $scaled
    }

    try {
        return [OcrPrep]::Prepare($work, 1.0, 10)
    } finally {
        if (-not [object]::ReferenceEquals($work, $Source)) { $work.Dispose() }
        $Source.Dispose()
    }
}
function Await-Operation {
    param($Operation, [Type]$ResultType)
    if (-not $script:asTask) {
        $script:asTask = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
            $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
        })[0]
    }
    $task = $script:asTask.MakeGenericMethod($ResultType).Invoke($null, @($Operation))
    $task.Wait(-1) | Out-Null
    return $task.Result
}

function Get-OcrEngine {
    try { Initialize-WinRt } catch { throw '系统 OCR 组件不可用（需要 Windows 10 或 11）。' }

    foreach ($tag in @('zh-Hans-CN', 'zh-CN', 'en-US')) {
        try {
            $language = New-Object Windows.Globalization.Language $tag
            $engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage($language)
            if ($engine) { return $engine }
        } catch { }
    }
    $engine = $null
    try { $engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages() } catch { }
    if (-not $engine) { throw '系统没有安装 OCR 语言包（需要简体中文或英文）。' }
    return $engine
}

function Get-WindowTitleSafe {
    param([IntPtr]$Window)
    $length = [ReaderNative]::GetWindowTextLength($Window)
    if ($length -le 0) { return '' }
    $sb = New-Object System.Text.StringBuilder ($length + 2)
    [void][ReaderNative]::GetWindowText($Window, $sb, $sb.Capacity)
    return $sb.ToString()
}

function Test-BitmapBlank {
    param([System.Drawing.Bitmap]$Bitmap)
    $dark = 0; $samples = 0
    $stepX = [Math]::Max(1, [int]($Bitmap.Width / 32))
    $stepY = [Math]::Max(1, [int]($Bitmap.Height / 32))
    for ($y = 0; $y -lt $Bitmap.Height; $y += $stepY) {
        for ($x = 0; $x -lt $Bitmap.Width; $x += $stepX) {
            $pixel = $Bitmap.GetPixel($x, $y)
            $samples++
            if (($pixel.R + $pixel.G + $pixel.B) -lt 24) { $dark++ }
        }
    }
    if ($samples -eq 0) { return $true }
    return ($dark -eq $samples)
}

# OCR 会在汉字之间插入空格，这里清掉。
function Optimize-OcrText {
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return $Text }
    $cjk = '[\u3400-\u4DBF\u4E00-\u9FFF\u3040-\u30FF\uF900-\uFAFF]'
    $wide = '[\u3000-\u303F\uFF00-\uFFEF]'
    $text = [regex]::Replace($Text, "(?<=$cjk)\s+(?=$cjk)", '')
    $text = [regex]::Replace($text, "(?<=$cjk)\s+(?=$wide)", '')
    $text = [regex]::Replace($text, "(?<=$wide)\s+(?=$cjk)", '')
    $text = [regex]::Replace($text, "(?<=$wide)\s+(?=$wide)", '')
    return $text
}

<#
  读取一个窗口：抓图 -> OCR -> 返回文字与元数据。
  最大宽度控制 OCR 速度；窗口被遮挡时抓屏会读到别的内容，返回值里会带提示。
#>
function Read-WindowText {
    param(
        [long]$Hwnd,
        [int]$MaxWidth = 0,
        [IntPtr]$ForegroundHwnd = [IntPtr]::Zero
    )

    if ($Hwnd -le 0) { throw '没有可读的窗口。' }
    $window = [IntPtr]$Hwnd
    $title = Get-WindowTitleSafe -Window $window
    if ([string]::IsNullOrWhiteSpace($title)) { $title = '(未命名窗口)' }

    $ownerPid = [uint32]0
    [void][ReaderNative]::GetWindowThreadProcessId($window, [ref]$ownerPid)
    $process = [ReaderNative]::ProcessName($ownerPid)

    if ([ReaderNative]::IsIconic($window)) { throw '窗口已最小化，请先还原再读取。' }

    $bounds = [ReaderNative]::Bounds($window)
    $width = $bounds.Right - $bounds.Left
    $height = $bounds.Bottom - $bounds.Top
    if ($width -lt 40 -or $height -lt 40) { throw '窗口尺寸过小，无法读取。' }

    $warnings = New-Object System.Collections.Generic.List[string]

    $bitmap = New-Object System.Drawing.Bitmap $width, $height
    $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
    $hdc = $graphics.GetHdc()
    $printed = $false
    try { $printed = [ReaderNative]::PrintWindow($window, $hdc, [ReaderNative]::PW_RENDERFULLCONTENT) } catch { $printed = $false }
    finally { $graphics.ReleaseHdc($hdc); $graphics.Dispose() }

    $source = 'printwindow'
    if (-not $printed -or (Test-BitmapBlank -Bitmap $bitmap)) {
        $bitmap.Dispose()
        if ($ForegroundHwnd -ne [IntPtr]::Zero -and $window -ne $ForegroundHwnd) {
            $warnings.Add((T '该窗口不在最前，读到的是屏幕上这一区域当前显示的内容。'))
        }
        $bitmap = New-Object System.Drawing.Bitmap $width, $height
        $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
        $graphics.CopyFromScreen($bounds.Left, $bounds.Top, 0, 0, (New-Object System.Drawing.Size $width, $height))
        $graphics.Dispose()
        $source = 'screen'
    }

    $bitmap = New-OcrReadableBitmap -Source $bitmap -MaxWidth $MaxWidth

    $tempPng = $null
    try {
        $engine = Get-OcrEngine
        $tempPng = [System.IO.Path]::Combine([System.IO.Path]::GetTempPath(), ('reader-' + [guid]::NewGuid().ToString('N') + '.png'))
        $bitmap.Save($tempPng, [System.Drawing.Imaging.ImageFormat]::Png)

        $file = Await-Operation ([Windows.Storage.StorageFile]::GetFileFromPathAsync($tempPng)) ([Windows.Storage.StorageFile])
        $stream = Await-Operation ($file.OpenAsync([Windows.Storage.FileAccessMode]::Read)) ([Windows.Storage.Streams.IRandomAccessStream])
        $decoder = Await-Operation ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
        $software = Await-Operation ($decoder.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
        $ocr = Await-Operation ($engine.RecognizeAsync($software)) ([Windows.Media.Ocr.OcrResult])

        $lines = New-Object System.Collections.Generic.List[string]
        foreach ($line in $ocr.Lines) {
            $clean = Optimize-OcrText -Text $line.Text
            if ([string]::IsNullOrWhiteSpace($clean)) { continue }
            $lines.Add($clean)
        }
        $text = ($lines -join "`n").Trim()
        if ([string]::IsNullOrWhiteSpace($text)) {
            $warnings.Add((T '没有识别到文字：可能只有图形内容，或内容受保护无法截图。'))
        }

        return [pscustomobject]@{
            hwnd     = $Hwnd
            title    = $title
            process  = $process
            text     = $text
            source   = $source
            lines    = $lines.Count
            warnings = $warnings
        }
    } finally {
        $bitmap.Dispose()
        if ($tempPng) { Remove-Item $tempPng -Force -ErrorAction SilentlyContinue }
    }
}

<# 抓屏前避免把自己的界面拍进去。
   首选 WDA_EXCLUDEFROMCAPTURE：把本窗口和选区遮罩窗设为「不在截屏里出现」，
   这样抓屏时不用隐藏/变透明，画面完全不会闪烁（Win10 2004 及以上）。
   老系统不支持时退回旧办法：临时藏遮罩 + 主窗变全透明。 #>
$script:DisplayAffinityOk = $false
function Invoke-CaptureGuard {
    param([scriptblock]$Capture)

    if ($script:DisplayAffinityOk) {
        return & $Capture
    }

    $wasOpacity = 1.0
    $markerWasVisible = $false
    try {
        if ($null -ne $script:RegionMarker -and $script:RegionMarker.IsVisible) {
            $markerWasVisible = $true
            $script:RegionMarker.Hide()
            $script:RegionMarker.Dispatcher.Invoke([Action]{}, [System.Windows.Threading.DispatcherPriority]::Render)
        }
    } catch { $markerWasVisible = $false }
    $frameWasVisible = $false
    try {
        if ($null -ne $script:RegionFrame -and $script:RegionFrame.IsVisible) {
            $frameWasVisible = $true
            $script:RegionFrame.Hide()
            $script:RegionFrame.Dispatcher.Invoke([Action]{}, [System.Windows.Threading.DispatcherPriority]::Render)
        }
    } catch { $frameWasVisible = $false }
    if ($null -ne $window) {
        $wasOpacity = $window.Opacity
        $window.Opacity = 0
        $window.Dispatcher.Invoke([Action]{}, [System.Windows.Threading.DispatcherPriority]::Render)
        Start-Sleep -Milliseconds 130
        $window.Dispatcher.Invoke([Action]{}, [System.Windows.Threading.DispatcherPriority]::Render)
    }
    try {
        return & $Capture
    } finally {
        if ($null -ne $window) {
            $window.Opacity = $wasOpacity
            $window.Dispatcher.Invoke([Action]{}, [System.Windows.Threading.DispatcherPriority]::Render)
        }
        if ($markerWasVisible) {
            try {
                if ($null -ne $script:RegionMarker) { $script:RegionMarker.Show() }
            } catch { }
        }
        if ($frameWasVisible) {
            try {
                if ($null -ne $script:RegionFrame) { $script:RegionFrame.Show() }
            } catch { }
        }
    }
}

<# 对一张位图跑 OCR。会消费并释放传入的位图，返回文字与行数。 #>
function Invoke-OcrOnBitmap {
    param(
        [Parameter(Mandatory = $true)][System.Drawing.Bitmap]$Bitmap,
        [int]$MaxWidth = 0
    )

    $bitmap = New-OcrReadableBitmap -Source $Bitmap -MaxWidth $MaxWidth
    $tempPng = $null
    try {
        $engine = Get-OcrEngine
        $tempPng = [System.IO.Path]::Combine([System.IO.Path]::GetTempPath(), ('reader-ocr-' + [guid]::NewGuid().ToString('N') + '.png'))
        $bitmap.Save($tempPng, [System.Drawing.Imaging.ImageFormat]::Png)

        $file = Await-Operation ([Windows.Storage.StorageFile]::GetFileFromPathAsync($tempPng)) ([Windows.Storage.StorageFile])
        $stream = Await-Operation ($file.OpenAsync([Windows.Storage.FileAccessMode]::Read)) ([Windows.Storage.Streams.IRandomAccessStream])
        $decoder = Await-Operation ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
        $software = Await-Operation ($decoder.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
        $ocr = Await-Operation ($engine.RecognizeAsync($software)) ([Windows.Media.Ocr.OcrResult])

        $lines = New-Object System.Collections.Generic.List[string]
        foreach ($line in $ocr.Lines) {
            $clean = Optimize-OcrText -Text $line.Text
            if ([string]::IsNullOrWhiteSpace($clean)) { continue }
            $lines.Add($clean)
        }
        return [pscustomobject]@{
            text  = (($lines -join "`n").Trim())
            lines = $lines.Count
        }
    } finally {
        $bitmap.Dispose()
        if ($tempPng) { Remove-Item $tempPng -Force -ErrorAction SilentlyContinue }
    }
}

<# 抓屏幕上的一块矩形并识别。坐标是物理像素（虚拟桌面坐标）。 #>
function Read-ScreenArea {
    param(
        [int]$X, [int]$Y, [int]$W, [int]$H,
        [string]$Title = '屏幕区域',
        [int]$MaxWidth = 0
    )

    if ($W -lt 8 -or $H -lt 8) { throw (T '选区太小了，重新框一下。') }

    $bitmap = Invoke-CaptureGuard {
        $bmp = New-Object System.Drawing.Bitmap $W, $H
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        $g.CopyFromScreen($X, $Y, 0, 0, (New-Object System.Drawing.Size $W, $H))
        $g.Dispose()
        return $bmp
    }

    $ocr = Invoke-OcrOnBitmap -Bitmap $bitmap -MaxWidth $MaxWidth
    $warnings = New-Object System.Collections.Generic.List[string]
    if ([string]::IsNullOrWhiteSpace($ocr.text)) { $warnings.Add((T '选区里没有识别到文字。')) }

    return [pscustomobject]@{
        hwnd     = 0
        title    = $Title
        process  = ''
        text     = $ocr.text
        source   = 'region'
        lines    = $ocr.lines
        warnings = $warnings
    }
}

<# 读取整块屏幕（多显示器时是整个虚拟桌面）。 #>
function Read-ScreenText {
    param([int]$MaxWidth = 0)

    $vx = [ReaderNative]::GetSystemMetrics(76)
    $vy = [ReaderNative]::GetSystemMetrics(77)
    $vw = [ReaderNative]::GetSystemMetrics(78)
    $vh = [ReaderNative]::GetSystemMetrics(79)
    if ($vw -lt 60 -or $vh -lt 60) { throw (T '读不到屏幕尺寸。') }

    return Read-ScreenArea -X $vx -Y $vy -W $vw -H $vh -Title (T '整个屏幕') -MaxWidth $MaxWidth
}

<# System.Drawing.Bitmap -> WPF 图像源（框选时把冻结的屏幕当背景显示）。 #>
function ConvertTo-ImageSource {
    param([System.Drawing.Bitmap]$Bitmap)
    $hBitmap = $Bitmap.GetHbitmap()
    try {
        return [System.Windows.Interop.Imaging]::CreateBitmapSourceFromHBitmap(
            $hBitmap, [IntPtr]::Zero,
            [System.Windows.Int32Rect]::Empty,
            [System.Windows.Media.Imaging.BitmapSizeOptions]::FromEmptyOptions())
    } finally {
        [void][ReaderNative]::DeleteObject($hBitmap)
    }
}

function Convert-HexToColor([string]$Value) {
    if ([string]::IsNullOrWhiteSpace($Value)) { return $null }
    $hex = $Value.Trim().TrimStart('#')
    if ($hex.Length -eq 3) { $hex = "$($hex[0])$($hex[0])$($hex[1])$($hex[1])$($hex[2])$($hex[2])" }
    if ($hex -notmatch '^[0-9A-Fa-f]{6}$') { return $null }
    return [System.Windows.Media.Color]::FromRgb(
        [Convert]::ToByte($hex.Substring(0, 2), 16),
        [Convert]::ToByte($hex.Substring(2, 2), 16),
        [Convert]::ToByte($hex.Substring(4, 2), 16))
}

function Get-Luminance([System.Windows.Media.Color]$Color) {
    return (0.2126 * $Color.R + 0.7152 * $Color.G + 0.0722 * $Color.B) / 255
}

function Mix-Color([System.Windows.Media.Color]$A, [System.Windows.Media.Color]$B, [double]$T) {
    return [System.Windows.Media.Color]::FromRgb(
        [int][Math]::Round($A.R + ($B.R - $A.R) * $T),
        [int][Math]::Round($A.G + ($B.G - $A.G) * $T),
        [int][Math]::Round($A.B + ($B.B - $A.B) * $T))
}

<# 带 alpha 的画刷：透明度按百分比给出，背景/文字/边框各用各的。 #>
function New-Brush([System.Windows.Media.Color]$Color, [int]$AlphaPercent) {
    $alpha = [Math]::Max(0, [Math]::Min(255, [int][Math]::Round($AlphaPercent * 255 / 100)))
    return [System.Windows.Media.SolidColorBrush]::new(
        [System.Windows.Media.Color]::FromArgb($alpha, $Color.R, $Color.G, $Color.B))
}


<# 取框选外观设置；-SelectRegion 命令行模式还没有 Settings，退回默认值。 #>
function Get-SelSetting {
    param([string]$Name, $Default)
    if ($null -ne $script:Settings) {
        $value = $script:Settings[$Name]
        if ($null -ne $value -and "$value" -ne '') { return $value }
    }
    return $Default
}

<# 选区窗口的交互状态（一次只有一个选区窗口，放脚本作用域里最省心）。 #>
$script:SelBand = $null
$script:SelHandles = $null
$script:SelHint = $null
$script:SelCanvas = $null
$script:SelBox = @{ x = 0.0; y = 0.0; w = 0.0; h = 0.0 }
$script:SelBoxActive = $false
$script:SelDragMode = ''
$script:SelResizeEdge = ''
$script:SelDragStart = $null
$script:SelStartBox = $null

<# 把当前选区矩形同步到描边框和 8 个拖拽手柄。 #>
function Update-SelBoxVisual {
    if ($null -eq $script:SelBand) { return }
    $b = $script:SelBox
    [System.Windows.Controls.Canvas]::SetLeft($script:SelBand, $b.x)
    [System.Windows.Controls.Canvas]::SetTop($script:SelBand, $b.y)
    $script:SelBand.Width = [Math]::Max(0.0, $b.w)
    $script:SelBand.Height = [Math]::Max(0.0, $b.h)
    $script:SelBand.Visibility = if ($b.w -ge 1 -and $b.h -ge 1) { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed }
    if ($null -eq $script:SelHandles) { return }
    $on = ($script:SelBoxActive -and $b.w -ge 6 -and $b.h -ge 6)
    $cx = $b.x + $b.w / 2.0
    $cy = $b.y + $b.h / 2.0
    $pts = @(
        @($b.x, $b.y), @($cx, $b.y), @(($b.x + $b.w), $b.y),
        @(($b.x + $b.w), $cy), @(($b.x + $b.w), ($b.y + $b.h)),
        @($cx, ($b.y + $b.h)), @($b.x, ($b.y + $b.h)), @($b.x, $cy)
    )
    $half = 4.5
    for ($i = 0; $i -lt 8 -and $i -lt $script:SelHandles.Count; $i++) {
        $hnd = $script:SelHandles[$i]
        if ($on) {
            [System.Windows.Controls.Canvas]::SetLeft($hnd, $pts[$i][0] - $half)
            [System.Windows.Controls.Canvas]::SetTop($hnd, $pts[$i][1] - $half)
            $hnd.Visibility = [System.Windows.Visibility]::Visible
        } else {
            $hnd.Visibility = [System.Windows.Visibility]::Collapsed
        }
    }
}

<# 鼠标点落在哪个手柄上：nw / n / ne / e / se / s / sw / w，不在手柄上返回空串。 #>
function Get-SelHandleAt {
    param([double]$x, [double]$y)
    if (-not $script:SelBoxActive) { return '' }
    $b = $script:SelBox
    $tol = 9.0
    if ($x -lt ($b.x - $tol) -or $x -gt ($b.x + $b.w + $tol) -or $y -lt ($b.y - $tol) -or $y -gt ($b.y + $b.h + $tol)) { return '' }
    $nearL = [Math]::Abs($x - $b.x) -le $tol
    $nearR = [Math]::Abs($x - ($b.x + $b.w)) -le $tol
    $nearT = [Math]::Abs($y - $b.y) -le $tol
    $nearB = [Math]::Abs($y - ($b.y + $b.h)) -le $tol
    if ($nearL -and $nearT) { return 'nw' }
    if ($nearR -and $nearT) { return 'ne' }
    if ($nearL -and $nearB) { return 'sw' }
    if ($nearR -and $nearB) { return 'se' }
    if ($nearT) { return 'n' }
    if ($nearB) { return 's' }
    if ($nearL) { return 'w' }
    if ($nearR) { return 'e' }
    return ''
}

<#
  全屏框选：先把屏幕冻结成背景图，再让用户拖一个框。
  返回 @{ x; y; w; h; bitmap }（x/y 为虚拟桌面物理坐标，bitmap 是裁好的图）；
  取消返回 $null。调用方负责释放 bitmap。
#>
function Select-ScreenRegion {
    param([string]$Simulate = '')
    $vx = [ReaderNative]::GetSystemMetrics(76)
    $vy = [ReaderNative]::GetSystemMetrics(77)
    $vw = [ReaderNative]::GetSystemMetrics(78)
    $vh = [ReaderNative]::GetSystemMetrics(79)
    if ($vw -lt 60 -or $vh -lt 60) { throw (T '读不到屏幕尺寸。') }

    $frozen = Invoke-CaptureGuard {
        $bmp = New-Object System.Drawing.Bitmap $vw, $vh
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        $g.CopyFromScreen($vx, $vy, 0, 0, (New-Object System.Drawing.Size $vw, $vh))
        $g.Dispose()
        return $bmp
    }

    $script:RegionChoice = $null
    $script:RegionDrag = $null
    $script:SelBand = $null
    $script:SelHandles = $null
    $script:SelHint = $null
    $script:SelCanvas = $null
    $script:SelBox = @{ x = 0.0; y = 0.0; w = 0.0; h = 0.0 }
    $script:SelBoxActive = $false
    $script:SelDragMode = ''
    $script:SelResizeEdge = ''
    $script:SelDragStart = $null
    $script:SelStartBox = $null
    try {
        $dpi = 1.0
        try {
            $systemDpi = [ReaderNative]::GetDpiForSystem()
            if ($systemDpi -gt 0) { $dpi = $systemDpi / 96.0 }
        } catch { $dpi = 1.0 }

        $sel = New-Object System.Windows.Window
        $sel.WindowStyle = [System.Windows.WindowStyle]::None
        $sel.AllowsTransparency = $true
        $sel.Background = [System.Windows.Media.Brushes]::Transparent
        $sel.Topmost = $true
        $sel.ShowInTaskbar = $false
        $sel.ShowActivated = $true
        $sel.WindowStartupLocation = [System.Windows.WindowStartupLocation]::Manual
        $sel.Left = $vx / $dpi
        $sel.Top = $vy / $dpi
        $sel.Width = $vw / $dpi
        $sel.Height = $vh / $dpi
        $sel.Cursor = [System.Windows.Input.Cursors]::Cross

        $canvas = New-Object System.Windows.Controls.Canvas
        $canvas.Background = [System.Windows.Media.Brushes]::Transparent

        $bg = New-Object System.Windows.Controls.Image
        $bg.Source = (ConvertTo-ImageSource -Bitmap $frozen)
        $bg.Stretch = [System.Windows.Media.Stretch]::Fill
        $bg.Width = $sel.Width
        $bg.Height = $sel.Height
        [void]$canvas.Children.Add($bg)

        $tint = New-Object System.Windows.Controls.Border
        $tint.Width = $sel.Width
        $tint.Height = $sel.Height
        $tint.Background = New-Brush (Convert-HexToColor (Get-SelSetting 'selMaskColor' '#000000')) ([int](Get-SelSetting 'selMaskAlpha' 38))
        [void]$canvas.Children.Add($tint)

        $band = New-Object System.Windows.Shapes.Rectangle
        $band.Stroke = New-Brush (Convert-HexToColor (Get-SelSetting 'selBorderColor' '#409EFF')) 100
        $band.StrokeThickness = 1.5
        $band.Fill = New-Brush (Convert-HexToColor (Get-SelSetting 'selFillColor' '#409EFF')) ([int](Get-SelSetting 'selFillAlpha' 14))
        $band.Visibility = [System.Windows.Visibility]::Collapsed
        $band.IsHitTestVisible = $false
        [void]$canvas.Children.Add($band)
        $script:SelBand = $band
        $script:SelCanvas = $canvas

        $selBorderColor = Convert-HexToColor (Get-SelSetting 'selBorderColor' '#409EFF')
        $band.Stroke = New-Brush $selBorderColor 100

        # 8 个拖拽手柄：四角 + 四边中点
        $handles = New-Object System.Collections.ArrayList
        for ($i = 0; $i -lt 8; $i++) {
            $hnd = New-Object System.Windows.Shapes.Rectangle
            $hnd.Width = 9
            $hnd.Height = 9
            $hnd.Fill = [System.Windows.Media.Brushes]::White
            $hnd.Stroke = New-Brush $selBorderColor 100
            $hnd.StrokeThickness = 1.5
            $hnd.IsHitTestVisible = $false
            $hnd.Visibility = [System.Windows.Visibility]::Collapsed
            [void]$canvas.Children.Add($hnd)
            [void]$handles.Add($hnd)
        }
        $script:SelHandles = $handles

        # 顶部提示条 + 确定 / 取消
        $hint = New-Object System.Windows.Controls.TextBlock
        $hint.Text = (T '拖动鼠标框选要识别的区域　·　Esc / 右键取消')
        $hint.Foreground = [System.Windows.Media.Brushes]::White
        $hint.FontSize = 14
        $hint.FontFamily = 'Microsoft YaHei UI'
        $hint.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
        $hint.Margin = New-Object System.Windows.Thickness 0, 0, 12, 0
        $script:SelHint = $hint

        $btnSelOk = New-Object System.Windows.Controls.Button
        $btnSelOk.Content = (T '确定')
        $btnSelOk.Width = 56
        $btnSelOk.Height = 26
        $btnSelOk.Margin = New-Object System.Windows.Thickness 0, 0, 6, 0
        $btnSelOk.Cursor = [System.Windows.Input.Cursors]::Hand

        $btnSelCancel = New-Object System.Windows.Controls.Button
        $btnSelCancel.Content = (T '取消')
        $btnSelCancel.Width = 56
        $btnSelCancel.Height = 26
        $btnSelCancel.Cursor = [System.Windows.Input.Cursors]::Hand

        $barPanel = New-Object System.Windows.Controls.StackPanel
        $barPanel.Orientation = [System.Windows.Controls.Orientation]::Horizontal
        [void]$barPanel.Children.Add($hint)
        [void]$barPanel.Children.Add($btnSelOk)
        [void]$barPanel.Children.Add($btnSelCancel)

        $bar = New-Object System.Windows.Controls.Border
        $bar.Background = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromArgb(200, 0, 0, 0))
        $bar.CornerRadius = New-Object System.Windows.CornerRadius 8
        $bar.Padding = New-Object System.Windows.Thickness 14, 7, 8, 7
        $bar.Child = $barPanel
        [void]$canvas.Children.Add($bar)
        [System.Windows.Controls.Canvas]::SetLeft($bar, 24)
        [System.Windows.Controls.Canvas]::SetTop($bar, 24)
        $bar.Add_SizeChanged({
            try {
                if ($canvas.ActualWidth -gt 0 -and $bar.ActualWidth -gt 0) {
                    [System.Windows.Controls.Canvas]::SetLeft($bar, [Math]::Max(8.0, ($canvas.ActualWidth - $bar.ActualWidth) / 2.0))
                }
            } catch { }
        })

        $sel.Content = $canvas

        $finish = {
            param([bool]$ok)
            if ($ok -and $script:SelBoxActive -and $script:SelBox.w -ge 6 -and $script:SelBox.h -ge 6) {
                $script:RegionChoice = @{
                    x  = $script:SelBox.x
                    y  = $script:SelBox.y
                    w  = $script:SelBox.w
                    h  = $script:SelBox.h
                    cw = $canvas.ActualWidth
                    ch = $canvas.ActualHeight
                }
            } else {
                $script:RegionChoice = $null
            }
            try { [void]$canvas.ReleaseMouseCapture() } catch { }
            $sel.Close()
        }

        $btnSelOk.Add_Click({ & $finish $true })
        $btnSelCancel.Add_Click({ & $finish $false })

        $canvas.Add_MouseLeftButtonDown({
            param($sender, $e)
            if ($script:SelDragMode -ne '') { return }
            $p = $e.GetPosition($canvas)
            if ($script:SelBoxActive) {
                $b = $script:SelBox
                $inside = ($p.X -ge $b.x -and $p.X -le ($b.x + $b.w) -and $p.Y -ge $b.y -and $p.Y -le ($b.y + $b.h))
                if ($e.ClickCount -ge 2 -and $inside) { & $finish $true; return }
                $edge = Get-SelHandleAt $p.X $p.Y
                if ($edge -ne '') {
                    $script:SelDragMode = 'resize'
                    $script:SelResizeEdge = $edge
                    $script:SelDragStart = $p
                    $script:SelStartBox = @{ x = $b.x; y = $b.y; w = $b.w; h = $b.h }
                    [void]$canvas.CaptureMouse()
                    $e.Handled = $true
                    return
                }
                if ($inside) {
                    $script:SelDragMode = 'move'
                    $script:SelDragStart = $p
                    $script:SelStartBox = @{ x = $b.x; y = $b.y; w = $b.w; h = $b.h }
                    [void]$canvas.CaptureMouse()
                    $e.Handled = $true
                    return
                }
            }
            $script:SelBoxActive = $false
            $script:SelDragMode = 'new'
            $script:SelDragStart = $p
            $script:SelBox = @{ x = $p.X; y = $p.Y; w = 0.0; h = 0.0 }
            $hint.Text = (T '拖动鼠标框选要识别的区域　·　Esc / 右键取消')
            Update-SelBoxVisual
            [void]$canvas.CaptureMouse()
            $e.Handled = $true
        })

        $canvas.Add_MouseMove({
            param($sender, $e)
            if ($script:SelDragMode -eq '') { return }
            $p = $e.GetPosition($canvas)
            $cw = $canvas.ActualWidth
            $ch = $canvas.ActualHeight
            $minSize = 6.0
            if ($script:SelDragMode -eq 'new') {
                $s = $script:SelDragStart
                $x = [Math]::Max(0.0, [Math]::Min($s.X, $p.X))
                $y = [Math]::Max(0.0, [Math]::Min($s.Y, $p.Y))
                $x2 = [Math]::Min($cw, [Math]::Max($s.X, $p.X))
                $y2 = [Math]::Min($ch, [Math]::Max($s.Y, $p.Y))
                $script:SelBox = @{ x = $x; y = $y; w = ($x2 - $x); h = ($y2 - $y) }
                $hint.Text = (Tf '{0} × {1}　·　松开后拖动移动、拖边角缩放　·　Esc / 右键取消' ([int]($x2 - $x)) ([int]($y2 - $y)))
            } elseif ($script:SelDragMode -eq 'move') {
                $sb = $script:SelStartBox
                $dx = $p.X - $script:SelDragStart.X
                $dy = $p.Y - $script:SelDragStart.Y
                $x = $sb.x + $dx
                $y = $sb.y + $dy
                if ($x -lt 0) { $x = 0.0 }
                if ($y -lt 0) { $y = 0.0 }
                if ($x + $sb.w -gt $cw) { $x = $cw - $sb.w }
                if ($y + $sb.h -gt $ch) { $y = $ch - $sb.h }
                $script:SelBox = @{ x = $x; y = $y; w = $sb.w; h = $sb.h }
                $hint.Text = (Tf '{0} × {1}　·　拖动选区移动、拖边角缩放　·　双击或 Enter 确认　·　Esc / 右键取消' ([int]$sb.w) ([int]$sb.h))
            } elseif ($script:SelDragMode -eq 'resize') {
                $sb = $script:SelStartBox
                $edge = $script:SelResizeEdge
                $left = $sb.x; $top = $sb.y; $right = $sb.x + $sb.w; $bottom = $sb.y + $sb.h
                $px = [Math]::Max(0.0, [Math]::Min($cw, $p.X))
                $py = [Math]::Max(0.0, [Math]::Min($ch, $p.Y))
                if ($edge.Contains('w')) { $left = [Math]::Min($px, $right - $minSize) }
                if ($edge.Contains('e')) { $right = [Math]::Max($px, $left + $minSize) }
                if ($edge.Contains('n')) { $top = [Math]::Min($py, $bottom - $minSize) }
                if ($edge.Contains('s')) { $bottom = [Math]::Max($py, $top + $minSize) }
                if ($left -lt 0) { $left = 0.0 }
                if ($top -lt 0) { $top = 0.0 }
                if ($right -gt $cw) { $right = $cw }
                if ($bottom -gt $ch) { $bottom = $ch }
                $script:SelBox = @{ x = $left; y = $top; w = [Math]::Max($minSize, $right - $left); h = [Math]::Max($minSize, $bottom - $top) }
                $hint.Text = (Tf '{0} × {1}　·　拖动选区移动、拖边角缩放　·　双击或 Enter 确认　·　Esc / 右键取消' ([int]$script:SelBox.w) ([int]$script:SelBox.h))
            }
            Update-SelBoxVisual
            $e.Handled = $true
        })

        $canvas.Add_MouseLeftButtonUp({
            param($sender, $e)
            if ($script:SelDragMode -eq '') { return }
            $mode = $script:SelDragMode
            $script:SelDragMode = ''
            try { [void]$canvas.ReleaseMouseCapture() } catch { }
            $b = $script:SelBox
            if ($mode -eq 'new' -and ($b.w -lt 6 -or $b.h -lt 6)) {
                $script:SelBoxActive = $false
                $script:SelBox = @{ x = 0.0; y = 0.0; w = 0.0; h = 0.0 }
                Update-SelBoxVisual
                $hint.Text = (T '选区太小了，重新拖一次　·　Esc / 右键取消')
                return
            }
            $script:SelBoxActive = $true
            $hint.Text = (Tf '{0} × {1}　·　拖动选区移动、拖边角缩放　·　双击或 Enter 确认　·　Esc / 右键取消' ([int]$b.w) ([int]$b.h))
            Update-SelBoxVisual
            $e.Handled = $true
        })

        $canvas.Add_MouseRightButtonUp({
            param($sender, $e)
            & $finish $false
        })

        # 焦点不可靠，直接轮询 Esc / Enter。
        $script:EscWatch = New-Object System.Windows.Threading.DispatcherTimer
        $script:EscWatch.Interval = [TimeSpan]::FromMilliseconds(60)
        $script:EscWatch.Add_Tick({
            if (([ReaderNative]::GetAsyncKeyState(0x1B)) -band 0x8000) {
                $script:EscWatch.Stop()
                & $finish $false
                return
            }
            if ($script:SelBoxActive -and $script:SelDragMode -eq '' -and (([ReaderNative]::GetAsyncKeyState(0x0D)) -band 0x8000)) {
                $script:EscWatch.Stop()
                & $finish $true
            }
        })
        $sel.Add_ContentRendered({
            $script:EscWatch.Start()
            # 强制激活选区窗：从别的程序按热键打开时，第一次点击可能只用来激活窗口，
            # 表现出来就是「要框两次」。
            try {
                $helper = New-Object System.Windows.Interop.WindowInteropHelper($sel)
                $h = $helper.Handle
                [void][ReaderNative]::BringWindowToTop($h)
                [void][ReaderNative]::SetForegroundWindow($h)
                $sel.Activate()
                [void]$canvas.Focus()
                if ([ReaderNative]::GetForegroundWindow() -ne $h) {
                    $fg = [ReaderNative]::GetForegroundWindow()
                    $fgPid = [uint32]0
                    $fgThread = [ReaderNative]::GetWindowThreadProcessId($fg, [ref]$fgPid)
                    $cur = [ReaderNative]::GetCurrentThreadId()
                    if ($fgThread -ne 0 -and $fgThread -ne $cur) {
                        [void][ReaderNative]::AttachThreadInput($cur, $fgThread, $true)
                        [void][ReaderNative]::SetForegroundWindow($h)
                        [void][ReaderNative]::AttachThreadInput($cur, $fgThread, $false)
                    }
                }
            } catch { }
            # 顶部提示条居中
            try {
                if ($canvas.ActualWidth -gt 0 -and $bar.ActualWidth -gt 0) {
                    [System.Windows.Controls.Canvas]::SetLeft($bar, [Math]::Max(8.0, ($canvas.ActualWidth - $bar.ActualWidth) / 2.0))
                }
            } catch { }
            # 有上次选区就先摆出来，方便直接用鼠标微调
            try {
                if ($null -ne $script:Settings -and [string]::IsNullOrEmpty($Simulate)) {
                    $rw = [int]$script:Settings.regionW
                    $rh = [int]$script:Settings.regionH
                    if ($rw -ge 8 -and $rh -ge 8 -and $canvas.ActualWidth -gt 0 -and $canvas.ActualHeight -gt 0) {
                        $scaleX = $canvas.ActualWidth / $vw
                        $scaleY = $canvas.ActualHeight / $vh
                        $bx = ([int]$script:Settings.regionX - $vx) * $scaleX
                        $by = ([int]$script:Settings.regionY - $vy) * $scaleY
                        $bw = $rw * $scaleX
                        $bh = $rh * $scaleY
                        if ($bw -gt ($canvas.ActualWidth - 4)) { $bw = $canvas.ActualWidth - 4 }
                        if ($bh -gt ($canvas.ActualHeight - 4)) { $bh = $canvas.ActualHeight - 4 }
                        if ($bx -lt 0) { $bx = 0.0 }
                        if ($by -lt 0) { $by = 0.0 }
                        if ($bx + $bw -gt $canvas.ActualWidth) { $bx = $canvas.ActualWidth - $bw }
                        if ($by + $bh -gt $canvas.ActualHeight) { $by = $canvas.ActualHeight - $bh }
                        $script:SelBox = @{ x = $bx; y = $by; w = $bw; h = $bh }
                        $script:SelBoxActive = $true
                        $hint.Text = (Tf '{0} × {1}　·　已载入上次选区，拖动移动或拖边角缩放　·　双击或 Enter 确认　·　Esc / 右键取消' ([int]$bw) ([int]$bh))
                        Update-SelBoxVisual
                    }
                }
            } catch { }
        })
        $sel.Add_Closed({ $script:EscWatch.Stop() })

        # 仅供自检：无鼠标输入时按给定 DIP 矩形自动完成一次选择
        if ($Simulate) {
            $sel.Add_ContentRendered({
                $script:SimParts = $Simulate -split ','
                if ($script:SimParts.Count -eq 4) {
                    $script:SimTimer = New-Object System.Windows.Threading.DispatcherTimer
                    $script:SimTimer.Interval = [TimeSpan]::FromMilliseconds(450)
                    $script:SimTimer.Add_Tick({
                        $script:SimTimer.Stop()
                        $script:SelBox = @{ x = [double]$script:SimParts[0]; y = [double]$script:SimParts[1]; w = [double]$script:SimParts[2]; h = [double]$script:SimParts[3] }
                        $script:SelBoxActive = $true
                        Update-SelBoxVisual
                        & $finish $true
                    })
                    $script:SimTimer.Start()
                }
            })
        }

        [void]$sel.ShowDialog()

        if ($null -eq $script:RegionChoice) { return $null }

        $c = $script:RegionChoice
        if ($c.cw -lt 1 -or $c.ch -lt 1) { return $null }

        $scaleX = $vw / $c.cw
        $scaleY = $vh / $c.ch
        $px = [Math]::Max(0, [int][Math]::Round($c.x * $scaleX))
        $py = [Math]::Max(0, [int][Math]::Round($c.y * $scaleY))
        $pw = [int][Math]::Round($c.w * $scaleX)
        $ph = [int][Math]::Round($c.h * $scaleY)
        if ($px + $pw -gt $vw) { $pw = $vw - $px }
        if ($py + $ph -gt $vh) { $ph = $vh - $py }
        if ($pw -lt 8 -or $ph -lt 8) { return $null }

        $crop = $frozen.Clone(
            (New-Object System.Drawing.Rectangle $px, $py, $pw, $ph),
            $frozen.PixelFormat)

        return @{
            x      = $vx + $px
            y      = $vy + $py
            w      = $pw
            h      = $ph
            bitmap = $crop
        }
    } finally {
        $frozen.Dispose()
    }
}

<#
  选区常驻边框和持续识别遮罩。
  RegionMarker：持续识别时把选区压暗的点击穿透窗口。
  RegionFrame：选区完成后的可交互边框（不压暗），拖边框移动、拖 8 个手柄缩放；
               改好的位置直接写回 Settings，自动读和下一次读取立刻用新位置。
  抓屏时两个窗口都靠 WDA 排除在截图外；老系统退回临时隐藏。
#>
$script:RegionMarker = $null
$script:RegionMarkerCanvas = $null
$script:RegionMaskShape = $null
$script:RegionFrame = $null
$script:RegionFrameCanvas = $null
$script:RegionFrameStroke = $null
$script:RegionFrameStrips = $null
$script:RegionFrameHandles = $null
$script:RegionFrameDragMode = ''
$script:RegionFrameDragStart = $null
$script:ShowRegionFrame = $false   # 只有本次会话里框选过之后才显示常驻边框，启动时不主动画框
$script:EscHotkeyActive = $false   # 选区边框显示期间临时占用 Esc，用来取消选区并删除方框

<# 按 Settings.region* 把遮罩矩形、边框、吸附条和手柄摆到正确位置。拖拽过程中用这个，不重建元素。 #>
function Update-RegionVisualLayout {
    if ($null -eq $script:Settings) { return }
    $vx = [ReaderNative]::GetSystemMetrics(76)
    $vy = [ReaderNative]::GetSystemMetrics(77)
    $dpi = 1.0
    try {
        $sd = [ReaderNative]::GetDpiForSystem()
        if ($sd -gt 0) { $dpi = $sd / 96.0 }
    } catch { $dpi = 1.0 }

    $rx = ([double]$script:Settings.regionX - $vx) / $dpi
    $ry = ([double]$script:Settings.regionY - $vy) / $dpi
    $rwDip = [double]([int]$script:Settings.regionW) / $dpi
    $rhDip = [double]([int]$script:Settings.regionH) / $dpi
    $midX = $rx + $rwDip / 2.0
    $midY = $ry + $rhDip / 2.0

    if ($null -ne $script:RegionMaskShape) {
        [System.Windows.Controls.Canvas]::SetLeft($script:RegionMaskShape, $rx)
        [System.Windows.Controls.Canvas]::SetTop($script:RegionMaskShape, $ry)
        $script:RegionMaskShape.Width = [Math]::Max(0.0, $rwDip)
        $script:RegionMaskShape.Height = [Math]::Max(0.0, $rhDip)
    }

    if ($null -ne $script:RegionFrameStroke) {
        [System.Windows.Controls.Canvas]::SetLeft($script:RegionFrameStroke, $rx - 1)
        [System.Windows.Controls.Canvas]::SetTop($script:RegionFrameStroke, $ry - 1)
        $script:RegionFrameStroke.Width = $rwDip + 2
        $script:RegionFrameStroke.Height = $rhDip + 2
    }

    if ($null -ne $script:RegionFrameStrips) {
        $s = $script:RegionFrameStrips
        $band = 10.0
        [System.Windows.Controls.Canvas]::SetLeft($s['n'], $rx)
        [System.Windows.Controls.Canvas]::SetTop($s['n'], $ry - $band / 2.0)
        $s['n'].Width = [Math]::Max($band, $rwDip)
        $s['n'].Height = $band

        [System.Windows.Controls.Canvas]::SetLeft($s['s'], $rx)
        [System.Windows.Controls.Canvas]::SetTop($s['s'], $ry + $rhDip - $band / 2.0)
        $s['s'].Width = [Math]::Max($band, $rwDip)
        $s['s'].Height = $band

        [System.Windows.Controls.Canvas]::SetLeft($s['w'], $rx - $band / 2.0)
        [System.Windows.Controls.Canvas]::SetTop($s['w'], $ry)
        $s['w'].Width = $band
        $s['w'].Height = [Math]::Max($band, $rhDip)

        [System.Windows.Controls.Canvas]::SetLeft($s['e'], $rx + $rwDip - $band / 2.0)
        [System.Windows.Controls.Canvas]::SetTop($s['e'], $ry)
        $s['e'].Width = $band
        $s['e'].Height = [Math]::Max($band, $rhDip)
    }

    if ($null -ne $script:RegionFrameHandles) {
        $pts = @{
            nw = @($rx, $ry)
            n  = @($midX, $ry)
            ne = @(($rx + $rwDip), $ry)
            e  = @(($rx + $rwDip), $midY)
            se = @(($rx + $rwDip), ($ry + $rhDip))
            s  = @($midX, ($ry + $rhDip))
            sw = @($rx, ($ry + $rhDip))
            w  = @($rx, $midY)
        }
        foreach ($key in $pts.Keys) {
            $h = $script:RegionFrameHandles[$key]
            if ($null -ne $h) {
                [System.Windows.Controls.Canvas]::SetLeft($h, $pts[$key][0] - 5)
                [System.Windows.Controls.Canvas]::SetTop($h, $pts[$key][1] - 5)
            }
        }
    }
}

<# 鼠标点在框的哪里：靠近 8 个手柄返回手柄名（缩放），其他边框附近返回 move（移动）。 #>
function Get-RegionFrameDragMode {
    param([double]$X, [double]$Y, [double]$Left, [double]$Top, [double]$Width, [double]$Height)
    $tol = 8.0
    $cx = $Left + $Width / 2.0
    $cy = $Top + $Height / 2.0
    $pts = @{
        nw = @($Left, $Top)
        n  = @($cx, $Top)
        ne = @(($Left + $Width), $Top)
        e  = @(($Left + $Width), $cy)
        se = @(($Left + $Width), ($Top + $Height))
        s  = @($cx, ($Top + $Height))
        sw = @($Left, ($Top + $Height))
        w  = @($Left, $cy)
    }
    foreach ($key in $pts.Keys) {
        if ([Math]::Abs($X - $pts[$key][0]) -le $tol -and [Math]::Abs($Y - $pts[$key][1]) -le $tol) {
            return $key
        }
    }
    if (($X -ge ($Left - 12.0)) -and ($X -le ($Left + $Width + 12.0)) -and
        ($Y -ge ($Top - 12.0)) -and ($Y -le ($Top + $Height + 12.0))) {
        return 'move'
    }
    return ''
}

function Get-RegionFrameCursor {
    param([string]$Mode)
    switch ($Mode) {
        'nw' { return [System.Windows.Input.Cursors]::SizeNWSE }
        'se' { return [System.Windows.Input.Cursors]::SizeNWSE }
        'ne' { return [System.Windows.Input.Cursors]::SizeNESW }
        'sw' { return [System.Windows.Input.Cursors]::SizeNESW }
        'n'  { return [System.Windows.Input.Cursors]::SizeNS }
        's'  { return [System.Windows.Input.Cursors]::SizeNS }
        'e'  { return [System.Windows.Input.Cursors]::SizeWE }
        'w'  { return [System.Windows.Input.Cursors]::SizeWE }
        'move' { return [System.Windows.Input.Cursors]::SizeAll }
        default { return [System.Windows.Input.Cursors]::Arrow }
    }
}

<# 把一次拖拽增量应用到选区（坐标都是物理像素）；Start 是按下时的快照。 #>
function Apply-RegionFrameDrag {
    param([string]$Mode, [hashtable]$Start, [double]$Dx, [double]$Dy)
    if ($null -eq $script:Settings -or $null -eq $Start) { return }
    $minSz = 24.0
    $vx = [double]$Start.vx; $vy = [double]$Start.vy
    $maxX = $vx + [double]$Start.vw; $maxY = $vy + [double]$Start.vh
    $rx = [double]$Start.x; $ry = [double]$Start.y; $rw = [double]$Start.w; $rh = [double]$Start.h
    $left = $rx; $top = $ry; $right = $rx + $rw; $bottom = $ry + $rh
    if ($Mode -eq 'move') {
        $rx = [Math]::Max($vx, [Math]::Min($maxX - $rw, $rx + $Dx))
        $ry = [Math]::Max($vy, [Math]::Min($maxY - $rh, $ry + $Dy))
    } else {
        if ($Mode.Contains('w')) { $left = [Math]::Max($vx, [Math]::Min($right - $minSz, $left + $Dx)) }
        if ($Mode.Contains('e')) { $right = [Math]::Min($maxX, [Math]::Max($left + $minSz, $right + $Dx)) }
        if ($Mode.Contains('n')) { $top = [Math]::Max($vy, [Math]::Min($bottom - $minSz, $top + $Dy)) }
        if ($Mode.Contains('s')) { $bottom = [Math]::Min($maxY, [Math]::Max($top + $minSz, $bottom + $Dy)) }
        $rx = $left; $ry = $top; $rw = [Math]::Max($minSz, $right - $left); $rh = [Math]::Max($minSz, $bottom - $top)
    }
    $script:Settings.regionX = [int][Math]::Round($rx)
    $script:Settings.regionY = [int][Math]::Round($ry)
    $script:Settings.regionW = [int][Math]::Round($rw)
    $script:Settings.regionH = [int][Math]::Round($rh)
}

<# 选区常驻边框显示期间把 Esc 注册为全局热键，按 Esc 取消选区并删掉方框。 #>
function Set-EscHotkey {
    param([bool]$On)
    if ($On) {
        if ($script:EscHotkeyActive) { return }
        if ($script:SelfHwnd -eq [IntPtr]::Zero) { return }
        try {
            if ([ReaderNative]::RegisterHotKey($script:SelfHwnd, 4, 0, 0x1B)) { $script:EscHotkeyActive = $true }
        } catch { }
    } else {
        if (-not $script:EscHotkeyActive) { return }
        try { [void][ReaderNative]::UnregisterHotKey($script:SelfHwnd, 4) } catch { }
        $script:EscHotkeyActive = $false
    }
}

<# Esc：取消选区框选，删除常驻方框，同时关掉自动读并清空已存选区。 #>
function Cancel-RegionFrame {
    $wasActive = [bool]$script:ShowRegionFrame
    try { if ($null -ne $script:RegionFrame -and $script:RegionFrame.IsVisible) { $wasActive = $true } } catch { }
    if (-not $wasActive) { return }

    $script:ShowRegionFrame = $false
    try { if ($null -ne $chkAuto -and $chkAuto.IsChecked) { $chkAuto.IsChecked = $false } } catch { }
    $script:Settings.regionX = 0
    $script:Settings.regionY = 0
    $script:Settings.regionW = 0
    $script:Settings.regionH = 0
    $null = Save-Settings
    try { Update-ReadModeUi } catch { }
    Update-RegionMarker
    $selKey = ''
    try { $selKey = Get-HotkeyLabel 'hotSelect' } catch { $selKey = '' }
    if ($selKey) { Set-Status ("已取消选区（按 {0} 可重新框选）。" -f $selKey) }
    else { Set-Status '已取消选区（点「框选区域」可重新框选）。' }
}

function Update-RegionMarker {
    $mode = 'window'
    $rw = 0
    $rh = 0
    try {
        if ($null -ne $script:Settings) { $mode = [string]$script:Settings.readMode }
        $rw = [int](Get-SelSetting 'regionW' 0)
        $rh = [int](Get-SelSetting 'regionH' 0)
    } catch { }

    $auto = $false
    try { if ($null -ne $chkAuto) { $auto = [bool]$chkAuto.IsChecked } } catch { $auto = $false }

    $valid = ($mode -eq 'region') -and ($rw -ge 8) -and ($rh -ge 8) -and (-not [bool]$script:Selecting)
    $wantDim = $auto -and $valid
    $showFrame = $valid -and [bool]$script:ShowRegionFrame

    if (-not $valid) {
        try { if ($null -ne $script:RegionMarker -and $script:RegionMarker.IsVisible) { $script:RegionMarker.Hide() } } catch { }
        try { if ($null -ne $script:RegionFrame -and $script:RegionFrame.IsVisible) { $script:RegionFrame.Hide() } } catch { }
        Set-EscHotkey $false
        return
    }

    $vx = [ReaderNative]::GetSystemMetrics(76)
    $vy = [ReaderNative]::GetSystemMetrics(77)
    $vw = [ReaderNative]::GetSystemMetrics(78)
    $vh = [ReaderNative]::GetSystemMetrics(79)
    if ($vw -lt 60 -or $vh -lt 60) { return }

    $dpi = 1.0
    try {
        $systemDpi = [ReaderNative]::GetDpiForSystem()
        if ($systemDpi -gt 0) { $dpi = $systemDpi / 96.0 }
    } catch { $dpi = 1.0 }
    $screenW = $vw / $dpi
    $screenH = $vh / $dpi

    try {
        # ---------------- 压暗遮罩窗（点击穿透，只在持续识别时显示） ----------------
        if ($null -eq $script:RegionMarker) {
            $mark = New-Object System.Windows.Window
            $mark.WindowStyle = [System.Windows.WindowStyle]::None
            $mark.AllowsTransparency = $true
            $mark.Background = [System.Windows.Media.Brushes]::Transparent
            $mark.Topmost = $true
            $mark.ShowInTaskbar = $false
            $mark.ShowActivated = $false
            $mark.Focusable = $false
            $mark.ResizeMode = [System.Windows.ResizeMode]::NoResize
            $mark.IsHitTestVisible = $false
            $mark.WindowStartupLocation = [System.Windows.WindowStartupLocation]::Manual
            $mark.Title = '窗口阅读选区遮罩'

            $canvas = New-Object System.Windows.Controls.Canvas
            $canvas.Background = [System.Windows.Media.Brushes]::Transparent
            $canvas.IsHitTestVisible = $false
            $mark.Content = $canvas

            # 点击穿透 + 不激活 + 不进任务栏/Alt+Tab
            $mark.Add_SourceInitialized({
                try {
                    $helper = New-Object System.Windows.Interop.WindowInteropHelper($script:RegionMarker)
                    $h = $helper.Handle
                    $style = [ReaderNative]::GetWindowLong($h, -20)
                    $style = $style -bor 0x00000020 -bor 0x08000000 -bor 0x00000080 -bor 0x00080000
                    [void][ReaderNative]::SetWindowLong($h, -20, $style)
                    [void][ReaderNative]::SetWindowDisplayAffinity($h, 0x11)
                } catch { }
            })

            $script:RegionMarker = $mark
            $script:RegionMarkerCanvas = $canvas
        }

        $mark = $script:RegionMarker
        $markCanvas = $script:RegionMarkerCanvas
        $mark.Left = $vx / $dpi
        $mark.Top = $vy / $dpi
        $mark.Width = $screenW
        $mark.Height = $screenH

        $markCanvas.Children.Clear()
        $script:RegionMaskShape = $null
        $maskBrush = New-Brush (Convert-HexToColor (Get-SelSetting 'selMaskColor' '#000000')) ([int](Get-SelSetting 'selMaskAlpha' 38))
        if ($rw -ge 8 -and $rh -ge 8) {
            $shape = New-Object System.Windows.Shapes.Rectangle
            $shape.Fill = $maskBrush
            $shape.Width = 1
            $shape.Height = 1
            $shape.IsHitTestVisible = $false
            [void]$markCanvas.Children.Add($shape)
            $script:RegionMaskShape = $shape
        }

        # ---------------- 可交互边框窗 ----------------
        if ($null -eq $script:RegionFrame) {
            $frame = New-Object System.Windows.Window
            $frame.WindowStyle = [System.Windows.WindowStyle]::None
            $frame.AllowsTransparency = $true
            $frame.Background = [System.Windows.Media.Brushes]::Transparent
            $frame.Topmost = $true
            $frame.ShowInTaskbar = $false
            $frame.ShowActivated = $false
            $frame.Focusable = $false
            $frame.ResizeMode = [System.Windows.ResizeMode]::NoResize
            $frame.WindowStartupLocation = [System.Windows.WindowStartupLocation]::Manual
            $frame.Title = '窗口阅读选区边框'
            $frame.Cursor = [System.Windows.Input.Cursors]::Arrow

            $frameCanvas = New-Object System.Windows.Controls.Canvas
            $frameCanvas.Background = [System.Windows.Media.Brushes]::Transparent
            $frameCanvas.Focusable = $false
            $frame.Content = $frameCanvas
            $frame.Add_PreviewKeyDown({
                param($s, $e)
                if ($e.Key -eq [System.Windows.Input.Key]::Escape) { $e.Handled = $true; Cancel-RegionFrame }
            })

            $edgeBrush = New-Brush (Convert-HexToColor (Get-SelSetting 'selBorderColor' '#409EFF')) 100
            $stroke = New-Object System.Windows.Shapes.Rectangle
            $stroke.Stroke = $edgeBrush
            $stroke.StrokeThickness = 2
            $stroke.Fill = [System.Windows.Media.Brushes]::Transparent
            $stroke.IsHitTestVisible = $false
            [void]$frameCanvas.Children.Add($stroke)

            # 边框附近的几乎透明的吸附条（alpha=1/255）：用来接鼠标拖动移动选区
            $hitBrush = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromArgb(1, 255, 255, 255))
            $strips = @{}
            foreach ($k in @('n', 's', 'w', 'e')) {
                $r = New-Object System.Windows.Shapes.Rectangle
                $r.Fill = $hitBrush
                $r.Width = 10
                $r.Height = 10
                [void]$frameCanvas.Children.Add($r)
                $strips[$k] = $r
            }

            # 8 个缩放手柄：四角 + 四边中点
            $handles = @{}
            foreach ($k in @('nw', 'n', 'ne', 'e', 'se', 's', 'sw', 'w')) {
                $h = New-Object System.Windows.Shapes.Rectangle
                $h.Width = 10
                $h.Height = 10
                $h.Fill = [System.Windows.Media.Brushes]::White
                $h.Stroke = $edgeBrush
                $h.StrokeThickness = 1.5
                [void]$frameCanvas.Children.Add($h)
                $handles[$k] = $h
            }

            $script:RegionFrameStroke = $stroke
            $script:RegionFrameStrips = $strips
            $script:RegionFrameHandles = $handles
            $script:RegionFrameCanvas = $frameCanvas
            $script:RegionFrame = $frame
            $script:RegionFrameDragMode = ''
            $script:RegionFrameDragStart = $null

            # 点击时可以激活（WPF 收不到非激活窗口的鼠标事件，所以不能加 WS_EX_NOACTIVATE）；
            # 不进任务栏/Alt+Tab、抓屏不可见；不能加 WS_EX_TRANSPARENT，否则鼠标接不到
            $frame.Add_SourceInitialized({
                try {
                    $helper = New-Object System.Windows.Interop.WindowInteropHelper($script:RegionFrame)
                    $h = $helper.Handle
                    $style = [ReaderNative]::GetWindowLong($h, -20)
                    $style = $style -bor 0x00000080 -bor 0x00080000
                    [void][ReaderNative]::SetWindowLong($h, -20, $style)
                    [void][ReaderNative]::SetWindowDisplayAffinity($h, 0x11)
                } catch { }
            })

            $frameCanvas.Add_MouseLeftButtonDown({
                param($sender, $e)
                if ($script:RegionFrameDragMode -ne '') { return }
                if ($null -eq $script:Settings) { return }
                $cv = $script:RegionFrameCanvas
                if ($null -eq $cv) { return }
                $p = $e.GetPosition($cv)
                $vx = [ReaderNative]::GetSystemMetrics(76)
                $vy = [ReaderNative]::GetSystemMetrics(77)
                $dpi = 1.0
                try { $sd = [ReaderNative]::GetDpiForSystem(); if ($sd -gt 0) { $dpi = $sd / 96.0 } } catch { }
                $bx = ([double]$script:Settings.regionX - $vx) / $dpi
                $by = ([double]$script:Settings.regionY - $vy) / $dpi
                $bw = [double]([int]$script:Settings.regionW) / $dpi
                $bh = [double]([int]$script:Settings.regionH) / $dpi
                $mode = Get-RegionFrameDragMode $p.X $p.Y $bx $by $bw $bh
                if ($mode -eq '') { return }
                $script:RegionFrameDragMode = $mode
                $script:RegionFrameDragStart = @{
                    px = $p.X; py = $p.Y; dpi = $dpi
                    x = [double]$script:Settings.regionX; y = [double]$script:Settings.regionY
                    w = [double]$script:Settings.regionW; h = [double]$script:Settings.regionH
                    vx = $vx; vy = $vy
                    vw = [ReaderNative]::GetSystemMetrics(78); vh = [ReaderNative]::GetSystemMetrics(79)
                }
                try { [void]$cv.CaptureMouse() } catch { }
                $e.Handled = $true
            })

            $frameCanvas.Add_MouseMove({
                param($sender, $e)
                if ($null -eq $script:Settings) { return }
                $cv = $script:RegionFrameCanvas
                if ($null -eq $cv) { return }
                $p = $e.GetPosition($cv)
                $st = $script:RegionFrameDragStart
                if ($script:RegionFrameDragMode -eq '' -or $null -eq $st) {
                    $vx = [ReaderNative]::GetSystemMetrics(76)
                    $vy = [ReaderNative]::GetSystemMetrics(77)
                    $dpi = 1.0
                    try { $sd = [ReaderNative]::GetDpiForSystem(); if ($sd -gt 0) { $dpi = $sd / 96.0 } } catch { }
                    $bx = ([double]$script:Settings.regionX - $vx) / $dpi
                    $by = ([double]$script:Settings.regionY - $vy) / $dpi
                    $bw = [double]([int]$script:Settings.regionW) / $dpi
                    $bh = [double]([int]$script:Settings.regionH) / $dpi
                    $hm = Get-RegionFrameDragMode $p.X $p.Y $bx $by $bw $bh
                    try { $cv.Cursor = Get-RegionFrameCursor $hm } catch { }
                    return
                }
                $dm = $script:RegionFrameDragMode
                $dx = ($p.X - [double]$st.px) * [double]$st.dpi
                $dy = ($p.Y - [double]$st.py) * [double]$st.dpi
                Apply-RegionFrameDrag $dm $st $dx $dy
                Update-RegionVisualLayout
                $e.Handled = $true
            })

            $frameCanvas.Add_MouseLeftButtonUp({
                param($sender, $e)
                if ($script:RegionFrameDragMode -eq '') { return }
                $script:RegionFrameDragMode = ''
                $script:RegionFrameDragStart = $null
                $cv = $script:RegionFrameCanvas
                if ($null -ne $cv) { try { [void]$cv.ReleaseMouseCapture() } catch { } }
                $null = Save-Settings
                $rw = [int]$script:Settings.regionW
                $rh = [int]$script:Settings.regionH
                try { $script:LastTitle = (Tf '选区 {0}×{1}' $rw $rh); Update-TargetLabel } catch { }
                Set-Status ("选区已调整：{0}×{1}（拖边框移动、拖手柄缩放）" -f $rw, $rh) 'ok'
                $e.Handled = $true
            })
        }

        $frame = $script:RegionFrame
        $frame.Left = $vx / $dpi
        $frame.Top = $vy / $dpi
        $frame.Width = $screenW
        $frame.Height = $screenH

        # 颜色可能被设置里的「框选外观」改过，同步给边框和手柄
        $edgeBrush2 = New-Brush (Convert-HexToColor (Get-SelSetting 'selBorderColor' '#409EFF')) 100
        if ($null -ne $script:RegionFrameStroke) { $script:RegionFrameStroke.Stroke = $edgeBrush2 }
        if ($null -ne $script:RegionFrameHandles) {
            foreach ($k in $script:RegionFrameHandles.Keys) {
                try { $script:RegionFrameHandles[$k].Stroke = $edgeBrush2 } catch { }
            }
        }

        Update-RegionVisualLayout

        if ($wantDim) { if (-not $mark.IsVisible) { $mark.Show() } }
        else { if ($mark.IsVisible) { $mark.Hide() } }

        if ($showFrame) {
            if (-not $frame.IsVisible) { $frame.Show() }
            Set-EscHotkey $true
        } else {
            if ($frame.IsVisible) { $frame.Hide() }
            Set-EscHotkey $false
        }
    } catch {
        try { Set-Status ("选区遮罩显示失败：{0}" -f $_.Exception.Message) 'error' } catch { }
    }
}

# --------------------------------------------------------------------------
# 自检模式（无界面）
# --------------------------------------------------------------------------
if ($Test -or $ReadHwnd -gt 0) {
    $target = $ReadHwnd
    if ($target -le 0) { $target = [long][ReaderNative]::GetForegroundWindow() }
    try {
        $result = Read-WindowText -Hwnd $target -ForegroundHwnd ([ReaderNative]::GetForegroundWindow())
        [pscustomobject]@{
            ok       = $true
            hwnd     = $result.hwnd
            title    = $result.title
            process  = $result.process
            source   = $result.source
            lines    = $result.lines
            warnings = @($result.warnings)
            text     = $result.text
        } | ConvertTo-Json -Depth 5 | Write-Output
        exit 0
    } catch {
        [pscustomobject]@{ ok = $false; error = $_.Exception.Message } | ConvertTo-Json | Write-Output
        exit 1
    }
}

# 区域读取自检：-RegionTest "x,y,w,h"（物理像素，虚拟桌面坐标）
if ($RegionTest) {
    $parts = $RegionTest -split ','
    if ($parts.Count -ne 4) {
        [pscustomobject]@{ ok = $false; error = '-RegionTest 需要 "x,y,w,h"' } | ConvertTo-Json
        exit 1
    }
    try {
        $r = Read-ScreenArea -X ([int]$parts[0]) -Y ([int]$parts[1]) -W ([int]$parts[2]) -H ([int]$parts[3]) -Title '测试选区'
        [pscustomobject]@{
            ok = $true; x = [int]$parts[0]; y = [int]$parts[1]; w = [int]$parts[2]; h = [int]$parts[3]
            lines = $r.lines; text = $r.text
        } | ConvertTo-Json -Depth 4 | Write-Output
        exit 0
    } catch {
        [pscustomobject]@{ ok = $false; error = $_.Exception.Message } | ConvertTo-Json | Write-Output
        exit 1
    }
}

# 框选自检：-SelectRegion 打开选择层，拖完打印选区（Esc/右键 取消）
if ($SelectRegion) {
    Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml
    try {
        $c = Select-ScreenRegion -Simulate $SimulateRect
        if ($null -eq $c) {
            [pscustomobject]@{ ok = $false; cancelled = $true } | ConvertTo-Json | Write-Output
            exit 0
        }
        $payload = [pscustomobject]@{ ok = $true; x = $c.x; y = $c.y; w = $c.w; h = $c.h }
        if ($c.bitmap) { $c.bitmap.Dispose() }
        $payload | ConvertTo-Json | Write-Output
        exit 0
    } catch {
        [pscustomobject]@{ ok = $false; error = $_.Exception.Message } | ConvertTo-Json | Write-Output
        exit 1
    }
}

# --------------------------------------------------------------------------
# 配置
# --------------------------------------------------------------------------

$script:AppDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$script:SettingsPath = Join-Path $script:AppDir 'settings.json'

$script:Settings = [ordered]@{
    baseUrl      = 'https://api.deepseek.com/v1'
    model        = 'deepseek-chat'
    apiKey       = ''
    systemPrompt = '你是一个屏幕伴读助手。用户给你一段从别的程序窗口截图识别出的文字，并就此提问。只依据给定文字作答；文字缺失或乱码就直说看不清，不要编造。OCR 会有错别字，按最合理含义理解，必要时指出。用简体中文，简洁直接。'
    maxWidth     = 0
    topmost      = $false
    intervalSec  = 8
    autoAnswer   = $false
    answerLang   = 'zh'
    uiLang       = 'zh'
    themeColor   = '#F5F6F8'
    textColor    = ''
    readMode     = 'window'
    regionX      = 0
    regionY      = 0
    regionW      = 0
    regionH      = 0
    toastOn      = $false
    toastPos     = 'br'
    toastW       = 420
    toastH       = 280
    toastAlpha   = 92
    toastSeconds = 8
    selMaskColor = '#000000'
    selMaskAlpha = 38
    selBorderColor = '#409EFF'
    selFillColor = '#409EFF'
    selFillAlpha = 14
    hotRead      = 'Ctrl+Alt+R'
    hotSelect    = 'Ctrl+Alt+S'
    hotSelectD   = 'Ctrl+Alt+D'
    toastColor   = '#1F2430'
    bgAlpha      = 100
    textAlpha    = 100
    edgeAlpha    = 100
}

function Import-Settings {
    if (-not (Test-Path $script:SettingsPath)) { return }
    try {
        $loaded = Get-Content $script:SettingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($name in @($script:Settings.Keys)) {
            if ($null -ne $loaded.$name -and "$($loaded.$name)" -ne '') {
                if ($name -eq 'maxWidth' -or $name -eq 'intervalSec' -or $name -eq 'bgAlpha' -or $name -eq 'textAlpha' -or $name -eq 'edgeAlpha' -or $name -eq 'regionX' -or $name -eq 'regionY' -or $name -eq 'regionW' -or $name -eq 'regionH' -or $name -eq 'toastW' -or $name -eq 'toastH' -or $name -eq 'toastAlpha' -or $name -eq 'toastSeconds' -or $name -eq 'selMaskAlpha' -or $name -eq 'selFillAlpha') { $script:Settings[$name] = [int]$loaded.$name }
                elseif ($name -eq 'topmost' -or $name -eq 'toastOn' -or $name -eq 'autoAnswer') { $script:Settings[$name] = [bool]$loaded.$name }
                else { $script:Settings[$name] = [string]$loaded.$name }
            }
        }
    } catch { }
}

$script:UiReady = $false

# 界面翻译字典（中文原文 -> 英文）
$script:ZhEn = @{
    '窗口阅读' = 'Window Reader'
    '（未选择窗口）' = '(no window)'
    '置顶' = 'Always on top'
    '设置' = 'Settings'
    '最小化' = 'Minimize'
    '关闭' = 'Close'
    '接口地址' = 'Endpoint'
    '模型' = 'Model'
    '保存' = 'Save'
    '密钥只保存在本机 settings.json（明文），接口需兼容 OpenAI /chat/completions。' = 'The key is stored locally in settings.json (plain text). The endpoint must be OpenAI /chat/completions compatible.'
    '不透明度' = 'Opacity'
    '背景' = 'Background'
    '文字' = 'Text'
    '边框' = 'Border'
    '配色' = 'Theme'
    '文字色' = 'Text color'
    '自动' = 'Auto'
    '跟随配色自动推导' = 'Derived from the theme'
    '回答弹窗' = 'Answer popup'
    '用弹窗显示回答' = 'Show answers in a popup'
    '位置：右下' = 'Position: bottom right'
    '点一下换位置：右下 → 左下 → 右上 → 左上 → 居中' = 'Click to cycle the position'
    '停留' = 'Stay'
    '秒（0 = 不自动关）' = 'sec (0 = stay open)'
    '显示多少秒后自动淡出；填 0 表示不自动关闭' = 'Seconds before the popup fades out; 0 = stay open'
    '弹窗外观' = 'Popup look'
    '宽' = 'W'
    '高' = 'H'
    '不透明' = 'Alpha'
    '底色' = 'Popup background'
    '框选外观' = 'Selection look'
    '遮罩' = 'Dim'
    '选区' = 'Region'
    '自动回答' = 'Auto answer'
    '读取后立即回答（无需提问）' = 'Answer immediately after reading'
    '回答语言' = 'Answer language'
    '中文' = 'Chinese'
    '点一下切换：中文 → English → 跟随原文' = 'Click to cycle: Chinese, English, Follow source'
    '快捷键' = 'Hotkeys'
    '读取' = 'Read'
    '框选一次' = 'Box once'
    '框选并持续' = 'Box & keep reading'
    '框选持续' = 'Box & continue'
    '格式如 Ctrl+Alt+R，可改 Ctrl/Alt/Shift/Win + 字母、数字或 F1-F24' = 'e.g. Ctrl+Alt+R; modifiers Ctrl/Alt/Shift/Win plus a letter, digit or F1-F24'
    '格式如 Ctrl+Alt+S；留空表示不启用' = 'e.g. Ctrl+Alt+S; leave empty to disable'
    '格式如 Ctrl+Alt+D；留空表示不启用' = 'e.g. Ctrl+Alt+D; leave empty to disable'
    '应用' = 'Apply'
    '三个滑块分别控制背景、文字、边框的透明度（互不影响）；文字色可点「自动」交给配色推导，也可点色块或填 #RRGGBB 自定义。' = 'The three sliders control the opacity of the background, text and border independently. Text color: click Auto to derive it from the theme, or pick a swatch / type a custom #RRGGBB.'
    '读取当前窗口  Ctrl+Alt+R' = 'Read current window  Ctrl+Alt+R'
    '框选区域' = 'Select region'
    'Ctrl+Alt+S 框选识别一次；Ctrl+Alt+D 框选并持续识别' = 'Ctrl+Alt+S box and read once; Ctrl+Alt+D box and keep reading'
    '范围：窗口' = 'Scope: window'
    '点一下切换读取范围：当前窗口 → 整个屏幕 → 框选区域' = 'Click to cycle the read scope: current window, whole screen, selected region'
    '自动读' = 'Auto read'
    '秒' = 'sec'
    '从列表选窗口' = 'Pick window'
    '读后即答' = 'Answer after read'
    '读取完成后直接把文字交给模型回答；问题框留空时使用默认提示' = 'Hand the text to the model right after reading; an empty question uses the default prompt'
    '窗口文字' = 'Window text'
    '复制' = 'Copy'
    '提问  Ctrl+Enter' = 'Ask  Ctrl+Enter'
    '清空' = 'Clear'
    '回答' = 'Answer'
    '就绪' = 'Ready'
    '界面语言' = 'Interface language'
    '界面语言：中文 / English' = 'Interface language: Chinese / English'
    '选择要读取的窗口' = 'Choose a window to read'
    '确定' = 'OK'
    '取消' = 'Cancel'
    '跟随原文' = 'Follow source'
    '右下' = 'bottom right'
    '左下' = 'bottom left'
    '右上' = 'top right'
    '左上' = 'top left'
    '居中' = 'center'
    '［最小化］' = '[minimized]'
    '，' = ', '
    '、' = ', '
    '；' = '; '
    '正在读取…' = 'Reading…'
    '还没有框选区域：请先点「框选区域」。' = 'No region selected yet: click "Select region" first.'
    '还没有框选区域：按 {0} 框一下。' = 'No region selected yet: press {0} to box one.'
    '选区 {0}×{1}' = 'Region {0}×{1}'
    '整个屏幕' = 'Whole screen'
    '还没有可读的窗口：先在别的窗口里停留一下，再回来点读取。' = 'No readable window: hover over another window for a moment, then click Read.'
    '{0} 字 · {1} 行' = '{0} chars · {1} lines'
    '已读取：{0}{1}{2}' = 'Read: {0}{1}{2}'
    '读取失败：{0}' = 'Read failed: {0}'
    '选区 {0}×{1}：持续识别中，每 {2} 秒一次（取消勾选「自动读」即停止；拖选区边框可移动、拖手柄缩放）' = 'Region {0}×{1}: reading continuously every {2}s (uncheck Auto read to stop; drag the frame to move, drag handles to resize)'
    '选区里没有识别到文字，换个区域再框一次。' = 'No text recognized in the region; box a different area.'
    '已读取：{0}（{1} 字）；拖选区边框可移动、拖手柄缩放' = 'Read: {0} ({1} chars); drag the frame to move, drag handles to resize'
    '请输入问题。' = 'Please enter a question.'
    '请先读取窗口文字。' = 'Please read the window text first.'
    '请先在「设置」里填写 API Key。' = 'Please fill in the API Key under Settings first.'
    '回答（生成中…）' = 'Answer (generating…)'
    '正在请求模型…' = 'Requesting the model…'
    '模型返回错误：{0}' = 'Model error: {0}'
    '弹窗显示失败：{0}' = 'Popup failed to show: {0}'
    '回答中… 已 {0} 字' = 'Answering… {0} chars'
    '设置已保存到本机 settings.json。' = 'Settings saved to settings.json.'
    '设置保存失败（目录不可写）。' = 'Failed to save settings (directory not writable).'
    '配色已切换为 {0}' = 'Theme set to {0}'
    '颜色格式不对，请用 #RRGGBB（例如 #2B3038）。' = 'Invalid color format; use #RRGGBB (e.g. #2B3038).'
    '文字色格式不对，请用 #RRGGBB（例如 #FFD166）。' = 'Invalid text color format; use #RRGGBB (e.g. #FFD166).'
    '文字色已设为 {0}' = 'Text color set to {0}'
    '文字色：自动（由配色推导）' = 'Text color: Auto (derived from theme)'
    '已清空问题与回答。' = 'Question and answer cleared.'
    '已复制窗口文字。' = 'Window text copied.'
    '已复制回答。' = 'Answer copied.'
    '回答弹窗已开启：回答生成完会显示在屏幕上。' = 'Answer popup on: answers will appear on screen.'
    '回答弹窗已关闭。' = 'Answer popup off.'
    '弹窗位置：{0}' = 'Popup position: {0}'
    '位置：{0}' = 'Position: {0}'
    '弹窗外观已更新。' = 'Popup look updated.'
    '弹窗设置失败：{0}' = 'Popup settings failed: {0}'
    '框选外观已更新（下次框选生效）。' = 'Selection look updated (applies to the next box).'
    '框选外观设置失败：{0}' = 'Selection look failed: {0}'
    '拖动开始时出错：{0}' = 'Window drag error: {0}'
    '自动读取已开启，每 {0} 秒。' = 'Auto read on, every {0}s.'
    '自动读取已关闭。' = 'Auto read off.'
    '读取后自动回答已开启：读完就把文字交给模型，不用再点提问。' = 'Auto answer on: text goes to the model right after reading.'
    '读取后自动回答已关闭。' = 'Auto answer off.'
    '读后即答已开启：读取完成后自动回答。' = 'Answer-after-read on: answers follow each read.'
    '读后即答已关闭。' = 'Answer-after-read off.'
    '回答语言：{0}' = 'Answer language: {0}'
    '读取范围：整个屏幕（读取时本窗口会短暂隐藏一下）' = 'Scope: whole screen (this window may briefly hide while reading)'
    '读取范围：选区 {0}×{1}（点「框选区域」可重新框）' = 'Scope: region {0}×{1} (click "Select region" to re-box)'
    '读取范围：当前窗口' = 'Scope: current window'
    '框选失败：{0}' = 'Boxing failed: {0}'
    '已取消框选。' = 'Boxing cancelled.'
    '正在枚举窗口…' = 'Listing windows…'
    '枚举窗口失败：{0}' = 'Listing windows failed: {0}'
    '没有枚举到窗口。' = 'No windows found.'
    '共 {0} 个窗口。' = '{0} windows.'
    '快捷键格式不对：{0}（{1}）。示例 Ctrl+Alt+R，至少含 Ctrl / Alt / Shift / Win 之一，键位用字母、数字或 F1-F24。' = 'Invalid hotkey: {0} ({1}). Example: Ctrl+Alt+R; needs at least one of Ctrl / Alt / Shift / Win plus a letter, digit or F1-F24.'
    '快捷键重复：{0} 和 {1} 都是 {2}。' = 'Duplicate hotkey: both {0} and {1} use {2}.'
    '快捷键已保存，但这些被系统或其他程序占用：{0}' = 'Hotkeys saved, but these are taken by Windows or another app: {0}'
    '快捷键已保存：{0}。' = 'Hotkeys saved: {0}.'
    '快捷键已保存（当前未启用任何快捷键）。' = 'Hotkeys saved (none enabled).'
    '自动读取已开启。快捷键：{0}{1}。' = 'Auto read on. Hotkeys: {0}{1}.'
    '自动读取已开启。未设置快捷键，用按钮操作。{0}' = 'Auto read on. No hotkeys set; use the buttons.{0}'
    '就绪。快捷键：{0}{1}。' = 'Ready. Hotkeys: {0}{1}.'
    '就绪。未设置快捷键，用按钮读取或框选。' = 'Ready. No hotkeys set; use the buttons to read or box.'
    '已取消选区（按 {0} 可重新框选）。' = 'Region cleared (press {0} to box again).'
    '已取消选区（点「框选区域」可重新框选）。' = 'Region cleared (click "Select region" to box again).'
    '选区已调整：{0}×{1}（拖边框移动、拖手柄缩放）' = 'Region resized: {0}×{1} (drag the frame to move, drag handles to resize)'
    '选区遮罩显示失败：{0}' = 'Region overlay failed: {0}'
    '（被占用：{0}）' = '(taken: {0})'
    '（{0}）' = ' ({0})'
    '未设置框选快捷键，点按钮使用' = 'No box hotkeys; use the buttons'
    '范围：整屏' = 'Scope: screen'
    '范围：选区' = 'Scope: region'
    '读取整个屏幕{0}' = 'Read whole screen{0}'
    '读取选区{0}' = 'Read region{0}'
    '读取选区（先框选）{0}' = 'Read region (box first){0}'
    '读取当前窗口{0}' = 'Read current window{0}'
    '{0} 读取' = '{0} read'
    '{0} 框选一次' = '{0} box once'
    '{0} 框选并持续识别' = '{0} box and keep reading'
    '{0} 框选识别一次' = '{0} box and read once'
    '该窗口不在最前，读到的是屏幕上这一区域当前显示的内容。' = 'The window is not in front; the text came from whatever is currently shown in that area.'
    '没有识别到文字：可能只有图形内容，或内容受保护无法截图。' = 'No text recognized: it may be graphics only or protected from capture.'
    '选区太小了，重新框一下。' = 'The region is too small; box it again.'
    '选区里没有识别到文字。' = 'No text recognized in the region.'
    '读不到屏幕尺寸。' = 'Could not read the screen size.'
    '拖动鼠标框选要识别的区域　·　Esc / 右键取消' = 'Drag to box the area to recognize　·　Esc / right-click to cancel'
    '{0} × {1}　·　松开后拖动移动、拖边角缩放　·　Esc / 右键取消' = '{0} × {1}　·　Drag to move, drag a corner/edge to resize　·　Esc / right-click to cancel'
    '{0} × {1}　·　拖动选区移动、拖边角缩放　·　双击或 Enter 确认　·　Esc / 右键取消' = '{0} × {1}　·　Drag to move, drag a corner/edge to resize　·　Double-click or Enter to confirm　·　Esc / right-click to cancel'
    '{0} × {1}　·　已载入上次选区，拖动移动或拖边角缩放　·　双击或 Enter 确认　·　Esc / 右键取消' = '{0} × {1}　·　Loaded the previous region; drag to move or resize　·　Double-click or Enter to confirm　·　Esc / right-click to cancel'
    '选区太小了，重新拖一次　·　Esc / 右键取消' = 'Region too small; drag again　·　Esc / right-click to cancel'
    '系统 OCR 组件不可用（需要 Windows 10 或 11）。' = 'The system OCR component is unavailable (Windows 10 or 11 is required).'
    '系统没有安装 OCR 语言包（需要简体中文或英文）。' = 'No OCR language pack is installed (Simplified Chinese or English is required).'
    '当前系统不是 Windows 10 或 11，无法使用系统自带 OCR。请升级到 Windows 10 或 11。' = 'This version of Windows (not Windows 10 or 11) cannot use the built-in OCR. Please upgrade to Windows 10 or 11.'
    '当前 Windows 10 版本低于 2004：读取时无法把本工具窗口从截屏里排除，可能会短暂闪烁。' = 'This Windows 10 build is older than 2004: the reader window cannot be excluded from screen captures, so reads may flicker briefly.'
    '当前不是交互式桌面会话（锁屏、服务会话或远程桌面已断开），无法截屏。请回到正常桌面再试。' = 'Not an interactive desktop session (locked screen, service session, or disconnected remote desktop), so screen capture is unavailable. Return to a normal desktop and try again.'
    '截屏测试得到纯黑画面：可能正处于锁屏 / 安全桌面，或远程桌面已断开（如果桌面本来就是纯黑，可忽略）。' = 'The test capture was completely black: the screen may be locked / on a secure desktop, or the remote desktop disconnected (ignore this if your desktop is simply black).'
    '截屏失败：请在正常桌面上运行，不要锁屏或断开远程桌面后再试。' = 'Screen capture failed: run on a normal desktop, without locking the screen or disconnecting the remote desktop.'
    '系统没有安装 OCR 语言包：打开「设置 → 时间和语言 → 语言和区域」，给中文或英文安装语言包。' = 'No OCR language pack is installed: open Settings → Time & language → Language & region and install the language pack for Chinese or English.'
    '没有检测到中文 OCR 语言包：中文识别准确率会下降。到「设置 → 时间和语言 → 语言和区域」给中文安装语言包。' = 'No Chinese OCR language pack detected: Chinese recognition will be less accurate. Install the Chinese language pack in Settings → Time & language → Language & region.'
    '系统 OCR 引擎无法创建（语言包可能损坏）：请到「设置 → 时间和语言 → 语言和区域」重新安装中文或英文语言包。' = 'The system OCR engine could not be created (the language pack may be corrupted): reinstall the Chinese or English language pack in Settings → Time & language → Language & region.'
    '无法加载系统 OCR 组件（Windows.Media.Ocr）：本工具需要 Windows 10 或 11。' = 'Could not load the Windows OCR component (Windows.Media.Ocr): this tool requires Windows 10 or 11.'
    '设置目录不可写，设置无法保存：请把程序放到有写入权限的目录（例如桌面），或检查文件夹权限。' = 'The settings directory is not writable, so settings cannot be saved: move the program to a writable folder (e.g. the Desktop) or check folder permissions.'
    '发现以下环境问题，按提示处理后重新打开本工具：' = 'The following environment issues were found; fix them and reopen this tool:'
    '窗口阅读 · 环境检查' = 'Window Reader · Environment check'
    '可用 OCR 语言：' = 'Available OCR languages: '
    '一键安装中文 OCR 语言包（需管理员）' = 'Install Chinese OCR language pack (admin)'
    '打开系统设置' = 'Open system settings'
    '复制安装命令' = 'Copy install command'
    '正在启动管理员安装窗口…' = 'Starting the administrator installer…'
    '已取消管理员授权，未执行安装。' = 'Administrator authorization was cancelled; nothing was installed.'
    '无法启动管理员安装窗口：{0}' = 'Could not start the administrator installer: {0}'
    '安装结果读取失败。' = 'Could not read the installation result.'
    '安装窗口没有返回结果（可能被安全软件拦截或被取消）。' = 'The installer returned no result (it may have been blocked by security software or cancelled).'
    '安装完成，已重新检测。' = 'Installation finished; re-checked.'
    '安装完成，请重启系统后再试。' = 'Installation finished; restart Windows and try again.'
    '安装未完成：' = 'Installation did not complete: '
    '安装未完成。' = 'Installation did not complete.'
    '环境检查已通过，可以正常使用了。' = 'Environment check passed; you can use the tool normally.'
    '无法打开系统设置，请手动打开：设置 → 时间和语言 → 语言和区域。' = 'Could not open system settings; open Settings → Time & language → Language & region manually.'
    '已复制安装命令到剪贴板，请在「管理员 PowerShell」里粘贴运行。' = 'Install command copied to clipboard; paste it into an Administrator PowerShell and run it.'
    '复制失败：剪贴板不可用。' = 'Copy failed: the clipboard is unavailable.'
}
$script:EnZh = @{}
foreach ($k in @($script:ZhEn.Keys)) { $script:EnZh[[string]$script:ZhEn[$k]] = $k }
$script:PatKeys = @($script:ZhEn.Keys | Where-Object { $_ -like '*{*' } | Sort-Object { $_.Length } -Descending)
$script:PatRegex = @{}
foreach ($key in $script:PatKeys) {
    $pat = '^'
    $rest = [string]$key
    while ($true) {
        $mm = [regex]::Match($rest, '\{([012])\}')
        if (-not $mm.Success) { $pat += [regex]::Escape($rest); break }
        $pat += [regex]::Escape($rest.Substring(0, $mm.Index)) + '(?<a' + $mm.Groups[1].Value + '>.*?)'
        $rest = $rest.Substring($mm.Index + $mm.Length)
    }
    $script:PatRegex[$key] = $pat + '$'
}

function T {
    param([string]$s)
    if ($null -eq $s -or $s -eq '') { return $s }
    if ([string]$script:Settings.uiLang -eq 'en') {
        if ($script:ZhEn.ContainsKey($s)) { return $script:ZhEn[$s] }
        foreach ($key in $script:PatKeys) {
            $m = [regex]::Match($s, [string]$script:PatRegex[$key])
            if ($m.Success) {
                $val = [string]$script:ZhEn[$key]
                foreach ($i in 0..2) {
                    $g = $m.Groups["a$i"]
                    if ($g.Success) { $val = $val.Replace("{$i}", (T $g.Value)) }
                }
                return $val
            }
        }
        $out = $s
        $out = $out.Replace('、', ', ').Replace('；', '; ').Replace('，', ', ')
        return $out
    }
    if ($script:EnZh.ContainsKey($s)) { return $script:EnZh[$s] }
    return $s
}

function Tf {
    param([string]$Template, $A = $null, $B = $null, $C = $null)
    $t = T $Template
    $vals = @($A, $B, $C)
    try { return ($t -f $vals) } catch { return $t }
}

function Join-Text {
    param($Items)
    $arr = @($Items)
    if ([string]$script:Settings.uiLang -eq 'en') { return ($arr -join ', ') }
    return ($arr -join '、')
}

function Sync-SettingsFromUi {
    if (-not $script:UiReady) { return }
    if ($null -eq $script:Settings) { return }
    try {
        $script:Settings.topmost = [bool]$chkTop.IsChecked
        $script:Settings.bgAlpha = [int]$sldBg.Value
        $script:Settings.textAlpha = [int]$sldText.Value
        $script:Settings.edgeAlpha = [int]$sldEdge.Value
        $script:Settings.toastOn = [bool]$chkToast.IsChecked
        $script:Settings.toastAlpha = [int]$sldToastAlpha.Value
        $script:Settings.selMaskAlpha = [int]$sldSelMaskAlpha.Value
        $script:Settings.selFillAlpha = [int]$sldSelFillAlpha.Value
        $script:Settings.autoAnswer = [bool]$chkAutoAnswer.IsChecked
        $script:Settings.baseUrl = [string]$boxBase.Text.Trim()
        $script:Settings.model = [string]$boxModel.Text.Trim()
        $script:Settings.apiKey = [string]$boxKey.Password
        $script:Settings.toastColor = [string]$boxToastColor.Text.Trim()
        $script:Settings.selMaskColor = [string]$boxSelMask.Text.Trim()
        $script:Settings.selBorderColor = [string]$boxSelBorder.Text.Trim()
        $script:Settings.selFillColor = [string]$boxSelFill.Text.Trim()
        $script:Settings.hotRead = [string]$boxHotRead.Text.Trim()
        $script:Settings.hotSelect = [string]$boxHotSel.Text.Trim()
        $script:Settings.hotSelectD = [string]$boxHotSelD.Text.Trim()
        $iv = 0
        if ([int]::TryParse(($boxInterval.Text -replace '\D', ''), [ref]$iv) -and $iv -ge 2) { $script:Settings.intervalSec = [Math]::Max(2, [Math]::Min(3600, $iv)) }
        $tw = 0
        if ([int]::TryParse(($boxToastW.Text -replace '\D', ''), [ref]$tw) -and $tw -ge 120) { $script:Settings.toastW = [Math]::Min(1600, $tw) }
        $th = 0
        if ([int]::TryParse(($boxToastH.Text -replace '\D', ''), [ref]$th) -and $th -ge 80) { $script:Settings.toastH = [Math]::Min(1200, $th) }
        $ts = 0
        if ([int]::TryParse(($boxToastSeconds.Text -replace '\D', ''), [ref]$ts) -and $ts -ge 0) { $script:Settings.toastSeconds = [Math]::Min(600, $ts) }
    } catch { }
}

function Save-Settings {
    try {
        Sync-SettingsFromUi
        $json = $script:Settings | ConvertTo-Json -Depth 4
        [System.IO.File]::WriteAllText($script:SettingsPath, $json, (New-Object System.Text.UTF8Encoding($false)))
        return $true
    } catch { return $false }
}

Import-Settings

# --------------------------------------------------------------------------
# 启动环境自检：系统版本、OCR 语言包、交互式会话/截屏、设置目录可写
# --------------------------------------------------------------------------

function Get-OsDisplayName {
    param($Version)
    if ($Version.Major -ge 10 -and $Version.Build -ge 22000) { return 'Windows 11' }
    if ($Version.Major -ge 10) { return 'Windows 10' }
    if ($Version.Major -eq 6 -and $Version.Minor -eq 3) { return 'Windows 8.1' }
    if ($Version.Major -eq 6 -and $Version.Minor -eq 2) { return 'Windows 8' }
    if ($Version.Major -eq 6 -and $Version.Minor -eq 1) { return 'Windows 7' }
    return ("Windows {0}.{1}" -f $Version.Major, $Version.Minor)
}

function Get-EnvReport {
    $issues = New-Object System.Collections.Generic.List[object]
    $add = { param($level, $kind, $message) $issues.Add([pscustomobject]@{ Level = $level; Kind = $kind; Message = $message }) }

    $version = [Environment]::OSVersion.Version
    $osName = Get-OsDisplayName $version
    $osOk = ($version.Major -ge 10)
    if (-not $osOk) {
        & $add 'error' 'os' '当前系统不是 Windows 10 或 11，无法使用系统自带 OCR。请升级到 Windows 10 或 11。'
    } elseif ($version.Build -lt 19041) {
        & $add 'warn' 'os' '当前 Windows 10 版本低于 2004：读取时无法把本工具窗口从截屏里排除，可能会短暂闪烁。'
    }

    $sessionId = [System.Diagnostics.Process]::GetCurrentProcess().SessionId
    $sessionOk = ([bool][Environment]::UserInteractive -and $sessionId -ne 0)
    if (-not $sessionOk) {
        & $add 'error' 'screen' '当前不是交互式桌面会话（锁屏、服务会话或远程桌面已断开），无法截屏。请回到正常桌面再试。'
    }

    $screenOk = $false
    if ($sessionOk) {
        try {
            $sw = [ReaderNative]::GetSystemMetrics(0)
            $sh = [ReaderNative]::GetSystemMetrics(1)
            if ($sw -le 0 -or $sh -le 0) { throw 'bad screen size' }
            $sample = 32
            $sx = [Math]::Max(0, [int]($sw / 2) - 16)
            $sy = [Math]::Max(0, [int]($sh / 2) - 16)
            $bmp = New-Object System.Drawing.Bitmap $sample, $sample
            try {
                $g = [System.Drawing.Graphics]::FromImage($bmp)
                try { $g.CopyFromScreen($sx, $sy, 0, 0, (New-Object System.Drawing.Size $sample, $sample)) } finally { $g.Dispose() }
                $nonBlack = 0
                for ($y = 0; $y -lt $sample; $y++) {
                    for ($x = 0; $x -lt $sample; $x++) {
                        $c = $bmp.GetPixel($x, $y)
                        if (($c.R + $c.G + $c.B) -gt 24) { $nonBlack++ }
                    }
                }
                $screenOk = $true
                if ($nonBlack -eq 0) {
                    & $add 'warn' 'screen' '截屏测试得到纯黑画面：可能正处于锁屏 / 安全桌面，或远程桌面已断开（如果桌面本来就是纯黑，可忽略）。'
                }
            } finally {
                if ($bmp) { $bmp.Dispose() }
            }
        } catch {
            $screenOk = $false
            & $add 'error' 'screen' '截屏失败：请在正常桌面上运行，不要锁屏或断开远程桌面后再试。'
        }
    }

    $ocrLangs = @()
    $ocrOk = $false
    try {
        Initialize-WinRt
        foreach ($lang in [Windows.Media.Ocr.OcrEngine]::AvailableRecognizerLanguages) {
            $ocrLangs += [string]$lang.LanguageTag
        }
        if ($ocrLangs.Count -eq 0) {
            & $add 'error' 'ocr' '系统没有安装 OCR 语言包：打开「设置 → 时间和语言 → 语言和区域」，给中文或英文安装语言包。'
        } else {
            if (-not ($ocrLangs | Where-Object { $_ -like 'zh*' })) {
                & $add 'warn' 'ocr' '没有检测到中文 OCR 语言包：中文识别准确率会下降。到「设置 → 时间和语言 → 语言和区域」给中文安装语言包。'
            }
            $engineOk = $false
            foreach ($tag in $ocrLangs) {
                try {
                    $lang = New-Object Windows.Globalization.Language $tag
                    if ([Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage($lang)) { $engineOk = $true; break }
                } catch { }
            }
            if (-not $engineOk) {
                try { if ([Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages()) { $engineOk = $true } } catch { }
            }
            $ocrOk = $engineOk
            if (-not $engineOk) {
                & $add 'error' 'ocr' '系统 OCR 引擎无法创建（语言包可能损坏）：请到「设置 → 时间和语言 → 语言和区域」重新安装中文或英文语言包。'
            }
        }
    } catch {
        & $add 'error' 'ocr' '无法加载系统 OCR 组件（Windows.Media.Ocr）：本工具需要 Windows 10 或 11。'
    }

    $settingsWritable = $false
    try {
        $probe = Join-Path $script:AppDir ('.write-test-' + [guid]::NewGuid().ToString('N') + '.tmp')
        [System.IO.File]::WriteAllText($probe, 'x')
        Remove-Item -LiteralPath $probe -Force -ErrorAction Stop
        $settingsWritable = $true
    } catch {
        & $add 'error' 'settings' '设置目录不可写，设置无法保存：请把程序放到有写入权限的目录（例如桌面），或检查文件夹权限。'
    }

    return [pscustomobject]@{
        ok = ($issues.Count -eq 0)
        os = $osName
        osVersion = ("{0}.{1}.{2}" -f $version.Major, $version.Minor, $version.Build)
        osOk = $osOk
        sessionOk = $sessionOk
        screenOk = $screenOk
        ocrLangs = @($ocrLangs)
        ocrOk = $ocrOk
        settingsWritable = $settingsWritable
        issues = $issues.ToArray()
    }
}

function Format-EnvBody {
    param($Report)
    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($it in @($Report.issues)) {
        if ($it.Level -eq 'error') { $lines.Add('× ' + (T $it.Message)) }
        else { $lines.Add('! ' + (T $it.Message)) }
    }
    if (@($Report.ocrLangs).Count -gt 0) {
        $lines.Add('')
        $lines.Add((T '可用 OCR 语言：') + (@($Report.ocrLangs) -join ', '))
    }
    return ($lines -join "`r`n")
}

# 以管理员身份运行一次系统自带的 OCR 语言包安装（只调用微软官方组件，不下载第三方文件）。
function Invoke-InstallChineseOcr {
    $resultPath = Join-Path ([System.IO.Path]::GetTempPath()) ('wr-ocr-result-' + [guid]::NewGuid().ToString('N') + '.json')
    $scriptPath = Join-Path ([System.IO.Path]::GetTempPath()) ('wr-ocr-install-' + [guid]::NewGuid().ToString('N') + '.ps1')
    $child = @'
$ErrorActionPreference = 'Stop'
$resultPath = '__RESULT_PATH__'
$result = @{ ok = $false; capability = ''; restartNeeded = $false; message = '' }
try {
    Write-Host '正在查询系统语言包组件，请稍候…'
    $caps = @(Get-WindowsCapability -Online | Where-Object { $_.Name -like 'Language.OCR*' })
    $target = @($caps | Where-Object { $_.Name -like '*zh-CN*' -or $_.Name -like '*zh-Hans*' } | Select-Object -First 1)
    if ($null -eq $target) {
        $names = ($caps | ForEach-Object { $_.Name }) -join ', '
        if ([string]::IsNullOrWhiteSpace($names)) { $names = '(no Language.OCR capability listed)' }
        throw ('No Chinese OCR language capability found. Available: ' + $names)
    }
    $result.capability = [string]$target.Name
    Write-Host ('正在安装：' + $result.capability)
    Write-Host '需要联网从 Windows Update 下载，请耐心等待，不要关闭本窗口…'
    $added = Add-WindowsCapability -Online -Name $result.capability
    $result.ok = $true
    if ($added) { $result.restartNeeded = [bool]$added.RestartNeeded }
    Write-Host '安装完成。'
    Start-Sleep -Milliseconds 1500
} catch {
    $result.ok = $false
    $result.message = $_.Exception.Message
    Write-Host ('安装失败：' + $result.message)
    Start-Sleep -Seconds 2
}
$json = $result | ConvertTo-Json
[System.IO.File]::WriteAllText($resultPath, $json, (New-Object System.Text.UTF8Encoding($false)))
if ($result.ok) { exit 0 } else { exit 1 }
'@
    $out = [pscustomobject]@{ ok = $false; message = ''; capability = ''; restartNeeded = $false }
    try {
        $child = $child.Replace('__RESULT_PATH__', $resultPath.Replace("'", "''"))
        [System.IO.File]::WriteAllText($scriptPath, $child, (New-Object System.Text.UTF8Encoding($true)))
        $psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        try {
            [void](Start-Process -FilePath $psExe -Verb RunAs -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $scriptPath + '"')) -PassThru -Wait)
        } catch {
            $msg = $_.Exception.Message
            if ($msg -match '取消|canceled|cancelled|1223') { $out.message = (T '已取消管理员授权，未执行安装。') }
            else { $out.message = (Tf '无法启动管理员安装窗口：{0}' $msg) }
            return $out
        }
        if (Test-Path -LiteralPath $resultPath) {
            try {
                $r = Get-Content -LiteralPath $resultPath -Raw -Encoding UTF8 | ConvertFrom-Json
                $out.ok = [bool]$r.ok
                $out.message = [string]$r.message
                $out.capability = [string]$r.capability
                $out.restartNeeded = [bool]$r.restartNeeded
            } catch { $out.message = (T '安装结果读取失败。') }
        } else {
            $out.message = (T '安装窗口没有返回结果（可能被安全软件拦截或被取消）。')
        }
        return $out
    } finally {
        try { if (Test-Path -LiteralPath $scriptPath) { Remove-Item -LiteralPath $scriptPath -Force } } catch { }
        try { if (Test-Path -LiteralPath $resultPath) { Remove-Item -LiteralPath $resultPath -Force } } catch { }
    }
}

function Show-EnvironmentReport {
    param($Window, $Report)
    if ($null -eq $Report -or @($Report.issues).Count -eq 0) { return }
    $dlgXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Environment check" Width="660" SizeToContent="Height"
        WindowStartupLocation="CenterOwner" ResizeMode="NoResize" ShowInTaskbar="False"
        Background="White">
    <Grid Margin="20,16,20,16">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>
        <TextBlock x:Name="DlgHead" Grid.Row="0" Text="Environment check" FontWeight="SemiBold" TextWrapping="Wrap" Margin="0,0,0,8"/>
        <ScrollViewer Grid.Row="1" MaxHeight="300" VerticalScrollBarVisibility="Auto">
            <TextBlock x:Name="DlgBody" TextWrapping="Wrap" FontSize="13"/>
        </ScrollViewer>
        <StackPanel Grid.Row="2" Margin="0,14,0,0">
            <TextBlock x:Name="DlgStatus" TextWrapping="Wrap" Margin="0,0,0,8" Visibility="Collapsed"/>
            <WrapPanel x:Name="DlgOcrPanel" Visibility="Collapsed" Margin="0,0,0,6">
                <Button x:Name="BtnInstallOcr" Content="Install OCR" Padding="10,6" Margin="0,0,8,6"/>
                <Button x:Name="BtnOpenLang" Content="Open settings" Padding="10,6" Margin="0,0,8,6"/>
                <Button x:Name="BtnCopyCmd" Content="Copy command" Padding="10,6" Margin="0,0,8,6"/>
            </WrapPanel>
            <Button x:Name="BtnOk" Content="OK" Width="88" Padding="0,6" HorizontalAlignment="Right" IsDefault="True" IsCancel="True"/>
        </StackPanel>
    </Grid>
</Window>
'@
    $dlg = [System.Windows.Markup.XamlReader]::Parse($dlgXaml)
    $dlg.Title = (T '窗口阅读 · 环境检查')
    if ($null -ne $Window -and $Window.IsVisible) { $dlg.Owner = $Window }
    $head = $dlg.FindName('DlgHead')
    $body = $dlg.FindName('DlgBody')
    $status = $dlg.FindName('DlgStatus')
    $ocrPanel = $dlg.FindName('DlgOcrPanel')
    $btnInstall = $dlg.FindName('BtnInstallOcr')
    $btnOpen = $dlg.FindName('BtnOpenLang')
    $btnCopy = $dlg.FindName('BtnCopyCmd')
    $btnOk = $dlg.FindName('BtnOk')
    $head.Text = (T '发现以下环境问题，按提示处理后重新打开本工具：')
    $body.Text = (Format-EnvBody $Report)
    $btnOk.Content = (T '确定')
    $btnInstall.Content = (T '一键安装中文 OCR 语言包（需管理员）')
    $btnOpen.Content = (T '打开系统设置')
    $btnCopy.Content = (T '复制安装命令')
    $btnOk.Add_Click({ $dlg.Close() })
    try { [void]$btnOk.Focus() } catch { }

    $needOcr = @(@($Report.issues) | Where-Object { $_.Kind -eq 'ocr' })
    if ($needOcr.Count -gt 0 -and [bool]$Report.osOk) { $ocrPanel.Visibility = 'Visible' }

    $setStatus = {
        param($message, $isError)
        $status.Text = $message
        if ($isError) { $status.Foreground = [System.Windows.Media.Brushes]::Firebrick }
        else { $status.Foreground = [System.Windows.Media.Brushes]::SeaGreen }
        $status.Visibility = 'Visible'
    }
    $refresh = {
        $newReport = Get-EnvReport
        if ($newReport.ok) {
            $body.Text = (T '环境检查已通过，可以正常使用了。')
            $ocrPanel.Visibility = 'Collapsed'
        } else {
            $body.Text = (Format-EnvBody $newReport)
            $need2 = @(@($newReport.issues) | Where-Object { $_.Kind -eq 'ocr' })
            if ($need2.Count -gt 0 -and [bool]$newReport.osOk) { $ocrPanel.Visibility = 'Visible' }
            else { $ocrPanel.Visibility = 'Collapsed' }
        }
        return $newReport
    }

    $btnOpen.Add_Click({
        try { Start-Process 'ms-settings:regionlanguage' }
        catch {
            try { Start-Process 'ms-settings:languagepackinstall' }
            catch { & $setStatus (T '无法打开系统设置，请手动打开：设置 → 时间和语言 → 语言和区域。') $true }
        }
    })

    $btnCopy.Add_Click({
        $cmd = "Get-WindowsCapability -Online | Where-Object { `$_.Name -like 'Language.OCR*' -and (`$_.Name -like '*zh-CN*' -or `$_.Name -like '*zh-Hans*') } | Select-Object -First 1 | ForEach-Object { Add-WindowsCapability -Online -Name `$_.Name }"
        try {
            [System.Windows.Clipboard]::SetText($cmd)
            & $setStatus (T '已复制安装命令到剪贴板，请在「管理员 PowerShell」里粘贴运行。') $false
        } catch {
            & $setStatus (T '复制失败：剪贴板不可用。') $true
        }
    })

    $btnInstall.Add_Click({
        $btnInstall.IsEnabled = $false
        $btnOpen.IsEnabled = $false
        $btnCopy.IsEnabled = $false
        & $setStatus (T '正在启动管理员安装窗口…') $false
        try { [void]$dlg.Dispatcher.Invoke([System.Windows.Threading.DispatcherPriority]::Render, [Action]{}) } catch { }
        $res = Invoke-InstallChineseOcr
        if ($res.ok) {
            [void](& $refresh)
            if ($res.restartNeeded) { & $setStatus (T '安装完成，请重启系统后再试。') $false }
            else { & $setStatus (T '安装完成，已重新检测。') $false }
        } else {
            $m = $res.message
            if ([string]::IsNullOrWhiteSpace($m)) { $m = (T '安装未完成。') }
            & $setStatus ((T '安装未完成：') + $m) $true
        }
        $btnInstall.IsEnabled = $true
        $btnOpen.IsEnabled = $true
        $btnCopy.IsEnabled = $true
    })

    [void]$dlg.ShowDialog()
}

function Show-StartupEnvironmentCheck {
    try {
        $report = Get-EnvReport
        if ($report.ok) { return }
        $first = @($report.issues)[0]
        if ($first.Level -eq 'error') { Set-Status ([string]$first.Message) 'error' }
        else { Set-Status ([string]$first.Message) }
        Show-EnvironmentReport -Window $window -Report $report
    } catch { }
}

if ($EnvTest) {
    $report = Get-EnvReport
    $report | ConvertTo-Json -Depth 5
    if ($report.ok) { exit 0 } else { exit 1 }
}

# --------------------------------------------------------------------------
# 界面
# --------------------------------------------------------------------------

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml

# 单实例：重复双击时不再开第二个窗口（两个实例会互相抢 Ctrl+Alt+R 热键）。
# 自检 / 预览模式不走这个限制，方便自动化测试。
if ($script:PlainRun) {
    $script:InstanceMutex = New-Object System.Threading.Mutex($false, 'Local\dsh-window-reader-single')
    $alreadyRunning = -not $script:InstanceMutex.WaitOne(0)
    if ($alreadyRunning) {
        # 互斥量可能被残留进程卡住：只有在真的存在活窗口时才算重复启动
        try {
            if ([ReaderNative]::FindReaderInstance() -eq [IntPtr]::Zero) { $alreadyRunning = $false }
        } catch { }
    }
    if ($alreadyRunning) {
        [void][System.Windows.MessageBox]::Show(
            '窗口阅读已经在运行了。请用任务栏或 Alt+Tab 切到已经打开的窗口。',
            '窗口阅读')
        exit 0
    }
}

$script:Xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="窗口阅读" Height="820" Width="640" MinWidth="380" MinHeight="460"
        WindowStartupLocation="CenterScreen"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        ResizeMode="NoResize" UseLayoutRounding="True"
        FontFamily="Microsoft YaHei UI, Segoe UI" FontSize="12.5">
  <Window.Resources>
    <Style TargetType="Button">
      <Setter Property="Padding" Value="10,5"/>
      <Setter Property="Margin" Value="0,0,6,0"/>
      <Setter Property="Background" Value="#FFFFFF"/>
      <Setter Property="BorderBrush" Value="#D7DAE0"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Cursor" Value="Hand"/>
    </Style>
    <Style x:Key="Primary" TargetType="Button">
      <Setter Property="Padding" Value="12,5"/>
      <Setter Property="Background" Value="#2F6FE0"/>
      <Setter Property="Foreground" Value="White"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Cursor" Value="Hand"/>
    </Style>
    <Style TargetType="TextBox">
      <Setter Property="Padding" Value="6,4"/>
      <Setter Property="BorderBrush" Value="#D7DAE0"/>
      <Setter Property="Background" Value="#FFFFFF"/>
      <Setter Property="VerticalScrollBarVisibility" Value="Auto"/>
    </Style>
    <Style TargetType="PasswordBox">
      <Setter Property="Padding" Value="6,4"/>
      <Setter Property="BorderBrush" Value="#D7DAE0"/>
      <Setter Property="Background" Value="#FFFFFF"/>
    </Style>
  </Window.Resources>

  <!-- 无边框窗口：整块由 RootChrome 画出圆角、底色和描边，三者透明度各自可调。 -->
  <Border x:Name="RootChrome" CornerRadius="12" BorderThickness="1"
          Background="#F5F6F8" BorderBrush="#E3E6EB">
    <Grid>
  <!-- 这一圈 margin 就是可拖动的窗口边缘（16px） -->
  <Grid Margin="16">
    <Grid.RowDefinitions>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="2*"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="1*"/>
      <RowDefinition Height="Auto"/>
    </Grid.RowDefinitions>

    <!-- 标题行（无边框窗口的自绘标题栏：整条卡片都可拖动移动窗口） -->
    <Border x:Name="TitleCard" Grid.Row="0" Background="#FFFFFF" CornerRadius="8" Padding="6,5" Margin="0,0,0,8">
    <Grid x:Name="TitleBar" Background="Transparent">
      <Grid.ColumnDefinitions>
        <ColumnDefinition Width="*"/>
        <ColumnDefinition Width="Auto"/>
      </Grid.ColumnDefinitions>
      <Grid Grid.Column="0" VerticalAlignment="Center">
        <Grid.ColumnDefinitions>
          <ColumnDefinition Width="Auto"/>
          <ColumnDefinition Width="*"/>
        </Grid.ColumnDefinitions>
        <TextBlock Grid.Column="0" Text="窗口阅读" FontSize="16" FontWeight="SemiBold" Foreground="#1F2328" VerticalAlignment="Center"/>
        <TextBlock Grid.Column="1" x:Name="TxtTarget" Text="（未选择窗口）" Foreground="#6B7280"
                   Margin="10,0,10,0" VerticalAlignment="Center"
                   TextWrapping="NoWrap" TextTrimming="CharacterEllipsis"/>
      </Grid>
      <StackPanel Grid.Column="1" Orientation="Horizontal">
        <CheckBox x:Name="ChkTop" Content="置顶" VerticalAlignment="Center" Margin="0,0,10,0"/>
        <Button x:Name="BtnSettings" Content="设置" Padding="10,5" Margin="0,0,6,0"/>
        <Button x:Name="BtnMin" Content="—" Width="26" Height="24" Padding="0" Margin="0,0,4,0" VerticalAlignment="Center" ToolTip="最小化"/>
        <Button x:Name="BtnClose" Content="×" Width="26" Height="24" Padding="0" Margin="0" VerticalAlignment="Center" ToolTip="关闭"/>
      </StackPanel>
    </Grid>
    </Border>

    <!-- 设置面板 -->
    <Border x:Name="PanelSettings" Grid.Row="1" Visibility="Collapsed"
            Background="#FFFFFF" BorderBrush="#E3E6EB" BorderThickness="1" CornerRadius="6"
            Padding="10" Margin="0,0,0,8">
      <Grid>
        <Grid.RowDefinitions>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>
        <Grid.ColumnDefinitions>
          <ColumnDefinition Width="74"/>
          <ColumnDefinition Width="*"/>
          <ColumnDefinition Width="Auto"/>
        </Grid.ColumnDefinitions>

        <TextBlock Grid.Row="0" Grid.Column="0" Text="接口地址" VerticalAlignment="Center" Foreground="#4B5563"/>
        <TextBox   Grid.Row="0" Grid.Column="1" x:Name="BoxBase" Margin="0,0,6,6"/>

        <TextBlock Grid.Row="1" Grid.Column="0" Text="模型" VerticalAlignment="Center" Foreground="#4B5563"/>
        <TextBox   Grid.Row="1" Grid.Column="1" x:Name="BoxModel" Margin="0,0,6,6"/>

        <TextBlock Grid.Row="2" Grid.Column="0" Text="API Key" VerticalAlignment="Center" Foreground="#4B5563"/>
        <PasswordBox Grid.Row="2" Grid.Column="1" x:Name="BoxKey" Margin="0,0,6,6"/>

        <StackPanel Grid.Row="2" Grid.Column="2" Orientation="Horizontal">
          <Button x:Name="BtnSave" Content="保存" Padding="10,4" Margin="0"/>
        </StackPanel>

        <TextBlock Grid.Row="3" Grid.Column="0" Grid.ColumnSpan="3" x:Name="TxtSettingsNote"
                   Text="密钥只保存在本机 settings.json（明文），接口需兼容 OpenAI /chat/completions。"
                   Foreground="#6B7280" TextWrapping="Wrap" Margin="0,4,0,0"/>

        <!-- 透明度：背景 / 文字 / 边框 三者各自独立 -->
        <TextBlock Grid.Row="4" Grid.Column="0" Text="不透明度" VerticalAlignment="Center" Foreground="#4B5563" Margin="0,6,0,0"/>
        <WrapPanel Grid.Row="4" Grid.Column="1" Grid.ColumnSpan="2" Margin="0,6,0,0" VerticalAlignment="Center">
          <StackPanel Orientation="Horizontal" Margin="0,0,14,4" VerticalAlignment="Center">
            <TextBlock Text="背景" VerticalAlignment="Center" Foreground="#6B7280"/>
            <Slider x:Name="SldBg" Width="104" Minimum="15" Maximum="100" Value="100"
                    TickFrequency="5" IsSnapToTickEnabled="True" Margin="6,0,6,0" VerticalAlignment="Center"/>
            <TextBlock x:Name="TxtBgValue" Text="100%" Width="42" VerticalAlignment="Center" Foreground="#6B7280"/>
          </StackPanel>
          <StackPanel Orientation="Horizontal" Margin="0,0,14,4" VerticalAlignment="Center">
            <TextBlock Text="文字" VerticalAlignment="Center" Foreground="#6B7280"/>
            <Slider x:Name="SldText" Width="104" Minimum="20" Maximum="100" Value="100"
                    TickFrequency="5" IsSnapToTickEnabled="True" Margin="6,0,6,0" VerticalAlignment="Center"/>
            <TextBlock x:Name="TxtTextValue" Text="100%" Width="42" VerticalAlignment="Center" Foreground="#6B7280"/>
          </StackPanel>
          <StackPanel Orientation="Horizontal" Margin="0,0,0,4" VerticalAlignment="Center">
            <TextBlock Text="边框" VerticalAlignment="Center" Foreground="#6B7280"/>
            <Slider x:Name="SldEdge" Width="104" Minimum="0" Maximum="100" Value="100"
                    TickFrequency="5" IsSnapToTickEnabled="True" Margin="6,0,6,0" VerticalAlignment="Center"/>
            <TextBlock x:Name="TxtEdgeValue" Text="100%" Width="42" VerticalAlignment="Center" Foreground="#6B7280"/>
          </StackPanel>
        </WrapPanel>

        <!-- 配色 -->
        <TextBlock Grid.Row="5" Grid.Column="0" Text="配色" VerticalAlignment="Center" Foreground="#4B5563" Margin="0,6,0,0"/>
        <WrapPanel Grid.Row="5" Grid.Column="1" Grid.ColumnSpan="2"
                    Margin="0,6,0,0" VerticalAlignment="Center">
          <Button x:Name="Sw1" Tag="#F5F6F8" Width="26" Height="22" Margin="0,0,4,0" Padding="0" Background="#F5F6F8" BorderBrush="#B9C0CA"/>
          <Button x:Name="Sw2" Tag="#EDEFF2" Width="26" Height="22" Margin="0,0,4,0" Padding="0" Background="#EDEFF2" BorderBrush="#B9C0CA"/>
          <Button x:Name="Sw3" Tag="#F3E9D8" Width="26" Height="22" Margin="0,0,4,0" Padding="0" Background="#F3E9D8" BorderBrush="#B9C0CA"/>
          <Button x:Name="Sw4" Tag="#2B3038" Width="26" Height="22" Margin="0,0,4,0" Padding="0" Background="#2B3038" BorderBrush="#B9C0CA"/>
          <Button x:Name="Sw5" Tag="#1E3A5F" Width="26" Height="22" Margin="0,0,4,0" Padding="0" Background="#1E3A5F" BorderBrush="#B9C0CA"/>
          <Button x:Name="Sw6" Tag="#22463C" Width="26" Height="22" Margin="0,0,10,0" Padding="0" Background="#22463C" BorderBrush="#B9C0CA"/>
          <TextBox x:Name="BoxColor" Width="92" Height="22" Padding="4,2" VerticalContentAlignment="Center"
                   Text="#F5F6F8"/>
          <Button x:Name="BtnColor" Content="应用" Padding="8,2" Margin="6,0,0,0"/>
        </WrapPanel>

        <!-- 文字颜色 -->
        <TextBlock Grid.Row="6" Grid.Column="0" Text="文字色" VerticalAlignment="Center" Foreground="#4B5563" Margin="0,6,0,0"/>
        <WrapPanel Grid.Row="6" Grid.Column="1" Grid.ColumnSpan="2" Margin="0,6,0,0" VerticalAlignment="Center">
          <Button x:Name="BtnTextAuto" Content="自动" Padding="8,2" Margin="0,0,6,0" ToolTip="跟随配色自动推导"/>
          <Button x:Name="Tx1" Tag="#1F2328" Width="26" Height="22" Margin="0,0,4,0" Padding="0" Background="#1F2328" BorderBrush="#B9C0CA"/>
          <Button x:Name="Tx2" Tag="#FFFFFF" Width="26" Height="22" Margin="0,0,4,0" Padding="0" Background="#FFFFFF" BorderBrush="#B9C0CA"/>
          <Button x:Name="Tx3" Tag="#FFD166" Width="26" Height="22" Margin="0,0,4,0" Padding="0" Background="#FFD166" BorderBrush="#B9C0CA"/>
          <Button x:Name="Tx4" Tag="#8FD3FF" Width="26" Height="22" Margin="0,0,10,0" Padding="0" Background="#8FD3FF" BorderBrush="#B9C0CA"/>
          <TextBox x:Name="BoxTextColor" Width="92" Height="22" Padding="4,2" VerticalContentAlignment="Center" Text="#1F2328"/>
          <Button x:Name="BtnTextApply" Content="应用" Padding="8,2" Margin="6,0,0,0"/>
        </WrapPanel>

        <!-- 回答弹窗 -->
        <TextBlock Grid.Row="7" Grid.Column="0" Text="回答弹窗" VerticalAlignment="Center" Foreground="#4B5563" Margin="0,8,0,0"/>
        <WrapPanel Grid.Row="7" Grid.Column="1" Grid.ColumnSpan="2" Margin="0,8,0,0" VerticalAlignment="Center">
          <CheckBox x:Name="ChkToast" Content="用弹窗显示回答" VerticalAlignment="Center" Margin="0,0,10,0"/>
          <Button x:Name="BtnToastPos" Content="位置：右下" Padding="8,2" ToolTip="点一下换位置：右下 → 左下 → 右上 → 左上 → 居中"/>
          <TextBlock Text="停留" VerticalAlignment="Center" Foreground="#6B7280" Margin="12,0,0,0"/>
          <TextBox x:Name="BoxToastSeconds" Width="40" Height="22" Padding="4,2" VerticalContentAlignment="Center" Margin="4,0,4,0" Text="8" ToolTip="显示多少秒后自动淡出；填 0 表示不自动关闭"/>
          <TextBlock Text="秒（0 = 不自动关）" VerticalAlignment="Center" Foreground="#6B7280"/>
        </WrapPanel>

        <TextBlock Grid.Row="8" Grid.Column="0" Text="弹窗外观" VerticalAlignment="Center" Foreground="#4B5563" Margin="0,8,0,0"/>
        <WrapPanel Grid.Row="8" Grid.Column="1" Grid.ColumnSpan="2" Margin="0,8,0,0" VerticalAlignment="Center">
          <TextBlock Text="宽" VerticalAlignment="Center" Foreground="#6B7280"/>
          <TextBox x:Name="BoxToastW" Width="44" Height="22" Padding="4,2" VerticalContentAlignment="Center" Margin="4,0,8,0" Text="420"/>
          <TextBlock Text="高" VerticalAlignment="Center" Foreground="#6B7280"/>
          <TextBox x:Name="BoxToastH" Width="44" Height="22" Padding="4,2" VerticalContentAlignment="Center" Margin="4,0,10,0" Text="280"/>
          <TextBlock Text="不透明" VerticalAlignment="Center" Foreground="#6B7280"/>
          <Slider x:Name="SldToastAlpha" Width="80" Minimum="20" Maximum="100" Value="92" VerticalAlignment="Center" Margin="6,0,4,0"/>
          <TextBlock x:Name="TxtToastAlpha" Width="34" VerticalAlignment="Center" Foreground="#6B7280" Margin="0,0,10,0"/>
          <TextBlock Text="底色" VerticalAlignment="Center" Foreground="#6B7280"/>
          <TextBox x:Name="BoxToastColor" Width="84" Height="22" Padding="4,2" VerticalContentAlignment="Center" Margin="4,0,0,0" Text="#1F2430"/>
          <Button x:Name="BtnToastApply" Content="应用" Padding="8,2" Margin="6,0,0,0"/>
        </WrapPanel>

        <!-- 框选外观 -->
        <TextBlock Grid.Row="9" Grid.Column="0" Text="框选外观" VerticalAlignment="Center" Foreground="#4B5563" Margin="0,8,0,0"/>
        <WrapPanel Grid.Row="9" Grid.Column="1" Grid.ColumnSpan="2" Margin="0,8,0,0" VerticalAlignment="Center">
          <TextBlock Text="遮罩" VerticalAlignment="Center" Foreground="#6B7280"/>
          <TextBox x:Name="BoxSelMask" Width="70" Height="22" Padding="4,2" VerticalContentAlignment="Center" Margin="4,0,0,0" Text="#000000"/>
          <Slider x:Name="SldSelMaskAlpha" Width="40" Minimum="0" Maximum="100" Value="38" VerticalAlignment="Center" Margin="6,0,4,0"/>
          <TextBlock x:Name="TxtSelMaskAlpha" Width="28" VerticalAlignment="Center" Foreground="#6B7280" Margin="0,0,12,0"/>
          <TextBlock Text="边框" VerticalAlignment="Center" Foreground="#6B7280"/>
          <TextBox x:Name="BoxSelBorder" Width="70" Height="22" Padding="4,2" VerticalContentAlignment="Center" Margin="4,0,8,0" Text="#409EFF"/>
          <TextBlock Text="选区" VerticalAlignment="Center" Foreground="#6B7280"/>
          <TextBox x:Name="BoxSelFill" Width="70" Height="22" Padding="4,2" VerticalContentAlignment="Center" Margin="4,0,0,0" Text="#409EFF"/>
          <Slider x:Name="SldSelFillAlpha" Width="40" Minimum="0" Maximum="100" Value="14" VerticalAlignment="Center" Margin="6,0,4,0"/>
          <TextBlock x:Name="TxtSelFillAlpha" Width="28" VerticalAlignment="Center" Foreground="#6B7280" Margin="0,0,10,0"/>
          <Button x:Name="BtnSelApply" Content="应用" Padding="8,2"/>
        </WrapPanel>
        <!-- 自动回答 -->
        <TextBlock Grid.Row="10" Grid.Column="0" Text="自动回答" VerticalAlignment="Center" Foreground="#4B5563" Margin="0,8,0,0"/>
        <WrapPanel Grid.Row="10" Grid.Column="1" Grid.ColumnSpan="2" Margin="0,8,0,0" VerticalAlignment="Center">
          <CheckBox x:Name="ChkAutoAnswer" Content="读取后立即回答（无需提问）" VerticalAlignment="Center" Margin="0,0,10,0"/>
          <TextBlock Text="回答语言" VerticalAlignment="Center" Foreground="#6B7280" Margin="0,0,4,0"/>
          <Button x:Name="BtnLang" Content="中文" Padding="8,2" ToolTip="点一下切换：中文 → English → 跟随原文"/>
        </WrapPanel>
        <!-- 快捷键 -->
        <TextBlock Grid.Row="11" Grid.Column="0" Text="快捷键" VerticalAlignment="Center" Foreground="#4B5563" Margin="0,8,0,0"/>
        <WrapPanel Grid.Row="11" Grid.Column="1" Grid.ColumnSpan="2" Margin="0,8,0,0" VerticalAlignment="Center">
          <TextBlock Text="读取" VerticalAlignment="Center" Foreground="#6B7280"/>
          <TextBox x:Name="BoxHotRead" Width="86" Height="22" Padding="4,2" VerticalContentAlignment="Center" Margin="4,0,10,0" Text="Ctrl+Alt+R" ToolTip="格式如 Ctrl+Alt+R，可改 Ctrl/Alt/Shift/Win + 字母、数字或 F1-F24"/>
          <TextBlock Text="框选一次" VerticalAlignment="Center" Foreground="#6B7280"/>
          <TextBox x:Name="BoxHotSel" Width="86" Height="22" Padding="4,2" VerticalContentAlignment="Center" Margin="4,0,10,0" Text="Ctrl+Alt+S" ToolTip="格式如 Ctrl+Alt+S；留空表示不启用"/>
          <TextBlock Text="框选持续" VerticalAlignment="Center" Foreground="#6B7280"/>
          <TextBox x:Name="BoxHotSelD" Width="86" Height="22" Padding="4,2" VerticalContentAlignment="Center" Margin="4,0,10,0" Text="Ctrl+Alt+D" ToolTip="格式如 Ctrl+Alt+D；留空表示不启用"/>
          <Button x:Name="BtnHotApply" Content="应用" Padding="8,2"/>
        </WrapPanel>
        <!-- 界面语言 -->
        <TextBlock Grid.Row="12" Grid.Column="0" Text="界面语言" VerticalAlignment="Center" Foreground="#4B5563" Margin="0,8,0,0"/>
        <WrapPanel Grid.Row="12" Grid.Column="1" Grid.ColumnSpan="2" Margin="0,8,0,0" VerticalAlignment="Center">
          <Button x:Name="BtnUiLang" Content="中文" Padding="8,2" ToolTip="界面语言：中文 / English"/>
        </WrapPanel>
        <TextBlock Grid.Row="13" Grid.Column="0" Grid.ColumnSpan="3" x:Name="TxtThemeNote"
                   Text="三个滑块分别控制背景、文字、边框的透明度（互不影响）；文字色可点「自动」交给配色推导，也可点色块或填 #RRGGBB 自定义。"
                   Foreground="#6B7280" TextWrapping="Wrap" Margin="0,6,0,0"/>
      </Grid>
    </Border>

    <!-- 工具行 -->
    <WrapPanel Grid.Row="2" Margin="0,0,0,8">
      <Button x:Name="BtnRead" Style="{StaticResource Primary}" Content="读取当前窗口  Ctrl+Alt+R"/>
      <Button x:Name="BtnRegion" Content="框选区域" Padding="10,5" ToolTip="Ctrl+Alt+S 框选识别一次；Ctrl+Alt+D 框选并持续识别"/>
      <Button x:Name="BtnScope" Content="范围：窗口" Padding="10,5" ToolTip="点一下切换读取范围：当前窗口 → 整个屏幕 → 框选区域"/>
      <CheckBox x:Name="ChkAuto" Content="自动读" VerticalAlignment="Center" Margin="6,0,4,0"/>
      <TextBox x:Name="BoxInterval" Width="46" Text="8" VerticalAlignment="Center" Margin="0,0,4,0"/>
      <TextBlock Text="秒" VerticalAlignment="Center" Foreground="#6B7280" Margin="0,0,12,0"/>
      <Button x:Name="BtnPick" Content="从列表选窗口" Padding="10,5"/>
      <CheckBox x:Name="ChkAutoAns" Content="读后即答" VerticalAlignment="Center" Margin="8,0,0,0" ToolTip="读取完成后直接把文字交给模型回答；问题框留空时使用默认提示"/>
    </WrapPanel>

    <!-- 识别文字 -->
    <Border Grid.Row="3" Background="#FFFFFF" BorderBrush="#E3E6EB" BorderThickness="1" CornerRadius="6" Padding="2">
      <Grid>
        <Grid.RowDefinitions>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="*"/>
        </Grid.RowDefinitions>
        <Grid Grid.Row="0" Margin="8,6,8,2">
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="*"/>
            <ColumnDefinition Width="Auto"/>
          </Grid.ColumnDefinitions>
          <TextBlock Grid.Column="0" Text="窗口文字" Foreground="#6B7280"/>
          <StackPanel Grid.Column="1" Orientation="Horizontal">
            <TextBlock x:Name="TxtChars" Text="" Foreground="#9AA1AB" Margin="0,0,8,0"/>
            <Button x:Name="BtnCopyText" Content="复制" Padding="8,2" Margin="0"/>
          </StackPanel>
        </Grid>
        <TextBox Grid.Row="1" x:Name="BoxText" Margin="6,0,6,6" IsReadOnly="True"
                 TextWrapping="Wrap" AcceptsReturn="True" BorderThickness="0" Background="#FFFFFF"
                 VerticalScrollBarVisibility="Auto" FontFamily="Microsoft YaHei UI, Consolas"/>
      </Grid>
    </Border>

    <!-- 提问行 -->
    <Grid Grid.Row="4" Margin="0,8,0,8">
      <Grid.ColumnDefinitions>
        <ColumnDefinition Width="*"/>
        <ColumnDefinition Width="Auto"/>
      </Grid.ColumnDefinitions>
      <TextBox Grid.Column="0" x:Name="BoxQuestion" Height="58" Margin="0,0,6,0"
               TextWrapping="Wrap" AcceptsReturn="True" VerticalContentAlignment="Top"
               VerticalScrollBarVisibility="Auto"/>
      <StackPanel Grid.Column="1" VerticalAlignment="Bottom">
        <Button x:Name="BtnAsk" Style="{StaticResource Primary}" Content="提问  Ctrl+Enter" Padding="14,7" Margin="0,0,0,4"/>
        <Button x:Name="BtnClear" Content="清空" Padding="14,5" Margin="0"/>
      </StackPanel>
    </Grid>

    <!-- 回答 -->
    <Border Grid.Row="5" Background="#FFFFFF" BorderBrush="#E3E6EB" BorderThickness="1" CornerRadius="6" Padding="2">
      <Grid>
        <Grid.RowDefinitions>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="*"/>
        </Grid.RowDefinitions>
        <Grid Grid.Row="0" Margin="8,6,8,2">
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="*"/>
            <ColumnDefinition Width="Auto"/>
          </Grid.ColumnDefinitions>
          <TextBlock Grid.Column="0" x:Name="TxtAnswerTitle" Text="回答" Foreground="#6B7280"/>
          <Button Grid.Column="1" x:Name="BtnCopyAnswer" Content="复制" Padding="8,2" Margin="0"/>
        </Grid>
        <TextBox Grid.Row="1" x:Name="BoxAnswer" Margin="6,0,6,6" IsReadOnly="True"
                 TextWrapping="Wrap" AcceptsReturn="True" BorderThickness="0" Background="#FFFFFF"
                 VerticalScrollBarVisibility="Auto" FontFamily="Microsoft YaHei UI, Consolas"/>
      </Grid>
    </Border>

    <!-- 状态 -->
    <Border Grid.Row="6" Background="#FFFFFF" CornerRadius="6" Padding="6,4" Margin="2,6,0,0">
      <TextBlock x:Name="TxtStatus" Text="就绪" Foreground="#6B7280" TextWrapping="Wrap"/>
    </Border>
  </Grid>

      <!-- 无边框窗口的右下角手动缩放手柄 -->
      <Thumb x:Name="Grip" Width="18" Height="18" HorizontalAlignment="Right" VerticalAlignment="Bottom"
             Cursor="SizeNWSE" Opacity="0.45"/>
    </Grid>
  </Border>
</Window>
'@

$window = [Windows.Markup.XamlReader]::Parse($script:Xaml)

# 无边框窗口没有系统标题栏，任务栏图标要从文件补上。
try {
    $iconPath = Join-Path $script:AppDir 'icon.ico'
    if (Test-Path $iconPath) {
        $window.Icon = [System.Windows.Media.Imaging.BitmapFrame]::Create([Uri]$iconPath)
    }
} catch { }

function Get-Ctl { param([string]$Name) return $window.FindName($Name) }

$txtTarget = Get-Ctl 'TxtTarget'
$btnSettings = Get-Ctl 'BtnSettings'
$chkTop = Get-Ctl 'ChkTop'
$panelSettings = Get-Ctl 'PanelSettings'
$boxBase = Get-Ctl 'BoxBase'
$boxModel = Get-Ctl 'BoxModel'
$boxKey = Get-Ctl 'BoxKey'
$btnSave = Get-Ctl 'BtnSave'
$txtSettingsNote = Get-Ctl 'TxtSettingsNote'
$sldBg = Get-Ctl 'SldBg'
$sldText = Get-Ctl 'SldText'
$sldEdge = Get-Ctl 'SldEdge'
$txtBgValue = Get-Ctl 'TxtBgValue'
$txtTextValue = Get-Ctl 'TxtTextValue'
$txtEdgeValue = Get-Ctl 'TxtEdgeValue'
$boxColor = Get-Ctl 'BoxColor'
$btnColor = Get-Ctl 'BtnColor'
$txtThemeNote = Get-Ctl 'TxtThemeNote'
$rootChrome = Get-Ctl 'RootChrome'
$titleBar = Get-Ctl 'TitleBar'
$titleCard = Get-Ctl 'TitleCard'
$chkToast = Get-Ctl 'ChkToast'
$btnToastPos = Get-Ctl 'BtnToastPos'
$boxToastW = Get-Ctl 'BoxToastW'
$boxToastH = Get-Ctl 'BoxToastH'
$sldToastAlpha = Get-Ctl 'SldToastAlpha'
$txtToastAlpha = Get-Ctl 'TxtToastAlpha'
$boxToastColor = Get-Ctl 'BoxToastColor'
$btnToastApply = Get-Ctl 'BtnToastApply'
$boxToastSeconds = Get-Ctl 'BoxToastSeconds'
$boxSelMask = Get-Ctl 'BoxSelMask'
$sldSelMaskAlpha = Get-Ctl 'SldSelMaskAlpha'
$txtSelMaskAlpha = Get-Ctl 'TxtSelMaskAlpha'
$boxSelBorder = Get-Ctl 'BoxSelBorder'
$boxSelFill = Get-Ctl 'BoxSelFill'
$sldSelFillAlpha = Get-Ctl 'SldSelFillAlpha'
$txtSelFillAlpha = Get-Ctl 'TxtSelFillAlpha'
$btnSelApply = Get-Ctl 'BtnSelApply'
$script:TxtToastAlpha = $txtToastAlpha
$grip = Get-Ctl 'Grip'
$btnMin = Get-Ctl 'BtnMin'
$btnClose = Get-Ctl 'BtnClose'
$btnTextAuto = Get-Ctl 'BtnTextAuto'
$btnTextApply = Get-Ctl 'BtnTextApply'
$boxTextColor = Get-Ctl 'BoxTextColor'
$script:Swatches = @(foreach ($name in @('Sw1', 'Sw2', 'Sw3', 'Sw4', 'Sw5', 'Sw6')) { Get-Ctl $name })
$script:TextSwatches = @(foreach ($name in @('Tx1', 'Tx2', 'Tx3', 'Tx4')) { Get-Ctl $name })
$btnRead = Get-Ctl 'BtnRead'
$btnRegion = Get-Ctl 'BtnRegion'
$chkAuto = Get-Ctl 'ChkAuto'
$btnScope = Get-Ctl 'BtnScope'
$boxInterval = Get-Ctl 'BoxInterval'
$btnPick = Get-Ctl 'BtnPick'
$chkAutoAnswer = Get-Ctl 'ChkAutoAnswer'
$chkAutoAns = Get-Ctl 'ChkAutoAns'
$btnLang = Get-Ctl 'BtnLang'
$btnUiLang = Get-Ctl 'BtnUiLang'
$boxHotRead = Get-Ctl 'BoxHotRead'
$boxHotSel = Get-Ctl 'BoxHotSel'
$boxHotSelD = Get-Ctl 'BoxHotSelD'
$btnHotApply = Get-Ctl 'BtnHotApply'
$boxText = Get-Ctl 'BoxText'
$txtChars = Get-Ctl 'TxtChars'
$btnCopyText = Get-Ctl 'BtnCopyText'
$boxQuestion = Get-Ctl 'BoxQuestion'
$btnAsk = Get-Ctl 'BtnAsk'
$btnClear = Get-Ctl 'BtnClear'
$boxAnswer = Get-Ctl 'BoxAnswer'
$txtAnswerTitle = Get-Ctl 'TxtAnswerTitle'
$btnCopyAnswer = Get-Ctl 'BtnCopyAnswer'
$txtStatus = Get-Ctl 'TxtStatus'

# 初始值
$boxBase.Text = $script:Settings.baseUrl
$boxModel.Text = $script:Settings.model
$boxKey.Password = $script:Settings.apiKey
$boxInterval.Text = "$($script:Settings.intervalSec)"
if ($script:Settings.topmost) { $chkTop.IsChecked = $true; $window.Topmost = $true }

# 快捷键：解析、显示、注册
$script:HotkeyKeyNames = @{
    'SPACE' = 0x20; 'ENTER' = 0x0D; 'TAB' = 0x09; 'ESC' = 0x1B; 'ESCAPE' = 0x1B
    'BACKSPACE' = 0x08; 'DELETE' = 0x2E; 'DEL' = 0x2E; 'INSERT' = 0x2D; 'INS' = 0x2D
    'HOME' = 0x24; 'END' = 0x23; 'PAGEUP' = 0x21; 'PGUP' = 0x21; 'PAGEDOWN' = 0x22; 'PGDN' = 0x22
    'LEFT' = 0x25; 'UP' = 0x26; 'RIGHT' = 0x27; 'DOWN' = 0x28
}
$script:HotkeyKeyLabels = @{
    '32' = 'Space'; '13' = 'Enter'; '9' = 'Tab'; '27' = 'Esc'; '8' = 'Backspace'
    '46' = 'Delete'; '45' = 'Insert'; '36' = 'Home'; '35' = 'End'
    '33' = 'PageUp'; '34' = 'PageDown'; '37' = 'Left'; '38' = 'Up'; '39' = 'Right'; '40' = 'Down'
}
$script:HotkeyDefs = @(
    @{ Id = 1; Setting = 'hotRead';    Action = '读取' },
    @{ Id = 2; Setting = 'hotSelect';  Action = '框选一次' },
    @{ Id = 3; Setting = 'hotSelectD'; Action = '框选并持续' }
)
$script:HotkeyConflicts = @()
$script:HotkeyOk = $false

<# 解析 "Ctrl+Alt+R" 这样的快捷键文本，返回 @{ Mods; Key; Label }；无效返回 $null。 #>
function Convert-HotkeySpec {
    param([string]$Text)
    if (-not $Text) { return $null }
    $parts = @($Text -split '\+' | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
    if ($parts.Count -lt 2) { return $null }
    $mods = 0
    $key = $null
    foreach ($p in $parts) {
        $u = $p.ToUpperInvariant()
        if ($u -eq 'CTRL' -or $u -eq 'CONTROL') { $mods = $mods -bor 2; continue }
        if ($u -eq 'ALT') { $mods = $mods -bor 1; continue }
        if ($u -eq 'SHIFT') { $mods = $mods -bor 4; continue }
        if ($u -eq 'WIN' -or $u -eq 'WINDOWS') { $mods = $mods -bor 8; continue }
        if ($null -ne $key) { return $null }
        $key = $u
    }
    if ($mods -eq 0 -or $null -eq $key) { return $null }
    $vk = $null
    $keyLabel = ''
    if ($key -match '^[A-Z0-9]$') {
        $vk = [int][char]$key
        $keyLabel = $key
    } elseif ($key -match '^F([1-9]|1[0-9]|2[0-4])$') {
        $n = [int]$key.Substring(1)
        $vk = 0x70 + $n - 1
        $keyLabel = "F$n"
    } elseif ($script:HotkeyKeyNames.ContainsKey($key)) {
        $vk = [int]$script:HotkeyKeyNames[$key]
        $keyLabel = $script:HotkeyKeyLabels["$vk"]
    } else {
        return $null
    }
    $label = @()
    if ($mods -band 2) { $label += 'Ctrl' }
    if ($mods -band 1) { $label += 'Alt' }
    if ($mods -band 4) { $label += 'Shift' }
    if ($mods -band 8) { $label += 'Win' }
    $label += $keyLabel
    return @{ Mods = [uint32]$mods; Key = [uint32]$vk; Label = ($label -join '+') }
}

function Get-HotkeyLabel {
    param([string]$SettingName)
    $value = [string]$script:Settings[$SettingName]
    if (-not $value) { return '' }
    $spec = Convert-HotkeySpec $value
    if ($null -eq $spec) { return '' }
    return $spec.Label
}

function Get-HotkeyHint {
    $parts = @()
    $r = Get-HotkeyLabel 'hotRead'; if ($r) { $parts += (Tf '{0} 读取' $r) }
    $s = Get-HotkeyLabel 'hotSelect'; if ($s) { $parts += (Tf '{0} 框选一次' $s) }
    $d = Get-HotkeyLabel 'hotSelectD'; if ($d) { $parts += (Tf '{0} 框选并持续识别' $d) }
    if ($parts.Count -eq 0) { return '' }
    return ($parts -join (T '，'))
}

<# 重新注册三个全局热键；-- 失败项记到 $script:HotkeyConflicts。 #>
function Register-AllHotkeys {
    $script:HotkeyConflicts = @()
    if ($script:SelfHwnd -eq [IntPtr]::Zero) { return }
    foreach ($def in $script:HotkeyDefs) {
        try { [void][ReaderNative]::UnregisterHotKey($script:SelfHwnd, [int]$def.Id) } catch { }
    }
    foreach ($def in $script:HotkeyDefs) {
        $spec = Convert-HotkeySpec ([string]$script:Settings[$def.Setting])
        if ($null -eq $spec) { continue }
        $ok = $false
        try { $ok = [ReaderNative]::RegisterHotKey($script:SelfHwnd, [int]$def.Id, [uint32]$spec.Mods, [uint32]$spec.Key) } catch { $ok = $false }
        if (-not $ok) { $script:HotkeyConflicts += ("{0} {1}" -f (T $def.Action), $spec.Label) }
    }
    $script:HotkeyOk = ($script:HotkeyConflicts.Count -eq 0)
}

if ($HotkeyTest) {
    foreach ($sample in @('Ctrl+Alt+R', 'ctrl+shift+f5', 'Alt+Space', 'Win+D', 'Ctrl+Alt+R+Q', 'R', 'Ctrl+Alt+', 'Ctrl+Alt+F13', '')) {
        $spec = Convert-HotkeySpec $sample
        if ($null -eq $spec) { Write-Output ("BAD  [{0}]" -f $sample) }
        else { Write-Output ("OK   [{0}] -> mods=0x{1:X} key=0x{2:X} label={3}" -f $sample, $spec.Mods, $spec.Key, $spec.Label) }
    }
    exit 0
}

# 读取范围：当前窗口 / 整个屏幕 / 框选区域，主按钮与范围按钮的文字都跟着模式走
function Update-ReadModeUi {
    $readKey = Get-HotkeyLabel 'hotRead'
    $suffix = if ($readKey) { "  $readKey" } else { '' }
    switch ([string]$script:Settings.readMode) {
        'screen' {
            $btnScope.Content = (T '范围：整屏')
            $btnRead.Content = (Tf '读取整个屏幕{0}' $suffix)
        }
        'region' {
            $rw = [int]$script:Settings.regionW
            $rh = [int]$script:Settings.regionH
            $btnScope.Content = (T '范围：选区')
            $btnRead.Content = if ($rw -ge 8 -and $rh -ge 8) { (Tf '读取选区{0}' $suffix) } else { (Tf '读取选区（先框选）{0}' $suffix) }
        }
        default {
            $btnScope.Content = (T '范围：窗口')
            $btnRead.Content = (Tf '读取当前窗口{0}' $suffix)
        }
    }
    $selKey = Get-HotkeyLabel 'hotSelect'
    $seldKey = Get-HotkeyLabel 'hotSelectD'
    $tips = @()
    if ($selKey) { $tips += (Tf '{0} 框选识别一次' $selKey) }
    if ($seldKey) { $tips += (Tf '{0} 框选并持续识别' $seldKey) }
    $btnRegion.ToolTip = if ($tips.Count -gt 0) { $tips -join (T '；') } else { (T '未设置框选快捷键，点按钮使用') }
}

function Get-AnswerLanguagePrompt {
    switch ([string]$script:Settings.answerLang) {
        'en'   { return '【语言要求】无论前文如何要求，请一律用英文（English）回答。' }
        'auto' { return '【语言要求】无论前文如何要求，请用与所给识别文字相同的语言回答。' }
        default { return '【语言要求】无论前文如何要求，请一律用简体中文回答。' }
    }
}

function Update-LangLabel {
    switch ([string]$script:Settings.answerLang) {
        'en'   { $btnLang.Content = 'English' }
        'auto' { $btnLang.Content = (T '跟随原文') }
        default { $btnLang.Content = (T '中文') }
    }
}

function Update-UiLangLabel {
    if ($btnUiLang) { $btnUiLang.Content = if ([string]$script:Settings.uiLang -eq 'en') { 'English' } else { '中文' } }
}

$script:UiSkipNames = @('TxtTarget', 'TxtChars', 'TxtStatus', 'BtnRead', 'BtnScope', 'BtnLang', 'BtnUiLang', 'BtnToastPos', 'TxtBgValue', 'TxtTextValue', 'TxtEdgeValue', 'TxtToastAlpha', 'TxtSelMaskAlpha', 'TxtSelFillAlpha', 'BoxAnswer', 'BoxText', 'BoxQuestion')

function Update-NodeLanguage {
    param($node)
    if ($null -eq $node) { return }
    $name = ''
    try { $name = [string]$node.Name } catch { }
    if ($script:UiSkipNames -notcontains $name) {
        try { if ($node -is [System.Windows.Controls.TextBlock] -and $node.Text) { $node.Text = T ([string]$node.Text) } } catch { }
        try { if ($node.PSObject.Properties['Content'] -and $node.Content -is [string] -and $node.Content -ne '') { $node.Content = T ([string]$node.Content) } } catch { }
        try { if ($node.PSObject.Properties['ToolTip'] -and $node.ToolTip -is [string] -and $node.ToolTip -ne '') { $node.ToolTip = T ([string]$node.ToolTip) } } catch { }
        try { if ($node -is [System.Windows.Window] -and $node.Title) { $node.Title = T ([string]$node.Title) } } catch { }
    }
    $kids = $null
    try { $kids = [System.Windows.LogicalTreeHelper]::GetChildren($node) } catch { $kids = $null }
    if ($kids) { foreach ($k in @($kids)) { if ($null -ne $k) { Update-NodeLanguage $k } } }
}

function Update-UiLanguage {
    try { Update-NodeLanguage $window } catch { }
    try { if ($script:Toast) { Update-NodeLanguage $script:Toast } } catch { }
    Update-ReadModeUi
    Update-LangLabel
    Update-UiLangLabel
    try { Update-ToastPosLabel } catch { }
    Update-TargetLabel
    try { Update-IdleStatus } catch { }
}

$boxHotRead.Text = [string]$script:Settings.hotRead
$boxHotSel.Text = [string]$script:Settings.hotSelect
$boxHotSelD.Text = [string]$script:Settings.hotSelectD
Update-ReadModeUi
$chkAutoAnswer.IsChecked = [bool]$script:Settings.autoAnswer
$chkAutoAns.IsChecked = [bool]$script:Settings.autoAnswer
Update-LangLabel

function Apply-Hotkeys {
    $entries = @(
        @{ Setting = 'hotRead';    Box = $boxHotRead;  Name = '读取' },
        @{ Setting = 'hotSelect';  Box = $boxHotSel;   Name = '框选一次' },
        @{ Setting = 'hotSelectD'; Box = $boxHotSelD;  Name = '框选持续' }
    )
    $seen = @{}
    foreach ($e in $entries) {
        $raw = $e.Box.Text.Trim()
        if (-not $raw) { $script:Settings[$e.Setting] = ''; continue }
        $spec = Convert-HotkeySpec $raw
        if ($null -eq $spec) {
            Set-Status ("快捷键格式不对：{0}（{1}）。示例 Ctrl+Alt+R，至少含 Ctrl / Alt / Shift / Win 之一，键位用字母、数字或 F1-F24。" -f $e.Name, $raw) 'error'
            return
        }
        if ($seen.ContainsKey($spec.Label)) {
            Set-Status ("快捷键重复：{0} 和 {1} 都是 {2}。" -f $seen[$spec.Label], $e.Name, $spec.Label) 'error'
            return
        }
        $seen[$spec.Label] = $e.Name
        $script:Settings[$e.Setting] = $spec.Label
    }
    $null = Save-Settings
    $boxHotRead.Text = [string]$script:Settings.hotRead
    $boxHotSel.Text = [string]$script:Settings.hotSelect
    $boxHotSelD.Text = [string]$script:Settings.hotSelectD
    Register-AllHotkeys
    Update-ReadModeUi
    if ($script:HotkeyConflicts.Count -gt 0) {
        Set-Status ("快捷键已保存，但这些被系统或其他程序占用：{0}" -f (Join-Text $script:HotkeyConflicts)) 'error'
    } elseif (Get-HotkeyHint) {
        Set-Status ("快捷键已保存：{0}。" -f (Get-HotkeyHint)) 'ok'
    } else {
        Set-Status '快捷键已保存（当前未启用任何快捷键）。' 'ok'
    }
}

$btnHotApply.Add_Click({ Apply-Hotkeys })
foreach ($hb in @($boxHotRead, $boxHotSel, $boxHotSelD)) {
    $hb.Add_LostFocus({ param($sender, $e)
        $changed = $false
        if ($boxHotRead.Text.Trim() -ne [string]$script:Settings.hotRead) { $changed = $true }
        if ($boxHotSel.Text.Trim() -ne [string]$script:Settings.hotSelect) { $changed = $true }
        if ($boxHotSelD.Text.Trim() -ne [string]$script:Settings.hotSelectD) { $changed = $true }
        if ($changed) { Apply-Hotkeys }
    })
}

# --------------------------------------------------------------------------
# 外观：透明度与配色
# --------------------------------------------------------------------------

$script:ThemeNodes = @{
    primary = New-Object System.Collections.ArrayList
    muted   = New-Object System.Collections.ArrayList
    card    = New-Object System.Collections.ArrayList
    input   = New-Object System.Collections.ArrayList
    plain   = New-Object System.Collections.ArrayList
    accent  = New-Object System.Collections.ArrayList
    check   = New-Object System.Collections.ArrayList
}

$script:C_Muted = [System.Windows.Media.Color]::FromRgb(0x6B, 0x72, 0x80)
$script:C_Error = [System.Windows.Media.Color]::FromRgb(0xC0, 0x39, 0x2B)
$script:C_Ok = [System.Windows.Media.Color]::FromRgb(0x2E, 0x7D, 0x32)

function Color-Of([object]$brush) {
    if ($brush -is [System.Windows.Media.SolidColorBrush]) { return $brush.Color }
    return $null
}

<# 按 XAML 里的初始颜色给控件分类，之后换配色只改这几组引用。 #>
function Add-ThemeNode([object]$node) {
    $muted = @(
        [System.Windows.Media.Color]::FromRgb(0x6B, 0x72, 0x80),
        [System.Windows.Media.Color]::FromRgb(0x4B, 0x55, 0x63),
        [System.Windows.Media.Color]::FromRgb(0x9A, 0xA1, 0xAB)
    )

    if ($node -is [System.Windows.Controls.TextBlock]) {
        $color = Color-Of $node.Foreground
        if ($null -ne $color -and $muted -contains $color) {
            [void]$script:ThemeNodes.muted.Add($node)
        } else {
            [void]$script:ThemeNodes.primary.Add($node)
        }
    } elseif ($node -is [System.Windows.Controls.Border]) {
        $color = Color-Of $node.Background
        if ($null -ne $color -and ($color -eq [System.Windows.Media.Color]::FromRgb(0xFF, 0xFF, 0xFF) -or $node.Name -eq 'PanelSettings')) {
            [void]$script:ThemeNodes.card.Add($node)
        }
    } elseif ($node -is [System.Windows.Controls.PasswordBox] -or $node -is [System.Windows.Controls.TextBox]) {
        [void]$script:ThemeNodes.input.Add($node)
    } elseif ($node -is [System.Windows.Controls.CheckBox]) {
        # 勾选框的文字走 Foreground，方块本身由系统模板画，这里只修文字颜色。
        [void]$script:ThemeNodes.check.Add($node)
    } elseif ($node -is [System.Windows.Controls.Button]) {
        if ($node.Name -match '^(Sw|Tx)\d$') { return }   # 色块本身保持原色
        $color = Color-Of $node.Background
        if ($null -ne $color -and $color -eq [System.Windows.Media.Color]::FromRgb(0x2F, 0x6F, 0xE0)) {
            [void]$script:ThemeNodes.accent.Add($node)
        } else {
            [void]$script:ThemeNodes.plain.Add($node)
        }
    }
}

function Walk-ThemeTree([object]$node) {
    if ($null -eq $node) { return }
    Add-ThemeNode $node
    if ($node -is [System.Windows.Controls.Panel]) {
        foreach ($child in $node.Children) { Walk-ThemeTree $child }
    } elseif ($node -is [System.Windows.Controls.Decorator]) {
        Walk-ThemeTree $node.Child
    } elseif ($node -is [System.Windows.Controls.ContentControl]) {
        if ($node.Content -is [System.Windows.DependencyObject]) { Walk-ThemeTree $node.Content }
    }
}

Walk-ThemeTree $window.Content


<#
  由底色 + 三个透明度推导整套外观：
  背景只影响底色与卡片（文字仍然清晰）；文字、边框各有自己的 alpha。
#>
function Update-Appearance {
    $base = Convert-HexToColor $script:Settings.themeColor
    if ($null -eq $base) { return $false }

    $bgA = [int]$script:Settings.bgAlpha
    $textA = [int]$script:Settings.textAlpha
    $edgeA = [int]$script:Settings.edgeAlpha

    $dark = (Get-Luminance $base) -lt 0.45
    $white = [System.Windows.Media.Color]::FromRgb(0xFF, 0xFF, 0xFF)
    $ink = [System.Windows.Media.Color]::FromRgb(0x1F, 0x23, 0x28)

    if ($dark) {
        $card = Mix-Color $base $white 0.13
        $script:C_Error = [System.Windows.Media.Color]::FromRgb(0xFF, 0x8A, 0x80)
        $script:C_Ok = [System.Windows.Media.Color]::FromRgb(0x8F, 0xD6, 0x9A)
        $accent = [System.Windows.Media.Color]::FromRgb(0x3D, 0x7B, 0xE8)
    } else {
        $card = Mix-Color $base $white 0.92
        $script:C_Error = [System.Windows.Media.Color]::FromRgb(0xC0, 0x39, 0x2B)
        $script:C_Ok = [System.Windows.Media.Color]::FromRgb(0x2E, 0x7D, 0x32)
        $accent = [System.Windows.Media.Color]::FromRgb(0x2F, 0x6F, 0xE0)
    }

    # 文字色：默认按底色推导（深底白字、浅底墨字），用户自定义时用自定义色。
    $text = if ($dark) { $white } else { $ink }
    if ($script:Settings.textColor) {
        $custom = Convert-HexToColor $script:Settings.textColor
        if ($null -ne $custom) { $text = $custom }
    }
    # 次要文字跟着当前文字色走，自定义文字色时也不会残留旧色调。
    $script:C_Muted = Mix-Color $text $base 0.34
    $edge = Mix-Color $base $text 0.18

    # 内容卡片比窗口底色实一档：背景可以很透，正文所在的表面仍保持可读。
    $cardA = [Math]::Min(100, [int]($bgA + 20))

    # 窗口本体保持全透明，所有可见表面由 RootChrome 画，这样背景透明时文字不受影响。
    $window.Background = [System.Windows.Media.Brushes]::Transparent
    $rootChrome.Background = New-Brush $base $bgA
    $rootChrome.BorderBrush = New-Brush $edge $edgeA

    foreach ($border in $script:ThemeNodes.card) {
        $border.Background = New-Brush $card $cardA
        $border.BorderBrush = New-Brush $edge $edgeA
    }
    foreach ($block in $script:ThemeNodes.primary) {
        $block.Foreground = New-Brush $text $textA
    }
    foreach ($block in $script:ThemeNodes.muted) {
        $block.Foreground = New-Brush $script:C_Muted $textA
    }
    foreach ($box in $script:ThemeNodes.input) {
        $box.Background = New-Brush $card $cardA
        $box.BorderBrush = New-Brush $edge $edgeA
        $box.Foreground = New-Brush $text $textA
    }
    foreach ($button in $script:ThemeNodes.plain) {
        $button.Background = New-Brush $card $cardA
        $button.BorderBrush = New-Brush $edge $edgeA
        $button.Foreground = New-Brush $text $textA
    }
    foreach ($button in $script:ThemeNodes.accent) {
        $button.Background = New-Brush $accent $bgA
        $button.Foreground = New-Brush $white $textA
    }
    foreach ($check in $script:ThemeNodes.check) {
        $check.Foreground = New-Brush $text $textA
    }

    $txtBgValue.Text = "$bgA%"
    $txtTextValue.Text = "$textA%"
    $txtEdgeValue.Text = "$edgeA%"
    if ($boxTextColor) {
        $boxTextColor.Text = ('#{0:X2}{1:X2}{2:X2}' -f $text.R, $text.G, $text.B)
    }
    return $true
}

<# 换配色：只改底色，其余由 Update-Appearance 推导。 #>
function Apply-Theme([string]$Hex) {
    $base = Convert-HexToColor $Hex
    if ($null -eq $base) { return $false }
    $script:Settings.themeColor = ('#{0:X2}{1:X2}{2:X2}' -f $base.R, $base.G, $base.B)
    if ($boxColor) { $boxColor.Text = $script:Settings.themeColor }
    return (Update-Appearance)
}

# 启动时把保存的三档透明度应用到滑块，再整体刷新一次外观。
$sldBg.Value = [Math]::Max(15, [Math]::Min(100, [int]$script:Settings.bgAlpha))
$sldText.Value = [Math]::Max(20, [Math]::Min(100, [int]$script:Settings.textAlpha))
$sldEdge.Value = [Math]::Max(0, [Math]::Min(100, [int]$script:Settings.edgeAlpha))
$script:Settings.bgAlpha = [int]$sldBg.Value
$script:Settings.textAlpha = [int]$sldText.Value
$script:Settings.edgeAlpha = [int]$sldEdge.Value
[void](Update-Appearance)
if ($boxColor) { $boxColor.Text = $script:Settings.themeColor }

# --------------------------------------------------------------------------
# 状态
# --------------------------------------------------------------------------

$script:SelfHwnd = [IntPtr]::Zero
$script:LastTarget = [IntPtr]::Zero
$script:LastTitle = ''
$script:Answer = ''
$script:Asking = $false
$script:Queue = $null
$script:Worker = $null

function Set-Status {
    param([string]$Message, [string]$Tone = 'normal')
    $Message = T $Message
    $txtStatus.Text = $Message
    switch ($Tone) {
        'error' { $txtStatus.Foreground = New-Brush $script:C_Error ([int]$script:Settings.textAlpha) }
        'ok'    { $txtStatus.Foreground = New-Brush $script:C_Ok ([int]$script:Settings.textAlpha) }
        default { $txtStatus.Foreground = New-Brush $script:C_Muted ([int]$script:Settings.textAlpha) }
    }
}

function Update-TargetLabel {
    $txtTarget.Text = if ($script:LastTarget -ne [IntPtr]::Zero -and $script:LastTitle) {
        "→ $($script:LastTitle)"
    } else { (T '（未选择窗口）') }
}

# 记住最近一个「不是自己」的前台窗口，这样点按钮时不会读到自己。
function Remember-Foreground {
    $front = [ReaderNative]::GetForegroundWindow()
    if ($front -eq [IntPtr]::Zero) { return }
    if ($script:SelfHwnd -ne [IntPtr]::Zero -and $front -eq $script:SelfHwnd) { return }
    $title = Get-WindowTitleSafe -Window $front
    if ([string]::IsNullOrWhiteSpace($title)) { return }
    if ($front -ne $script:LastTarget -or $title -ne $script:LastTitle) {
        $script:LastTarget = $front
        $script:LastTitle = $title
        Update-TargetLabel
    }
}

function Do-Read {
    param([switch]$Quiet)
    if (-not $Quiet) { Set-Status '正在读取…' }
    $btnRead.IsEnabled = $false
    try {
        if ($script:Settings.readMode -eq 'region') {
            $rw = [int]$script:Settings.regionW
            $rh = [int]$script:Settings.regionH
            if ($rw -lt 8 -or $rh -lt 8) {
                $selKey = Get-HotkeyLabel 'hotSelect'
                if ($selKey) { throw (Tf '还没有框选区域：按 {0} 框一下。' $selKey) }
                throw (T '还没有框选区域：请先点「框选区域」。')
            }
            $result = Read-ScreenArea -X ([int]$script:Settings.regionX) -Y ([int]$script:Settings.regionY) `
                -W $rw -H $rh -Title (Tf '选区 {0}×{1}' $rw $rh) -MaxWidth $script:Settings.maxWidth
            $script:LastTitle = $result.title
        } elseif ($script:Settings.readMode -eq 'screen') {
            $result = Read-ScreenText -MaxWidth $script:Settings.maxWidth
            $script:LastTitle = (T '整个屏幕')
        } else {
            $targetHwnd = $script:LastTarget
            $front = [ReaderNative]::GetForegroundWindow()
            if ($front -ne [IntPtr]::Zero -and $front -ne $script:SelfHwnd) { $targetHwnd = $front }
            if ($targetHwnd -eq [IntPtr]::Zero) { throw (T '还没有可读的窗口：先在别的窗口里停留一下，再回来点读取。') }

            $result = Read-WindowText -Hwnd ([long]$targetHwnd) -MaxWidth $script:Settings.maxWidth -ForegroundHwnd $front
            $script:LastTarget = [IntPtr]$targetHwnd
            $script:LastTitle = $result.title
        }
        Update-TargetLabel

        $boxText.Text = $result.text
        $txtChars.Text = (Tf '{0} 字 · {1} 行' $result.text.Length $result.lines)
        $note = if ($result.warnings.Count -gt 0) { (Tf '（{0}）' (Join-Text $result.warnings)) } else { '' }
        $proc = if ($result.process) { " [$($result.process)]" } else { '' }
        Set-Status ("已读取：{0}{1}{2}" -f $result.title, $proc, $note) $(if ($result.warnings.Count) { 'normal' } else { 'ok' })
        Invoke-AutoAnswer
    } catch {
        Set-Status ("读取失败：{0}" -f $_.Exception.Message) 'error'
    } finally {
        $btnRead.IsEnabled = $true
    }
}

$window.Add_SourceInitialized({
    $helper = New-Object System.Windows.Interop.WindowInteropHelper($window)
    $script:SelfHwnd = $helper.Handle
    # 截屏时把自己（含半透明窗口）排除掉，取代原来「抓屏前变透明」的闪烁做法
    try { $script:DisplayAffinityOk = [ReaderNative]::SetWindowDisplayAffinity($script:SelfHwnd, 0x11) } catch { $script:DisplayAffinityOk = $false }
    Remember-Foreground

    # 消息钩子必须留一个引用，否则委托被回收后热键按下会崩。
    try {
        $source = [System.Windows.Interop.HwndSource]::FromHwnd($script:SelfHwnd)
        if ($source) {
            $script:HotkeyHook = [System.Windows.Interop.HwndSourceHook]{
                param([IntPtr]$h, [int]$msg, [IntPtr]$w, [IntPtr]$l, [ref]$handled)
                if ($msg -ne 0x0312) { return }
                $handled.Value = $true
                $id = $w.ToInt32()
                switch ($id) {
                    1 { Remember-Foreground; Do-Read }
                    2 { Start-RegionFlow }
                    3 { Start-RegionFlow -Continue }
                    4 { Cancel-RegionFrame }
                }
            }
            $source.AddHook($script:HotkeyHook)
            Register-AllHotkeys
        }
    } catch {
        $script:HotkeyOk = $false
    }
})

# --------------------------------------------------------------------------
# 模型调用（后台运行空间 + 队列，避免卡界面）
# --------------------------------------------------------------------------

$script:WorkerScript = @'
param($Queue, $BaseUrl, $Model, $Key, $SystemPrompt, $UserPrompt)

function Put([string]$Kind, [string]$Text) { $Queue.Enqueue("$Kind" + [char]1 + $Text) }

try {
    Add-Type -AssemblyName System.Net.Http
    $client = New-Object System.Net.Http.HttpClient
    $client.Timeout = [TimeSpan]::FromMinutes(3)
    if ($Key) {
        $client.DefaultRequestHeaders.Authorization =
            New-Object System.Net.Http.Headers.AuthenticationHeaderValue('Bearer', $Key)
    }

    $payload = @{
        model = $Model
        stream = $true
        temperature = 0.3
        messages = @(
            @{ role = 'system'; content = $SystemPrompt },
            @{ role = 'user'; content = $UserPrompt }
        )
    } | ConvertTo-Json -Depth 6 -Compress

    $url = $BaseUrl.TrimEnd('/') + '/chat/completions'
    $request = New-Object System.Net.Http.HttpRequestMessage('POST', $url)
    $request.Content = New-Object System.Net.Http.StringContent($payload, [System.Text.Encoding]::UTF8, 'application/json')

    $response = $client.SendAsync($request, [System.Net.Http.HttpCompletionOption]::ResponseHeadersRead).GetAwaiter().GetResult()
    if (-not $response.IsSuccessStatusCode) {
        $body = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
        if ($body.Length -gt 600) { $body = $body.Substring(0, 600) }
        Put 'e' ("HTTP $([int]$response.StatusCode) $body")
        Put 'x' ''
        return
    }

    $stream = $response.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
    $reader = New-Object System.IO.StreamReader($stream, [System.Text.Encoding]::UTF8)
    while ($null -ne ($line = $reader.ReadLine())) {
        if (-not $line.StartsWith('data:')) { continue }
        $data = $line.Substring(5).Trim()
        if ($data -eq '[DONE]') { break }
        if (-not $data) { continue }
        try { $chunk = $data | ConvertFrom-Json } catch { continue }
        if ($chunk.error -and $chunk.error.message) { Put 'e' ([string]$chunk.error.message); continue }
        $choice = $null
        if ($chunk.choices -and $chunk.choices.Count -gt 0) { $choice = $chunk.choices[0] }
        if ($null -eq $choice) { continue }
        if ($choice.delta -and $choice.delta.content) { Put 'd' ([string]$choice.delta.content) }
    }
    Put 'x' ''
} catch {
    Put 'e' $_.Exception.Message
    Put 'x' ''
}
'@

function Start-Ask {
    param([switch]$Auto)
    if ($script:Asking) { return }
    $question = $boxQuestion.Text.Trim()
    if (-not $question) {
        if ($Auto) { $question = '请说明这段文字在说什么。' }
        else { Set-Status '请输入问题。' 'error'; return }
    }
    if (-not $boxText.Text.Trim()) { Set-Status '请先读取窗口文字。' 'error'; return }
    if (-not $boxKey.Password) { Set-Status '请先在「设置」里填写 API Key。' 'error'; $panelSettings.Visibility = 'Visible'; return }

    $script:Settings.baseUrl = $boxBase.Text.Trim()
    $script:Settings.model = $boxModel.Text.Trim()
    $script:Settings.apiKey = $boxKey.Password
    $null = Save-Settings

    $userPrompt = @(
        "窗口标题：$($script:LastTitle)",
        '以下是该窗口 OCR 识别出的文字（可能有识别错误）：',
        '<<<',
        $boxText.Text,
        '>>>',
        '',
        "问题：$question"
    ) -join "`n"

    $script:Queue = New-Object System.Collections.Concurrent.ConcurrentQueue[string]
    $script:Worker = [powershell]::Create()
    $null = $script:Worker.AddScript($script:WorkerScript).
        AddArgument($script:Queue).
        AddArgument($script:Settings.baseUrl).
        AddArgument($script:Settings.model).
        AddArgument($script:Settings.apiKey).
        AddArgument($script:Settings.systemPrompt + "`n" + (Get-AnswerLanguagePrompt)).
        AddArgument($userPrompt)
    $null = $script:Worker.BeginInvoke()

    $script:Asking = $true
    $script:Answer = ''
    $boxAnswer.Text = ''
    $btnAsk.IsEnabled = $false
    $txtAnswerTitle.Text = (T '回答（生成中…）')
    Set-Status '正在请求模型…'
}

function Complete-Ask {
    $script:Asking = $false
    $btnAsk.IsEnabled = $true
    $txtAnswerTitle.Text = (T '回答')
    try { $script:Worker.Dispose() } catch { }
    $script:Worker = $null
}

<# 读取完成后（开关开着时）不再等用户点「提问」，直接把文字发给模型。 #>
function Invoke-AutoAnswer {
    if (-not $script:Settings.autoAnswer) { return }
    if ($script:Asking) { return }
    if ([string]::IsNullOrWhiteSpace($boxText.Text)) { return }
    Start-Ask -Auto
}

# --------------------------------------------------------------------------
# 定时器：排空流式队列 + 自动读取 + 记住前台窗口
# --------------------------------------------------------------------------

$script:Pump = New-Object System.Windows.Threading.DispatcherTimer
$script:Pump.Interval = [TimeSpan]::FromMilliseconds(40)
$script:Pump.Add_Tick({
    $appended = $false
    if ($script:Queue) {
        $entry = ''
        while ($script:Queue.TryDequeue([ref]$entry)) {
            $split = $entry.IndexOf([char]1)
            $kind = if ($split -ge 0) { $entry.Substring(0, $split) } else { 'd' }
            $text = if ($split -ge 0) { $entry.Substring($split + 1) } else { $entry }
            switch ($kind) {
                'd' { $script:Answer += $text; $appended = $true }
                'e' { Set-Status ("模型返回错误：{0}" -f $text) 'error' }
                'x' {
                    Complete-Ask
                    if ($script:Settings.toastOn -and $script:Answer) {
                        try { Show-AnswerToast $script:Answer }
                        catch { Set-Status ("弹窗显示失败：{0}" -f $_.Exception.Message) 'error' }
                    }
                }
            }
        }
    }
    if ($appended) {
        $boxAnswer.Text = $script:Answer
        $boxAnswer.ScrollToEnd()
        Set-Status ("回答中… 已 {0} 字" -f $script:Answer.Length)
    }
})
$script:Pump.Start()

# 仅供自检：往队列里塞一段假回答，走一遍「提问 → 流式 → 弹窗」链路
if ($AnswerTest) {
    $script:Settings.toastOn = $true
    $chkToast.IsChecked = $true
    $script:Answer = ''
    $script:Asking = $true
    $script:Queue = New-Object System.Collections.Concurrent.ConcurrentQueue[string]
    $sample = "这是模拟的回答，用来验证回答弹窗的链路是否通。`n如果屏幕上出现了这个弹窗，说明提问后的弹窗是正常的。"
    for ($i = 0; $i -lt $sample.Length; $i += 8) {
        $piece = $sample.Substring($i, [Math]::Min(8, $sample.Length - $i))
        $script:Queue.Enqueue('d' + [char]1 + $piece)
    }
    $script:Queue.Enqueue('x' + [char]1 + '')
}

# 仅供自检：验证「读后即答」开关确实会在读取完成后自动发起提问（不联网）
if ($AutoAnswerTest) {
    $script:Settings.autoAnswer = $true
    $script:Settings.answerLang = 'en'
    $script:Settings.apiKey = 'sk-test'
    $boxKey.Password = 'sk-test'
    $script:Settings.baseUrl = 'http://127.0.0.1:9/v1'
    $boxText.Text = '测试文本 test text'
    $boxQuestion.Text = ''
    $script:LastTitle = '自检'
    Invoke-AutoAnswer
    $started = [bool]$script:Asking
    $prompt = Get-AnswerLanguagePrompt
    if ($script:Worker) { try { $script:Worker.Stop(); $script:Worker.Dispose() } catch { }; $script:Worker = $null }
    $script:Asking = $false
    [pscustomobject]@{ ok = $started; asking = $started; lang = $script:Settings.answerLang; prompt = $prompt } | ConvertTo-Json | Write-Output
    exit 0
}

# 仅供自检：验证选区拖动/缩放的边界数学（移动、四角缩放、贴边与最小尺寸）
if ($FrameTest) {
    $script:Settings.readMode = 'region'
    $start = @{ x = 300; y = 200; w = 600; h = 400; vx = 0; vy = 0; vw = 2560; vh = 1600 }
    $script:Settings.regionX = 300; $script:Settings.regionY = 200
    $script:Settings.regionW = 600; $script:Settings.regionH = 400
    Apply-RegionFrameDrag 'move' $start 200 100
    $moved = @($script:Settings.regionX, $script:Settings.regionY, $script:Settings.regionW, $script:Settings.regionH)
    $start2 = @{ x = 500; y = 300; w = 600; h = 400; vx = 0; vy = 0; vw = 2560; vh = 1600 }
    Apply-RegionFrameDrag 'se' $start2 80 40
    $resized = @($script:Settings.regionX, $script:Settings.regionY, $script:Settings.regionW, $script:Settings.regionH)
    $start3 = @{ x = 500; y = 300; w = 680; h = 440; vx = 0; vy = 0; vw = 2560; vh = 1600 }
    Apply-RegionFrameDrag 'nw' $start3 -10000 -10000
    $clamped = @($script:Settings.regionX, $script:Settings.regionY, $script:Settings.regionW, $script:Settings.regionH)
    $start4 = @{ x = 500; y = 300; w = 680; h = 440; vx = 0; vy = 0; vw = 2560; vh = 1600 }
    Apply-RegionFrameDrag 'e' $start4 -10000 0
    $tiny = @($script:Settings.regionX, $script:Settings.regionY, $script:Settings.regionW, $script:Settings.regionH)
    $ok = ($moved[0] -eq 500 -and $moved[1] -eq 300 -and $moved[2] -eq 600 -and $moved[3] -eq 400 -and
           $resized[0] -eq 500 -and $resized[1] -eq 300 -and $resized[2] -eq 680 -and $resized[3] -eq 440 -and
           $clamped[0] -eq 0 -and $clamped[1] -eq 0 -and $clamped[2] -eq 1180 -and $clamped[3] -eq 740 -and
           $tiny[2] -eq 24)
    [pscustomobject]@{ ok = $ok; moved = $moved; resized = $resized; clamped = $clamped; tinyW = $tiny[2] } | ConvertTo-Json | Write-Output
    exit 0
}

$script:Watch = New-Object System.Windows.Threading.DispatcherTimer
$script:Watch.Interval = [TimeSpan]::FromMilliseconds(700)
$script:Watch.Add_Tick({
    if ($chkTop.IsChecked) { $window.Topmost = $true } else { $window.Topmost = $false }
    Remember-Foreground
})
$script:Watch.Start()

$script:Auto = New-Object System.Windows.Threading.DispatcherTimer
$script:Auto.Interval = [TimeSpan]::FromSeconds([Math]::Max(2, [int]$script:Settings.intervalSec))
$script:Auto.Add_Tick({
    if (-not $chkAuto.IsChecked) { return }
    if ($script:Asking) { return }
    Remember-Foreground
    if ($script:LastTarget -ne [IntPtr]::Zero) { Do-Read -Quiet }
})
$script:Auto.Start()

# --------------------------------------------------------------------------
# 事件
# --------------------------------------------------------------------------

$btnSettings.Add_Click({
    $panelSettings.Visibility = if ($panelSettings.Visibility -eq 'Visible') { 'Collapsed' } else { 'Visible' }
})

$btnSave.Add_Click({
    if (Save-Settings) { Set-Status '设置已保存到本机 settings.json。' 'ok' }
    else { Set-Status '设置保存失败（目录不可写）。' 'error' }
})

# 所有设置项改完自动落盘
foreach ($ctl in @($boxBase, $boxModel, $boxKey, $boxInterval)) {
    $ctl.Add_LostFocus({ param($sender, $e) $null = Save-Settings })
}
$boxColor.Add_LostFocus({ param($sender, $e)
    if ($boxColor.Text.Trim() -and $boxColor.Text.Trim() -ne [string]$script:Settings.themeColor) { Set-ThemeFromBox }
})
$boxTextColor.Add_LostFocus({ param($sender, $e)
    $v = $boxTextColor.Text.Trim()
    if ($v -and $v -ne [string]$script:Settings.textColor) { Set-TextColorFromBox }
})

# 三档透明度滑块：拖动即时生效，互不影响。
$sldBg.Add_ValueChanged({
    if ($null -eq $sldBg) { return }
    $script:Settings.bgAlpha = [int]$sldBg.Value
    [void](Update-Appearance)
    $null = Save-Settings
})

$sldText.Add_ValueChanged({
    if ($null -eq $sldText) { return }
    $script:Settings.textAlpha = [int]$sldText.Value
    [void](Update-Appearance)
    $null = Save-Settings
})

$sldEdge.Add_ValueChanged({
    if ($null -eq $sldEdge) { return }
    $script:Settings.edgeAlpha = [int]$sldEdge.Value
    [void](Update-Appearance)
    $null = Save-Settings
})

# 色块：点一下换整套配色
foreach ($swatch in $script:Swatches) {
    $swatch.Add_Click({
        param($sender, $e)
        $hex = [string]$sender.Tag
        if (-not $hex) { return }
        if (Apply-Theme $hex) {
            $null = Save-Settings
            Set-Status "配色已切换为 $($script:Settings.themeColor)" 'ok'
        }
    })
}

function Set-ThemeFromBox {
    $hex = $boxColor.Text
    if (Apply-Theme $hex) {
        $null = Save-Settings
        Set-Status "配色已切换为 $($script:Settings.themeColor)" 'ok'
    } else {
        Set-Status '颜色格式不对，请用 #RRGGBB（例如 #2B3038）。' 'error'
    }
}

$btnColor.Add_Click({ Set-ThemeFromBox })

$boxColor.Add_KeyDown({
    param($sender, $e)
    if ($e.Key -eq [System.Windows.Input.Key]::Enter) {
        $e.Handled = $true
        Set-ThemeFromBox
    }
})

# 文字色：自动（跟随配色推导）或自定义
function Set-TextColorFromBox {
    $hex = $boxTextColor.Text
    if ($null -eq (Convert-HexToColor $hex)) {
        Set-Status '文字色格式不对，请用 #RRGGBB（例如 #FFD166）。' 'error'
        return
    }
    $base = Convert-HexToColor $hex
    $script:Settings.textColor = ('#{0:X2}{1:X2}{2:X2}' -f $base.R, $base.G, $base.B)
    [void](Update-Appearance)
    $null = Save-Settings
    Set-Status "文字色已设为 $($script:Settings.textColor)" 'ok'
}

$btnTextApply.Add_Click({ Set-TextColorFromBox })

$boxTextColor.Add_KeyDown({
    param($sender, $e)
    if ($e.Key -eq [System.Windows.Input.Key]::Enter) {
        $e.Handled = $true
        Set-TextColorFromBox
    }
})

$btnTextAuto.Add_Click({
    $script:Settings.textColor = ''
    [void](Update-Appearance)
    $null = Save-Settings
    Set-Status '文字色：自动（由配色推导）' 'ok'
})

foreach ($swatch in $script:TextSwatches) {
    $swatch.Add_Click({
        param($sender, $e)
        $hex = [string]$sender.Tag
        if (-not $hex) { return }
        $base = Convert-HexToColor $hex
        if ($null -eq $base) { return }
        $script:Settings.textColor = ('#{0:X2}{1:X2}{2:X2}' -f $base.R, $base.G, $base.B)
        [void](Update-Appearance)
        $null = Save-Settings
        Set-Status "文字色已设为 $($script:Settings.textColor)" 'ok'
    })
}

$btnRead.Add_Click({ Do-Read })

$btnAsk.Add_Click({ Start-Ask })

$btnClear.Add_Click({
    $boxQuestion.Clear(); $boxAnswer.Clear(); $script:Answer = ''
    $txtAnswerTitle.Text = (T '回答')
    Set-Status '已清空问题与回答。'
})

$btnCopyText.Add_Click({
    if ($boxText.Text) { [System.Windows.Clipboard]::SetText($boxText.Text); Set-Status '已复制窗口文字。' 'ok' }
})

$btnCopyAnswer.Add_Click({
    if ($boxAnswer.Text) { [System.Windows.Clipboard]::SetText($boxAnswer.Text); Set-Status '已复制回答。' 'ok' }
})

$chkTop.Add_Click({
    $window.Topmost = [bool]$chkTop.IsChecked
    $null = Save-Settings
})

# --------------------------------------------------------------------------
# 回答弹窗：把模型回答单独显示在屏幕某个角落
# --------------------------------------------------------------------------

$script:ToastXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="回答" WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        ShowInTaskbar="False" Topmost="True" ResizeMode="NoResize" ShowActivated="False"
        Width="420" Height="280" MinWidth="200" MinHeight="120">
  <Border x:Name="ToastChrome" CornerRadius="10" BorderThickness="1">
    <Grid>
      <Grid.RowDefinitions>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="*"/>
      </Grid.RowDefinitions>
      <Grid x:Name="ToastHead" Margin="12,9,8,6">
        <Grid.ColumnDefinitions>
          <ColumnDefinition Width="*"/>
          <ColumnDefinition Width="Auto"/>
        </Grid.ColumnDefinitions>
        <TextBlock x:Name="TxtToastTitle" Text="回答" FontWeight="SemiBold" VerticalAlignment="Center"/>
        <Button x:Name="BtnToastClose" Grid.Column="1" Content="×" Width="26" Height="22" Padding="0"
                Background="Transparent" BorderThickness="0" Cursor="Hand" ToolTip="关闭"/>
      </Grid>
      <TextBox x:Name="ToastBody" Grid.Row="1" Margin="12,0,10,10" IsReadOnly="True" TextWrapping="Wrap"
               BorderThickness="0" Background="Transparent" VerticalScrollBarVisibility="Auto"
               HorizontalScrollBarVisibility="Disabled" IsTabStop="False"/>
    </Grid>
  </Border>
</Window>
'@

$script:Toast = [System.Windows.Markup.XamlReader]::Parse($script:ToastXaml)
$script:ToastChrome = $script:Toast.FindName('ToastChrome')
$script:ToastBody = $script:Toast.FindName('ToastBody')
$script:ToastTitle = $script:Toast.FindName('TxtToastTitle')
$script:ToastClose = $script:Toast.FindName('BtnToastClose')
$script:ToastClose.Add_Click({ Hide-ToastWithAnimation })

# ---- 淡入 / 淡出 + 停留计时 ----
$script:ToastTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:ToastTimer.Add_Tick({
    $script:ToastTimer.Stop()
    Hide-ToastWithAnimation
})

function Stop-ToastAnimation {
    $script:Toast.BeginAnimation([System.Windows.Window]::OpacityProperty, $null)
    $script:Toast.BeginAnimation([System.Windows.Window]::LeftProperty, $null)
    $script:Toast.BeginAnimation([System.Windows.Window]::TopProperty, $null)
}

function Show-ToastWithAnimation {
    Stop-ToastAnimation
    $script:Toast.Opacity = 1.0
    $script:Toast.Show()

    $ease = New-Object System.Windows.Media.Animation.CubicEase
    $ease.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseOut
    $dur = [TimeSpan]::FromMilliseconds(240)

    $fade = New-Object System.Windows.Media.Animation.DoubleAnimation(0.0, 1.0, $dur)
    $fade.EasingFunction = $ease
    $script:Toast.BeginAnimation([System.Windows.Window]::OpacityProperty, $fade)

    # 顺着停靠方向轻微滑入：顶部停靠从上方下来，其余从下方上来
    $offset = 22.0
    $top = [double]$script:Toast.Top
    $from = if ($script:Settings.toastPos -eq 'tl' -or $script:Settings.toastPos -eq 'tr') { $top - $offset } else { $top + $offset }
    $slide = New-Object System.Windows.Media.Animation.DoubleAnimation($from, $top, $dur)
    $slide.EasingFunction = $ease
    $script:Toast.BeginAnimation([System.Windows.Window]::TopProperty, $slide)
}

function Hide-ToastWithAnimation {
    if ($null -eq $script:Toast -or -not $script:Toast.IsVisible) { return }
    $script:ToastTimer.Stop()

    $ease = New-Object System.Windows.Media.Animation.CubicEase
    $ease.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseIn
    $dur = [TimeSpan]::FromMilliseconds(180)

    $fade = New-Object System.Windows.Media.Animation.DoubleAnimation([double]$script:Toast.Opacity, 0.0, $dur)
    $fade.EasingFunction = $ease
    $fade.Add_Completed({
        try { $script:Toast.Hide() } catch { }
        Stop-ToastAnimation
        $script:Toast.Opacity = 1.0
    })
    $script:Toast.BeginAnimation([System.Windows.Window]::OpacityProperty, $fade)
}

function Start-ToastTimer {
    $script:ToastTimer.Stop()
    $sec = [int]$script:Settings.toastSeconds
    if ($sec -le 0) { return }
    $script:ToastTimer.Interval = [TimeSpan]::FromSeconds([Math]::Max(1, $sec))
    $script:ToastTimer.Start()
}

$script:ToastPositions = @('br', 'bl', 'tr', 'tl', 'center')
$script:ToastPosLabels = @{ br = '右下'; bl = '左下'; tr = '右上'; tl = '左上'; center = '居中' }

function Get-ToastTextColor {
    param([string]$Hex)
    $color = Convert-HexToColor $Hex
    if ((Get-Luminance $color) -gt 0.55) { return [System.Windows.Media.Color]::FromArgb(255, 26, 30, 36) }
    return [System.Windows.Media.Color]::FromArgb(255, 255, 255, 255)
}

function Update-ToastAppearance {
    $hex = [string]$script:Settings.toastColor
    if (-not $hex) { $hex = '#1F2430' }
    $bg = Convert-HexToColor $hex
    $alpha = [Math]::Min(100, [Math]::Max(20, [int]$script:Settings.toastAlpha))
    $text = Get-ToastTextColor $hex
    $txtA = [Math]::Min(100, $alpha + 8)

    $script:ToastChrome.Background = New-Brush $bg $alpha
    $script:ToastChrome.BorderBrush = New-Brush (Mix-Color $text $bg 0.32) ([Math]::Max(0, $alpha - 24))
    $script:ToastBody.Foreground = New-Brush $text $txtA
    $script:ToastBody.CaretBrush = New-Brush $text $txtA
    $script:ToastTitle.Foreground = New-Brush $text $txtA
    $script:ToastClose.Foreground = New-Brush $text $txtA
    if ($null -ne $script:TxtToastAlpha) { $script:TxtToastAlpha.Text = "$alpha%" }
}

function Update-ToastGeometry {
    $wa = [System.Windows.SystemParameters]::WorkArea
    $w = [Math]::Max(200, [Math]::Min([int]$script:Settings.toastW, [int]$wa.Width - 40))
    $h = [Math]::Max(120, [Math]::Min([int]$script:Settings.toastH, [int]$wa.Height - 40))
    $m = 24
    switch ([string]$script:Settings.toastPos) {
        'bl' { $l = $wa.Left + $m; $t = $wa.Bottom - $h - $m }
        'tr' { $l = $wa.Right - $w - $m; $t = $wa.Top + $m }
        'tl' { $l = $wa.Left + $m; $t = $wa.Top + $m }
        'center' { $l = [int]($wa.Left + ($wa.Width - $w) / 2); $t = [int]($wa.Top + ($wa.Height - $h) / 2) }
        default { $l = $wa.Right - $w - $m; $t = $wa.Bottom - $h - $m }
    }
    $script:Toast.Width = $w
    $script:Toast.Height = $h
    $script:Toast.Left = $l
    $script:Toast.Top = $t
}

function Show-AnswerToast {
    param([string]$Text)
    if (-not $script:Settings.toastOn) { return }
    if ([string]::IsNullOrWhiteSpace($Text)) { return }

    $wasVisible = $script:Toast.IsVisible
    $script:ToastBody.Text = $Text
    $script:ToastBody.ScrollToHome()
    Update-ToastAppearance
    Update-ToastGeometry

    if ($wasVisible) {
        # 已经显示着：不重播入场动画，只刷新内容、重置停留时间
        Stop-ToastAnimation
        $script:Toast.Opacity = 1.0
        $script:Toast.Topmost = $true
    } else {
        Show-ToastWithAnimation
    }
    Start-ToastTimer
}

function Update-ToastPosLabel {
    $label = $script:ToastPosLabels[[string]$script:Settings.toastPos]
    if (-not $label) { $label = '右下' }
    $btnToastPos.Content = (Tf '位置：{0}' (T $label))
}

function Sync-ToastFromBoxes {
    $w = 0
    $h = 0
    if ([int]::TryParse($boxToastW.Text, [ref]$w) -and $w -ge 200) { $script:Settings.toastW = $w }
    if ([int]::TryParse($boxToastH.Text, [ref]$h) -and $h -ge 120) { $script:Settings.toastH = $h }
    $ts = 0
    if ([int]::TryParse($boxToastSeconds.Text, [ref]$ts) -and $ts -ge 0) { $script:Settings.toastSeconds = [Math]::Min(600, $ts) }
    $script:Settings.toastAlpha = [int]$sldToastAlpha.Value
    $hex = $boxToastColor.Text.Trim()
    if ($hex -match '^#[0-9A-Fa-f]{6}$') { $script:Settings.toastColor = $hex }
    Update-ToastAppearance
    if ($script:Toast.IsVisible) { Update-ToastGeometry }
}

# 初始化控件状态
$chkToast.IsChecked = [bool]$script:Settings.toastOn
$boxToastW.Text = [string]$script:Settings.toastW
$boxToastH.Text = [string]$script:Settings.toastH
$boxToastColor.Text = [string]$script:Settings.toastColor
$boxToastSeconds.Text = [string]$script:Settings.toastSeconds
$sldToastAlpha.Value = [Math]::Min(100, [Math]::Max(20, [int]$script:Settings.toastAlpha))
$script:TxtToastAlpha.Text = "$([int]$sldToastAlpha.Value)%"
Update-ToastPosLabel
Update-ToastAppearance

# 仅供自检：直接弹一条示例回答，用来检查外观与位置
if ($ToastTest) {
    $script:Settings.toastOn = $true
    $script:ToastBody.Text = @'
这是回答弹窗的预览文本。
· 位置、底色、大小、不透明度都能在「设置」里调整。
· 点右上角 × 关闭；再问一次会在原地刷新内容。
'@
    Update-ToastAppearance
    Update-ToastGeometry
    Show-ToastWithAnimation
    Start-ToastTimer
}
$chkToast.Add_Click({
    $script:Settings.toastOn = [bool]$chkToast.IsChecked
    $null = Save-Settings
    if ($script:Settings.toastOn) { Set-Status '回答弹窗已开启：回答生成完会显示在屏幕上。' }
    else { Set-Status '回答弹窗已关闭。'; Hide-ToastWithAnimation }
})

$btnToastPos.Add_Click({
    $idx = [Array]::IndexOf($script:ToastPositions, [string]$script:Settings.toastPos)
    if ($idx -lt 0) { $idx = 0 }
    $script:Settings.toastPos = $script:ToastPositions[($idx + 1) % $script:ToastPositions.Count]
    Update-ToastPosLabel
    $null = Save-Settings
    if ($script:Toast.IsVisible) { Update-ToastGeometry }
    Set-Status ("弹窗位置：" + $script:ToastPosLabels[$script:Settings.toastPos])
})

$btnToastApply.Add_Click({
    try { Sync-ToastFromBoxes; $null = Save-Settings; Set-Status '弹窗外观已更新。' 'ok' }
    catch { Set-Status ("弹窗设置失败：{0}" -f $_.Exception.Message) 'error' }
})

$sldToastAlpha.Add_ValueChanged({
    $script:TxtToastAlpha.Text = "$([int]$sldToastAlpha.Value)%"
    if ($null -ne $script:Toast -and $script:Settings) {
        $script:Settings.toastAlpha = [int]$sldToastAlpha.Value
        Update-ToastAppearance
    }
})
$sldToastAlpha.Add_LostMouseCapture({ $null = Save-Settings })

$boxToastW.Add_LostFocus({ try { Sync-ToastFromBoxes; $null = Save-Settings } catch { } })
$boxToastH.Add_LostFocus({ try { Sync-ToastFromBoxes; $null = Save-Settings } catch { } })
$boxToastSeconds.Add_LostFocus({ try { Sync-ToastFromBoxes; $null = Save-Settings } catch { } })

# ---- 框选外观 ----
function Sync-SelFromBoxes {
    $hex = $boxSelMask.Text.Trim()
    if ($hex -match '^#[0-9A-Fa-f]{6}$') { $script:Settings.selMaskColor = $hex }
    $hex = $boxSelBorder.Text.Trim()
    if ($hex -match '^#[0-9A-Fa-f]{6}$') { $script:Settings.selBorderColor = $hex }
    $hex = $boxSelFill.Text.Trim()
    if ($hex -match '^#[0-9A-Fa-f]{6}$') { $script:Settings.selFillColor = $hex }
    $script:Settings.selMaskAlpha = [int]$sldSelMaskAlpha.Value
    $script:Settings.selFillAlpha = [int]$sldSelFillAlpha.Value
}

$boxSelMask.Text = [string](Get-SelSetting 'selMaskColor' '#000000')
$boxSelBorder.Text = [string](Get-SelSetting 'selBorderColor' '#409EFF')
$boxSelFill.Text = [string](Get-SelSetting 'selFillColor' '#409EFF')
$sldSelMaskAlpha.Value = [Math]::Min(100, [Math]::Max(0, [int](Get-SelSetting 'selMaskAlpha' 38)))
$sldSelFillAlpha.Value = [Math]::Min(100, [Math]::Max(0, [int](Get-SelSetting 'selFillAlpha' 14)))
$txtSelMaskAlpha.Text = "$([int]$sldSelMaskAlpha.Value)%"
$txtSelFillAlpha.Text = "$([int]$sldSelFillAlpha.Value)%"

$btnSelApply.Add_Click({
    try {
        Sync-SelFromBoxes
        $null = Save-Settings
        Update-RegionMarker
        Set-Status '框选外观已更新（下次框选生效）。' 'ok'
    } catch { Set-Status ("框选外观设置失败：{0}" -f $_.Exception.Message) 'error' }
})

$sldSelMaskAlpha.Add_ValueChanged({
    $txtSelMaskAlpha.Text = "$([int]$sldSelMaskAlpha.Value)%"
    if ($null -ne $script:Settings) { $script:Settings.selMaskAlpha = [int]$sldSelMaskAlpha.Value }
    Update-RegionMarker
})
$sldSelFillAlpha.Add_ValueChanged({
    $txtSelFillAlpha.Text = "$([int]$sldSelFillAlpha.Value)%"
    if ($null -ne $script:Settings) { $script:Settings.selFillAlpha = [int]$sldSelFillAlpha.Value }
})
$sldSelMaskAlpha.Add_LostMouseCapture({ $null = Save-Settings })
$sldSelFillAlpha.Add_LostMouseCapture({ $null = Save-Settings })
$boxSelMask.Add_LostFocus({ try { Sync-SelFromBoxes; $null = Save-Settings } catch { } })
$boxSelBorder.Add_LostFocus({ try { Sync-SelFromBoxes; $null = Save-Settings } catch { } })
$boxSelFill.Add_LostFocus({ try { Sync-SelFromBoxes; $null = Save-Settings } catch { } })

# 无边框窗口的自绘拖动（不依赖 Window.DragMove，它在无边框+透明窗口上会抛异常）。
# 两个可拖区域：整条标题卡片 + 窗口外圈的留白（RootChrome 自己的背景）。
$script:DragState = $null

function Start-WindowDrag {
    param($Element, $EventArgs)
    if ($EventArgs.ButtonState -ne [System.Windows.Input.MouseButtonState]::Pressed) { return }
    try {
        $screen = $window.PointToScreen($EventArgs.GetPosition($window))
        # PointToScreen 给的是物理像素，Left/Top 是 DIP，按 DPI 换回 1:1 跟随
        $dpi = [System.Windows.Media.VisualTreeHelper]::GetDpi($window)
        $script:DragState = @{
            screenX = [double]$screen.X
            screenY = [double]$screen.Y
            scaleX  = if ($dpi.DpiScaleX -gt 0) { $dpi.DpiScaleX } else { 1.0 }
            scaleY  = if ($dpi.DpiScaleY -gt 0) { $dpi.DpiScaleY } else { 1.0 }
            left    = [double]$window.Left
            top     = [double]$window.Top
        }
        [void]$Element.CaptureMouse()
        $EventArgs.Handled = $true
    } catch {
        $script:DragState = $null
        Set-Status ("拖动开始时出错：{0}" -f $_.Exception.Message) 'error'
    }
}

function Update-WindowDrag {
    param($Element, $EventArgs)
    if ($null -eq $script:DragState) { return }
    if ($EventArgs.LeftButton -ne [System.Windows.Input.MouseButtonState]::Pressed) {
        $script:DragState = $null
        try { [void]$Element.ReleaseMouseCapture() } catch { }
        return
    }
    try {
        $screen = $window.PointToScreen($EventArgs.GetPosition($window))
        $dx = ($screen.X - $script:DragState.screenX) / $script:DragState.scaleX
        $dy = ($screen.Y - $script:DragState.screenY) / $script:DragState.scaleY
        $window.Left = $script:DragState.left + $dx
        $window.Top = $script:DragState.top + $dy
    } catch {
        $script:DragState = $null
    }
}

function End-WindowDrag {
    param($Element, $EventArgs)
    $script:DragState = $null
    try { [void]$Element.ReleaseMouseCapture() } catch { }
    $EventArgs.Handled = $true
}

# 标题卡片本身不做拖动（和下面的外圈处理器会抢同一次拖动，导致窗口抖动）；
# 只剩窗口外圈那一圈留白可拖。
# 外圈留白：只有当点击落在 RootChrome 自己的背景上才拖，点控件不受影响
$rootChrome.Add_MouseLeftButtonDown({
    param($sender, $e)
    if ($e.OriginalSource -ne $rootChrome) { return }
    Start-WindowDrag $rootChrome $e
})
$rootChrome.Add_MouseMove({ param($sender, $e) Update-WindowDrag $rootChrome $e })
$rootChrome.Add_MouseLeftButtonUp({ param($sender, $e) End-WindowDrag $rootChrome $e })
$btnMin.Add_Click({
    $window.WindowState = [System.Windows.WindowState]::Minimized
})

$btnClose.Add_Click({
    $window.Close()
})

$grip.Add_DragDelta({
    param($sender, $e)
    $window.Width = [Math]::Max(380, $window.Width + $e.HorizontalChange)
    $window.Height = [Math]::Max(460, $window.Height + $e.VerticalChange)
})

$chkAuto.Add_Click({
    if ($chkAuto.IsChecked) { Set-Status ("自动读取已开启，每 {0} 秒。" -f [int]$boxInterval.Text) } else { Set-Status '自动读取已关闭。' }
    Update-RegionMarker
})
# 不管状态是点出来还是脚本改的（框选持续会把勾选打开），事件都要同步遮罩
$chkAuto.Add_Checked({ Update-RegionMarker })
$chkAuto.Add_Unchecked({ Update-RegionMarker })

# 读后即答：设置里的开关和工具行上的「读后即答」是同一个状态
$chkAutoAnswer.Add_Click({
    $on = [bool]$chkAutoAnswer.IsChecked
    $script:Settings.autoAnswer = $on
    $chkAutoAns.IsChecked = $on
    $null = Save-Settings
    if ($on) { Set-Status '读取后自动回答已开启：读完就把文字交给模型，不用再点提问。' }
    else { Set-Status '读取后自动回答已关闭。' }
})

$chkAutoAns.Add_Click({
    $on = [bool]$chkAutoAns.IsChecked
    $script:Settings.autoAnswer = $on
    $chkAutoAnswer.IsChecked = $on
    $null = Save-Settings
    if ($on) { Set-Status '读后即答已开启：读取完成后自动回答。' }
    else { Set-Status '读后即答已关闭。' }
})

# 回答语言：点一下在 中文 / English / 跟随原文 之间切换
$btnLang.Add_Click({
    switch ([string]$script:Settings.answerLang) {
        'zh' { $script:Settings.answerLang = 'en' }
        'en' { $script:Settings.answerLang = 'auto' }
        default { $script:Settings.answerLang = 'zh' }
    }
    Update-LangLabel
    $null = Save-Settings
    $label = switch ([string]$script:Settings.answerLang) { 'en' { 'English' }; 'auto' { (T '跟随原文') }; default { '简体中文' } }
    Set-Status ("回答语言：{0}" -f $label) 'ok'
})

# 界面语言：中文 / English
$btnUiLang.Add_Click({
    $script:Settings.uiLang = if ([string]$script:Settings.uiLang -eq 'en') { 'zh' } else { 'en' }
    $null = Save-Settings
    Update-UiLanguage
    if ([string]$script:Settings.uiLang -eq 'en') { $txtStatus.Text = 'Interface language: English' }
    else { $txtStatus.Text = '界面语言已切回中文' }
})

# 读取范围按钮：点一下循环 当前窗口 → 整个屏幕 → 框选区域
$btnScope.Add_Click({
    switch ($script:Settings.readMode) {
        'window' { $script:Settings.readMode = 'screen' }
        'screen' { $script:Settings.readMode = 'region' }
        default  { $script:Settings.readMode = 'window' }
    }
    Update-ReadModeUi
    $null = Save-Settings
    Update-RegionMarker

    switch ($script:Settings.readMode) {
        'screen' {
            Set-Status '读取范围：整个屏幕（读取时本窗口会短暂隐藏一下）'
        }
        'region' {
            $rw = [int]$script:Settings.regionW
            $rh = [int]$script:Settings.regionH
            if ($rw -lt 8 -or $rh -lt 8) {
                # 还没有选区，直接进入框选，免得停在一个不可用的状态
                Start-RegionFlow
            } else {
                Set-Status ("读取范围：选区 {0}×{1}（点「框选区域」可重新框）" -f $rw, $rh)
            }
        }
        default {
            Set-Status '读取范围：当前窗口'
        }
    }
})

# 框选：拖框后识别一次
$btnRegion.Add_Click({ Start-RegionFlow })

<# 框选流程：冻结屏幕 → 拖框 → 存选区 → 读一次（可选持续）。 #>
function Start-RegionFlow {
    param([switch]$Continue)

    if ($script:Selecting) { return }
    $script:Selecting = $true
    Update-RegionMarker
    $wasTopmost = $window.Topmost
    try {
        $window.Topmost = $false      # 让选择窗盖在最上面，别被自己的置顶挡住
        $choice = Select-ScreenRegion
    } catch {
        Set-Status ("框选失败：{0}" -f $_.Exception.Message) 'error'
        $script:Selecting = $false
        $window.Topmost = $wasTopmost
        Update-RegionMarker
        return
    } finally {
        $window.Topmost = $wasTopmost
        $script:Selecting = $false
    }

    if ($null -eq $choice) {
        Set-Status '已取消框选。'
        Update-RegionMarker
        return
    }

    $script:Settings.readMode = 'region'
    $script:Settings.regionX = [int]$choice.x
    $script:Settings.regionY = [int]$choice.y
    $script:Settings.regionW = [int]$choice.w
    $script:Settings.regionH = [int]$choice.h
    $null = Save-Settings
    $script:ShowRegionFrame = $true    # 本次会话完成框选后，常驻边框才出现

    try {
        # 单次模式直接用刚冻结的那张图，画面和框的时候完全一致，也不会闪
        if ($Continue) {
            if ($choice.bitmap) { $choice.bitmap.Dispose() }
            $chkAuto.IsChecked = $true
        }
        Update-ReadModeUi
        Update-RegionMarker

        if ($Continue) {
            Set-Status ("选区 {0}×{1}：持续识别中，每 {2} 秒一次（取消勾选「自动读」即停止；拖选区边框可移动、拖手柄缩放）" -f $choice.w, $choice.h, [int]$boxInterval.Text)
            Do-Read
        } else {
            if ($choice.bitmap) {
                $ocr = Invoke-OcrOnBitmap -Bitmap $choice.bitmap -MaxWidth $script:Settings.maxWidth
                $script:LastTitle = (Tf '选区 {0}×{1}' $choice.w $choice.h)
                Update-TargetLabel
                $boxText.Text = $ocr.text
                $txtChars.Text = (Tf '{0} 字 · {1} 行' $ocr.text.Length $ocr.lines)
                if ([string]::IsNullOrWhiteSpace($ocr.text)) {
                    Set-Status '选区里没有识别到文字，换个区域再框一次。' 'error'
                } else {
                    Set-Status ("已读取：{0}（{1} 字）；拖选区边框可移动、拖手柄缩放" -f $script:LastTitle, $ocr.text.Length) 'ok'
                }
                Invoke-AutoAnswer
            } else {
                Do-Read
            }
        }
    } finally {
        if ($null -ne $choice.bitmap) { $choice.bitmap.Dispose() }
    }
}

$boxInterval.Add_TextChanged({
    $seconds = [int]($boxInterval.Text -replace '\D', '')
    if ($seconds -ge 2) { $script:Auto.Interval = [TimeSpan]::FromSeconds($seconds) }
})

# 从列表选窗口：枚举所有可见窗口供点选
# （列表来自 ReaderNative.ListWindows，同步调用足够快）
$btnPick.Add_Click({
    Set-Status '正在枚举窗口…'
    $items = @()
    try {
        foreach ($row in [ReaderNative]::ListWindows()) {
            $parts = $row -split "`t", 2
            if ($parts.Count -lt 2) { continue }
            $minimized = $parts[1].StartsWith([string][char]2)
            $title = if ($minimized) { $parts[1].Substring(1) } else { $parts[1] }
            $items += [pscustomobject]@{
                hwnd  = [long]$parts[0]
                label = $(if ($minimized) { (T '［最小化］') } else { '' }) + $title
            }
        }
    } catch {
        Set-Status ("枚举窗口失败：{0}" -f $_.Exception.Message) 'error'
        return
    }

        $picker = New-Object System.Windows.Window
        $picker.Title = (T '选择要读取的窗口')
        $picker.Width = 560
        $picker.Height = 420
        $picker.WindowStartupLocation = 'CenterOwner'
        $picker.Owner = $window
        $picker.Background = [System.Windows.Media.Brushes]::White

        $list = New-Object System.Windows.Controls.ListBox
        $list.Margin = [System.Windows.Thickness]::new(12)
        foreach ($item in $items) { [void]$list.Items.Add($item) }
        $list.DisplayMemberPath = 'label'

        $buttons = New-Object System.Windows.Controls.StackPanel
        $buttons.Orientation = 'Horizontal'
        $buttons.HorizontalAlignment = 'Right'
        $buttons.Margin = [System.Windows.Thickness]::new(0, 0, 12, 12)

        $ok = New-Object System.Windows.Controls.Button
        $ok.Content = (T '读取')
        $ok.Width = 84
        $ok.Padding = [System.Windows.Thickness]::new(0, 5, 0, 5)
        $ok.Margin = [System.Windows.Thickness]::new(0, 0, 8, 0)

        $cancel = New-Object System.Windows.Controls.Button
        $cancel.Content = (T '取消')
        $cancel.Width = 84
        $cancel.Padding = [System.Windows.Thickness]::new(0, 5, 0, 5)

        $ok.Add_Click({
            if ($null -eq $list.SelectedItem) { return }
            $script:LastTarget = [IntPtr]$list.SelectedItem.hwnd
            $script:LastTitle = $list.SelectedItem.label -replace ('^' + [regex]::Escape((T '［最小化］'))), ''
            Update-TargetLabel
            # 从列表挑窗口 = 明确要读单个窗口，顺便把范围切回「当前窗口」
            $script:Settings.readMode = 'window'
            Update-ReadModeUi
            $picker.Close()
            Do-Read
        })
        $cancel.Add_Click({ $picker.Close() })

        [void]$buttons.Children.Add($ok)
        [void]$buttons.Children.Add($cancel)

        $dock = New-Object System.Windows.Controls.DockPanel
        [System.Windows.Controls.DockPanel]::SetDock($buttons, 'Bottom')
        [void]$dock.Children.Add($buttons)
        [void]$dock.Children.Add($list)
        $picker.Content = $dock

        if ($items.Count -eq 0) { Set-Status '没有枚举到窗口。' 'error' } else { Set-Status ("共 {0} 个窗口。" -f $items.Count) }
        [void]$picker.ShowDialog()
})

# 全局热键：即使本窗口不在前台也能读你正在看的窗口
function Update-IdleStatus {
    $hint = Get-HotkeyHint
    $conflictNote = ''
    if ($script:HotkeyConflicts.Count -gt 0) { $conflictNote = (Tf '（被占用：{0}）' (Join-Text $script:HotkeyConflicts)) }
    if ($chkAuto.IsChecked) {
        if ($hint) { Set-Status ("自动读取已开启。快捷键：{0}{1}。" -f $hint, $conflictNote) }
        else { Set-Status ("自动读取已开启。未设置快捷键，用按钮操作。{0}" -f $conflictNote) }
    } elseif ($hint) {
        Set-Status ("就绪。快捷键：{0}{1}。" -f $hint, $conflictNote)
    } else {
        Set-Status '就绪。未设置快捷键，用按钮读取或框选。'
    }
}

$window.Add_ContentRendered({
    Update-IdleStatus
    Update-RegionMarker
    if ($script:PlainRun) { Show-StartupEnvironmentCheck }
})

$window.Add_PreviewKeyDown({
    param($s, $e)
    if ($e.Key -eq [System.Windows.Input.Key]::Escape -and $script:ShowRegionFrame) {
        $e.Handled = $true
        Cancel-RegionFrame
    }
})

$window.Add_Closing({
    try { if ($script:SelfHwnd -ne [IntPtr]::Zero) { [void][ReaderNative]::UnregisterHotKey($script:SelfHwnd, 1); [void][ReaderNative]::UnregisterHotKey($script:SelfHwnd, 2); [void][ReaderNative]::UnregisterHotKey($script:SelfHwnd, 3); [void][ReaderNative]::UnregisterHotKey($script:SelfHwnd, 4) } } catch { }
    $script:Pump.Stop(); $script:Watch.Stop(); $script:Auto.Stop()
    try { if ($script:Worker) { $script:Worker.Stop(); $script:Worker.Dispose() } } catch { }
    try {
        if ($null -ne $script:RegionFrame) {
            $script:RegionFrame.Close()
            $script:RegionFrame = $null
            $script:RegionFrameCanvas = $null
            $script:RegionFrameStroke = $null
            $script:RegionFrameStrips = $null
            $script:RegionFrameHandles = $null
        }
    } catch { }
    try {
        if ($null -ne $script:RegionMarker) {
            $script:RegionMarker.Close()
            $script:RegionMarker = $null
            $script:RegionMarkerCanvas = $null
        }
    } catch { }
    # 外观改动随窗口关闭落盘，避免拖完滑块忘了点保存就丢了。
    try {
        $script:Settings.bgAlpha = [int]$sldBg.Value
        $script:Settings.textAlpha = [int]$sldText.Value
        $script:Settings.edgeAlpha = [int]$sldEdge.Value
        $null = Save-Settings
    } catch { }
})

Update-UiLanguage
$script:UiReady = $true

if ($EnvDialogTest) {
    # 自检弹窗预览：用一段假问题确认弹窗文字/换行正常，不依赖真的缺少环境。
    $window.Show()
    $fakeReport = [pscustomobject]@{
        osOk = $true
        issues = @(
            [pscustomobject]@{ Level = 'error'; Kind = 'ocr'; Message = '系统没有安装 OCR 语言包：打开「设置 → 时间和语言 → 语言和区域」，给中文或英文安装语言包。' },
            [pscustomobject]@{ Level = 'warn'; Kind = 'os'; Message = '当前 Windows 10 版本低于 2004：读取时无法把本工具窗口从截屏里排除，可能会短暂闪烁。' }
        )
        ocrLangs = @('en-US')
    }
    Show-EnvironmentReport -Window $window -Report $fakeReport
    $window.Close()
    Write-Output 'ENV DIALOG OK'
    exit 0
}

if ($SmokeUi) {
    # 冒烟：真显示窗口并跑几百毫秒消息循环，用来暴露 XAML 或布局异常。
    $window.Show()
    $script:SmokeFrame = New-Object System.Windows.Threading.DispatcherFrame
    $script:SmokeTimer = New-Object System.Windows.Threading.DispatcherTimer
    $script:SmokeTimer.Interval = [TimeSpan]::FromMilliseconds(700)
    $script:SmokeTimer.Add_Tick({
        $script:SmokeTimer.Stop()
        $script:SmokeFrame.Continue = $false
    })
    $script:SmokeTimer.Start()
    [System.Windows.Threading.Dispatcher]::PushFrame($script:SmokeFrame)
    $window.Close()
    Write-Output 'UI OK'
    exit 0
}

[void]$window.ShowDialog()
