# Run on the interactive desktop behind a private port. Only one job can use the screen.
# Return timings, names of failed tests and a verdict, never command output or artifacts.
$ErrorActionPreference = 'Stop'
Set-Location C:\ci
$listener = [Net.HttpListener]::new()
$listener.Prefixes.Add('http://+:18742/')
$listener.Start()
$job = $null
$next = $null
# The run that asked reads every 10 s. Cancelled, or cut off from here, it never says so: it only stops reading.
$patience = 120
$read = [Diagnostics.Stopwatch]::StartNew()
function Reply($text) {
    $data = [Text.Encoding]::ASCII.GetBytes($text)
    $response.ContentLength64 = $data.Length
    $response.Headers['Cache-Control'] = 'no-store'
    $response.OutputStream.Write($data, 0, $data.Length)
}
try {
    while ($listener.IsListening) {
        if ($job -and !$job.HasExited -and $read.Elapsed.TotalSeconds -gt $patience) {
            # With everything it opened: a test left spinning takes the processors from the next run.
            cmd.exe /d /c "taskkill.exe /PID $($job.Id) /T /F >nul 2>&1"
        }
        if (!$next) { $next = $listener.GetContextAsync() }
        if (!$next.Wait(5000)) { continue }
        $context = $next.Result
        $next = $null
        $request = $context.Request
        $response = $context.Response
        try {
            if ($request.RawUrl -notmatch '^/([0-9]{1,20}-[0-9]{1,5}-([a-f0-9]{40}))(?:/(main|[0-9]{1,10}))?$') {
                $response.StatusCode = 404
                continue
            }
            $id = $Matches[1]
            $sha = $Matches[2]
            $ref = $Matches[3]
            if ($request.HttpMethod -eq 'POST' -and $ref) {
                if (($job -and !$job.HasExited) -or (Test-Path busy)) { Reply 'busy'; continue }
                if (!(Get-Process explorer -ErrorAction SilentlyContinue) -or (Test-Path "$id.txt")) {
                    Reply 'unavailable'
                    continue
                }
                $current = $id
                $job = Start-Process powershell.exe -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File C:\ci\worker.ps1 $id $sha $ref" -WindowStyle Hidden -PassThru
                [void]$job.Handle
                $read.Restart()
                Reply 'accepted'
            } elseif ($request.HttpMethod -eq 'GET' -and $id -eq $current -and $job) {
                $read.Restart()
                $state = 'running'
                if ($job.HasExited) {
                    $state = switch ($job.ExitCode) { 0 { 'passed' } 10 { 'failed' } default { 'unavailable' } }
                }
                $steps = @(Get-Content "$id.txt" -ErrorAction SilentlyContinue)
                if ($state -eq 'passed' -and @($steps -match ' 0$').Count -lt 8) { $state = 'unavailable' }
                Reply (($steps + $state) -join "`n")
            } else {
                Reply 'unavailable'
            }
        } catch { $response.StatusCode = 503 } finally { $response.Close() }
    }
} finally { $listener.Close() }
