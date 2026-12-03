# What the scheduled task CodeMySpec runs (install.ps1 registers it): starts the
# loop, writes everything it prints to logs\workflow.log beside the app folder,
# and starts it again five seconds after it stops.
#
# The log is turned over at 5 MB: workflow.log.1 is the one before, up to
# workflow.log.3.
#
# The loop's standard input is a pipe only this script holds, and the loop is
# told to stop when it ends (WORKFLOW_STOP_WITH_INPUT). So ending the task
# takes the loop down however this script goes (Workflow.StopWithInput).

$ErrorActionPreference = 'Stop'
$app = Split-Path $PSScriptRoot -Parent
$logs = Join-Path (Split-Path $app -Parent) 'logs'
$log = Join-Path $logs 'workflow.log'
$limit = 5MB
$kept = 3

# What install.ps1 was given (port, data folder): the `workflow` command reads the same file.
$settings = Join-Path $app 'service.env'
if (Test-Path $settings) {
  foreach ($line in Get-Content $settings) {
    if ($line -match '^([A-Z_]+)=(.*)$' -and -not (Test-Path "Env:$($Matches[1])")) {
      Set-Item "Env:$($Matches[1])" $Matches[2]
    }
  }
}
$env:WORKFLOW_STOP_WITH_INPUT = '1'
# Where Claude Code's own installer puts `claude`.
$local = Join-Path $env:USERPROFILE '.local\bin'
if (Test-Path $local) { $env:Path = "$env:Path;$local" }

New-Item -ItemType Directory -Force $logs | Out-Null

function Open-Log {
  $file = New-Object IO.FileStream($log, [IO.FileMode]::Append, [IO.FileAccess]::Write, [IO.FileShare]::ReadWrite)
  $writer = New-Object IO.StreamWriter($file, (New-Object Text.UTF8Encoding($false)))
  $writer.AutoFlush = $true
  $writer
}

function Step-Log($writer) {
  $writer.Dispose()
  for ($n = $kept; $n -ge 1; $n--) {
    $from = if ($n -eq 1) { $log } else { "$log.$($n - 1)" }
    if (Test-Path $from) { Move-Item -Force $from "$log.$n" }
  }
  Open-Log
}

$writer = Open-Log

while ($true) {
  $start = New-Object Diagnostics.ProcessStartInfo
  $start.FileName = $env:ComSpec
  $start.Arguments = "/d /s /c `"`"$app\bin\workflow.bat`" start 2>&1`""
  $start.WorkingDirectory = $env:USERPROFILE
  $start.UseShellExecute = $false
  $start.CreateNoWindow = $true
  $start.RedirectStandardInput = $true
  $start.RedirectStandardOutput = $true
  $start.StandardOutputEncoding = [Text.Encoding]::UTF8
  $loop = [Diagnostics.Process]::Start($start)

  while ($null -ne ($line = $loop.StandardOutput.ReadLine())) {
    $writer.WriteLine($line)
    if ($writer.BaseStream.Length -gt $limit) { $writer = Step-Log $writer }
  }

  $loop.WaitForExit()
  $writer.WriteLine("$(Get-Date -Format s) [service] the loop stopped (status $($loop.ExitCode)); starting it again in 5 seconds")
  Start-Sleep -Seconds 5
}
