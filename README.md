# 窗口阅读 / Window Reader

[中文](#中文) | [English](#english)

---

## 中文

一个 Windows 小工具：截取任意窗口（或屏幕 / 选区）的画面，用 Windows 自带 OCR 识别文字，再交给 OpenAI 兼容接口的模型回答。不依赖额外安装的框架，双击 `窗口阅读.exe` 即可使用。

### 功能

- **读取其他窗口的文字**：`Ctrl+Alt+R` 读取当前窗口 / 整个屏幕 / 上次框选的区域
- **框选区域识别**：`Ctrl+Alt+S` 框选一次；`Ctrl+Alt+D` 框选并持续识别（可鼠标移动选区、拖手柄缩放，完成后仍保留常驻边框可继续调整）
- **读完自动回答**（读后即答）：勾选开关后，读取完成立刻把文字交给模型，无需再点提问
- **预设回答语言**：中文 / English / 跟随原文
- **回答弹窗**：回答生成完显示在屏幕角落，位置、大小、停留时间、不透明度、底色均可调
- **界面语言**：中文 / English 一键切换
- **外观自定义**：背景 / 文字 / 边框三档独立不透明度、整套配色、自定义文字色；框选遮罩 / 边框 / 填充外观可调
- **所有设置自动保存** 到本机 `settings.json`
- **启动环境自检**：启动时检查 Windows 版本、OCR 语言包、截屏可用性、设置目录可写；缺条件时弹窗给出中文提示与解决办法（也可用 `app.ps1 -EnvTest` 输出 JSON）
- **缺少 OCR 语言包时的一键处理**：弹窗提供「一键安装中文 OCR 语言包（需管理员）」「打开系统设置」「复制安装命令」三个按钮；一键安装会弹 UAC 确认，调用 Windows 官方 `Add-WindowsCapability`（联网从 Windows Update 下载），装完自动重新检测；不会下载第三方文件
- **全局快捷键可改**，支持任意 A–Z、数字、F1–F24 及常用按键
- 识别质量优化：按原分辨率 OCR、深色界面自动反相、窄窗口自动放大
- 截图时本工具窗口 / 遮罩 / 选区边框自动排除，不会混入自己的文字；Win10 2004+ 抓屏不闪烁

### 运行要求

- Windows 10 / 11（64 位）
- PowerShell 5.1（系统自带）与 .NET Framework 4.x（WPF 自带，无需安装）
- Windows 自带 OCR 语言包（设置 → 时间和语言 → 语言 中安装中文 / 英文即可）
- 一个 OpenAI 兼容的 `/chat/completions` 接口和 API Key（默认 DeepSeek 官方接口）
- 启动时会自动做环境自检；缺少上面任何一项都会弹窗说明问题与解决办法

### 使用

1. 双击 `窗口阅读.exe`（或 `窗口阅读.vbs`，如果 exe 被拦截）
2. 点右上角「设置」，填 API Key（接口地址、模型已预填），改完自动保存
3. 在任意窗口按 `Ctrl+Alt+R` 读取；或按 `Ctrl+Alt+S` / `Ctrl+Alt+D` 框选一小块再识别
4. 在问题框输入问题（或打开「读后即答」自动回答）

详细说明见 [使用说明.txt](使用说明.txt)。

### 文件说明

| 文件 | 说明 |
| --- | --- |
| `app.ps1` | 主程序（PowerShell + WPF 界面） |
| `窗口阅读.exe` | 单文件启动器（内嵌 app.ps1 与图标；同目录有 app.ps1 时直接运行它，单独复制走时解包到 `%LOCALAPPDATA%\WindowReader`） |
| `launcher.cs` | `窗口阅读.exe` 的启动器源码 |
| `窗口阅读.vbs` / `启动.bat` | 备用启动入口 |
| `icon.ico` | 图标 |
| `使用说明.txt` | 完整使用说明 |
| `settings.json` | 本机设置（**已 .gitignore，含 API Key 明文，不要提交**） |

### 重新打包 exe

```powershell
cd window-reader-tool
C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe /nologo /target:winexe /out:窗口阅读.exe /win32icon:icon.ico /resource:app.ps1,AppScript /resource:icon.ico,AppIcon launcher.cs
```

### 隐私与安全

- 截图和 OCR 全部在本机完成。
- 只有**识别出的文字 + 你的问题**会发给你在设置里配置的模型接口。
- API Key 只保存在本机 `settings.json`（明文），该文件已在 `.gitignore` 中排除，不会提交到仓库。

### 已知限制

- 最小化的窗口读不到；被遮挡的窗口读到的是屏幕上当前可见内容。
- 视频、DRM、部分游戏窗口截图是黑的，读不到文字。
- OCR 对极小字号、艺术字、深色主题会有错字。
- 只读不写，不会操作其他程序。
- 仅支持 Windows。

### 许可

[MIT License](LICENSE)

---

## English

A small Windows utility: captures any window (or the screen / a selected region), recognizes text with the built-in Windows OCR, and sends it to an OpenAI-compatible model for an answer. No extra frameworks need to be installed — just double-click `窗口阅读.exe`.

### Features

- **Read text from other windows**: `Ctrl+Alt+R` reads the active window / the whole screen / the last selected region
- **Region capture**: `Ctrl+Alt+S` selects a region once; `Ctrl+Alt+D` selects and keeps reading (the selection can be moved with the mouse and resized with handles; the frame stays on screen afterwards so it can be adjusted again)
- **Answer automatically after reading**: when enabled, the recognized text is sent to the model immediately after each read — no extra click
- **Preset answer language**: Chinese / English / follow the source text
- **Answer pop-up**: appears in a screen corner when the answer is ready; position, size, display duration, opacity and background color are adjustable
- **Interface language**: Chinese / English, one-click switch
- **Custom appearance**: independent opacity for background / text / border, full color schemes, custom text color; selection mask / border / fill adjustable
- **All settings auto-save** to the local `settings.json`
- **Startup environment self-check**: checks Windows version, OCR language packs, screen capture availability and settings-folder writability at startup; missing items trigger a dialog with instructions and fixes (also available as JSON via `app.ps1 -EnvTest`)
- **One-click handling when the OCR language pack is missing**: the dialog offers "Install Chinese OCR language pack (admin)", "Open system settings" and "Copy install command"; the one-click install asks for UAC approval, calls the official Windows `Add-WindowsCapability` (downloads via Windows Update) and re-checks automatically afterwards; no third-party files are downloaded
- **Configurable global shortcuts**: any A–Z, digits, F1–F24 and common keys
- OCR quality improvements: OCR at native resolution, automatic inversion for dark interfaces, auto-zoom for narrow windows
- The app window / mask / selection frame are excluded from captures so they never mix into the OCR text; no flicker when capturing on Windows 10 2004+

### Requirements

- Windows 10 / 11 (64-bit)
- PowerShell 5.1 (built in) and .NET Framework 4.x (WPF is built in, nothing to install)
- A Windows OCR language pack (install Chinese / English via Settings → Time & language → Language)
- An OpenAI-compatible `/chat/completions` endpoint and API key (DeepSeek official API is pre-filled by default)
- An environment self-check runs at startup; if any of the above is missing, a dialog explains the problem and how to fix it

### Usage

1. Double-click `窗口阅读.exe` (or `窗口阅读.vbs` if the exe is blocked)
2. Click "设置 / Settings" in the top-right corner and enter your API key (endpoint and model are pre-filled); changes save automatically
3. Press `Ctrl+Alt+R` in any window to read it; or press `Ctrl+Alt+S` / `Ctrl+Alt+D` to select a small region and recognize it
4. Type a question in the question box (or turn on "读后即答 / Auto-answer" to answer automatically)

Full details (Chinese): [使用说明.txt](使用说明.txt).

### Files

| File | Description |
| --- | --- |
| `app.ps1` | Main program (PowerShell + WPF UI) |
| `窗口阅读.exe` | Single-file launcher (embeds app.ps1 and the icon; uses app.ps1 in the same folder when present, otherwise extracts to `%LOCALAPPDATA%\WindowReader`) |
| `launcher.cs` | Source of the `窗口阅读.exe` launcher |
| `窗口阅读.vbs` / `启动.bat` | Alternative launchers |
| `icon.ico` | Icon |
| `使用说明.txt` | Full user manual (Chinese) |
| `settings.json` | Local settings (**git-ignored, contains the API key in plain text — do not commit**) |

### Rebuilding the exe

```powershell
cd window-reader-tool
C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe /nologo /target:winexe /out:窗口阅读.exe /win32icon:icon.ico /resource:app.ps1,AppScript /resource:icon.ico,AppIcon launcher.cs
```

### Privacy & security

- Screen capture and OCR are performed entirely on the local machine.
- Only the **recognized text + your question** are sent to the model endpoint configured in the settings.
- The API key is stored only in the local `settings.json` (plain text); that file is excluded by `.gitignore` and never committed.

### Known limitations

- Minimized windows cannot be read; occluded windows yield whatever is currently visible on screen.
- Video, DRM-protected and some game windows capture as black and cannot be read.
- OCR makes mistakes on very small fonts, decorative text and some dark themes.
- Read-only: the tool never clicks or types into other programs.
- Windows only.

### License

[MIT License](LICENSE)
