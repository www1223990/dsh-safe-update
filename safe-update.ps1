<#
.SYNOPSIS
  Safely update DeepSeek Harness (DSH) desktop on Windows.

.DESCRIPTION
  Portable update helper:
    1. Finds the DSH install directory (or uses -InstallDir).
    2. Reads the update feed URL from <InstallDir>\resources\app-update.yml
       when -FeedUrl is not supplied.
    3. Downloads the official full installer and verifies its SHA-512.
    4. Stops DSH and helper processes that can keep the install directory busy.
    5. Runs the installer silently from a safe working directory.
    6. Verifies the installed version and restarts DSH.

  Run this from a regular PowerShell / Windows Terminal window OUTSIDE DSH.
  It terminates the running DSH session, so save your work first.

.PARAMETER InstallDir
  DSH install directory. If omitted, auto-detected from the running process,
  the uninstall registry entry, common install paths, and D:\deepseek.

.PARAMETER FeedUrl
  Update feed URL. If omitted, read from <InstallDir>\resources\app-update.yml,
  falling back to the official stable Windows feed.

.PARAMETER CheckOnly
  Only check the current/latest version and list DSH-related processes.
  Does not download, stop processes, or install anything.

.PARAMETER NoStart
  Do not restart DSH after a successful update.

.PARAMETER Force
  Do not ask for confirmation before stopping DSH-related processes.
#>
[CmdletBinding()]
param(
    [string]$InstallDir = '',
    [string]$FeedUrl = '',
    [switch]$CheckOnly,
    [switch]$NoStart,
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch {}

$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$logDir = if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'dsh-safe-update' } else { $scriptDir }
try {
    if (-not (Test-Path -LiteralPath $logDir)) {
        New-Item -ItemType Directory -Path $logDir -Force | Out-Null
    }
} catch {
    $logDir = $scriptDir
}
$logFile = Join-Path $logDir 'safe-update.log'
$defaultFeedUrl = 'https://download.deepseek.com/dsh-desk/feeds/win-x64/stable.yml'

function Write-Log {
    param([string]$Message)
    $line = '[{0}] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
    Write-Host $Message
    try {
        Add-Content -LiteralPath $logFile -Value $line -Encoding UTF8 -ErrorAction SilentlyContinue
    } catch {}
}

function Get-ProcessSnapshot {
    return @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue)
}

function Test-DshInstallDir {
    param([string]$Dir)
    if ([string]::IsNullOrWhiteSpace($Dir)) { return $false }
    $exe = Join-Path $Dir 'DeepSeek Harness.exe'
    $asar = Join-Path $Dir 'resources\app.asar'
    return ((Test-Path -LiteralPath $exe -PathType Leaf) -and (Test-Path -LiteralPath $asar -PathType Leaf))
}

function Get-RegistryInstallDirs {
    $result = New-Object System.Collections.Generic.List[string]
    $keys = @(
        'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    foreach ($key in $keys) {
        $entries = @(Get-ItemProperty -Path $key -ErrorAction SilentlyContinue)
        foreach ($e in $entries) {
            if (-not $e) { continue }
            $name = [string]$e.DisplayName
            if ($name -notmatch '(?i)DeepSeek\s+Harness') { continue }
            if ($e.InstallLocation) {
                $result.Add(([string]$e.InstallLocation).Trim().Trim('"'))
            }
            foreach ($prop in @('UninstallString', 'QuietUninstallString', 'DisplayIcon')) {
                $value = [string]$e.$prop
                if (-not $value) { continue }
                $exe = ''
                if ($value -match '^\s*"([^"]+\.exe)"') { $exe = $Matches[1] }
                elseif ($value -match '^\s*([^\s"]+\.exe)') { $exe = $Matches[1] }
                elseif ($value -match '([A-Za-z]:\\[^,"]+?\.exe)') { $exe = $Matches[1] }
                if ($exe) {
                    try { $result.Add((Split-Path -Parent $exe)) } catch {}
                }
            }
        }
    }
    return @($result)
}

function Resolve-DshInstallDir {
    if ($InstallDir) {
        $explicit = $InstallDir.Trim().Trim('"').TrimEnd([char[]]@('\', '/'))
        if (-not (Test-DshInstallDir $explicit)) {
            throw "DSH install directory not found or invalid: $explicit (expected DeepSeek Harness.exe and resources\app.asar)."
        }
        return $explicit
    }

    $candidates = New-Object System.Collections.Generic.List[string]
    $all = @(Get-ProcessSnapshot)
    foreach ($p in $all) {
        if (([string]$p.Name -ieq 'DeepSeek Harness.exe') -and $p.ExecutablePath) {
            try { $candidates.Add((Split-Path -Parent ([string]$p.ExecutablePath))) } catch {}
        }
    }
    foreach ($d in @(Get-RegistryInstallDirs)) {
        if ($d) { $candidates.Add($d) }
    }
    if ($env:LOCALAPPDATA) { $candidates.Add((Join-Path $env:LOCALAPPDATA 'Programs\DeepSeek Harness')) }
    if ($env:ProgramFiles) { $candidates.Add((Join-Path $env:ProgramFiles 'DeepSeek Harness')) }
    if (${env:ProgramFiles(x86)}) { $candidates.Add((Join-Path ${env:ProgramFiles(x86)} 'DeepSeek Harness')) }
    $candidates.Add('D:\deepseek')

    $seen = @{}
    foreach ($c in $candidates) {
        if (-not $c) { continue }
        $dir = ([string]$c).Trim().Trim('"').TrimEnd([char[]]@('\', '/'))
        if (-not $dir) { continue }
        $key = $dir.ToLowerInvariant()
        if ($seen.ContainsKey($key)) { continue }
        $seen[$key] = $true
        if (Test-DshInstallDir $dir) { return $dir }
    }
    throw 'DeepSeek Harness installation was not found. Pass -InstallDir with the folder containing "DeepSeek Harness.exe".'
}

function Get-EffectiveFeedUrl {
    param([string]$Dir)
    if ($FeedUrl) { return $FeedUrl }
    $cfg = Join-Path $Dir 'resources\app-update.yml'
    if (Test-Path -LiteralPath $cfg) {
        try {
            $text = Get-Content -LiteralPath $cfg -Raw -ErrorAction Stop
            $mUrl = [regex]::Match($text, '(?m)^\s*url:\s*(.+?)\s*$')
            $mChannel = [regex]::Match($text, '(?m)^\s*channel:\s*(\S+)')
            if ($mUrl.Success) {
                $base = $mUrl.Groups[1].Value.Trim().Trim('"').Trim("'")
                if ($base -match '^https?://') {
                    if ($base -match '\.ya?ml$') { return $base }
                    $channel = if ($mChannel.Success) { $mChannel.Groups[1].Value.Trim().Trim('"').Trim("'") } else { 'stable' }
                    return ($base.TrimEnd('/') + '/' + $channel + '.yml')
                }
            }
        } catch {}
    }
    return $defaultFeedUrl
}

function Get-DshProfileRoots {
    param($AllProcesses)
    $roots = New-Object System.Collections.Generic.List[string]
    foreach ($p in @($AllProcesses)) {
        $cmd = [string]$p.CommandLine
        if (-not $cmd) { continue }
        $found = [regex]::Matches($cmd, '(?i)("[^"]*?[\\/]profiles[\\/][^"]*?"|\S*?[\\/]profiles[\\/]\S*)')
        foreach ($m in $found) {
            $raw = $m.Value.Trim('"')
            $m2 = [regex]::Match($raw, '(?i)^(.+?[\\/]profiles[\\/][^\\/\s"]+)')
            if ($m2.Success) {
                $root = $m2.Groups[1].Value.TrimEnd([char[]]@('\', '/'))
                if ($root) { $roots.Add($root) }
            }
        }
    }
    return @($roots | Select-Object -Unique)
}

function Get-DshProcesses {
    $all = @(Get-ProcessSnapshot)
    $profileRoots = @(Get-DshProfileRoots $all)
    $installPrefix = ''
    if ($InstallDir) { $installPrefix = $InstallDir.TrimEnd([char[]]@('\', '/')) + '\' }
    $list = @()
    foreach ($p in $all) {
        if ([int]$p.ProcessId -eq $PID) { continue }
        $name = [string]$p.Name
        $cmd = [string]$p.CommandLine
        $exePath = [string]$p.ExecutablePath
        $isNamed = ($name -ieq 'DeepSeek Harness.exe') -or ($name -ieq 'dsh-cua-windows.exe') -or ($name -ieq 'dsh-tailcat-host.exe') -or ($name -ieq 'dsh-cua-animator.exe')
        $inInstallDir = $false
        if ($installPrefix -and $exePath) {
            $inInstallDir = $exePath.StartsWith($installPrefix, [System.StringComparison]::OrdinalIgnoreCase)
        }
        $isProfileNode = $false
        if (($name -ieq 'node.exe') -and $cmd) {
            if ($cmd -match '(?i)dsh-local-backup[\\/]+lib[\\/]+watch\.mjs') { $isProfileNode = $true }
            if (-not $isProfileNode) {
                foreach ($root in $profileRoots) {
                    if ($cmd.IndexOf($root, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
                        $isProfileNode = $true
                        break
                    }
                }
            }
        }
        if ($isNamed -or $inInstallDir -or $isProfileNode) { $list += $p }
    }
    return $list
}

function Test-DshAncestor {
    param([int]$StartPid)
    $all = @(Get-ProcessSnapshot)
    $byId = @{}
    foreach ($p in $all) { $byId[[int]$p.ProcessId] = $p }
    $cur = $StartPid
    for ($i = 0; $i -lt 20; $i++) {
        if (-not $byId.ContainsKey($cur)) { break }
        $p = $byId[$cur]
        $ppid = [int]$p.ParentProcessId
        if ($ppid -le 0 -or $ppid -eq $cur) { break }
        if (-not $byId.ContainsKey($ppid)) { break }
        $parent = $byId[$ppid]
        $pname = [string]$parent.Name
        if ($pname -ieq 'DeepSeek Harness.exe' -or $pname -ieq 'dsh-cua-windows.exe' -or $pname -ieq 'dsh-tailcat-host.exe') { return $true }
        $pexe = [string]$parent.ExecutablePath
        if ($pexe -and $InstallDir) {
            $prefix = $InstallDir.TrimEnd([char[]]@('\', '/')) + '\'
            if ($pexe.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
        }
        $cur = $ppid
    }
    return $false
}

function Get-LocalVersion {
    $exe = Join-Path $InstallDir 'DeepSeek Harness.exe'
    if (-not (Test-Path -LiteralPath $exe)) { return '' }
    $v = (Get-Item -LiteralPath $exe).VersionInfo.FileVersion
    if ($v) { return ([string]$v).Trim() }
    return ''
}

function Get-Sha512Base64 {
    param([string]$Path)
    $sha = [System.Security.Cryptography.SHA512]::Create()
    try {
        $fs = [System.IO.File]::OpenRead($Path)
        try { $bytes = $sha.ComputeHash($fs) } finally { $fs.Dispose() }
    } finally {
        $sha.Dispose()
    }
    return [Convert]::ToBase64String($bytes)
}

function Get-FeedScalar {
    param([string]$Text, [string]$Key)
    $lines = $Text -split "\r?\n"
    $pattern = '^{0}:\s*(.*?)\s*$' -f [regex]::Escape($Key)
    for ($i = 0; $i -lt $lines.Length; $i++) {
        if ($lines[$i] -match $pattern) {
            $raw = [string]$Matches[1]
            # Electron-builder feeds use YAML folded block scalars for long
            # values, e.g. "path: >-" followed by an indented URL line.
            if ($raw -match '^[>|][+-]?\d*$') {
                $parts = New-Object System.Collections.Generic.List[string]
                $j = $i + 1
                while ($j -lt $lines.Length) {
                    $line = $lines[$j]
                    if ($line -match '^\s+\S') {
                        $parts.Add($line.Trim())
                        $j++
                        continue
                    }
                    if ($line -match '^\s*$') { $j++; continue }
                    break
                }
                return (($parts -join '') -replace '\s+', '')
            }
            return $raw.Trim().Trim('"').Trim("'")
        }
    }
    return $null
}

function Get-FeedInfo {
    param([string]$Url)
    $web = New-Object System.Net.WebClient
    $web.Encoding = [System.Text.Encoding]::UTF8
    try { $web.Headers['User-Agent'] = 'dsh-safe-update/1.1' } catch {}
    $yaml = $web.DownloadString($Url)
    $version = Get-FeedScalar -Text $yaml -Key 'version'
    $installerUrl = Get-FeedScalar -Text $yaml -Key 'path'
    $sha512 = Get-FeedScalar -Text $yaml -Key 'sha512'
    if ([string]::IsNullOrWhiteSpace($version) -or [string]::IsNullOrWhiteSpace($installerUrl) -or [string]::IsNullOrWhiteSpace($sha512)) {
        throw 'Could not parse the update feed.'
    }
    if ($installerUrl -notmatch '^https?://') {
        $base = $Url.Substring(0, $Url.LastIndexOf('/') + 1)
        $installerUrl = $base + $installerUrl.TrimStart('/')
    }
    if ($installerUrl -notmatch '^https?://\S+$') {
        throw "Could not resolve a valid installer URL from the update feed (got '$installerUrl')."
    }
    if ($sha512 -notmatch '^[A-Za-z0-9+/=]+$') {
        throw 'The update feed SHA-512 value is not valid base64.'
    }
    $mSize = [regex]::Match($yaml, '(?m)^\s*size:\s*(\d+)')
    $size = 0
    if ($mSize.Success) { $size = [int64]$mSize.Groups[1].Value }
    return [pscustomobject]@{
        Version = $version.Trim()
        Url = $installerUrl
        Sha512 = $sha512.Trim()
        Size = $size
    }
}

function Get-Installer {
    param($Feed)
    $cacheDir = $logDir
    if (-not (Test-Path -LiteralPath $cacheDir)) {
        New-Item -ItemType Directory -Path $cacheDir -Force | Out-Null
    }
    $file = Join-Path $cacheDir ('deepseek-harness-{0}-win-x64.exe' -f $Feed.Version)
    $needDownload = $true
    if (Test-Path -LiteralPath $file) {
        $sizeOk = $true
        if ($Feed.Size -gt 0) {
            $sizeOk = ((Get-Item -LiteralPath $file).Length -eq $Feed.Size)
        }
        if ($sizeOk -and ((Get-Sha512Base64 $file) -eq $Feed.Sha512)) {
            $needDownload = $false
            Write-Log "Using cached installer: $file"
        }
    }
    if ($needDownload) {
        Write-Log "Downloading full installer: $($Feed.Url)"
        $part = "$file.part"
        if (Test-Path -LiteralPath $part) { Remove-Item -LiteralPath $part -Force }
        $web = New-Object System.Net.WebClient
        $web.Encoding = [System.Text.Encoding]::UTF8
        try { $web.Headers['User-Agent'] = 'dsh-safe-update/1.0' } catch {}
        $attempt = 0
        while ($true) {
            $attempt++
            try {
                $web.DownloadFile($Feed.Url, $part)
                break
            } catch {
                if ($attempt -ge 3) { throw }
                Write-Log "Download attempt $attempt failed; retrying..."
                Start-Sleep -Seconds 2
            }
        }
        if ($Feed.Size -gt 0) {
            $actualSize = (Get-Item -LiteralPath $part).Length
            if ($actualSize -ne $Feed.Size) {
                Remove-Item -LiteralPath $part -Force -ErrorAction SilentlyContinue
                throw "Installer size mismatch: got $actualSize, expected $($Feed.Size)."
            }
        }
        $actual = Get-Sha512Base64 $part
        if ($actual -ne $Feed.Sha512) {
            Remove-Item -LiteralPath $part -Force -ErrorAction SilentlyContinue
            throw 'Installer SHA-512 verification failed. Download was not installed.'
        }
        if (Test-Path -LiteralPath $file) { Remove-Item -LiteralPath $file -Force }
        Move-Item -LiteralPath $part -Destination $file
        Write-Log "Downloaded and verified: $file"
    }
    return $file
}

function Stop-DshProcesses {
    $procs = @(Get-DshProcesses)
    if ($procs.Count -eq 0) {
        Write-Log 'No DSH-related processes are running.'
        return
    }
    Write-Host ''
    Write-Host 'The following DSH-related processes will be stopped:'
    foreach ($p in $procs) {
        $detail = [string]$p.CommandLine
        if (-not $detail) { $detail = [string]$p.ExecutablePath }
        if ($detail.Length -gt 150) { $detail = $detail.Substring(0, 150) + '...' }
        Write-Host ('  PID {0,-7} {1}  {2}' -f $p.ProcessId, $p.Name, $detail)
    }
    Write-Host ''
    if (-not $Force) {
        $ans = Read-Host 'Save your work first. Stop these processes and continue? [y/N]'
        if ($ans -notmatch '^(y|yes)$') {
            Write-Log 'Cancelled by user.'
            exit 2
        }
    }
    foreach ($p in $procs) {
        try { Stop-Process -Id ([int]$p.ProcessId) -Force -ErrorAction SilentlyContinue } catch {}
    }
    $deadline = (Get-Date).AddSeconds(30)
    do {
        Start-Sleep -Milliseconds 500
        $left = @(Get-DshProcesses)
        if ($left.Count -gt 0) {
            foreach ($p in $left) {
                try { Stop-Process -Id ([int]$p.ProcessId) -Force -ErrorAction SilentlyContinue } catch {}
            }
        }
    } while ($left.Count -gt 0 -and (Get-Date) -lt $deadline)
    $left = @(Get-DshProcesses)
    if ($left.Count -gt 0) {
        $names = ($left | ForEach-Object { '{0}({1})' -f $_.Name, $_.ProcessId }) -join ', '
        throw "Some DSH processes are still running after 30s: $names"
    }
    Write-Log 'All DSH-related processes stopped.'
}

try {
    $InstallDir = Resolve-DshInstallDir
    $effectiveFeedUrl = Get-EffectiveFeedUrl -Dir $InstallDir
    Write-Log "Install directory: $InstallDir"
    Write-Log "Update feed: $effectiveFeedUrl"
    $feed = Get-FeedInfo -Url $effectiveFeedUrl
    $local = Get-LocalVersion
    if ($local) { Write-Log "Installed version: $local" } else { Write-Log 'Installed version: not found' }
    Write-Log "Latest version: $($feed.Version)"
    $running = @(Get-DshProcesses)
    Write-Log "DSH-related processes currently running: $($running.Count)"
    if ($local -eq $feed.Version) {
        Write-Log 'Already up to date. Nothing to do.'
        exit 0
    }
    if ($CheckOnly) {
        Write-Log "Installer URL: $($feed.Url)"
        Write-Log "Installer SHA-512: $($feed.Sha512)"
        Write-Log 'CheckOnly: update is available, but nothing was downloaded or installed.'
        exit 0
    }
    if (Test-DshAncestor $PID) {
        throw 'Refusing to run from inside DeepSeek Harness. Open a regular PowerShell or Windows Terminal window (or use the desktop shortcut) instead.'
    }

    $installer = Get-Installer -Feed $feed
    Write-Log 'Preparation complete. The next step stops DSH and installs the update.'
    Stop-DshProcesses

    try {
        Set-Location -LiteralPath $logDir
        [System.IO.Directory]::SetCurrentDirectory($logDir)
    } catch {}

    Write-Log "Running installer silently: $installer"
    Write-Log "Installer arguments: /S /D=$InstallDir"
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $installer
    $psi.Arguments = "/S /D=$InstallDir"
    $psi.WorkingDirectory = $logDir
    $psi.UseShellExecute = $true
    $proc = [System.Diagnostics.Process]::Start($psi)
    $proc.WaitForExit()
    $exitCode = $proc.ExitCode
    Write-Log "Installer exit code: $exitCode"
    if ($exitCode -ne 0 -and $exitCode -ne 3010) {
        throw "Installer failed with exit code $exitCode."
    }

    $deadline = (Get-Date).AddSeconds(120)
    do {
        Start-Sleep -Seconds 1
        $newLocal = Get-LocalVersion
    } while ($newLocal -ne $feed.Version -and (Get-Date) -lt $deadline)
    if ($newLocal -ne $feed.Version) {
        throw "Installed version is '$newLocal', expected '$($feed.Version)'."
    }
    Write-Log "Update succeeded: $newLocal"

    if (-not $NoStart) {
        $after = @(Get-DshProcesses)
        if ($after.Count -eq 0) {
            Start-Process -FilePath (Join-Path $InstallDir 'DeepSeek Harness.exe') -WorkingDirectory $InstallDir | Out-Null
            Write-Log 'DeepSeek Harness started.'
        } else {
            Write-Log 'DeepSeek Harness is already running; not starting another instance.'
        }
    }
    Write-Log 'Done.'
    exit 0
} catch {
    Write-Log ("ERROR: " + $_.Exception.Message)
    exit 1
}
