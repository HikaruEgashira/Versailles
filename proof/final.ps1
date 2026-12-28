# final.ps1: puts the new version over 0.2.2, checks that the settings stay, asks one thing with no key and leaves no trace.
# ASCII only: Windows PowerShell does not read accents from this file. Run from the root of the repository, on the desktop.
param([Parameter(Mandatory)][string]$New, [Parameter(Mandatory)][string]$Old, [Parameter(Mandatory)][string]$Out)
$ErrorActionPreference = "Stop"
$App = "$env:LOCALAPPDATA\Programs\Versailles"; $Exe = "$App\Versailles.exe"
$Data = "$env:LOCALAPPDATA\Versailles"; $Plist = "$env:LOCALAPPDATA\Versailles.exe.plist"
$Key = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\{9F4C2D8E-4E7B-4B9E-A5C7-7D4F12B3E109}_is1"
$New = (Resolve-Path $New).Path; $Old = (Resolve-Path $Old).Path
New-Item -ItemType Directory $Out -Force | Out-Null
$Out = (Resolve-Path $Out).Path
Add-Type -AssemblyName System.Drawing, System.Windows.Forms
Add-Type @"
using System; using System.Runtime.InteropServices;
public static class Win {
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr FindWindowW(string kind, string title);
    public static IntPtr Find(string kind) { return FindWindowW(kind, null); }
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll")] public static extern bool PostMessageW(IntPtr window, uint message, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
}
"@
[void][Win]::SetProcessDPIAware()
$script:wrong = 0
function Check([string]$what, $isTrue) { if ($isTrue) { "certo:  $what" } else { $script:wrong++; "ERRADO: $what" } }
function Wait-For([scriptblock]$what, [double]$seconds = 20) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    do { if (& $what) { return $true }; Start-Sleep -Milliseconds 100 } while ($clock.Elapsed.TotalSeconds -lt $seconds)
    return $false
}
function Test-Shown([string]$kind) { $window = [Win]::Find($kind); $window -ne [IntPtr]::Zero -and [Win]::IsWindowVisible($window) }
function Test-IsOpen { [Win]::Find("VersaillesTray") -ne [IntPtr]::Zero }
function Get-Version { "$(Get-Content "$App\version.txt" -ErrorAction SilentlyContinue)".Trim() }
function Close-App { [void][Win]::PostMessageW([Win]::Find("VersaillesTray"), 0x0010, [IntPtr]::Zero, [IntPtr]::Zero); Wait-For { -not (Test-IsOpen) -and -not (Get-Process Versailles -ErrorAction SilentlyContinue) } | Out-Null }
function Install([string]$setup) {
    $one = Start-Process $setup "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /TASKS=desktopicon" -PassThru
    [void]$one.Handle
    if (-not $one.WaitForExit(90000)) { throw "the installer did not leave" }
    $one.ExitCode
}
function Take-Picture([string]$name) {
    $area = [Windows.Forms.Screen]::PrimaryScreen.Bounds
    $picture = New-Object Drawing.Bitmap $area.Width, $area.Height
    $drawing = [Drawing.Graphics]::FromImage($picture)
    $drawing.CopyFromScreen($area.Location, [Drawing.Point]::Empty, $area.Size)
    $picture.Save("$Out\$name.png"); $drawing.Dispose(); $picture.Dispose()
}
if ((Test-Path $App) -or (Test-Path $Key) -or (Test-IsOpen)) { "PAREI: ja ha um Versailles instalado. Nada foi tocado."; exit 2 }
# What older tests left waits aside and comes back at the end.
$aside = @()
foreach ($one in $Data, $Plist) { if (Test-Path $one) { Move-Item $one "$one.antes"; $aside += $one } }
$mine = @()
try {
    "-- the screens of the installer: over 0.2.2, fresh, update and uninstall"
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts\tests\installer-windows.ps1 -Installer $New -Previous $Old -Folder "$Out\telas" |
        Where-Object { $_ -match "FAILED|all proved|failed|sha256|settings" }
    Check "the installer test passed" ($LASTEXITCODE -eq 0)
    # It erased what it made. Now over 0.2.2 again, to ask something of the new one.
    "-- over 0.2.2, then one request"
    Check "0.2.2 installed" ((Install $Old) -eq 0 -and (Get-Version) -eq "0.2.2")
    New-Item -ItemType Directory $Data -Force | Out-Null
    '{"version":1,"providers":[{"id":"prova","type":"openAICompatible","capabilities":["textInput","textGeneration"],"priority":85,"enabled":true,"baseURL":"http://127.0.0.1:9/v1","model":"prova","options":{}}]}' |
        Set-Content "$Data\providers.json" -Encoding ascii
    $kept = Get-Content "$Data\providers.json" -Raw
    Start-Process $Exe
    Check "0.2.2 is open" (Wait-For { Test-IsOpen })
    Start-Sleep -Seconds 2
    Check "the new one installed over it" ((Install $New) -eq 0 -and (Get-Version) -ne "0.2.2")
    Check "version $(Get-Version) is open" (Wait-For { Test-IsOpen })
    Check "the settings stayed" ((Get-Content "$Data\providers.json" -Raw) -eq $kept)
    Check "brings the address that receives the reports" (Test-Path "$App\report_url.txt")
    Start-Sleep -Seconds 1
    Close-App
    Start-Process $Exe
    Check "the bar is on the screen" (Wait-For { Test-Shown "VersaillesInvocationBar" })
    Start-Sleep -Seconds 1
    Check "the bar has the keys" ([Win]::GetForegroundWindow() -eq [Win]::Find("VersaillesInvocationBar"))
    $before = @(Get-Process notepad -ErrorAction SilentlyContinue | ForEach-Object Id)
    if ([Win]::GetForegroundWindow() -eq [Win]::Find("VersaillesInvocationBar")) { [Windows.Forms.SendKeys]::SendWait("open notepad{ENTER}") }
    $asked = Wait-For { @(Get-Process notepad -ErrorAction SilentlyContinue | Where-Object { $before -notcontains $_.Id }).Count -gt 0 } 30
    Check "the request opened Notepad" $asked
    Start-Sleep -Milliseconds 800
    Take-Picture "pedido"
    $mine = @(Get-Process notepad -ErrorAction SilentlyContinue | Where-Object { $before -notcontains $_.Id })
    Close-App
} catch {
    $script:wrong++; "ERRADO: $($_.Exception.Message)"
} finally {
    foreach ($one in $mine) { Stop-Process -Id $one.Id -Force -ErrorAction SilentlyContinue }
    if (Test-Path "$App\unins000.exe") {
        Start-Process "$App\unins000.exe" "/VERYSILENT /SUPPRESSMSGBOXES /NORESTART"
        Check "uninstalled" (Wait-For { -not (Test-Path $App) -and -not (Test-IsOpen) } 60)
    }
    # Not with /erase=1: that would also delete keys that were not made here.
    if (-not (Test-Path $App)) {
        foreach ($one in $Data, $Plist) { if (Test-Path $one) { Remove-Item $one -Recurse -Force -ErrorAction SilentlyContinue } }
        foreach ($one in $aside) { Move-Item "$one.antes" $one }
    }
}
if ($script:wrong) { "$($script:wrong) falharam" } else { "tudo certo" }
exit $script:wrong
