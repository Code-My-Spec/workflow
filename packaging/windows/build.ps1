# Builds codemyspec-windows-x64.zip: `just package` for Windows. Run it in the
# repository's root on an x64 Windows machine with Elixir, Erlang and git:
#
#   powershell -ExecutionPolicy Bypass -File packaging\windows\build.ps1 -App C:\path\to\the\app
#
# The zip is the prod release (its own Erlang), `cli\workflow.cmd` (the
# `workflow` command), `cli\service.ps1` (what the scheduled task runs) and, from the
# CodeMySpec app's repository, the default plugin and instructions. It prints
# `zip: <path>` and `sha256: <hash>`. Upload the zip and install.ps1 to the
# GitHub release; it publishes nothing itself.
#
#   -App PATH     the CodeMySpec app's repository (without it the package has no plugin)

[CmdletBinding()]
param(
  [string]$App
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$release = Join-Path $root '_build\prod\rel\workflow'
$zip = Join-Path $root '_build\codemyspec-windows-x64.zip'

function Run([string]$program, [string[]]$arguments) {
  & $program @arguments
  if ($LASTEXITCODE -ne 0) { throw "$program $arguments failed ($LASTEXITCODE)" }
}

if ($App) {
  foreach ($needed in 'plugins\phoenix\.claude-plugin\plugin.json', 'plugins\claude\directory\skills\interview\SKILL.md') {
    if (-not (Test-Path (Join-Path $App $needed))) { throw "build.ps1: $App has no $needed" }
  }
}

Push-Location $root
try {
  $env:MIX_ENV = 'prod'
  Run 'mix' @('deps.get')
  Run 'mix' @('release', '--overwrite')
} finally {
  Pop-Location
}

foreach ($stale in 'plugin', 'instructions.md', 'cli', 'service.env', 'tmp') {
  $path = Join-Path $release $stale
  if (Test-Path $path) { Remove-Item -Recurse -Force $path }
}

if ($App) {
  Copy-Item -Recurse (Join-Path $App 'plugins\phoenix') (Join-Path $release 'plugin')
  Copy-Item (Join-Path $App 'plugins\claude\directory\skills\interview\SKILL.md') (Join-Path $release 'instructions.md')
} else {
  Write-Warning 'build.ps1: no -App given: this package carries no default plugin or instructions.'
}

New-Item -ItemType Directory -Force (Join-Path $release 'cli') | Out-Null
Copy-Item (Join-Path $PSScriptRoot 'workflow.cmd') (Join-Path $release 'cli\workflow.cmd')
Copy-Item (Join-Path $PSScriptRoot 'service.ps1') (Join-Path $release 'cli\service.ps1')

if (Test-Path $zip) { Remove-Item -Force $zip }
Compress-Archive -Path (Join-Path $release '*') -DestinationPath $zip
Write-Output "zip: $zip"
Write-Output "sha256: $((Get-FileHash -Algorithm SHA256 $zip).Hash.ToLower())"
