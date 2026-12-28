# vigia.ps1 <folder>: runs the installer test with a limit of its own, so that a hang still leaves what it said and what was on the screen.
param([string]$Folder)
Add-Type -AssemblyName System.Drawing, System.Windows.Forms
New-Item -ItemType Directory "$Folder\hang" -Force | Out-Null
$out = "$Folder\hang\out.txt"; $err = "$Folder\hang\err.txt"
$one = Start-Process powershell.exe "-NoProfile -ExecutionPolicy Bypass -File scripts\tests\installer-windows.ps1 -Folder `"$Folder`"" -PassThru -NoNewWindow -RedirectStandardOutput $out -RedirectStandardError $err
[void]$one.Handle
$ended = $one.WaitForExit(600000)
if (-not $ended) {
    "HUNG after 10 minutes"
    $area = [Windows.Forms.Screen]::PrimaryScreen.Bounds
    $picture = New-Object Drawing.Bitmap $area.Width, $area.Height
    $drawing = [Drawing.Graphics]::FromImage($picture)
    $drawing.CopyFromScreen($area.Location, [Drawing.Point]::Empty, $area.Size)
    $picture.Save("$Folder\hang\screen.png")
    Get-Process | Where-Object { $_.MainWindowTitle } | ForEach-Object { "window: $($_.ProcessName) | $($_.MainWindowTitle)" }
    Get-CimInstance Win32_Process | Where-Object { $_.Name -match "Versailles|unins|_iu|powershell|cmd" } | ForEach-Object { "process $($_.ProcessId) parent $($_.ParentProcessId): $($_.Name) $($_.CommandLine)" }
}
Get-Content $out -ErrorAction SilentlyContinue
Get-Content $err -ErrorAction SilentlyContinue
if (-not $ended) {
    Get-Process Versailles* -ErrorAction SilentlyContinue | Stop-Process -Force
    taskkill /T /F /PID $one.Id | Out-Null
    exit 1
}
exit $one.ExitCode
