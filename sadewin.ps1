# SadeWin - Windows'u sadeleştiren, hızlandıran ve onaran tek dosyalık araç
# Kullanım (Yönetici PowerShell):  irm https://raw.githubusercontent.com/evertyege/SadeWin/main/sadewin.ps1 | iex
# Lisans: MIT

$SadeWinVersion = '0.2.1'
$RawUrl = 'https://raw.githubusercontent.com/evertyege/SadeWin/main/sadewin.ps1'

# ---------------------------------------------------------------------------
# Yönetici + Windows PowerShell + STA kontrolü (gerekirse kendini yeniden başlatır)
# ---------------------------------------------------------------------------
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$needRelaunch = (-not $isAdmin) -or ($PSVersionTable.PSEdition -eq 'Core') -or ([Threading.Thread]::CurrentThread.ApartmentState -ne 'STA')

if ($needRelaunch) {
    if ($PSCommandPath) {
        $argLine = "-NoProfile -ExecutionPolicy Bypass -STA -File `"$PSCommandPath`""
    } else {
        $argLine = "-NoProfile -ExecutionPolicy Bypass -STA -Command `"irm '$RawUrl' | iex`""
    }
    try {
        Start-Process powershell.exe -ArgumentList $argLine -Verb RunAs
    } catch {
        Write-Host 'SadeWin yönetici izni olmadan çalışamaz.' -ForegroundColor Yellow
    }
}
else {

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

# Konsol penceresini gizle (kapanınca geri gelir)
Add-Type -Namespace SadeWin -Name Win32 -MemberDefinition @'
[DllImport("kernel32.dll")] public static extern System.IntPtr GetConsoleWindow();
[DllImport("user32.dll")] public static extern bool ShowWindow(System.IntPtr h, int n);
'@ -ErrorAction SilentlyContinue
$consoleHandle = [SadeWin.Win32]::GetConsoleWindow()

# ---------------------------------------------------------------------------
# Arka planda çalışan işçinin yardımcı fonksiyonları
# ---------------------------------------------------------------------------
$Helpers = @'
function Log([string]$m) { $Q.Enqueue($m) }
# Gizli satır: ekranda görünür ama günlük dosyasına yazılmaz
function Log-Secret([string]$m) { $Q.Enqueue([string][char]1 + $m) }

function Set-Reg([string]$Path, [string]$Name, $Value, [string]$Type = 'DWord') {
    if (-not (Test-Path $Path)) { New-Item -Path $Path -Force | Out-Null }
    New-ItemProperty -Path $Path -Name $Name -Value $Value -PropertyType $Type -Force | Out-Null
}

function Remove-Reg([string]$Path, [string]$Name) {
    Remove-ItemProperty -Path $Path -Name $Name -ErrorAction SilentlyContinue
}

function Format-Size([double]$b) {
    if ([math]::Abs($b) -ge 1GB) { '{0:N1} GB' -f ($b / 1GB) }
    elseif ([math]::Abs($b) -ge 1MB) { '{0:N0} MB' -f ($b / 1MB) }
    else { '{0:N0} KB' -f ($b / 1KB) }
}

function Get-FolderSize([string]$p) {
    [double]((Get-ChildItem -LiteralPath $p -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum)
}

function Get-Free { (Get-PSDrive ($env:SystemDrive.TrimEnd(':'))).Free }

# Harici komutu pencere açmadan çalıştırır, çıktıyı satır satır döndürür
function Exec([string]$File, [string]$Arguments = '', [switch]$Unicode, [switch]$Utf8) {
    if ($Sync.Cancel) { throw 'Durduruldu.' }
    $psi = New-Object System.Diagnostics.ProcessStartInfo $File, $Arguments
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    if ($Unicode) { $psi.StandardOutputEncoding = [Text.Encoding]::Unicode }
    elseif ($Utf8) { $psi.StandardOutputEncoding = [Text.Encoding]::UTF8 }
    else { $psi.StandardOutputEncoding = [Text.Encoding]::GetEncoding([Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage) }
    $p = [Diagnostics.Process]::Start($psi)
    $Sync.Proc = $p
    try {
        $errTask = $p.StandardError.ReadToEndAsync()
        $out = $p.StandardOutput.ReadToEnd()
        $p.WaitForExit()
    } finally { $Sync.Proc = $null }
    if ($Sync.Cancel) { throw 'Durduruldu.' }
    $script:LastExit = $p.ExitCode
    (($out + "`n" + $errTask.Result) -replace "`0", '') -split "`r?`n"
}

# Çıktının son anlamlı satırlarını günlüğe yazar
function Log-Tail($Lines, [int]$n = 3) {
    @($Lines | ForEach-Object { "$_".Trim() } | Where-Object { $_ -and $_ -notmatch '^[\s\-\\|/\.=\[\]%0-9]+$' }) |
        Select-Object -Last $n | ForEach-Object { Log "  $_" }
}

function Remove-Apps([string[]]$Names) {
    $prov = @(Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue)
    foreach ($n in $Names) {
        Get-AppxPackage -Name $n -AllUsers -ErrorAction SilentlyContinue | ForEach-Object {
            try { Remove-AppxPackage -Package $_.PackageFullName -AllUsers -ErrorAction Stop; Log "  - $($_.Name)" } catch { }
        }
        $prov | Where-Object { $_.DisplayName -like $n } | ForEach-Object {
            try { Remove-AppxProvisionedPackage -Online -PackageName $_.PackageName -ErrorAction Stop | Out-Null } catch { }
        }
    }
}
'@

$Worker = @'
$ErrorActionPreference = 'Stop'
try {
    if ($Restore) {
        $Sync.Status = 'Geri yükleme noktası oluşturuluyor...'
    Log 'Geri yükleme noktası oluşturuluyor (1-2 dk)...'
        try {
            Enable-ComputerRestore -Drive "$env:SystemDrive\"
            Set-Reg 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore' 'SystemRestorePointCreationFrequency' 0
            Checkpoint-Computer -Description 'SadeWin' -RestorePointType MODIFY_SETTINGS
            Log '  ✓ Hazır'
        } catch { Log "  ! Oluşturulamadı: $($_.Exception.Message)" }
    }
    $needExplorer = $false; $needReboot = $false
    $k = 0; $ok = 0; $fail = 0
    foreach ($j in $Jobs) {
        if ($Sync.Cancel) { Log "■ Durduruldu. Kalan $($Jobs.Count - $k) madde atlandı."; break }
        $k++
        $Sync.Status = "$k / $($Jobs.Count)  ·  $($j.Title)"
        Log "→ $($j.Title)"
        try {
            & ([scriptblock]::Create($j.Code))
            if ($Sync.Cancel) { throw 'Durduruldu.' }
            Log '  ✓ Tamam'; $ok++
            if ($j.Explorer) { $needExplorer = $true }
            if ($j.Reboot) { $needReboot = $true }
        } catch {
            Log "  ✗ $($_.Exception.Message)"; $fail++
        }
    }
    if ($needExplorer) {
        Log 'Explorer yeniden başlatılıyor...'
        Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue
        # Windows Explorer'ı normalde kendisi geri açar; 5 sn içinde açmazsa biz açarız
        for ($w = 0; $w -lt 10 -and -not (Get-Process explorer -ErrorAction SilentlyContinue); $w++) { Start-Sleep -Milliseconds 500 }
        if (-not (Get-Process explorer -ErrorAction SilentlyContinue)) { Start-Process explorer.exe }
    }
    if ($needReboot) { Log '⟳ Bazı değişiklikler için bilgisayarı yeniden başlatman gerekiyor.' }
    $sum = "— Bitti: $ok başarılı"
    if ($fail) { $sum += ", $fail hatalı" }
    Log "$sum —"
    Log ''
} finally {
    $Sync.Busy = $false
}
'@

# ---------------------------------------------------------------------------
# Maddeler
# ---------------------------------------------------------------------------
$Categories = [ordered]@{
    'Hızlandır'  = 'Açılışı ve günlük kullanımı hızlandır.'
    'Temizle'    = 'Disk alanı aç, gereksiz dosyaları sil.'
    'Sadeleştir' = 'Reklamları, önerileri ve dayatmaları kapat.'
    'Kullanım'   = 'Küçük ama sinir bozucu ayarları düzelt.'
    'Güncelleme' = 'Güncellemeleri kontrol altına al.'
    'Onar'       = 'Sık görülen arızaları düzelt.'
    'Bilgi'      = 'Bilgisayarın durumunu öğren.'
}

$Items = New-Object System.Collections.Generic.List[object]
function Add-Item {
    param([string]$Cat, [string]$Title, [string]$Desc, [scriptblock]$Apply, [scriptblock]$Undo = $null,
        [switch]$Explorer, [switch]$ReadOnly, [switch]$Reboot, [string]$Warn = '')
    $Items.Add([pscustomobject]@{ Cat = $Cat; Title = $Title; Desc = $Desc; Apply = $Apply; Undo = $Undo
            Explorer = [bool]$Explorer; ReadOnly = [bool]$ReadOnly; Reboot = [bool]$Reboot; Warn = $Warn; Check = $null })
}

$adv = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'

# ----- Hızlandır -----
Add-Item 'Hızlandır' 'Gereksiz hazır uygulamaları kaldır' 'Haberler, Hava Durumu, Solitaire, Clipchamp, Candy Crush, Başlarken gibi uygulamalar. Gerekirse Microsoft Store''dan geri yüklenir.' {
    Remove-Apps @('Microsoft.BingNews', 'Microsoft.BingWeather', 'Microsoft.BingSearch', 'Microsoft.GetHelp', 'Microsoft.Getstarted',
        'Microsoft.MicrosoftSolitaireCollection', 'Microsoft.People', 'Microsoft.WindowsFeedbackHub', 'Microsoft.MicrosoftOfficeHub',
        'Microsoft.PowerAutomateDesktop', 'Microsoft.WindowsMaps', 'Microsoft.549981C3F5F10', 'Clipchamp.Clipchamp', 'MicrosoftTeams',
        'Microsoft.MixedReality.Portal', 'Microsoft.SkypeApp', 'Microsoft.3DBuilder', 'Microsoft.Microsoft3DViewer',
        '*CandyCrush*', '*BubbleWitch*', 'king.com.*')
} -Warn 'Kaldırılan uygulamalar yalnızca Microsoft Store''dan tekrar kurularak geri gelir.'

Add-Item 'Hızlandır' 'Açılışta çalışan programları göster' 'Listeyi aşağıya yazar ve Görev Yöneticisi''nin Başlangıç sekmesini açar. Gereksizleri oradan kapat.' {
    Get-CimInstance Win32_StartupCommand | Sort-Object Name | ForEach-Object { Log "  • $($_.Name)" }
    Start-Process taskmgr.exe -ArgumentList '/0 /startup'
} -ReadOnly

Add-Item 'Hızlandır' 'Arka plan uygulamalarını kısıtla' 'Store uygulamaları kullanılmadığında arka planda çalışmaz.' {
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications' 'GlobalUserDisabled' 1
} {
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications' 'GlobalUserDisabled' 0
}

Add-Item 'Hızlandır' 'Şeffaflık ve animasyonları kapat' 'Eski ve zayıf bilgisayarlarda arayüzü belirgin şekilde hızlandırır.' {
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' 'EnableTransparency' 0
    Set-Reg 'HKCU:\Control Panel\Desktop\WindowMetrics' 'MinAnimate' '0' 'String'
    Set-Reg $adv 'TaskbarAnimations' 0
} {
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' 'EnableTransparency' 1
    Set-Reg 'HKCU:\Control Panel\Desktop\WindowMetrics' 'MinAnimate' '1' 'String'
    Set-Reg $adv 'TaskbarAnimations' 1
} -Explorer

Add-Item 'Hızlandır' 'Yüksek performans güç planı' 'Masaüstü bilgisayarlar için. Dizüstünde pili daha hızlı bitirir.' {
    $hp = '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c'
    if (((Exec powercfg '/list') -join ' ') -notmatch $hp) { Exec powercfg "/duplicatescheme $hp $hp" | Out-Null }
    Exec powercfg "/setactive $hp" | Out-Null
    if ($LastExit -ne 0) { throw 'Bu cihaz yüksek performans planını desteklemiyor.' }
} {
    Exec powercfg '/setactive 381b4222-f694-41f0-9685-ff5bb260df2e' | Out-Null
}

# ----- Temizle -----
Add-Item 'Temizle' 'Geçici dosyaları sil' 'Temp klasörleri, tarayıcı önbelleği artıkları ve çökme dökümleri.' {
    $before = Get-Free
    foreach ($p in @($env:TEMP, "$env:SystemRoot\Temp", "$env:LOCALAPPDATA\Microsoft\Windows\INetCache", "$env:LOCALAPPDATA\CrashDumps")) {
        if (Test-Path $p) { Get-ChildItem $p -Force -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue }
    }
    Log "  Açılan alan: $(Format-Size ((Get-Free) - $before))"
}

Add-Item 'Temizle' 'Geri dönüşüm kutusunu boşalt' 'Çöp kutusundaki her şey kalıcı olarak silinir.' {
    $before = Get-Free
    Clear-RecycleBin -Force -ErrorAction SilentlyContinue
    Log "  Açılan alan: $(Format-Size ((Get-Free) - $before))"
} -Warn 'Geri dönüşüm kutusundaki dosyalar kalıcı olarak silinir.'

Add-Item 'Temizle' 'Windows Update artıklarını temizle' 'İndirilip kurulmuş güncelleme dosyalarını ve teslim önbelleğini siler.' {
    $before = Get-Free
    Stop-Service wuauserv, bits -Force -ErrorAction SilentlyContinue
    Get-ChildItem "$env:SystemRoot\SoftwareDistribution\Download" -Force -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
    Start-Service wuauserv, bits -ErrorAction SilentlyContinue
    if (Get-Command Delete-DeliveryOptimizationCache -ErrorAction SilentlyContinue) { Delete-DeliveryOptimizationCache -Force -ErrorAction SilentlyContinue }
    Log "  Açılan alan: $(Format-Size ((Get-Free) - $before))"
}

Add-Item 'Temizle' 'Sistem bileşenlerini küçült (WinSxS)' 'Eski güncelleme kopyalarını siler. 5-20 dakika sürebilir.' {
    $before = Get-Free
    Log-Tail (Exec dism.exe '/Online /Cleanup-Image /StartComponentCleanup') 2
    Log "  Açılan alan: $(Format-Size ((Get-Free) - $before))"
}

Add-Item 'Temizle' 'Hazırda bekletmeyi kapat' 'hiberfil.sys dosyasını silip RAM kadar yer açar. Hızlı başlatma da kapanır.' {
    Exec powercfg '/h off' | Out-Null
} {
    Exec powercfg '/h on' | Out-Null
}

Add-Item 'Temizle' 'Disk kullanım raporu' 'Hangi klasörün ne kadar yer kapladığını aşağıya yazar.' {
    Get-PSDrive -PSProvider FileSystem | Where-Object { $_.Used } | ForEach-Object {
        Log ('  {0}:  {1} boş / {2}' -f $_.Name, (Format-Size $_.Free), (Format-Size ($_.Used + $_.Free)))
    }
    $u = $env:USERPROFILE
    $targets = [ordered]@{
        'İndirilenler' = "$u\Downloads"; 'Masaüstü' = "$u\Desktop"; 'Belgeler' = "$u\Documents"; 'Resimler' = "$u\Pictures"
        'Videolar' = "$u\Videos"; 'AppData' = "$u\AppData"; 'Windows.old' = "$env:SystemDrive\Windows.old"
    }
    foreach ($k in $targets.Keys) {
        if (Test-Path $targets[$k]) { Log ('  {0,-14} {1}' -f $k, (Format-Size (Get-FolderSize $targets[$k]))) }
    }
    foreach ($f in 'hiberfil.sys', 'pagefile.sys') {
        $i = Get-Item "$env:SystemDrive\$f" -Force -ErrorAction SilentlyContinue
        if ($i) { Log ('  {0,-14} {1}' -f $f, (Format-Size $i.Length)) }
    }
} -ReadOnly

# ----- Sadeleştir -----
Add-Item 'Sadeleştir' 'Başlat menüsü ve kilit ekranı reklamlarını kapat' 'Önerilen uygulamalar, ipuçları, "kurulumu bitir" ekranları ve sessizce yüklenen uygulamalar.' {
    $cdm = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'
    foreach ($n in 'SystemPaneSuggestionsEnabled', 'SilentInstalledAppsEnabled', 'SoftLandingEnabled', 'RotatingLockScreenOverlayEnabled',
        'SubscribedContent-310093Enabled', 'SubscribedContent-338387Enabled', 'SubscribedContent-338388Enabled',
        'SubscribedContent-338389Enabled', 'SubscribedContent-353694Enabled', 'SubscribedContent-353696Enabled') { Set-Reg $cdm $n 0 }
    Set-Reg $adv 'Start_IrisRecommendations' 0
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\UserProfileEngagement' 'ScoobeSystemSettingEnabled' 0
    Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent' 'DisableWindowsConsumerFeatures' 1
} {
    $cdm = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'
    foreach ($n in 'SystemPaneSuggestionsEnabled', 'SilentInstalledAppsEnabled', 'SoftLandingEnabled', 'RotatingLockScreenOverlayEnabled',
        'SubscribedContent-310093Enabled', 'SubscribedContent-338387Enabled', 'SubscribedContent-338388Enabled',
        'SubscribedContent-338389Enabled', 'SubscribedContent-353694Enabled', 'SubscribedContent-353696Enabled') { Set-Reg $cdm $n 1 }
    Set-Reg $adv 'Start_IrisRecommendations' 1
    Remove-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\UserProfileEngagement' 'ScoobeSystemSettingEnabled'
    Remove-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent' 'DisableWindowsConsumerFeatures'
} -Explorer

Add-Item 'Sadeleştir' 'Copilot''u kapat ve kaldır' 'Görev çubuğundaki Copilot düğmesi ve uygulaması.' {
    Set-Reg 'HKCU:\Software\Policies\Microsoft\Windows\WindowsCopilot' 'TurnOffWindowsCopilot' 1
    Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsCopilot' 'TurnOffWindowsCopilot' 1
    Set-Reg $adv 'ShowCopilotButton' 0
    Remove-Apps @('Microsoft.Copilot', '*Microsoft.Windows.Ai.Copilot*')
} {
    Remove-Reg 'HKCU:\Software\Policies\Microsoft\Windows\WindowsCopilot' 'TurnOffWindowsCopilot'
    Remove-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsCopilot' 'TurnOffWindowsCopilot'
    Set-Reg $adv 'ShowCopilotButton' 1
    Log '  Uygulamayı geri istersen Microsoft Store''dan "Copilot" kur.'
} -Explorer

Add-Item 'Sadeleştir' 'Aramadaki Bing ve web sonuçlarını kapat' 'Başlat araması yalnızca bilgisayardaki dosya ve uygulamaları gösterir.' {
    Set-Reg 'HKCU:\Software\Policies\Microsoft\Windows\Explorer' 'DisableSearchBoxSuggestions' 1
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Search' 'BingSearchEnabled' 0
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\SearchSettings' 'IsDynamicSearchBoxEnabled' 0
} {
    Remove-Reg 'HKCU:\Software\Policies\Microsoft\Windows\Explorer' 'DisableSearchBoxSuggestions'
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Search' 'BingSearchEnabled' 1
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\SearchSettings' 'IsDynamicSearchBoxEnabled' 1
} -Explorer

Add-Item 'Sadeleştir' 'Haberler ve pencere öğelerini kapat' 'Görev çubuğundaki hava durumu / haber paneli (Widgets).' {
    Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Dsh' 'AllowNewsAndInterests' 0
    Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Feeds' 'EnableFeeds' 0
} {
    Remove-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Dsh' 'AllowNewsAndInterests'
    Remove-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Feeds' 'EnableFeeds'
} -Explorer

Add-Item 'Sadeleştir' 'Telemetri ve reklam kimliğini kapat' 'Microsoft''a giden kullanım verisini en aza indirir, kişiselleştirilmiş reklamları kapatır.' {
    Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection' 'AllowTelemetry' 0
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo' 'Enabled' 0
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Privacy' 'TailoredExperiencesWithDiagnosticDataEnabled' 0
    foreach ($s in 'DiagTrack', 'dmwappushservice') {
        Stop-Service $s -Force -ErrorAction SilentlyContinue
        Set-Service $s -StartupType Disabled -ErrorAction SilentlyContinue
    }
} {
    Remove-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection' 'AllowTelemetry'
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo' 'Enabled' 1
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Privacy' 'TailoredExperiencesWithDiagnosticDataEnabled' 1
    Set-Service DiagTrack -StartupType Automatic -ErrorAction SilentlyContinue
    Set-Service dmwappushservice -StartupType Manual -ErrorAction SilentlyContinue
    Start-Service DiagTrack -ErrorAction SilentlyContinue
}

Add-Item 'Sadeleştir' 'Edge''in ısrarlarını kapat' 'Varsayılan tarayıcı uyarısı, ilk açılış sihirbazı ve arka planda çalışma. Edge ayarlarında "kuruluşunuz tarafından yönetiliyor" yazısı görünür; bu normal.' {
    $e = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'
    Set-Reg $e 'HideFirstRunExperience' 1
    Set-Reg $e 'DefaultBrowserSettingEnabled' 0
    Set-Reg $e 'StartupBoostEnabled' 0
    Set-Reg $e 'BackgroundModeEnabled' 0
    Set-Reg $e 'ShowRecommendationsEnabled' 0
} {
    $e = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'
    foreach ($n in 'HideFirstRunExperience', 'DefaultBrowserSettingEnabled', 'StartupBoostEnabled', 'BackgroundModeEnabled', 'ShowRecommendationsEnabled') { Remove-Reg $e $n }
}

Add-Item 'Sadeleştir' 'Varsayılan tarayıcıyı seç' 'Windows bunu programlara yaptırmadığı için doğru ayar sayfasını açar.' {
    Start-Process 'ms-settings:defaultapps'
} -ReadOnly

Add-Item 'Sadeleştir' 'OneDrive klasörleri sahiplenmesin' 'Masaüstü, Belgeler ve Resimler kendiliğinden OneDrive''a taşınmaz.' {
    Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\OneDrive' 'KFMBlockOptIn' 1
} {
    Remove-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\OneDrive' 'KFMBlockOptIn'
}

Add-Item 'Sadeleştir' 'OneDrive''ı tamamen kaldır' 'Bilgisayardaki dosyalar silinmez; ama yalnızca bulutta duran dosyalara artık buradan erişemezsin. Önce önemli dosyaların indirildiğinden emin ol.' {
    Stop-Process -Name OneDrive -Force -ErrorAction SilentlyContinue
    $setup = @(
        "$env:SystemRoot\System32\OneDriveSetup.exe", "$env:SystemRoot\SysWOW64\OneDriveSetup.exe"
        (Get-ChildItem "$env:LOCALAPPDATA\Microsoft\OneDrive\*\OneDriveSetup.exe" -ErrorAction SilentlyContinue).FullName
        (Get-ChildItem "$env:ProgramFiles\Microsoft OneDrive\*\OneDriveSetup.exe" -ErrorAction SilentlyContinue).FullName
    ) | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
    if ($setup) { Start-Process $setup -ArgumentList '/uninstall' -Wait }
    elseif (Get-Command winget -ErrorAction SilentlyContinue) { Exec winget 'uninstall --id Microsoft.OneDrive --silent --accept-source-agreements' | Out-Null }
    else { throw 'OneDrive kaldırıcısı bulunamadı.' }
} -Warn 'OneDrive kaldırılacak. Yalnızca bulutta duran dosyalara bu bilgisayardan erişemeyeceksin.'

# ----- Kullanım -----
Add-Item 'Kullanım' 'Dosya uzantılarını göster' 'fatura.pdf.exe gibi sahte dosyaları anlamayı kolaylaştırır.' {
    Set-Reg $adv 'HideFileExt' 0
} {
    Set-Reg $adv 'HideFileExt' 1
} -Explorer

Add-Item 'Kullanım' 'Gizli dosyaları göster' 'AppData gibi gizli klasörler görünür olur.' {
    Set-Reg $adv 'Hidden' 1
} {
    Set-Reg $adv 'Hidden' 2
} -Explorer

Add-Item 'Kullanım' 'Eski sağ tık menüsünü geri getir' 'Windows 11''de "Daha fazla seçenek göster"e basmadan tam menü açılır.' {
    New-Item -Path 'HKCU:\Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}\InprocServer32' -Value '' -Force | Out-Null
} {
    Remove-Item -Path 'HKCU:\Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}' -Recurse -Force -ErrorAction SilentlyContinue
} -Explorer

Add-Item 'Kullanım' 'Alt+Shift ile klavye dilinin değişmesini kapat' 'Türkçe Q / F arasında kazara geçişi önler. Win+Boşluk çalışmaya devam eder. Oturumu kapatıp açınca etkinleşir.' {
    $t = 'HKCU:\Keyboard Layout\Toggle'
    Set-Reg $t 'Language Hotkey' '3' 'String'
    Set-Reg $t 'Hotkey' '3' 'String'
    Set-Reg $t 'Layout Hotkey' '3' 'String'
} {
    $t = 'HKCU:\Keyboard Layout\Toggle'
    Set-Reg $t 'Language Hotkey' '1' 'String'
    Set-Reg $t 'Hotkey' '1' 'String'
    Set-Reg $t 'Layout Hotkey' '2' 'String'
} -Reboot

Add-Item 'Kullanım' 'Yapışkan tuşlar uyarısını kapat' 'Shift''e 5 kez basınca çıkan pencere (oyun oynarken özellikle can sıkar).' {
    Set-Reg 'HKCU:\Control Panel\Accessibility\StickyKeys' 'Flags' '506' 'String'
} {
    Set-Reg 'HKCU:\Control Panel\Accessibility\StickyKeys' 'Flags' '510' 'String'
}

Add-Item 'Kullanım' 'Görev çubuğunu sola hizala' 'Windows 11''de Başlat düğmesi eski yerine, sol köşeye gelir.' {
    Set-Reg $adv 'TaskbarAl' 0
} {
    Set-Reg $adv 'TaskbarAl' 1
} -Explorer

Add-Item 'Kullanım' 'Dosya Gezgini "Bu bilgisayar" ile açılsın' 'Diskler doğrudan görünür.' {
    Set-Reg $adv 'LaunchTo' 1
} {
    Remove-Reg $adv 'LaunchTo'
} -Explorer

# ----- Güncelleme -----
Add-Item 'Güncelleme' 'Otomatik yeniden başlatmayı engelle' 'Sen bilgisayardayken güncelleme yüzünden habersiz yeniden başlamaz.' {
    Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU' 'NoAutoRebootWithLoggedOnUsers' 1
} {
    Remove-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU' 'NoAutoRebootWithLoggedOnUsers'
}

Add-Item 'Güncelleme' 'Güncellemeleri 5 hafta duraklat' 'Önemli bir iş öncesi sürpriz olmasın diye. Süre bitince Windows kaldığı yerden devam eder.' {
    $s = 'HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings'
    $now = (Get-Date).ToUniversalTime(); $end = $now.AddDays(35); $f = "yyyy-MM-dd'T'HH:mm:ss'Z'"
    foreach ($k in 'PauseFeatureUpdatesStartTime', 'PauseQualityUpdatesStartTime', 'PauseUpdatesStartTime') { Set-Reg $s $k $now.ToString($f) 'String' }
    foreach ($k in 'PauseFeatureUpdatesEndTime', 'PauseQualityUpdatesEndTime', 'PauseUpdatesExpiryTime') { Set-Reg $s $k $end.ToString($f) 'String' }
    Log "  Bitiş: $($end.ToLocalTime().ToString('dd.MM.yyyy'))"
} {
    $s = 'HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings'
    foreach ($k in 'PauseFeatureUpdatesStartTime', 'PauseQualityUpdatesStartTime', 'PauseUpdatesStartTime',
        'PauseFeatureUpdatesEndTime', 'PauseQualityUpdatesEndTime', 'PauseUpdatesExpiryTime') { Remove-Reg $s $k }
}

Add-Item 'Güncelleme' 'Sürücüleri Windows Update ile güncelleme' 'Güncellemelerin çalışan yazıcı, ses veya ekran kartı sürücüsünü bozmasını önler.' {
    Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate' 'ExcludeWUDriversInQualityUpdate' 1
} {
    Remove-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate' 'ExcludeWUDriversInQualityUpdate'
}

Add-Item 'Güncelleme' 'Tüm programları güncelle' 'Kurulu programları winget ile sessizce son sürüme yükseltir. Birkaç dakika sürebilir.' {
    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) { throw 'winget bulunamadı (Microsoft Store''dan "Uygulama Yükleyici"yi güncelle).' }
    Log-Tail (Exec winget 'upgrade --all --silent --accept-source-agreements --accept-package-agreements --disable-interactivity' -Utf8) 4
}

Add-Item 'Güncelleme' 'Takılan Windows Update''i sıfırla' '%0 ya da %99''da kalan, sürekli hata veren güncellemeler için. Sonra bilgisayarı yeniden başlat.' {
    $svc = 'wuauserv', 'bits', 'cryptsvc', 'msiserver'
    Stop-Service $svc -Force -ErrorAction SilentlyContinue
    foreach ($p in "$env:SystemRoot\SoftwareDistribution", "$env:SystemRoot\System32\catroot2") {
        if (Test-Path "$p.old") { Remove-Item "$p.old" -Recurse -Force -ErrorAction SilentlyContinue }
        if (Test-Path $p) { Rename-Item $p "$(Split-Path $p -Leaf).old" -Force }
    }
    Start-Service $svc -ErrorAction SilentlyContinue
} -Reboot

# ----- Onar -----
Add-Item 'Onar' 'Sistem dosyalarını onar (DISM + SFC)' 'Bozuk Windows dosyalarını düzeltir. 15-30 dakika sürebilir, bu sırada bilgisayarı kullanabilirsin.' {
    Log '  DISM çalışıyor...'
    Log-Tail (Exec dism.exe '/Online /Cleanup-Image /RestoreHealth') 2
    Log '  SFC çalışıyor...'
    Log-Tail (Exec sfc.exe '/scannow' -Unicode) 2
}

Add-Item 'Onar' 'Yazıcı kuyruğunu temizle' 'Takılan, iptal edilemeyen yazdırma işlerini siler.' {
    Stop-Service Spooler -Force
    Get-ChildItem "$env:SystemRoot\System32\spool\PRINTERS" -Force -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
    Start-Service Spooler
}

Add-Item 'Onar' 'İnternet ayarlarını sıfırla' 'DNS önbelleği, Winsock ve IP ayarları. Bitince bilgisayarı yeniden başlat.' {
    Exec ipconfig '/flushdns' | Out-Null
    Exec netsh 'winsock reset' | Out-Null
    Exec netsh 'int ip reset' | Out-Null
} -Reboot -Warn 'Elle girilmiş sabit IP ve DNS ayarları (varsa) silinir.'

Add-Item 'Onar' 'Wi-Fi''ın uykudan sonra kopmasını önle' 'Ağ kartlarının güç tasarrufunu kapatır.' {
    Get-NetAdapter -Physical | ForEach-Object {
        try { Disable-NetAdapterPowerManagement -Name $_.Name -NoRestart -ErrorAction Stop } catch { }
        try { Set-NetAdapterPowerManagement -Name $_.Name -AllowComputerToTurnOffDevice Disabled -NoRestart -ErrorAction Stop } catch { }
        Log "  - $($_.Name)"
    }
} {
    Get-NetAdapter -Physical | ForEach-Object { Enable-NetAdapterPowerManagement -Name $_.Name -NoRestart -ErrorAction SilentlyContinue }
}

Add-Item 'Onar' 'Ses ve Bluetooth''u yeniden başlat' 'Ses gelmiyorsa ya da kulaklık bağlanmıyorsa ilk denenecek şey.' {
    Restart-Service AudioEndpointBuilder -Force
    Restart-Service Audiosrv -Force -ErrorAction SilentlyContinue
    Restart-Service bthserv -Force -ErrorAction SilentlyContinue
}

Add-Item 'Onar' 'Bilgisayarın kendiliğinden uyanmasını engelle' 'Uyandırma zamanlayıcılarını ve klavye dışındaki cihazların uyandırmasını kapatır. Geri al yalnızca zamanlayıcıları açar.' {
    Exec powercfg '/setacvalueindex SCHEME_CURRENT SUB_SLEEP RTCWAKE 0' | Out-Null
    Exec powercfg '/setdcvalueindex SCHEME_CURRENT SUB_SLEEP RTCWAKE 0' | Out-Null
    Exec powercfg '/setactive SCHEME_CURRENT' | Out-Null
    $last = (Exec powercfg '/lastwake' | Where-Object { $_.Trim() }) | Select-Object -Last 2
    Log "  Son uyandıran: $($last -join ' ')"
    Exec powercfg '/devicequery wake_armed' | Where-Object { $_.Trim() -and $_ -notmatch 'NONE|YOK|Keyboard|Klavye' } | ForEach-Object {
        Exec powercfg "/devicedisablewake `"$($_.Trim())`"" | Out-Null
        Log "  - $($_.Trim())"
    }
} {
    Exec powercfg '/setacvalueindex SCHEME_CURRENT SUB_SLEEP RTCWAKE 1' | Out-Null
    Exec powercfg '/setdcvalueindex SCHEME_CURRENT SUB_SLEEP RTCWAKE 1' | Out-Null
    Exec powercfg '/setactive SCHEME_CURRENT' | Out-Null
}

Add-Item 'Onar' 'Görev çubuğu ve aramayı onar' 'Donan görev çubuğu ya da sonuç bulamayan arama için. Arama dizini yeniden oluşturulur.' {
    Set-Reg 'HKLM:\SOFTWARE\Microsoft\Windows Search' 'SetupCompletedSuccessfully' 0
    Restart-Service WSearch -Force -ErrorAction SilentlyContinue
} -Explorer

Add-Item 'Onar' 'Virüs taraması (Microsoft Defender)' 'Hızlı tarama yapar. Başka bir antivirüs kuruluysa çalışmayabilir.' {
    Update-MpSignature -ErrorAction SilentlyContinue
    Start-MpScan -ScanType QuickScan
    $th = Get-MpThreat -ErrorAction SilentlyContinue
    if ($th) { $th | ForEach-Object { Log "  ! $($_.ThreatName)" } } else { Log '  Tehdit bulunmadı.' }
}

Add-Item 'Onar' 'Mavi ekran geçmişini göster' 'Son çökmeleri ve döküm dosyalarını listeler.' {
    $ev = Get-WinEvent -FilterHashtable @{ LogName = 'System'; Id = 1001; ProviderName = 'Microsoft-Windows-WER-SystemErrorReporting' } -MaxEvents 5 -ErrorAction SilentlyContinue
    if ($ev) { foreach ($e in $ev) { Log "  $($e.TimeCreated.ToString('dd.MM.yyyy HH:mm'))  $(($e.Message -split "`n")[0].Trim())" } }
    else { Log '  Kayıtlı mavi ekran yok.' }
    $d = @(Get-ChildItem "$env:SystemRoot\Minidump" -ErrorAction SilentlyContinue)
    if ($d.Count) { Log "  Döküm dosyaları: $env:SystemRoot\Minidump ($($d.Count) adet)" }
    Log '  İpucu: Sık tekrarlıyorsa RAM testi (mdsched) yap ve ekran kartı sürücüsünü güncelle.'
} -ReadOnly

# ----- Bilgi -----
Add-Item 'Bilgi' 'Sistem özeti' 'Windows sürümü, işlemci, RAM, diskler ve açık kalma süresi.' {
    $os = Get-CimInstance Win32_OperatingSystem; $cs = Get-CimInstance Win32_ComputerSystem
    $cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
    $v = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    Log "  Windows : $($os.Caption) $($v.DisplayVersion) (derleme $($os.BuildNumber).$($v.UBR))"
    Log "  İşlemci : $($cpu.Name.Trim())"
    Log "  RAM     : $([math]::Round($cs.TotalPhysicalMemory / 1GB, 1)) GB"
    Get-PhysicalDisk -ErrorAction SilentlyContinue | ForEach-Object {
        $mt = @{ SSD = 'SSD'; HDD = 'HDD'; SCM = 'SCM' }[[string]$_.MediaType]; if (-not $mt) { $mt = 'türü bilinmiyor' }
        $hs = @{ Healthy = 'sağlıklı'; Warning = 'UYARI'; Unhealthy = 'ARIZALI' }[[string]$_.HealthStatus]; if (-not $hs) { $hs = [string]$_.HealthStatus }
        Log "  Disk    : $($_.FriendlyName) - $mt, $(Format-Size $_.Size), $hs"
    }
    $up = (Get-Date) - $os.LastBootUpTime
    Log "  Açık    : $([int][math]::Floor($up.TotalDays)) gün $($up.Hours) saattir"
} -ReadOnly

Add-Item 'Bilgi' 'Windows 11''e uygun mu?' 'TPM, Güvenli Önyükleme, RAM, disk ve işlemci şartlarını kontrol eder.' {
    function Write-Check([string]$n, [bool]$ok) { Log ('  {0} {1}' -f $(if ($ok) { '✓' } else { '✗' }), $n) }
    $os = Get-CimInstance Win32_OperatingSystem
    if ([int]$os.BuildNumber -ge 22000) { Log '  Zaten Windows 11 kullanıyorsun.' }
    $tpm = Get-CimInstance -Namespace 'root\cimv2\security\microsofttpm' -ClassName Win32_Tpm -ErrorAction SilentlyContinue
    $tpmVer = [double]0; if ($tpm) { [double]::TryParse(($tpm.SpecVersion -split ',')[0].Trim(), [ref]$tpmVer) | Out-Null }
    Write-Check "TPM 2.0 (bulunan: $(if ($tpm) { $tpmVer } else { 'yok' }))" ($tpmVer -ge 2)
    $sb = try { Confirm-SecureBootUEFI -ErrorAction Stop } catch { $false }
    Write-Check 'Güvenli Önyükleme (Secure Boot)' $sb
    $cs = Get-CimInstance Win32_ComputerSystem
    Write-Check "En az 4 GB RAM ($([math]::Round($cs.TotalPhysicalMemory / 1GB, 1)) GB)" ($cs.TotalPhysicalMemory / 1GB -ge 3.7)
    $d = Get-PSDrive ($env:SystemDrive.TrimEnd(':'))
    Write-Check "En az 64 GB disk ($(Format-Size ($d.Used + $d.Free)))" (($d.Used + $d.Free) / 1GB -ge 60)
    $cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
    Write-Check "64 bit, 2+ çekirdek, 1+ GHz ($($cpu.NumberOfCores) çekirdek)" (($cpu.AddressWidth -eq 64) -and ($cpu.NumberOfCores -ge 2) -and ($cpu.MaxClockSpeed -ge 1000))
    Log "  İşlemci: $($cpu.Name.Trim())"
    Log '  Resmi liste kabaca: Intel 8. nesil ve üstü, AMD Ryzen 2000 ve üstü.'
} -ReadOnly

Add-Item 'Bilgi' 'Lisans durumu' 'Windows etkin mi, hangi sürüm?' {
    $l = Get-CimInstance SoftwareLicensingProduct -Filter "ApplicationID='55c92734-d682-4d71-983e-d6ec3f16059f' AND PartialProductKey IS NOT NULL" | Select-Object -First 1
    $st = @{ 0 = 'Lisanssız'; 1 = 'Etkin'; 2 = 'Ek süre'; 3 = 'Ek süre'; 4 = 'Orijinal olmayan'; 5 = 'Bildirim modu'; 6 = 'Uzatılmış ek süre' }
    if ($l) { Log "  $($st[[int]$l.LicenseStatus]) - $($l.Name)" } else { Log '  Ürün anahtarı bulunamadı.' }
} -ReadOnly

Add-Item 'Bilgi' 'BitLocker durumu ve kurtarma anahtarı' 'Disk şifreli mi? Şifreliyse kurtarma anahtarını gösterir; bir kâğıda yaz ve sakla.' {
    if (Get-Command Get-BitLockerVolume -ErrorAction SilentlyContinue) {
        foreach ($x in Get-BitLockerVolume) {
            $vs = @{ FullyEncrypted = 'şifreli'; FullyDecrypted = 'şifresiz'; EncryptionInProgress = 'şifreleniyor'; DecryptionInProgress = 'şifre çözülüyor' }[[string]$x.VolumeStatus]
            if (-not $vs) { $vs = [string]$x.VolumeStatus }
            $pr = $(if ([string]$x.ProtectionStatus -eq 'On') { 'koruma açık' } else { 'koruma kapalı' })
            Log "  $($x.MountPoint)  $vs, $pr"
            if ([string]$x.VolumeStatus -eq 'FullyEncrypted' -and [string]$x.ProtectionStatus -ne 'On') {
                Log '    Disk şifreli ama koruma askıda: anahtar diskte açıkta duruyor, yani şu an fiilen korumuyor.'
            }
            $keys = @($x.KeyProtector | Where-Object { $_.RecoveryPassword })
            if ($keys.Count) { $keys | ForEach-Object { Log-Secret "    Kurtarma anahtarı: $($_.RecoveryPassword)" } }
            elseif ([string]$x.VolumeStatus -ne 'FullyDecrypted') { Log '    Kurtarma anahtarı tanımlı değil.' }
        }
    } else {
        Log-Tail (Exec manage-bde "-status $env:SystemDrive") 8
        (Exec manage-bde "-protectors -get $env:SystemDrive") | Where-Object { $_ -match '\d{6}-\d{6}-' } | ForEach-Object { Log-Secret "    Kurtarma anahtarı: $($_.Trim())" }
    }
    Log '  Yedek: account.microsoft.com/devices/recoverykey'
    Log '  (Anahtar güvenlik için günlük dosyasına yazılmadı.)'
} -ReadOnly

Add-Item 'Bilgi' 'Pil sağlığı raporu' 'Dizüstü bilgisayarlar için. Masaüstüne pil-raporu.html kaydeder ve açar.' {
    if (-not (Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue)) { throw 'Bu bilgisayarda pil yok (masaüstü).' }
    $out = Join-Path ([Environment]::GetFolderPath('Desktop')) 'pil-raporu.html'
    Exec powercfg "/batteryreport /output `"$out`"" | Out-Null
    if (Test-Path $out) { Start-Process $out } else { throw 'Pil bulunamadı.' }
} -ReadOnly

# ---------------------------------------------------------------------------
# Arayüz
# ---------------------------------------------------------------------------
[xml]$Xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="SadeWin" Width="940" Height="660" MinWidth="780" MinHeight="540"
        WindowStartupLocation="CenterScreen" Background="#FFFFFF"
        FontFamily="Segoe UI" FontSize="13" UseLayoutRounding="True">
  <Window.Resources>
    <Style x:Key="Nav" TargetType="RadioButton">
      <Setter Property="Foreground" Value="#6B6B6B"/>
      <Setter Property="FontSize" Value="14"/>
      <Setter Property="Margin" Value="0,1"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="RadioButton">
            <Border x:Name="b" Background="Transparent" CornerRadius="7" Padding="14,9">
              <ContentPresenter/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="b" Property="Background" Value="#F1F1F1"/>
              </Trigger>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="b" Property="Background" Value="#EAEAEA"/>
                <Setter Property="Foreground" Value="#111111"/>
                <Setter Property="FontWeight" Value="SemiBold"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="Primary" TargetType="Button">
      <Setter Property="Foreground" Value="#FFFFFF"/>
      <Setter Property="Background" Value="#111111"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="b" Background="{TemplateBinding Background}" CornerRadius="8" Padding="24,10">
              <ContentPresenter HorizontalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="b" Property="Opacity" Value="0.85"/></Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter TargetName="b" Property="Opacity" Value="0.35"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="Ghost" TargetType="Button" BasedOn="{StaticResource Primary}">
      <Setter Property="Foreground" Value="#333333"/>
      <Setter Property="Background" Value="#F0F0F0"/>
    </Style>
  </Window.Resources>

  <Grid>
    <Grid.ColumnDefinitions>
      <ColumnDefinition Width="210"/>
      <ColumnDefinition Width="*"/>
    </Grid.ColumnDefinitions>

    <Border Background="#FAFAFA" BorderBrush="#EEEEEE" BorderThickness="0,0,1,0">
      <DockPanel Margin="14,24,14,16">
        <TextBlock DockPanel.Dock="Top" Text="SadeWin" FontSize="21" FontWeight="SemiBold" Foreground="#111111" Margin="14,0,0,0"/>
        <TextBlock DockPanel.Dock="Top" Text="Windows'u sadeleştir" Foreground="#9A9A9A" Margin="14,2,0,24"/>
        <TextBlock DockPanel.Dock="Bottom" x:Name="Ver" Foreground="#BBBBBB" FontSize="11" Margin="14,0,0,0"/>
        <StackPanel x:Name="NavPanel"/>
      </DockPanel>
    </Border>

    <Grid Grid.Column="1" Margin="34,26,34,22">
      <Grid.RowDefinitions>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="*"/>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="Auto"/>
      </Grid.RowDefinitions>

      <DockPanel>
        <TextBlock x:Name="SelectAll" DockPanel.Dock="Right" Text="Tümünü seç" Foreground="#2563EB" Cursor="Hand" VerticalAlignment="Top" Margin="0,8,0,0"/>
        <StackPanel>
          <TextBlock x:Name="PageTitle" FontSize="23" FontWeight="SemiBold" Foreground="#111111"/>
          <TextBlock x:Name="PageDesc" Foreground="#8A8A8A" Margin="0,3,0,12"/>
        </StackPanel>
      </DockPanel>

      <ScrollViewer x:Name="Scroll" Grid.Row="1" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled"/>

      <TextBox x:Name="LogBox" Grid.Row="2" Height="130" Margin="0,14,0,0" IsReadOnly="True" TextWrapping="Wrap"
               VerticalScrollBarVisibility="Auto" FontFamily="Consolas" FontSize="12" Background="#F7F7F7"
               BorderThickness="0" Padding="12,10" Foreground="#444444"/>

      <ProgressBar x:Name="Progress" Grid.Row="3" Height="3" Margin="0,10,0,0" IsIndeterminate="True"
                   Foreground="#111111" Background="#EEEEEE" BorderThickness="0" Visibility="Hidden"/>

      <DockPanel Grid.Row="4" Margin="0,12,0,0" LastChildFill="False">
        <CheckBox x:Name="ChkRestore" IsChecked="True" VerticalAlignment="Center" Foreground="#6B6B6B"
                  Content="Önce geri yükleme noktası oluştur"/>
        <TextBlock x:Name="StatusText" VerticalAlignment="Center" Foreground="#444444" Visibility="Collapsed"
                   TextTrimming="CharacterEllipsis" MaxWidth="380"/>
        <Button x:Name="BtnApply" DockPanel.Dock="Right" Content="Uygula" Style="{StaticResource Primary}"/>
        <Button x:Name="BtnUndo" DockPanel.Dock="Right" Content="Geri al" Style="{StaticResource Ghost}" Margin="0,0,8,0"/>
      </DockPanel>
    </Grid>
  </Grid>
</Window>
'@

$Window = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $Xaml))
$ui = @{}
foreach ($n in 'NavPanel', 'Ver', 'SelectAll', 'PageTitle', 'PageDesc', 'Scroll', 'LogBox', 'ChkRestore', 'BtnApply', 'BtnUndo', 'Progress', 'StatusText') { $ui[$n] = $Window.FindName($n) }
$ui.Ver.Text = "v$SadeWinVersion"

$Queue = New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'
$Sync = [hashtable]::Synchronized(@{ Busy = $false; PS = $null; Handle = $null; Cancel = $false; Proc = $null; Status = '' })
$State = @{ Current = $null }
$LogFile = Join-Path $env:TEMP 'SadeWin.log'
$Panels = @{}

function UiLog([string]$m) { $Queue.Enqueue($m) }

function Update-Count {
    if ($Sync.Busy) { return }
    $n = @($Items | Where-Object { $_.Check.IsChecked }).Count
    $ui.BtnApply.Content = $(if ($n) { "Uygula ($n)" } else { 'Uygula' })
    Update-SelectAllText
}

function Update-SelectAllText {
    $list = @($Items | Where-Object { $_.Cat -eq $State.Current })
    $allOn = $list.Count -and (@($list | Where-Object { -not $_.Check.IsChecked }).Count -eq 0)
    $ui.SelectAll.Text = $(if ($allOn) { 'Seçimi kaldır' } else { 'Tümünü seç' })
}

$brushTitle = New-Object Windows.Media.SolidColorBrush ([Windows.Media.Color]::FromRgb(0x1A, 0x1A, 0x1A))
$brushDesc = New-Object Windows.Media.SolidColorBrush ([Windows.Media.Color]::FromRgb(0x85, 0x85, 0x85))
$brushTag = New-Object Windows.Media.SolidColorBrush ([Windows.Media.Color]::FromRgb(0xA8, 0xA8, 0xA8))
$brushLine = New-Object Windows.Media.SolidColorBrush ([Windows.Media.Color]::FromRgb(0xF0, 0xF0, 0xF0))

# Kategoriler ve satırlar
foreach ($cat in $Categories.Keys) {
    $panel = New-Object Windows.Controls.StackPanel
    $Panels[$cat] = $panel

    foreach ($it in ($Items | Where-Object { $_.Cat -eq $cat })) {
        $text = New-Object Windows.Controls.StackPanel
        $text.Margin = '8,0,0,0'

        $t = New-Object Windows.Controls.TextBlock
        $t.Text = $it.Title; $t.FontSize = 14; $t.FontWeight = 'SemiBold'; $t.Foreground = $brushTitle; $t.TextWrapping = 'Wrap'
        [void]$text.Children.Add($t)

        $d = New-Object Windows.Controls.TextBlock
        $d.Text = $it.Desc; $d.Foreground = $brushDesc; $d.TextWrapping = 'Wrap'; $d.Margin = '0,2,0,0'
        [void]$text.Children.Add($d)

        $tags = @()
        if ($it.ReadOnly) { $tags += 'değişiklik yapmaz' }
        if ($it.Undo) { $tags += '↺ geri alınabilir' }
        if ($it.Reboot) { $tags += 'yeniden başlatma ister' }
        if ($it.Warn) { $tags += '⚠ kalıcı' }
        if ($tags.Count) {
            $u = New-Object Windows.Controls.TextBlock
            $u.Text = $tags -join '  ·  '; $u.Foreground = $brushTag; $u.FontSize = 11; $u.Margin = '0,3,0,0'
            [void]$text.Children.Add($u)
        }

        $cb = New-Object Windows.Controls.CheckBox
        $cb.Content = $text
        $cb.VerticalContentAlignment = 'Top'
        $cb.Cursor = 'Hand'
        $cb.Add_Checked({ Update-Count })
        $cb.Add_Unchecked({ Update-Count })
        $it.Check = $cb

        $row = New-Object Windows.Controls.Border
        $row.Padding = '2,13,8,13'
        $row.BorderBrush = $brushLine
        $row.BorderThickness = '0,0,0,1'
        $row.Child = $cb
        [void]$panel.Children.Add($row)
    }

    $rb = New-Object Windows.Controls.RadioButton
    $rb.Content = $cat
    $rb.GroupName = 'nav'
    $rb.Tag = $cat
    $rb.Style = $Window.FindResource('Nav')
    $rb.Add_Checked({
        $c = $this.Tag
        $State.Current = $c
        $ui.Scroll.Content = $Panels[$c]
        $ui.Scroll.ScrollToTop()
        $ui.PageTitle.Text = $c
        $ui.PageDesc.Text = $Categories[$c]
        Update-SelectAllText
    })
    [void]$ui.NavPanel.Children.Add($rb)
}

$ui.SelectAll.Add_MouseLeftButtonUp({
    if ($Sync.Busy) { return }
    $list = @($Items | Where-Object { $_.Cat -eq $State.Current })
    $allOn = @($list | Where-Object { -not $_.Check.IsChecked }).Count -eq 0
    foreach ($i in $list) { $i.Check.IsChecked = -not $allOn }
})

function Set-Busy([bool]$b) {
    $ui.BtnUndo.IsEnabled = -not $b
    $ui.BtnApply.IsEnabled = $true
    $ui.BtnApply.Content = $(if ($b) { 'Durdur' } else { 'Uygula' })
    $ui.Progress.Visibility = $(if ($b) { 'Visible' } else { 'Hidden' })
    $ui.ChkRestore.Visibility = $(if ($b) { 'Collapsed' } else { 'Visible' })
    $ui.StatusText.Visibility = $(if ($b) { 'Visible' } else { 'Collapsed' })
    $ui.SelectAll.Opacity = $(if ($b) { 0.4 } else { 1 })
    foreach ($p in $Panels.Values) { $p.IsEnabled = -not $b }
}

function Stop-Work([switch]$NoAsk) {
    if (-not $Sync.Busy -or $Sync.Cancel) { return }
    if (-not $NoAsk) {
        $r = [Windows.MessageBox]::Show("Şu anki adım yarıda kesilecek, kalan maddeler atlanacak.`n`nDurdurulsun mu?", 'SadeWin', 'YesNo', 'Question')
        if ($r -ne 'Yes') { return }
    }
    $Sync.Cancel = $true
    $Sync.Status = 'Durduruluyor...'
    UiLog '■ Durdurma istendi...'
    try { if ($Sync.Proc -and -not $Sync.Proc.HasExited) { $Sync.Proc.Kill() } } catch { }
    try { [void]$Sync.PS.BeginStop($null, $null) } catch { }
}

function Start-Work([string]$Mode) {
    if ($Sync.Busy) { return }
    $selected = @($Items | Where-Object { $_.Check.IsChecked })
    if (-not $selected.Count) { UiLog 'Önce listeden en az bir madde seç.'; return }

    if ($Mode -eq 'undo') {
        $skip = @($selected | Where-Object { -not $_.Undo })
        foreach ($s in $skip) { UiLog "• '$($s.Title)' geri alınamaz, atlandı." }
        $selected = @($selected | Where-Object { $_.Undo })
        if (-not $selected.Count) { return }
    }

    if ($Mode -eq 'apply') {
        $warns = @($selected | Where-Object { $_.Warn })
        if ($warns.Count) {
            $msg = "Bu maddeler geri alınamaz:`n`n" + (($warns | ForEach-Object { "• $($_.Title)`n   $($_.Warn)" }) -join "`n`n") + "`n`nDevam edilsin mi?"
            if ([Windows.MessageBox]::Show($msg, 'SadeWin', 'YesNo', 'Warning') -ne 'Yes') { return }
        }
    }

    $jobs = foreach ($i in $selected) {
        [pscustomobject]@{ Title = $i.Title; Code = $(if ($Mode -eq 'apply') { $i.Apply.ToString() } else { $i.Undo.ToString() }); Explorer = $i.Explorer; Reboot = $i.Reboot }
    }
    $changes = @($selected | Where-Object { -not $_.ReadOnly }).Count -gt 0
    UiLog $(if ($Mode -eq 'apply') { "=== $($jobs.Count) madde uygulanıyor ===" } else { "=== $($jobs.Count) madde geri alınıyor ===" })

    $rs = [runspacefactory]::CreateRunspace()
    $rs.ApartmentState = 'STA'
    $rs.Open()
    $rs.SessionStateProxy.SetVariable('Q', $Queue)
    $rs.SessionStateProxy.SetVariable('Sync', $Sync)
    $rs.SessionStateProxy.SetVariable('Jobs', @($jobs))
    $rs.SessionStateProxy.SetVariable('Restore', ($Mode -eq 'apply' -and $changes -and [bool]$ui.ChkRestore.IsChecked))
    $rs.SessionStateProxy.SetVariable('adv', $adv)

    $ps = [powershell]::Create()
    $ps.Runspace = $rs
    [void]$ps.AddScript($Helpers + "`n" + $Worker)

    $Sync.Busy = $true
    $Sync.Cancel = $false
    $Sync.Status = 'Başlıyor...'
    $Sync.PS = $ps
    $Sync.Handle = $ps.BeginInvoke()
    Set-Busy $true
}

$ui.BtnApply.Add_Click({ if ($Sync.Busy) { Stop-Work } else { Start-Work 'apply' } })
$ui.BtnUndo.Add_Click({ Start-Work 'undo' })

# Günlüğü arka plandan alıp ekrana yazan zamanlayıcı
$timer = New-Object Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromMilliseconds(150)
$timer.Add_Tick({
    $m = $null
    $buf = New-Object System.Text.StringBuilder
    $file = New-Object System.Text.StringBuilder
    while ($Queue.TryDequeue([ref]$m)) {
        if ($m.Length -and $m[0] -eq [char]1) { [void]$buf.AppendLine($m.Substring(1)) }
        else { [void]$buf.AppendLine($m); [void]$file.AppendLine($m) }
    }
    if ($buf.Length) {
        $ui.LogBox.AppendText($buf.ToString())
        $ui.LogBox.ScrollToEnd()
        if ($file.Length) { try { Add-Content -Path $LogFile -Value $file.ToString().TrimEnd() -Encoding UTF8 } catch { } }
    }
    if ($Sync.Busy) { $ui.StatusText.Text = $Sync.Status }
    if ($Sync.PS -and $Sync.Handle.IsCompleted) {
        $Sync.Busy = $false
        try { [void]$Sync.PS.EndInvoke($Sync.Handle) }
        catch {
            if ($Sync.Cancel) { UiLog '— Durduruldu —'; UiLog '' }
            else { UiLog "Hata: $($_.Exception.Message)" }
        }
        $Sync.PS.Runspace.Dispose()
        $Sync.PS.Dispose()
        $Sync.PS = $null
        Set-Busy $false
        foreach ($i in $Items) { $i.Check.IsChecked = $false }
        Update-Count
    }
})
$timer.Start()

$Window.Add_Closing({
    if ($Sync.Busy) {
        $r = [Windows.MessageBox]::Show('Bir işlem hâlâ sürüyor. Durdurup kapatılsın mı?', 'SadeWin', 'YesNo', 'Warning')
        if ($r -ne 'Yes') { $_.Cancel = $true }
        else { Stop-Work -NoAsk; Start-Sleep -Milliseconds 800 }
    }
})

$ui.NavPanel.Children[0].IsChecked = $true
UiLog "SadeWin $SadeWinVersion hazır."
UiLog 'Maddeleri seç, Uygula''ya bas. Seçimler kategoriler arasında korunur.'
UiLog "Günlük dosyası: $LogFile"
try {
    $consoleUser = (Get-CimInstance Win32_ComputerSystem).UserName
    $me = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    if ($consoleUser -and $consoleUser -ne $me) {
        UiLog "! Dikkat: Araç '$me' hesabıyla çalışıyor, oturum ise '$consoleUser' hesabında."
        UiLog '  Kişisel ayarlar (menü, uzantılar, reklamlar) oturumdaki hesaba değil yönetici hesabına uygulanır.'
    }
} catch { }
UiLog ''

if ($consoleHandle -ne [IntPtr]::Zero) { [void][SadeWin.Win32]::ShowWindow($consoleHandle, 0) }
[void]$Window.ShowDialog()
$timer.Stop()
if ($consoleHandle -ne [IntPtr]::Zero) { [void][SadeWin.Win32]::ShowWindow($consoleHandle, 5) }

}
