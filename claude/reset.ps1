$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

function Get-EnvironmentValue {
    param([string]$Name, [string]$DefaultValue)

    $value = [Environment]::GetEnvironmentVariable($Name)
    if ([string]::IsNullOrWhiteSpace($value)) {
        return $DefaultValue
    }
    return $value
}

function Test-SafePath {
    param(
        [string]$Path,
        [string]$UserHome
    )

    if ([string]::IsNullOrWhiteSpace($Path)) {
        return $false
    }

    $trimmed = $Path.TrimEnd('\', '/')
    $homeTrimmed = $UserHome.TrimEnd('\', '/')
    if ([string]::IsNullOrWhiteSpace($trimmed)) {
        return $false
    }
    if ($trimmed.Length -le 2 -and $trimmed.EndsWith(':')) {
        return $false
    }
    if ($trimmed.Equals($homeTrimmed, [StringComparison]::OrdinalIgnoreCase)) {
        return $false
    }
    if ($trimmed -eq '.' -or $trimmed -eq '/') {
        return $false
    }

    return $true
}

function Get-ClaudeDesktopProcesses {
    $procs = @(Get-Process -Name 'claude' -ErrorAction SilentlyContinue)
    $desktopProcs = @()
    foreach ($p in $procs) {
        $exePath = $null
        try {
            $exePath = $p.Path
        }
        catch {
            $exePath = $null
        }
        if ([string]::IsNullOrWhiteSpace($exePath)) {
            continue
        }
        if (
            ($exePath -like '*\WindowsApps\Claude_*') -or
            ($exePath -like '*\AnthropicClaude\*')
        ) {
            $desktopProcs += $p
        }
    }
    return $desktopProcs
}

function Stop-ClaudeDesktopIfNeeded {
    param([string]$OverrideDir)

    if (-not [string]::IsNullOrWhiteSpace($OverrideDir)) {
        return
    }
    $noRestart = [Environment]::GetEnvironmentVariable('GENKI_CLAUDE_DESKTOP_NO_RESTART')
    if (-not [string]::IsNullOrWhiteSpace($noRestart)) {
        switch ($noRestart.Trim().ToLowerInvariant()) {
            '1' { return }
            'true' { return }
            'yes' { return }
        }
    }

    $procs = @(Get-ClaudeDesktopProcesses)
    if ($procs.Count -eq 0) {
        return
    }

    Write-Host 'Closing Claude Desktop...'
    foreach ($p in $procs) {
        try {
            if ($p.MainWindowHandle -ne [IntPtr]::Zero) {
                $p.CloseMainWindow() | Out-Null
            }
        }
        catch {
            # Ignore processes that already exited
        }
    }

    for ($i = 0; $i -lt 10; $i++) {
        if (@(Get-ClaudeDesktopProcesses).Count -eq 0) {
            return
        }
        Start-Sleep -Milliseconds 500
    }

    $remaining = @(Get-ClaudeDesktopProcesses)
    foreach ($p in $remaining) {
        Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
    }

    for ($i = 0; $i -lt 10; $i++) {
        if (@(Get-ClaudeDesktopProcesses).Count -eq 0) {
            return
        }
        Start-Sleep -Milliseconds 500
    }

    if (@(Get-ClaudeDesktopProcesses).Count -gt 0) {
        throw 'Could not close Claude Desktop automatically. Please quit Claude Desktop (including from the system tray) and retry.'
    }
}

function Get-ResetTargets {
    param(
        [string]$UserHome,
        [string]$SettingsPath,
        [string]$OverrideDir
    )

    $targets = New-Object 'System.Collections.Generic.List[object]'
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)

    $addTarget = {
        param([string]$Key, [string]$Path)
        if (-not [string]::IsNullOrWhiteSpace($Path) -and $seen.Add($Path)) {
            $targets.Add([PSCustomObject]@{ Key = $Key; Path = $Path })
        }
    }

    $addNormalDir = {
        param([string]$Prefix, [string]$Dir)
        & $addTarget "$Prefix-config" (Join-Path $Dir 'claude_desktop_config.json')
        & $addTarget "$Prefix-dev-settings" (Join-Path $Dir 'developer_settings.json')
    }

    $addThreepDir = {
        param([string]$Prefix, [string]$Dir)
        & $addTarget "$Prefix-config" (Join-Path $Dir 'claude_desktop_config.json')
        & $addTarget "$Prefix-dev-settings" (Join-Path $Dir 'developer_settings.json')
        & $addTarget "$Prefix-config-library" (Join-Path $Dir 'configLibrary')
        & $addTarget "$Prefix-sync-hash" (Join-Path $Dir '.genki-sync-hash')
    }

    & $addTarget 'claude-settings' $SettingsPath

    if (-not [string]::IsNullOrWhiteSpace($OverrideDir)) {
        $trimmed = $OverrideDir.TrimEnd('\', '/')
        & $addNormalDir 'desktop-normal' (Join-Path $trimmed 'Claude')
        & $addThreepDir 'desktop-3p' (Join-Path $trimmed 'Claude-3p')
        return $targets
    }

    $localAppData = [Environment]::GetFolderPath('LocalApplicationData')
    if ([string]::IsNullOrWhiteSpace($localAppData)) {
        $localAppData = [Environment]::GetEnvironmentVariable('LOCALAPPDATA')
    }
    if ([string]::IsNullOrWhiteSpace($localAppData)) {
        $localAppData = Join-Path $UserHome 'AppData\Local'
    }

    $roamingAppData = [Environment]::GetFolderPath('ApplicationData')
    if ([string]::IsNullOrWhiteSpace($roamingAppData)) {
        $roamingAppData = [Environment]::GetEnvironmentVariable('APPDATA')
    }

    & $addNormalDir 'desktop-local-normal' (Join-Path $localAppData 'Claude')
    & $addThreepDir 'desktop-local-3p' (Join-Path $localAppData 'Claude-3p')

    if (-not [string]::IsNullOrWhiteSpace($roamingAppData)) {
        & $addNormalDir 'desktop-roaming-normal' (Join-Path $roamingAppData 'Claude')
        & $addThreepDir 'desktop-roaming-3p' (Join-Path $roamingAppData 'Claude-3p')
    }

    $msixLocalCache = Join-Path $localAppData 'Packages\Claude_pzs8sxrjxfjjc\LocalCache'
    & $addThreepDir 'desktop-msix-local-3p' (Join-Path $msixLocalCache 'Local\Claude-3p')
    & $addNormalDir 'desktop-msix-roaming-normal' (Join-Path $msixLocalCache 'Roaming\Claude')
    & $addThreepDir 'desktop-msix-roaming-3p' (Join-Path $msixLocalCache 'Roaming\Claude-3p')

    return $targets
}

function Resolve-RestoreDirectory {
    param(
        [string]$RestoreTarget,
        [string]$BackupRoot
    )

    if ($RestoreTarget.Equals('latest', [StringComparison]::OrdinalIgnoreCase)) {
        if (-not (Test-Path -LiteralPath $BackupRoot -PathType Container)) {
            throw "No backup directory found at $BackupRoot"
        }
        $latest = Get-ChildItem -LiteralPath $BackupRoot -Directory |
            Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'manifest.tsv') -PathType Leaf } |
            Sort-Object -Property Name |
            Select-Object -Last 1
        if ($null -eq $latest) {
            throw "No valid reset backups found in $BackupRoot"
        }
        return $latest.FullName
    }

    if (-not (Test-Path -LiteralPath $RestoreTarget -PathType Container)) {
        throw "Backup directory does not exist: $RestoreTarget"
    }
    if (-not (Test-Path -LiteralPath (Join-Path $RestoreTarget 'manifest.tsv') -PathType Leaf)) {
        throw "Backup manifest not found: $(Join-Path $RestoreTarget 'manifest.tsv')"
    }
    return $RestoreTarget
}

$UserHome = [Environment]::GetFolderPath('UserProfile')
if ([string]::IsNullOrWhiteSpace($UserHome)) {
    $UserHome = $HOME
}
$ClaudeConfigDirectory = Get-EnvironmentValue 'CLAUDE_CONFIG_DIR' (Join-Path $UserHome '.claude')
$SettingsPath = Get-EnvironmentValue 'CLAUDE_SETTINGS_PATH' (Join-Path $ClaudeConfigDirectory 'settings.json')
$OverrideDir = [Environment]::GetEnvironmentVariable('CLAUDE_DESKTOP_DATA_DIR')
$BackupRoot = Get-EnvironmentValue 'GENKI_CLAUDE_RESET_BACKUP_DIR' (Join-Path $UserHome '.genki-claude-reset-backups')
$RestoreTarget = [Environment]::GetEnvironmentVariable('GENKI_CLAUDE_RESTORE_BACKUP')

if (-not [string]::IsNullOrWhiteSpace($RestoreTarget)) {
    $restoreDir = Resolve-RestoreDirectory -RestoreTarget $RestoreTarget.Trim() -BackupRoot $BackupRoot
    $manifestPath = Join-Path $restoreDir 'manifest.tsv'
    $lines = @(Get-Content -LiteralPath $manifestPath | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    $entries = @()

    foreach ($line in $lines) {
        $parts = $line -split "`t", 3
        if ($parts.Count -ne 3) {
            throw "Invalid manifest line: $line"
        }
        $action = $parts[0]
        $itemKey = $parts[1]
        $targetPath = $parts[2]

        if (-not (Test-SafePath -Path $targetPath -UserHome $UserHome)) {
            throw "Refusing to restore unsafe path from manifest: $targetPath"
        }

        if ($action -eq 'MOVED') {
            $backupItem = Join-Path $restoreDir $itemKey
            if (-not (Test-Path -LiteralPath $backupItem)) {
                throw "Backup item missing: $backupItem"
            }
        }
        elseif ($action -ne 'ABSENT') {
            throw "Unknown manifest action: $action"
        }

        $entries += [PSCustomObject]@{
            Action     = $action
            ItemKey    = $itemKey
            TargetPath = $targetPath
        }
    }

    Stop-ClaudeDesktopIfNeeded -OverrideDir $OverrideDir

    $restoredCount = 0
    $cleanedCount = 0
    foreach ($entry in $entries) {
        if (Test-Path -LiteralPath $entry.TargetPath) {
            Remove-Item -LiteralPath $entry.TargetPath -Recurse -Force
            if ($entry.Action -eq 'ABSENT') {
                Write-Host "Removed test config: $($entry.TargetPath)"
                $cleanedCount++
            }
        }

        if ($entry.Action -eq 'MOVED') {
            $parentDir = Split-Path -Parent $entry.TargetPath
            if (-not [string]::IsNullOrWhiteSpace($parentDir)) {
                New-Item -ItemType Directory -Force -Path $parentDir | Out-Null
            }
            Move-Item -LiteralPath (Join-Path $restoreDir $entry.ItemKey) -Destination $entry.TargetPath -Force
            Write-Host "Restored: $($entry.TargetPath)"
            $restoredCount++
        }
    }

    Remove-Item -LiteralPath $manifestPath -Force -ErrorAction SilentlyContinue
    if (@(Get-ChildItem -LiteralPath $restoreDir -Force -ErrorAction SilentlyContinue).Count -eq 0) {
        Remove-Item -LiteralPath $restoreDir -Force -ErrorAction SilentlyContinue
    }

    Write-Host ''
    Write-Host "Restore complete ($restoredCount item(s) restored, $cleanedCount test item(s) removed)."
}
else {
    $targets = Get-ResetTargets -UserHome $UserHome -SettingsPath $SettingsPath -OverrideDir $OverrideDir

    $hasAny = $false
    foreach ($target in $targets) {
        if (Test-Path -LiteralPath $target.Path) {
            $hasAny = $true
            break
        }
    }

    if (-not $hasAny) {
        Write-Host 'Claude Code and Claude Desktop configuration is already clean (nothing to reset).'
        return
    }

    Stop-ClaudeDesktopIfNeeded -OverrideDir $OverrideDir

    $timestamp = Get-Date -Format 'yyyyMMddHHmmss'
    $backupDir = Join-Path $BackupRoot $timestamp
    if (Test-Path -LiteralPath $backupDir) {
        $backupDir = "$backupDir.$PID"
    }
    New-Item -ItemType Directory -Force -Path $backupDir | Out-Null

    $manifestLines = New-Object 'System.Collections.Generic.List[string]'
    $movedCount = 0

    foreach ($target in $targets) {
        if (-not (Test-SafePath -Path $target.Path -UserHome $UserHome)) {
            throw "Refusing to reset unsafe path: $($target.Path)"
        }
        if (Test-Path -LiteralPath $target.Path) {
            $dest = Join-Path $backupDir $target.Key
            Move-Item -LiteralPath $target.Path -Destination $dest -Force
            $manifestLines.Add("MOVED`t$($target.Key)`t$($target.Path)")
            Write-Host "Moved to backup: $($target.Path)"
            $movedCount++
        }
        else {
            $manifestLines.Add("ABSENT`t-`t$($target.Path)")
        }
    }

    $manifestPath = Join-Path $backupDir 'manifest.tsv'
    [IO.File]::WriteAllText($manifestPath, (($manifestLines -join "`n") + "`n"), [Text.UTF8Encoding]::new($false))

    Write-Host ''
    Write-Host "Config reset complete ($movedCount item(s) moved to backup)."
    Write-Host "Backup location: $backupDir"
    Write-Host 'Preserved: chat/Cowork history, vm_bundles/, Claude Code projects, and ~/Claude.'
    Write-Host 'To restore your previous configuration after testing:'
    Write-Host "  `$env:GENKI_CLAUDE_RESTORE_BACKUP = '$backupDir'; <reset command>"
    Write-Host "  (or set `$env:GENKI_CLAUDE_RESTORE_BACKUP = 'latest')"
}
