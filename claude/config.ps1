$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$RepositoryRawUrl = 'https://raw.githubusercontent.com/genkisystem/config-genki-ai-tools/main'
$FqVersion = '0.17.0'
$ClaudeDesktopProfileId = '7f3c9a2e-4d1b-4e8a-9c5f-2a6b8d0e4f1a'
$ClaudeDesktopProfileName = 'Genki'

function Get-EnvironmentValue {
    param([string]$Name, [string]$DefaultValue)

    $value = [Environment]::GetEnvironmentVariable($Name)
    if ([string]::IsNullOrWhiteSpace($value)) {
        return $DefaultValue
    }
    return $value
}

function Download-File {
    param([string]$Url, [string]$Destination)

    Invoke-WebRequest -UseBasicParsing -Uri $Url -OutFile $Destination
}

function Backup-TargetFile {
    param([string]$Path)

    if (Test-Path -LiteralPath $Path -PathType Leaf) {
        $timestamp = Get-Date -Format 'yyyyMMddHHmmss'
        $backup = "$Path.bak.$timestamp"
        if (Test-Path -LiteralPath $backup) {
            $backup = "$backup.$PID"
        }
        Copy-Item -LiteralPath $Path -Destination $backup
        Write-Host "Backup: $backup"
    }
}

function Backup-File {
    Backup-TargetFile -Path $SettingsPath
}

function Invoke-FqCommand {
    param(
        [string]$FqPath,
        [string[]]$Arguments,
        [string]$ErrorMessage
    )

    $previousErrorActionPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $output = & $FqPath @Arguments 2>&1
        $exitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previousErrorActionPreference
    }

    if ($exitCode -ne 0) {
        throw "$ErrorMessage`n$($output -join "`n")"
    }

    return ($output -join "`n")
}

function Load-ExistingJsonOrEmpty {
    param(
        [string]$FqPath,
        [string]$SourcePath,
        [string]$DestinationPath,
        [string]$Label,
        [string]$ValidationQueryPath
    )

    if (Test-Path -LiteralPath $SourcePath -PathType Leaf) {
        Copy-Item -LiteralPath $SourcePath -Destination $DestinationPath
    }
    else {
        [IO.File]::WriteAllText($DestinationPath, "{}`n", [Text.UTF8Encoding]::new($false))
    }

    Assert-ValidJsonObjectFile -FqPath $FqPath -Path $DestinationPath -Label $Label -QueryPath $ValidationQueryPath
}

function Commit-JsonFile {
    param(
        [string]$FqPath,
        [string]$SourcePath,
        [string]$DestinationPath,
        [string]$Label,
        [string]$ValidationQueryPath
    )

    Assert-ValidJsonObjectFile -FqPath $FqPath -Path $SourcePath -Label $Label -QueryPath $ValidationQueryPath

    $stagedBytes = [IO.File]::ReadAllBytes($SourcePath)
    if (Test-Path -LiteralPath $DestinationPath -PathType Leaf) {
        $existingBytes = [IO.File]::ReadAllBytes($DestinationPath)
        if ($existingBytes.Length -eq $stagedBytes.Length) {
            $same = $true
            for ($i = 0; $i -lt $existingBytes.Length; $i++) {
                if ($existingBytes[$i] -ne $stagedBytes[$i]) {
                    $same = $false
                    break
                }
            }
            if ($same) {
                return
            }
        }
    }

    $targetDir = Split-Path -Parent $DestinationPath
    New-Item -ItemType Directory -Force -Path $targetDir | Out-Null

    $script:ActiveStage = Join-Path $targetDir ('.genki-config-' + [Guid]::NewGuid().ToString('N'))
    [IO.File]::WriteAllBytes($script:ActiveStage, $stagedBytes)
    Backup-TargetFile -Path $DestinationPath
    Move-Item -LiteralPath $script:ActiveStage -Destination $DestinationPath -Force
    $script:ActiveStage = $null
    Write-Host "Updated: $DestinationPath"
}

function Configure-ClaudeDesktop {
    param(
        [string]$FqPath,
        [string]$SettingsPath,
        [string]$TemporaryDirectory,
        [string]$ValidationQueryPath
    )

    $skipValue = [Environment]::GetEnvironmentVariable('GENKI_CLAUDE_DESKTOP_SKIP')
    if (-not [string]::IsNullOrWhiteSpace($skipValue)) {
        switch ($skipValue.Trim().ToLowerInvariant()) {
            '1' { Write-Host 'Skipping Claude Desktop configuration (GENKI_CLAUDE_DESKTOP_SKIP is set).'; return }
            'true' { Write-Host 'Skipping Claude Desktop configuration (GENKI_CLAUDE_DESKTOP_SKIP is set).'; return }
            'yes' { Write-Host 'Skipping Claude Desktop configuration (GENKI_CLAUDE_DESKTOP_SKIP is set).'; return }
        }
    }

    $credsQuery = @'
{
  token: (
    if has("env")
      and (.env | type == "object")
      and (.env | has("ANTHROPIC_AUTH_TOKEN"))
      and (.env.ANTHROPIC_AUTH_TOKEN | type == "string")
      and (.env.ANTHROPIC_AUTH_TOKEN | test("\\S"))
    then
      .env.ANTHROPIC_AUTH_TOKEN
    else
      null
    end
  ),
  base_url: (
    if has("env")
      and (.env | type == "object")
      and (.env | has("ANTHROPIC_BASE_URL"))
      and (.env.ANTHROPIC_BASE_URL | type == "string")
      and (.env.ANTHROPIC_BASE_URL | test("\\S"))
    then
      (.env.ANTHROPIC_BASE_URL | sub("^\\s+"; "") | sub("\\s+$"; "") | sub("/+$"; ""))
    else
      null
    end
  )
}
'@
    $credsQueryPath = Join-Path $TemporaryDirectory 'desktop-creds.fq'
    [IO.File]::WriteAllText($credsQueryPath, $credsQuery, [Text.UTF8Encoding]::new($false))

    $credsFile = Join-Path $TemporaryDirectory 'desktop-creds.json'
    $credsJson = Invoke-FqCommand -FqPath $FqPath -Arguments @('-d', 'json', '-V', '-f', $credsQueryPath, $SettingsPath) -ErrorMessage "Could not read credentials from $SettingsPath for Claude Desktop configuration."
    [IO.File]::WriteAllText($credsFile, ($credsJson + "`n"), [Text.UTF8Encoding]::new($false))

    $credsReadyQueryPath = Join-Path $TemporaryDirectory 'desktop-creds-ready.fq'
    [IO.File]::WriteAllText($credsReadyQueryPath, '(.token != null) and (.base_url != null)', [Text.UTF8Encoding]::new($false))
    $credsReady = (Invoke-FqCommand -FqPath $FqPath -Arguments @('-r', '-f', $credsReadyQueryPath, $credsFile) -ErrorMessage 'Could not inspect Claude Desktop credentials.').Trim().ToLowerInvariant()
    if ($credsReady -ne 'true') {
        Write-Host 'Skipping Claude Desktop configuration: ANTHROPIC_AUTH_TOKEN and ANTHROPIC_BASE_URL are required.'
        return
    }

    $urlValidQueryPath = Join-Path $TemporaryDirectory 'desktop-url-valid.fq'
    [IO.File]::WriteAllText($urlValidQueryPath, '.base_url | test("^(https://|http://(localhost|127\\.0\\.0\\.1|\\[::1\\])(:[0-9]+)?(/|$))")', [Text.UTF8Encoding]::new($false))
    $urlValid = (Invoke-FqCommand -FqPath $FqPath -Arguments @('-r', '-f', $urlValidQueryPath, $credsFile) -ErrorMessage 'Could not validate ANTHROPIC_BASE_URL for Claude Desktop.').Trim().ToLowerInvariant()
    if ($urlValid -ne 'true') {
        Write-Host 'Warning: Skipping Claude Desktop configuration because ANTHROPIC_BASE_URL must start with https:// (or http://localhost / http://127.0.0.1).'
        return
    }

    $overrideDir = [Environment]::GetEnvironmentVariable('CLAUDE_DESKTOP_DATA_DIR')
    $deploymentConfigPaths = New-Object 'System.Collections.Generic.List[string]'
    $seenPaths = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)

    if (-not [string]::IsNullOrWhiteSpace($overrideDir)) {
        $trimmedOverride = $overrideDir.TrimEnd('\', '/')
        $threepDir = Join-Path $trimmedOverride 'Claude-3p'
        $candidates = @(
            (Join-Path $threepDir 'claude_desktop_config.json'),
            (Join-Path (Join-Path $trimmedOverride 'Claude') 'claude_desktop_config.json')
        )
    }
    else {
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

        $localThreepDir = Join-Path $localAppData 'Claude-3p'
        $msixLocalThreepDir = Join-Path $localAppData 'Packages\Claude_pzs8sxrjxfjjc\LocalCache\Local\Claude-3p'
        $osBuild = [Environment]::OSVersion.Version.Build
        if (
            (-not (Test-Path -LiteralPath $localThreepDir -PathType Container)) -and
            ($osBuild -gt 0) -and ($osBuild -lt 22000) -and
            (Test-Path -LiteralPath $msixLocalThreepDir -PathType Container)
        ) {
            $threepDir = $msixLocalThreepDir
        }
        else {
            $threepDir = $localThreepDir
        }

        $candidates = @(
            (Join-Path $threepDir 'claude_desktop_config.json'),
            (Join-Path (Join-Path $localAppData 'Claude') 'claude_desktop_config.json')
        )
        if (-not [string]::IsNullOrWhiteSpace($roamingAppData)) {
            $candidates += (Join-Path (Join-Path $roamingAppData 'Claude') 'claude_desktop_config.json')
        }
        $msixRoamingClaudeDir = Join-Path $localAppData 'Packages\Claude_pzs8sxrjxfjjc\LocalCache\Roaming\Claude'
        if (Test-Path -LiteralPath $msixRoamingClaudeDir -PathType Container) {
            $candidates += (Join-Path $msixRoamingClaudeDir 'claude_desktop_config.json')
        }
    }

    foreach ($candidate in $candidates) {
        if ($seenPaths.Add($candidate)) {
            $deploymentConfigPaths.Add($candidate)
        }
    }

    $libraryDir = Join-Path $threepDir 'configLibrary'
    $profilePath = Join-Path $libraryDir "$ClaudeDesktopProfileId.json"
    $metaPath = Join-Path $libraryDir '_meta.json'

    $deploymentQueryPath = Join-Path $TemporaryDirectory 'desktop-deployment.fq'
    [IO.File]::WriteAllText($deploymentQueryPath, '.deploymentMode = "3p"', [Text.UTF8Encoding]::new($false))

    $profileQuery = @'
.[0] as $current
| .[1] as $creds
| $current
| .inferenceProvider = "gateway"
| .inferenceCredentialKind = "static"
| .inferenceGatewayBaseUrl = $creds.base_url
| .inferenceGatewayApiKey = $creds.token
| .inferenceGatewayAuthScheme = "bearer"
| .disableDeploymentModeChooser = true
'@
    $profileQueryPath = Join-Path $TemporaryDirectory 'desktop-profile.fq'
    [IO.File]::WriteAllText($profileQueryPath, $profileQuery, [Text.UTF8Encoding]::new($false))

    $metaQuery = @'
.[0] as $current
| .[1] as $profile
| (
    if ($current | has("entries")) then
      if ($current.entries | type) == "array" then
        $current
      else
        error("Claude Desktop _meta.json entries must be an array")
      end
    else
      $current + {entries: []}
    end
  )
| if ([.entries[] | select(type == "object" and .id? == $profile.id)] | length) > 0 then
    .entries = [
      .entries[]
      | if (type == "object" and .id? == $profile.id) then
          . + {id: $profile.id, name: $profile.name}
        else
          .
        end
    ]
  else
    .entries += [{id: $profile.id, name: $profile.name}]
  end
| .appliedId = $profile.id
'@
    $metaQueryPath = Join-Path $TemporaryDirectory 'desktop-meta.fq'
    [IO.File]::WriteAllText($metaQueryPath, $metaQuery, [Text.UTF8Encoding]::new($false))

    $profileMetaFile = Join-Path $TemporaryDirectory 'desktop-profile-meta.json'
    $profileMetaJson = "{`"id`":`"$ClaudeDesktopProfileId`",`"name`":`"$ClaudeDesktopProfileName`"}`n"
    [IO.File]::WriteAllText($profileMetaFile, $profileMetaJson, [Text.UTF8Encoding]::new($false))

    $profileCurrent = Join-Path $TemporaryDirectory 'desktop-profile-current.json'
    $metaCurrent = Join-Path $TemporaryDirectory 'desktop-meta-current.json'
    Load-ExistingJsonOrEmpty -FqPath $FqPath -SourcePath $profilePath -DestinationPath $profileCurrent -Label "The existing Claude Desktop profile file ($profilePath)" -ValidationQueryPath $ValidationQueryPath
    Load-ExistingJsonOrEmpty -FqPath $FqPath -SourcePath $metaPath -DestinationPath $metaCurrent -Label "The existing Claude Desktop _meta.json file ($metaPath)" -ValidationQueryPath $ValidationQueryPath

    $profileOut = Join-Path $TemporaryDirectory 'desktop-profile-out.json'
    $profileRendered = Invoke-FqCommand -FqPath $FqPath -Arguments @('-d', 'json', '-V', '-s', '-f', $profileQueryPath, $profileCurrent, $credsFile) -ErrorMessage "Could not render Claude Desktop gateway profile ($profilePath)."
    [IO.File]::WriteAllText($profileOut, ($profileRendered + "`n"), [Text.UTF8Encoding]::new($false))
    Assert-ValidJsonObjectFile -FqPath $FqPath -Path $profileOut -Label 'The rendered Claude Desktop gateway profile' -QueryPath $ValidationQueryPath

    $metaOut = Join-Path $TemporaryDirectory 'desktop-meta-out.json'
    $metaRendered = Invoke-FqCommand -FqPath $FqPath -Arguments @('-d', 'json', '-V', '-s', '-f', $metaQueryPath, $metaCurrent, $profileMetaFile) -ErrorMessage "Could not render Claude Desktop _meta.json ($metaPath)."
    [IO.File]::WriteAllText($metaOut, ($metaRendered + "`n"), [Text.UTF8Encoding]::new($false))
    Assert-ValidJsonObjectFile -FqPath $FqPath -Path $metaOut -Label 'The rendered Claude Desktop _meta.json' -QueryPath $ValidationQueryPath

    $stagedDeploymentConfigs = @()
    $index = 0
    foreach ($configPath in $deploymentConfigPaths) {
        $currentCopy = Join-Path $TemporaryDirectory "desktop-deploy-current-$index.json"
        $outFile = Join-Path $TemporaryDirectory "desktop-deploy-out-$index.json"
        Load-ExistingJsonOrEmpty -FqPath $FqPath -SourcePath $configPath -DestinationPath $currentCopy -Label "The existing Claude Desktop config file ($configPath)" -ValidationQueryPath $ValidationQueryPath
        $rendered = Invoke-FqCommand -FqPath $FqPath -Arguments @('-d', 'json', '-V', '-f', $deploymentQueryPath, $currentCopy) -ErrorMessage "Could not render Claude Desktop config ($configPath)."
        [IO.File]::WriteAllText($outFile, ($rendered + "`n"), [Text.UTF8Encoding]::new($false))
        Assert-ValidJsonObjectFile -FqPath $FqPath -Path $outFile -Label "The rendered Claude Desktop config ($configPath)" -QueryPath $ValidationQueryPath
        $stagedDeploymentConfigs += [PSCustomObject]@{
            Source      = $outFile
            Destination = $configPath
        }
        $index++
    }

    Commit-JsonFile -FqPath $FqPath -SourcePath $profileOut -DestinationPath $profilePath -Label 'The Claude Desktop gateway profile' -ValidationQueryPath $ValidationQueryPath
    Commit-JsonFile -FqPath $FqPath -SourcePath $metaOut -DestinationPath $metaPath -Label 'The Claude Desktop _meta.json' -ValidationQueryPath $ValidationQueryPath
    foreach ($entry in $stagedDeploymentConfigs) {
        Commit-JsonFile -FqPath $FqPath -SourcePath $entry.Source -DestinationPath $entry.Destination -Label "The Claude Desktop config ($($entry.Destination))" -ValidationQueryPath $ValidationQueryPath
    }

    Remove-Item -LiteralPath $credsFile, $profileOut -Force -ErrorAction SilentlyContinue

    Write-Host "Claude Desktop 3P configuration updated (profile: $ClaudeDesktopProfileName)."
    $runningClaude = Get-Process -Name 'claude' -ErrorAction SilentlyContinue
    if ($null -ne $runningClaude) {
        Write-Host 'Note: Claude Desktop appears to be running. Fully quit Claude Desktop (including from the system tray) and reopen it to apply the new configuration.'
    }
}

function Install-Fq {
    $configuredPath = [Environment]::GetEnvironmentVariable('GENKI_FQ_PATH')
    if (-not [string]::IsNullOrWhiteSpace($configuredPath)) {
        if (-not (Test-Path -LiteralPath $configuredPath -PathType Leaf)) {
            throw "GENKI_FQ_PATH does not exist: $configuredPath"
        }
        return $configuredPath
    }

    $architecture = if ($env:PROCESSOR_ARCHITEW6432) {
        $env:PROCESSOR_ARCHITEW6432
    }
    else {
        $env:PROCESSOR_ARCHITECTURE
    }

    switch ($architecture.ToUpperInvariant()) {
        'AMD64' {
            $asset = "fq_${FqVersion}_windows_amd64.zip"
            $expectedHash = '9a84c41a4c088d7df748c8b210afbb3b5307cf69c2605d86aead595c6785fd97'
        }
        'ARM64' {
            $asset = "fq_${FqVersion}_windows_arm64.zip"
            $expectedHash = '488346a0935e6519e48a29e655b18d6af2f30412f1faebb0e98c9d27c0ed2b91'
        }
        default {
            throw "fq does not provide a supported Windows binary for $architecture"
        }
    }

    $archive = Join-Path $TempDir $asset
    Download-File "https://github.com/wader/fq/releases/download/v$FqVersion/$asset" $archive

    $actualHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $archive).Hash.ToLowerInvariant()
    if ($actualHash -ne $expectedHash) {
        throw "Checksum verification failed for $asset"
    }

    $extractDirectory = Join-Path $TempDir 'fq'
    Expand-Archive -LiteralPath $archive -DestinationPath $extractDirectory -Force
    $executable = Get-ChildItem -LiteralPath $extractDirectory -Filter 'fq.exe' -File -Recurse | Select-Object -First 1
    if ($null -eq $executable) {
        throw "fq.exe was not found in $asset"
    }

    return $executable.FullName
}

function Assert-ValidJsonObjectFile {
    param(
        [string]$FqPath,
        [string]$Path,
        [string]$Label,
        [string]$QueryPath
    )

    $previousErrorActionPreference = $ErrorActionPreference
    try {
        # Windows PowerShell promotes native stderr to an error record when the
        # global preference is Stop. Capture fq's parser error so the caller
        # receives the contextual validation message below.
        $ErrorActionPreference = 'Continue'
        $validationOutput = & $FqPath -R -s -V -f $QueryPath $Path 2>&1
        $validationExitCode = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previousErrorActionPreference
    }

    if ($validationExitCode -ne 0) {
        throw "$Label is not a valid JSON object.`n$($validationOutput -join "`n")"
    }
}

function Write-TokenInput {
    param(
        [string]$FqPath,
        [string]$CurrentPath,
        [string]$TokenInputPath,
        [string]$TemporaryDirectory
    )

    [IO.File]::WriteAllText($TokenInputPath, "null`n", [Text.UTF8Encoding]::new($false))

    $tokenExistsQuery = @'
has("env")
and (.env | type == "object")
and (.env | has("ANTHROPIC_AUTH_TOKEN"))
'@

    $tokenExistsQueryPath = Join-Path $TemporaryDirectory 'token-exists.fq'
    [IO.File]::WriteAllText($tokenExistsQueryPath, $tokenExistsQuery, [Text.UTF8Encoding]::new($false))
    $tokenExistsOutput = & $FqPath -r -f $tokenExistsQueryPath $CurrentPath 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "Could not inspect the existing Claude authentication configuration.`n$($tokenExistsOutput -join "`n")"
    }

    $tokenExists = ($tokenExistsOutput -join '').Trim().ToLowerInvariant()
    if ($tokenExists -eq 'true') {
        return
    }
    if ($tokenExists -ne 'false') {
        throw 'Could not determine whether ANTHROPIC_AUTH_TOKEN already exists.'
    }

    $token = [Environment]::GetEnvironmentVariable('GENKI_CLAUDE_ANTHROPIC_AUTH_TOKEN')
    if ([string]::IsNullOrEmpty($token)) {
        $secureToken = Read-Host 'Enter Claude ANTHROPIC_AUTH_TOKEN' -AsSecureString
        $pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secureToken)
        try {
            $token = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer)
        }
        finally {
            [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer)
        }
    }

    if ([string]::IsNullOrEmpty($token)) {
        return
    }

    $tokenRawPath = Join-Path $TemporaryDirectory 'token.txt'
    [IO.File]::WriteAllText($tokenRawPath, $token, [Text.UTF8Encoding]::new($false))
    try {
        $encodedToken = & $FqPath -R -s '.' $tokenRawPath 2>&1
        if ($LASTEXITCODE -ne 0) {
            throw "Could not encode ANTHROPIC_AUTH_TOKEN.`n$($encodedToken -join "`n")"
        }
        [IO.File]::WriteAllText($TokenInputPath, (($encodedToken -join "`n") + "`n"), [Text.UTF8Encoding]::new($false))
    }
    finally {
        Remove-Item -LiteralPath $tokenRawPath -Force -ErrorAction SilentlyContinue
        $token = $null
    }
}

function Write-BaseUrlInput {
    param(
        [string]$FqPath,
        [string]$CurrentPath,
        [string]$BaseUrlInputPath,
        [string]$TemporaryDirectory
    )

    [IO.File]::WriteAllText($BaseUrlInputPath, "null`n", [Text.UTF8Encoding]::new($false))

    $baseUrlExistsQuery = @'
has("env")
and (.env | type == "object")
and (.env | has("ANTHROPIC_BASE_URL"))
and (.env.ANTHROPIC_BASE_URL | type == "string")
and (.env.ANTHROPIC_BASE_URL | test("\\S"))
'@

    $baseUrlExistsQueryPath = Join-Path $TemporaryDirectory 'base-url-exists.fq'
    [IO.File]::WriteAllText($baseUrlExistsQueryPath, $baseUrlExistsQuery, [Text.UTF8Encoding]::new($false))
    $baseUrlExistsOutput = & $FqPath -r -f $baseUrlExistsQueryPath $CurrentPath 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "Could not inspect the existing Claude base URL configuration.`n$($baseUrlExistsOutput -join "`n")"
    }

    $baseUrlExists = ($baseUrlExistsOutput -join '').Trim().ToLowerInvariant()
    if ($baseUrlExists -eq 'true') {
        return
    }
    if ($baseUrlExists -ne 'false') {
        throw 'Could not determine whether ANTHROPIC_BASE_URL already has a value.'
    }

    $baseUrl = [Environment]::GetEnvironmentVariable('GENKI_CLAUDE_ANTHROPIC_BASE_URL')
    if ([string]::IsNullOrWhiteSpace($baseUrl)) {
        $baseUrl = Read-Host 'Enter Claude ANTHROPIC_BASE_URL'
    }

    if ([string]::IsNullOrWhiteSpace($baseUrl)) {
        return
    }

    $baseUrlRawPath = Join-Path $TemporaryDirectory 'base-url.txt'
    [IO.File]::WriteAllText($baseUrlRawPath, $baseUrl, [Text.UTF8Encoding]::new($false))
    try {
        $encodedBaseUrl = & $FqPath -R -s '.' $baseUrlRawPath 2>&1
        if ($LASTEXITCODE -ne 0) {
            throw "Could not encode ANTHROPIC_BASE_URL.`n$($encodedBaseUrl -join "`n")"
        }
        [IO.File]::WriteAllText($BaseUrlInputPath, (($encodedBaseUrl -join "`n") + "`n"), [Text.UTF8Encoding]::new($false))
    }
    finally {
        Remove-Item -LiteralPath $baseUrlRawPath -Force -ErrorAction SilentlyContinue
        $baseUrl = $null
    }
}

function Set-WindowsManagedHook {
    param([string]$SettingsPath)

    $settings = Get-Content -LiteralPath $SettingsPath -Raw | ConvertFrom-Json
    $matchingHooks = @()

    if ($null -ne $settings.hooks) {
        foreach ($eventProperty in $settings.hooks.PSObject.Properties) {
            foreach ($matcherBlock in @($eventProperty.Value)) {
                foreach ($hook in @($matcherBlock.hooks)) {
                    if (
                        $hook.type -eq 'command' -and
                        $hook.command -is [string] -and
                        $hook.command.Contains('GENKI_HOOK_ID=deny_nested_agent;')
                    ) {
                        $matchingHooks += $hook
                    }
                }
            }
        }
    }

    if ($matchingHooks.Count -ne 1) {
        throw 'Managed Claude settings must contain exactly one GENKI_HOOK_ID=deny_nested_agent hook.'
    }

    $windowsCommand = @'
# GENKI_HOOK_ID=deny_nested_agent;
$inputJson = [Console]::In.ReadToEnd()
$payload = $inputJson | ConvertFrom-Json
if (-not [string]::IsNullOrEmpty([string]$payload.agent_id)) {
    $response = @{
        hookSpecificOutput = @{
            hookEventName = 'PreToolUse'
            permissionDecision = 'deny'
            permissionDecisionReason = 'Nested subagent creation is disabled: a subagent cannot spawn another Agent.'
        }
    }
    [Console]::Out.WriteLine(($response | ConvertTo-Json -Compress -Depth 4))
}
'@

    $managedHook = $matchingHooks[0]
    $managedHook.command = $windowsCommand
    if ($null -eq $managedHook.PSObject.Properties['shell']) {
        $managedHook | Add-Member -NotePropertyName 'shell' -NotePropertyValue 'powershell'
    }
    else {
        $managedHook.shell = 'powershell'
    }

    $serializedSettings = $settings | ConvertTo-Json -Depth 100
    [IO.File]::WriteAllText($SettingsPath, ($serializedSettings + "`n"), [Text.UTF8Encoding]::new($false))
}

$ConfigBaseUrl = (Get-EnvironmentValue 'GENKI_CONFIG_BASE_URL' $RepositoryRawUrl).TrimEnd('/')
$SettingsUrl = Get-EnvironmentValue 'GENKI_CLAUDE_SETTINGS_URL' "$ConfigBaseUrl/claude/settings.json"
$DeleteUrl = Get-EnvironmentValue 'GENKI_CLAUDE_DELETE_URL' "$ConfigBaseUrl/claude/delete.json"
$UserHome = [Environment]::GetFolderPath('UserProfile')
$ClaudeConfigDirectory = Get-EnvironmentValue 'CLAUDE_CONFIG_DIR' (Join-Path $UserHome '.claude')
$SettingsPath = Get-EnvironmentValue 'CLAUDE_SETTINGS_PATH' (Join-Path $ClaudeConfigDirectory 'settings.json')

$TempDir = Join-Path ([IO.Path]::GetTempPath()) ("genki-claude-config-" + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $TempDir | Out-Null
$ActiveStage = $null

$FqQuery = @'
def manifest_paths:
  def descend($path):
    if type == "object" then
      to_entries[] | .key as $key | .value | descend($path + [$key])
    else
      $path
    end;
  descend([]);

def prune_empty_objects:
  walk(if type == "object" then with_entries(select(.value != {})) else . end);

def block_anchor_id:
  [
    .hooks[]?
    | select(.type? == "command")
    | .command?
    | select(type == "string")
    | select(contains("GENKI_HOOK_ID="))
    | if test("GENKI_HOOK_ID=[A-Za-z0-9_-]+;") then
        split("GENKI_HOOK_ID=")[1] | split(";")[0]
      else
        error("invalid GENKI_HOOK_ID marker")
      end
  ] as $ids
  | if ($ids | length) == 0 then
      null
    elif ($ids | length) == 1 then
      $ids[0]
    else
      error("a managed hook matcher block must contain exactly one GENKI_HOOK_ID")
    end;

def managed_hook_blocks:
  (.hooks // {})
  | if type == "object" then . else error("settings.hooks must be an object") end
  | to_entries[]
  | if (.value | type) == "array" then . else error("each hook event must be an array") end
  | .key as $event
  | .value[]
  | . as $block
  | (block_anchor_id) as $id
  | select($id != null)
  | {event: $event, id: $id, block: $block};

def without_managed_hook_blocks:
  . as $settings
  | reduce ((.hooks // {}) | keys[]) as $event (
      $settings;
      (.hooks[$event] | map(select(block_anchor_id == null))) as $regular_blocks
      | if ($regular_blocks | length) == 0 then
          del(.hooks[$event])
        else
          .hooks[$event] = $regular_blocks
        end
    )
  | if .hooks? == {} then del(.hooks) else . end;

def matching_hook_blocks($settings; $id):
  [
    ($settings.hooks // {} | to_entries[]) as $event
    | ($event.value | to_entries[]) as $indexed_block
    | $indexed_block.value.hooks[]?
    | select(.type? == "command")
    | .command?
    | select(type == "string")
    | select(contains("GENKI_HOOK_ID=" + $id + ";"))
    | {event: $event.key, index: $indexed_block.key}
  ];

def append_hook_block($event; $block):
  if .hooks? == null then .hooks = {} else . end
  | if .hooks[$event]? == null then .hooks[$event] = [] else . end
  | .hooks[$event] += [$block];

def remove_hook_block($event; $index):
  delpaths([["hooks", $event, $index]])
  | if (.hooks[$event] | length) == 0 then del(.hooks[$event]) else . end
  | if .hooks == {} then del(.hooks) else . end;

def upsert_managed_hook_blocks($settings; $managed_blocks):
  reduce $managed_blocks[] as $managed (
    $settings;
    (matching_hook_blocks(.; $managed.id)) as $matches
    | if ($matches | length) > 1 then
        error("duplicate GENKI_HOOK_ID=" + $managed.id)
      elif ($matches | length) == 0 then
        append_hook_block($managed.event; $managed.block)
      else
        $matches[0] as $match
        | if $match.event == $managed.event then
            setpath(["hooks", $match.event, $match.index]; $managed.block)
          else
            remove_hook_block($match.event; $match.index)
            | append_hook_block($managed.event; $managed.block)
          end
      end
  );

.[0] as $current
| .[1] as $incoming
| .[3] as $prompted_token
| .[4] as $prompted_base_url
| (
    $incoming
    | if $prompted_token == null then
        delpaths([["env", "ANTHROPIC_AUTH_TOKEN"]])
      else
        setpath(["env", "ANTHROPIC_AUTH_TOKEN"]; $prompted_token)
      end
    | if $prompted_base_url == null then
        delpaths([["env", "ANTHROPIC_BASE_URL"]])
      else
        setpath(["env", "ANTHROPIC_BASE_URL"]; $prompted_base_url)
      end
  ) as $effective_incoming
| ($effective_incoming | [managed_hook_blocks]) as $managed_blocks
| if (($managed_blocks | map(.id) | unique | length) != ($managed_blocks | length)) then
    error("duplicate GENKI_HOOK_ID in managed Claude settings")
  else
    .
  end
| reduce $managed_blocks[] as $managed (
    $current;
    if (matching_hook_blocks($current; $managed.id) | length) > 1 then
      error("duplicate GENKI_HOOK_ID=" + $managed.id + " in current Claude settings")
    else
      .
    end
  ) as $validated_current
| ($effective_incoming | without_managed_hook_blocks) as $regular_incoming
| ($validated_current * $regular_incoming) as $base_merged
| upsert_managed_hook_blocks($base_merged; $managed_blocks) as $merged
| .[2] as $manifest
| reduce ($manifest | manifest_paths) as $path (
    $merged;
    ($manifest | getpath($path)) as $expected
    | (try getpath($path) catch null) as $actual
    | if (
        $expected == "__GENKI_DELETE_ANY__"
        or (($actual | type) == ($expected | type) and $actual == $expected)
      ) then
        delpaths([$path])
      else
        .
      end
  )
| prune_empty_objects
'@

try {
    $settingsSource = Join-Path $TempDir 'settings.json'
    $deleteSource = Join-Path $TempDir 'delete.json'
    Write-Host 'Downloading managed Claude configuration...'
    Download-File $SettingsUrl $settingsSource
    Download-File $DeleteUrl $deleteSource
    $FqPath = Install-Fq

    $targetDirectory = Split-Path -Parent $SettingsPath
    New-Item -ItemType Directory -Force -Path $targetDirectory | Out-Null

    $current = Join-Path $TempDir 'current.json'
    if (Test-Path -LiteralPath $SettingsPath -PathType Leaf) {
        Copy-Item -LiteralPath $SettingsPath -Destination $current
    }
    else {
        [IO.File]::WriteAllText($current, "{}`n", [Text.UTF8Encoding]::new($false))
    }

    $validationQuery = @'
fromjson
| if type == "object" then
    .
  else
    error("the top-level JSON value must be an object")
  end
'@
    $validationQueryPath = Join-Path $TempDir 'validate-json-object.fq'
    [IO.File]::WriteAllText($validationQueryPath, $validationQuery, [Text.UTF8Encoding]::new($false))

    Assert-ValidJsonObjectFile -FqPath $FqPath -Path $current -Label 'The existing Claude settings file' -QueryPath $validationQueryPath
    Assert-ValidJsonObjectFile -FqPath $FqPath -Path $settingsSource -Label 'The downloaded Claude settings file' -QueryPath $validationQueryPath
    Assert-ValidJsonObjectFile -FqPath $FqPath -Path $deleteSource -Label 'The downloaded Claude deletion file' -QueryPath $validationQueryPath
    Set-WindowsManagedHook -SettingsPath $settingsSource
    Assert-ValidJsonObjectFile -FqPath $FqPath -Path $settingsSource -Label 'The platform-adjusted Claude settings file' -QueryPath $validationQueryPath

    $tokenInput = Join-Path $TempDir 'token.json'
    Write-TokenInput -FqPath $FqPath -CurrentPath $current -TokenInputPath $tokenInput -TemporaryDirectory $TempDir

    $baseUrlInput = Join-Path $TempDir 'base-url.json'
    Write-BaseUrlInput -FqPath $FqPath -CurrentPath $current -BaseUrlInputPath $baseUrlInput -TemporaryDirectory $TempDir

    $fqQueryPath = Join-Path $TempDir 'merge.fq'
    [IO.File]::WriteAllText($fqQueryPath, $FqQuery, [Text.UTF8Encoding]::new($false))
    $mergeOutput = & $FqPath -d json -V -s -f $fqQueryPath $current $settingsSource $deleteSource $tokenInput $baseUrlInput 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "Could not merge Claude settings. The existing file was left unchanged.`n$($mergeOutput -join "`n")"
    }

    $ActiveStage = Join-Path $targetDirectory ('.genki-config-' + [Guid]::NewGuid().ToString('N'))
    [IO.File]::WriteAllText($ActiveStage, (($mergeOutput -join "`n") + "`n"), [Text.UTF8Encoding]::new($false))

    Assert-ValidJsonObjectFile -FqPath $FqPath -Path $ActiveStage -Label 'The merged Claude settings file' -QueryPath $validationQueryPath

    Backup-File
    Move-Item -LiteralPath $ActiveStage -Destination $SettingsPath -Force
    $ActiveStage = $null

    Write-Host "Updated: $SettingsPath"
    Configure-ClaudeDesktop -FqPath $FqPath -SettingsPath $SettingsPath -TemporaryDirectory $TempDir -ValidationQueryPath $validationQueryPath
    Write-Host 'Claude configuration installed successfully. Managed values override matching local values.'
}
finally {
    if ($null -ne $ActiveStage) {
        Remove-Item -LiteralPath $ActiveStage -Force -ErrorAction SilentlyContinue
    }
    Remove-Item -LiteralPath $TempDir -Recurse -Force -ErrorAction SilentlyContinue
}
