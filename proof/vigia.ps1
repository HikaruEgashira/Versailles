# vigia.ps1 <folder>: runs the installer test under a 12-minute limit, repeating every line in the log as it comes and
# also leaving it outside the computer (a commit status), so that it is still there when the computer itself stops.
param([string]$Folder)
Add-Type -AssemblyName System.Drawing, System.Windows.Forms, Microsoft.VisualBasic
$token = $env:STATUS_TOKEN; Remove-Item Env:STATUS_TOKEN -ErrorAction SilentlyContinue
New-Item -ItemType Directory "$Folder\hang" -Force | Out-Null
$out = "$Folder\hang\out.txt"; $err = "$Folder\hang\err.txt"
$clock = [Diagnostics.Stopwatch]::StartNew()
function Send([string]$state, [string]$text) {
    if ($text.Length -gt 140) { $text = $text.Substring(0, 140) }
    try {
        Invoke-RestMethod -Method Post -TimeoutSec 8 -Uri "$env:GITHUB_API_URL/repos/$env:GITHUB_REPOSITORY/statuses/$env:GITHUB_SHA" `
            -Headers @{ Authorization = "Bearer $token" } -Body (@{ state = $state; context = $env:CONTEXT; description = $text } | ConvertTo-Json) | Out-Null
    } catch { "status not sent: $($_.Exception.Message)" }
}
function Alive {
    $all = @(Get-Process -ErrorAction SilentlyContinue)
    $n = { param($like) @($all | Where-Object { $_.ProcessName -match $like }).Count }
    $version = "$(Get-Content "$env:LOCALAPPDATA\Programs\Versailles\version.txt" -ErrorAction SilentlyContinue)".Trim()
    $free = [int]((New-Object Microsoft.VisualBasic.Devices.ComputerInfo).AvailablePhysicalMemory / 1MB)
    "v=$version app=$(& $n '^Versailles$') setup=$(& $n 'Versailles-Setup') unins=$(& $n 'unins|_iu') web=$(& $n 'msedgewebview2') ps=$(& $n 'powershell') free=${free}MB"
}
$one = Start-Process powershell.exe "-NoProfile -ExecutionPolicy Bypass -File scripts\tests\installer-windows.ps1 -Folder `"$Folder`"" -PassThru -NoNewWindow -RedirectStandardOutput $out -RedirectStandardError $err
[void]$one.Handle
$seen = 0; $last = ""; $next = 0
function Show {
    $lines = @()
    try {
        $stream = [IO.File]::Open($out, 'Open', 'Read', 'ReadWrite')
        $lines = @((New-Object IO.StreamReader $stream).ReadToEnd() -split "`r?`n" | Where-Object { $_ })
        $stream.Close()
    } catch {}
    while ($script:seen -lt $lines.Count) {
        $script:last = $lines[$script:seen++]
        "{0,6:n1}s {1}" -f $clock.Elapsed.TotalSeconds, $script:last
        # GitHub limits how much is written in an hour: outside goes only what tells where the run is.
        if ($script:last -match " -- |broken|back to|STOPPED|FAIL|proved|failed") { Send "pending" ("{0:n0}s | {1}" -f $clock.Elapsed.TotalSeconds, $script:last.Trim()) }
    }
}
while (-not $one.HasExited -and $clock.Elapsed.TotalSeconds -lt 720) {
    Show
    if ($clock.Elapsed.TotalSeconds -ge $next) {
        $now = Alive; "{0,6:n1}s [alive] {1}" -f $clock.Elapsed.TotalSeconds, $now
        Send "pending" ("{0:n0}s alive {1}" -f $clock.Elapsed.TotalSeconds, $now)
        $next += 30
    }
    Start-Sleep -Milliseconds 1000
}
Show
if (-not $one.HasExited) {
    "HUNG after 12 minutes. Last line: $last"
    $now = Alive; $now
    Send "failure" "HUNG 12 min | $now | $($last.Trim())"
    Get-Process | Where-Object { $_.MainWindowTitle } | ForEach-Object { "window: $($_.ProcessName) | $($_.MainWindowTitle)" }
    Get-CimInstance Win32_Process -OperationTimeoutSec 20 | Where-Object { $_.Name -match "Versailles|unins|_iu|powershell|cmd|msedgewebview|WerFault" } |
        ForEach-Object { "process $($_.ProcessId) parent $($_.ParentProcessId): $($_.Name) $($_.CommandLine)" }
    try {
        $area = [Windows.Forms.Screen]::PrimaryScreen.Bounds
        $picture = New-Object Drawing.Bitmap $area.Width, $area.Height
        $drawing = [Drawing.Graphics]::FromImage($picture)
        $drawing.CopyFromScreen($area.Location, [Drawing.Point]::Empty, $area.Size)
        $picture.Save("$Folder\hang\screen.png")
    } catch { "no picture: $($_.Exception.Message)" }
    Get-Content $err -ErrorAction SilentlyContinue
    Get-Process Versailles* -ErrorAction SilentlyContinue | Stop-Process -Force
    taskkill /T /F /PID $one.Id | Out-Null
    exit 1
}
Get-Content $err -ErrorAction SilentlyContinue
Send $(if ($one.ExitCode) { "failure" } else { "success" }) ("{0:n0}s exit {1} | {2}" -f $clock.Elapsed.TotalSeconds, $one.ExitCode, $last.Trim())
exit $one.ExitCode
