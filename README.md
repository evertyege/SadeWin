# SadeWin

**English** · [Türkçe](README.tr.md)

**A single-file tool to declutter, speed up and repair Windows.** English and Turkish UI; picked automatically from your Windows language, switchable with **TR · EN** in the bottom-left corner.

No installer, no ads, no accounts. One PowerShell file opens a clean window: tick what you want and press **Apply**.

## Download

**[Download the latest version → SadeWin.exe](https://github.com/evertyege/SadeWin/releases/latest/download/SadeWin.exe)**

Double-click it and answer **Yes** to the admin prompt. Nothing to install.

> The exe isn't code-signed, so Windows may show an "Unknown publisher" warning: **More info → Run anyway**. Some antivirus products wrongly flag exes compiled from PowerShell. The code is open, and every release exe is built automatically on GitHub's own servers from `sadewin.ps1` in this repo. You can also use the PowerShell method below.

## Run with PowerShell

Right-click **Start** → **Terminal (Admin)** or **Windows PowerShell (Admin)** and paste:

```powershell
irm https://raw.githubusercontent.com/evertyege/SadeWin/main/sadewin.ps1 | iex
```

Or download `sadewin.ps1`, right-click it → **Run with PowerShell**. It asks for admin rights by itself.

## What it does

| Section | Contents |
|---|---|
| **Speed up** | Remove bloatware, startup programs, background apps, animations, power plan |
| **Clean up** | Temp files, Recycle Bin, Windows Update leftovers, WinSxS cleanup, hibernation, disk usage report |
| **Declutter** | Start menu ads, Copilot, Bing in search, news widgets, telemetry, Edge nagging, OneDrive |
| **Usability** | File extensions, hidden files, classic right-click menu, Alt+Shift language switching, Sticky Keys, taskbar alignment |
| **Updates** | Block auto-restarts, pause for 5 weeks, keep drivers out of Windows Update, update all programs (winget), reset stuck updates |
| **Repair** | DISM + SFC, print queue, network reset, Wi-Fi drops, audio/Bluetooth, unwanted wake-ups, search repair, virus scan, blue screen history |
| **Info** | System summary, Windows 11 compatibility, license status, BitLocker recovery key, battery health report |

## Safety

- A **system restore point** is created before changes by default.
- Items tagged **↺ undoable** can be reverted in one click (select → **Undo**).
- Items that can't be undone (**⚠ permanent**) ask for confirmation first.
- Running tasks can be interrupted at any time with **Stop**.
- Everything is logged to `%TEMP%\SadeWin.log`. The BitLocker recovery key is only shown on screen, never written to the log.
- The code is open; read it before running. It sends no data anywhere and downloads nothing (except winget updates).

## Requirements

Windows 10 or 11 with admin rights. Windows PowerShell 5.1 (built into Windows).

## License

MIT
