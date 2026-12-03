# CodeMySpec for Windows (x64): installs the loop for the person who runs this,
# starts it now and at each sign-in to Windows, and puts the `workflow` command
# on PATH. No Administrator rights and no password.
#
#   irm https://github.com/Code-My-Spec/workflow/releases/latest/download/install.ps1 -OutFile $env:TEMP\codemyspec-install.ps1; powershell -ExecutionPolicy Bypass -File $env:TEMP\codemyspec-install.ps1
#
# It unpacks codemyspec-windows-x64.zip (a plain `mix release` with its own
# Erlang) into %LOCALAPPDATA%\CodeMySpec\app, adds its `cli` folder to your
# PATH, and registers and starts the scheduled task CodeMySpec, which runs the
# loop as you, with no window, while you are signed in (as `brew services` does
# on a Mac). Its log is %LOCALAPPDATA%\CodeMySpec\logs\workflow.log.
#
# Run it again to upgrade. -Uninstall removes it and leaves ~/.workflow alone.
#
#   -Zip PATH         install this zip instead of downloading the latest release
#   -Version vN.N.N   download that release instead of the latest
#   -TaskName, -InstallDir, -Port, -DataDir
#                     a second install beside the first: its own task, folder,
#                     port (default 4010) and data folder (default ~/.workflow)

[CmdletBinding()]
param(
  [string]$Zip,
  [string]$Version = 'latest',
  [string]$TaskName = 'CodeMySpec',
  [string]$InstallDir = (Join-Path $env:LOCALAPPDATA 'CodeMySpec'),
  [int]$Port = 4010,
  [string]$DataDir,
  [switch]$Uninstall
)

$ErrorActionPreference = 'Stop'
$Repo = 'Code-My-Spec/workflow'
$Asset = 'codemyspec-windows-x64.zip'
$app = Join-Path $InstallDir 'app'
$cli = Join-Path $app 'cli'
$logs = Join-Path $InstallDir 'logs'

function Say($m) { Write-Host ">>> $m" }

# Ends the task, then waits for every process running from this install's own
# folder to be gone, ending by its id any that is still there after 20 seconds.
function Stop-Loop {
  $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
  if ($task) {
    Say "Stopping the task $TaskName..."
    Stop-ScheduledTask -TaskName $TaskName
  }
  $ours = { @(Get-CimInstance Win32_Process | Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith("$app\", [StringComparison]::OrdinalIgnoreCase) }) }
  for ($waited = 0; $waited -lt 20 -and (& $ours).Count -gt 0; $waited++) { Start-Sleep -Seconds 1 }
  foreach ($left in (& $ours)) { Stop-Process -Id $left.ProcessId -Force -ErrorAction SilentlyContinue }
  [bool]$task
}

function Set-UserPath([string]$dir, [bool]$present) {
  $entries = @([Environment]::GetEnvironmentVariable('Path', 'User') -split ';' | Where-Object { $_ -and ($_.TrimEnd('\') -ne $dir.TrimEnd('\')) })
  if ($present) { $entries += $dir }
  [Environment]::SetEnvironmentVariable('Path', ($entries -join ';'), 'User')
}

if ($Uninstall) {
  if (Stop-Loop) { Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false }
  Set-UserPath $cli $false
  if (Test-Path $InstallDir) { Remove-Item -Recurse -Force $InstallDir }
  Say "Removed the task $TaskName and $InstallDir. Your projects and settings are left as they were."
  exit 0
}

if (-not $Zip) {
  $url = if ($Version -eq 'latest') { "https://github.com/$Repo/releases/latest/download/$Asset" }
         else { "https://github.com/$Repo/releases/download/$Version/$Asset" }
  $Zip = Join-Path $env:TEMP $Asset
  Say "Downloading $url..."
  $ProgressPreference = 'SilentlyContinue'
  Invoke-WebRequest -Uri $url -OutFile $Zip -UseBasicParsing
}

Stop-Loop | Out-Null

Say "Unpacking into $app..."
if (Test-Path $app) { Remove-Item -Recurse -Force $app }
New-Item -ItemType Directory -Force $app, $logs | Out-Null
Expand-Archive -Path $Zip -DestinationPath $app -Force
foreach ($needed in 'bin\workflow.bat', 'cli\workflow.cmd', 'cli\service.ps1') {
  if (-not (Test-Path (Join-Path $app $needed))) { throw "$Zip is not a CodeMySpec package: it has no $needed." }
}

# What the loop and the `workflow` command both run with (cli\service.ps1 and cli\workflow.cmd read it).
$settings = @('# Written by install.ps1.', "WORKFLOW_PORT=$Port")
if ($DataDir) { $settings += @("WORKFLOW_HOME=$DataDir", "CMS_STATE_DIR=$DataDir\state") }
Set-Content (Join-Path $app 'service.env') -Encoding Ascii -Value $settings

Set-UserPath $cli $true

# The task: cli\service.ps1 under a console host that shows no window, as you,
# from each sign-in until you sign out, with no time limit.
$me = [Security.Principal.WindowsIdentity]::GetCurrent().Name
$action = New-ScheduledTaskAction -Execute 'conhost.exe' `
  -Argument "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$cli\service.ps1`""
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $me
$principal = New-ScheduledTaskPrincipal -UserId $me -LogonType Interactive -RunLevel Limited
$rules = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries `
  -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew
Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $principal -Settings $rules `
  -Description "The CodeMySpec loop on 127.0.0.1:$Port." -Force | Out-Null
Say "Starting the task $TaskName..."
Start-ScheduledTask -TaskName $TaskName

Say "Installed: the loop is running on 127.0.0.1:$Port, and starts when you sign in. Log: $logs\workflow.log"
Say 'Open a new terminal, then, in your project''s repository:'
Write-Host '    workflow add --server wss://YOUR-SERVER/socket/websocket --project YOUR-PROJECT-ID'
Write-Host '    workflow sign-in'
Say "Stop it:  Stop-ScheduledTask $TaskName     Start it:  Start-ScheduledTask $TaskName"

# The loop runs these three, found on your PATH.
$path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User') + ";$env:USERPROFILE\.local\bin"
$missing = @{
  git    = 'winget install Git.Git'
  just   = 'winget install Casey.Just'
  claude = 'irm https://claude.ai/install.ps1 | iex    (then run claude once, to sign in)'
}
foreach ($program in 'git', 'just', 'claude') {
  $found = $path -split ';' | Where-Object { $_ } | Where-Object {
    (Test-Path (Join-Path $_ "$program.exe")) -or (Test-Path (Join-Path $_ "$program.cmd")) } | Select-Object -First 1
  if (-not $found) { Say "Not installed yet: $program. Install it with:  $($missing[$program])  then:  Stop-ScheduledTask $TaskName; Start-ScheduledTask $TaskName" }
}
