<#
.SYNOPSIS
  Create (or remove) a desktop shortcut for the safe DSH updater.

.PARAMETER Remove
  Remove the shortcut instead of creating it.
#>
[CmdletBinding()]
param(
    [switch]$Remove
)

$ErrorActionPreference = 'Stop'
$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$target = Join-Path $scriptDir 'safe-update.cmd'
$desktop = [Environment]::GetFolderPath('Desktop')
$linkPath = Join-Path $desktop 'DeepSeek Harness 安全更新.lnk'

if ($Remove) {
    if (Test-Path -LiteralPath $linkPath) {
        Remove-Item -LiteralPath $linkPath -Force
        Write-Host "Shortcut removed: $linkPath"
    } else {
        Write-Host "Shortcut not found: $linkPath"
    }
    exit 0
}

if (-not (Test-Path -LiteralPath $target)) {
    throw "safe-update.cmd was not found next to this script: $target"
}

$dshExe = ''
$keys = @(
    'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
)
foreach ($key in $keys) {
    if ($dshExe) { break }
    $entries = @(Get-ItemProperty -Path $key -ErrorAction SilentlyContinue)
    foreach ($e in $entries) {
        if (-not $e) { continue }
        if ([string]$e.DisplayName -notmatch '(?i)DeepSeek\s+Harness') { continue }
        if ($e.InstallLocation) {
            $candidate = Join-Path ([string]$e.InstallLocation) 'DeepSeek Harness.exe'
            if (Test-Path -LiteralPath $candidate) { $dshExe = $candidate; break }
        }
    }
}
if (-not $dshExe) {
    $running = Get-CimInstance Win32_Process -Filter "Name='DeepSeek Harness.exe'" -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($running -and $running.ExecutablePath -and (Test-Path -LiteralPath ([string]$running.ExecutablePath))) {
        $dshExe = [string]$running.ExecutablePath
    }
}
if (-not $dshExe) {
    $candidates = @()
    if ($env:LOCALAPPDATA) { $candidates += (Join-Path $env:LOCALAPPDATA 'Programs\DeepSeek Harness\DeepSeek Harness.exe') }
    if ($env:ProgramFiles) { $candidates += (Join-Path $env:ProgramFiles 'DeepSeek Harness\DeepSeek Harness.exe') }
    $candidates += 'D:\deepseek\DeepSeek Harness.exe'
    foreach ($c in $candidates) {
        if (Test-Path -LiteralPath $c) { $dshExe = $c; break }
    }
}

$shell = New-Object -ComObject WScript.Shell
$shortcut = $shell.CreateShortcut($linkPath)
$shortcut.TargetPath = $target
$shortcut.WorkingDirectory = $scriptDir
$shortcut.Description = '安全更新 DeepSeek Harness：检查官方版本、下载校验、关闭 DSH 相关进程、静默安装并重启'
if ($dshExe) { $shortcut.IconLocation = "$dshExe,0" }
$shortcut.Save()
Write-Host "Shortcut created: $linkPath"
Write-Host "Target: $target"
