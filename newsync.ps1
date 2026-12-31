<#
.SYNOPSIS
Copies the newest four Crystal 7z archives to a Windows destination.
#>

[CmdletBinding()]
param(
    [string]$LogFile,
    [string]$MaxLogSizeKb,
    [string]$MountWaitTime,
    [string]$CifsConfig,
    [string]$SourceMount,
    [string]$TargetDir,
    [string]$MaxUsedPercent
)

Set-StrictMode -Version 3.0
$ErrorActionPreference = 'Stop'

function Get-Setting {
    param(
        [Parameter(Mandatory)]
        [string]$Name,
        [AllowNull()]
        [string]$ParameterValue,
        [Parameter(Mandatory)]
        [string]$DefaultValue
    )

    if (-not [string]::IsNullOrWhiteSpace($ParameterValue)) {
        return $ParameterValue
    }

    $environmentValue = [Environment]::GetEnvironmentVariable($Name, 'Process')
    if (-not [string]::IsNullOrWhiteSpace($environmentValue)) {
        return $environmentValue
    }

    return $DefaultValue
}

$LogFile = Get-Setting -Name 'LOG_FILE' -ParameterValue $LogFile -DefaultValue 'C:\ProgramData\GemMirrorD\crystal-sync.log'
$MaxLogSizeKb = Get-Setting -Name 'MAX_LOG_SIZE_KB' -ParameterValue $MaxLogSizeKb -DefaultValue '10000'
$MountWaitTime = Get-Setting -Name 'MOUNT_WAIT_TIME' -ParameterValue $MountWaitTime -DefaultValue '15'
$CifsConfig = Get-Setting -Name 'CIFS_CONFIG' -ParameterValue $CifsConfig -DefaultValue 'C:\ProgramData\GemMirrorD\cifs.conf'
$SourceMount = Get-Setting -Name 'SOURCE_MOUNT' -ParameterValue $SourceMount -DefaultValue 'C:\GemMirrorD\Crystal'
$TargetDir = Get-Setting -Name 'TARGET_DIR' -ParameterValue $TargetDir -DefaultValue 'C:\GemMirrorD\CrystalArchives'
$MaxUsedPercent = Get-Setting -Name 'MAX_USED_PERCENT' -ParameterValue $MaxUsedPercent -DefaultValue '90'

$script:MountedByScript = $false
$script:PsDriveName = $null
$script:EffectiveSource = $SourceMount

function Write-Log {
    param(
        [Parameter(Mandatory)]
        [ValidateSet('INFO', 'WARNING', 'ERROR')]
        [string]$Level,
        [Parameter(Mandatory)]
        [string]$Message
    )

    Rotate-LogIfNeeded
    $timestamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $line = "[$timestamp] [$Level]: $Message"
    [System.IO.File]::AppendAllText($LogFile, $line + [Environment]::NewLine, [System.Text.UTF8Encoding]::new($false))
    Write-Host $line
}

function Rotate-LogIfNeeded {
    if (-not (Test-Path -LiteralPath $LogFile -PathType Leaf)) {
        return
    }

    $maxLogSizeBytes = [long]$script:MaxLogSizeBytes
    $item = Get-Item -LiteralPath $LogFile
    if ($item.Length -le $maxLogSizeBytes) {
        return
    }

    for ($index = 3; $index -ge 1; $index--) {
        $source = if ($index -eq 1) { $LogFile } else { "$LogFile.$($index - 1)" }
        $destination = "$LogFile.$index"
        if (Test-Path -LiteralPath $source -PathType Leaf) {
            if (Test-Path -LiteralPath $destination -PathType Leaf) {
                Remove-Item -LiteralPath $destination -Force
            }
            if ($source -ne $LogFile) {
                Move-Item -LiteralPath $source -Destination $destination -Force
            }
            else {
                Copy-Item -LiteralPath $source -Destination $destination -Force
            }
        }
    }

    [System.IO.File]::WriteAllText($LogFile, '', [System.Text.UTF8Encoding]::new($false))
    $timestamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    [System.IO.File]::AppendAllText(
        $LogFile,
        "[$timestamp] [INFO]: Log rotated (exceeded $script:MaxLogSizeKb KB)$([Environment]::NewLine)",
        [System.Text.UTF8Encoding]::new($false)
    )
}

function Show-Beep {
    param(
        [int[]]$Pattern
    )

    if ($Pattern.Count -eq 0) {
        return
    }

    try {
        for ($index = 0; $index -lt $Pattern.Count; $index += 2) {
            [Console]::Beep($Pattern[$index], $Pattern[$index + 1])
        }
    }
    catch {
        # Beeping is optional.
    }
}

function Remove-ScriptMount {
    if ($script:MountedByScript) {
        Write-Log -Level INFO -Message "Unmounting $SourceMount"
        try {
            if ($script:PsDriveName) {
                Remove-PSDrive -Name $script:PsDriveName -Scope Script -Force -ErrorAction Stop
            }
            else {
                Remove-SmbMapping -LocalPath $SourceMount -Force -ErrorAction Stop
            }
            $script:MountedByScript = $false
            Write-Log -Level INFO -Message 'Successfully unmounted source'
        }
        catch {
            Write-Log -Level ERROR -Message "Failed to unmount source: $($_.Exception.Message)"
        }
    }
}

function Stop-Emergency {
    param(
        [Parameter(Mandatory)]
        [string]$Reason
    )

    Show-Beep -Pattern @(200, 1000)
    Write-Log -Level ERROR -Message "Emergency halt: $Reason"
    Remove-ScriptMount
    Write-Log -Level INFO -Message '=== Crystal Sync Script Halted ==='
    throw [System.ApplicationException]::new($Reason)
}

function Test-ValidArchiveName {
    param([string]$Name)

    return $Name -match '^crystal_[0-9]{8}_[0-9]{4}\.7z$'
}

function Get-DestinationUsedPercent {
    $fullTarget = [System.IO.Path]::GetFullPath($TargetDir)
    $driveLetterMatch = [regex]::Match($fullTarget, '^([A-Za-z]):[\\/]')

    if ($driveLetterMatch.Success) {
        $drive = [System.IO.DriveInfo]::new($driveLetterMatch.Groups[1].Value + ':')
        if (-not $drive.IsReady) {
            throw 'Destination drive is not ready'
        }
        $used = $drive.TotalSize - $drive.AvailableFreeSpace
        return [int][Math]::Round(($used * 100.0) / $drive.TotalSize)
    }

    if ($script:PsDriveName) {
        $drive = Get-PSDrive -Name $script:PsDriveName -ErrorAction Stop
        if ($null -ne $drive.Free -and $null -ne $drive.Used) {
            $total = [long]$drive.Free + [long]$drive.Used
            if ($total -gt 0) {
                return [int][Math]::Round(([long]$drive.Used * 100.0) / $total)
            }
        }
    }

    throw 'Could not determine destination used-space percentage'
}

function Read-CifsConfig {
    param([Parameter(Mandatory)][string]$Path)

    $lines = @([System.IO.File]::ReadAllLines($Path) |
        ForEach-Object { $_.Trim() } |
        Where-Object { -not [string]::IsNullOrWhiteSpace($_) -and -not $_.StartsWith('#') })

    if ($lines.Count -eq 0) {
        Stop-Emergency -Reason 'CIFS config file is empty'
    }

    $remotePath = $null
    $username = $null
    $password = $null

    foreach ($line in $lines) {
        if ($line -match '^(UNC|RemotePath|Server)\s*[:=]\s*(.+)$') {
            $remotePath = $Matches[2].Trim()
        }
        elseif ($line -match '^Username\s*[:=]\s*(.+)$') {
            $username = $Matches[1].Trim()
        }
        elseif ($line -match '^Password\s*[:=]\s*(.*)$') {
            $password = $Matches[1]
        }
        elseif ($line -match '^(\\\\[^;]+|//[^ ]+)') {
            $remotePath = $Matches[1]

            if ($line -match '(?:^|[\s;,])username=([^,;\s]+)' -or $line -match '(?:^|[\s;,])user=([^,;\s]+)') {
                $username = $Matches[1]
            }
            if ($line -match '(?:^|[\s;,])password=([^,;\s]+)') {
                $password = $Matches[1]
            }
        }
    }

    if ([string]::IsNullOrWhiteSpace($remotePath)) {
        Stop-Emergency -Reason 'CIFS config must contain a UNC remote path'
    }
    if ($remotePath.StartsWith('//')) {
        $remotePath = '\\' + $remotePath.Substring(2).Replace('/', '\')
    }
    if (-not $remotePath.StartsWith('\\')) {
        Stop-Emergency -Reason "CIFS config remote path must be UNC: $remotePath"
    }

    return [PSCustomObject]@{
        RemotePath = $remotePath
        Username = $username
        Password = $password
    }
}

function Mount-CifsSource {
    param(
        [Parameter(Mandatory)][string]$RemotePath,
        [AllowNull()][string]$Username,
        [AllowNull()][string]$Password
    )

    if (Test-Path -LiteralPath $SourceMount -PathType Container) {
        $script:EffectiveSource = $SourceMount
        Write-Log -Level INFO -Message 'Source mount is already active'
        return
    }

    if ($SourceMount -match '^\\\\') {
        $script:EffectiveSource = $SourceMount
        if (Test-Path -LiteralPath $SourceMount -PathType Container) {
            Write-Log -Level INFO -Message 'Source UNC path is already active'
            return
        }
    }

    Write-Log -Level INFO -Message "Waiting $MountWaitTime seconds for mount stability..."
    Start-Sleep -Seconds ([int]$MountWaitTime)

    Write-Log -Level INFO -Message "Mounting SMB share using $CifsConfig"
    try {
        if ([System.IO.DriveInfo]::GetDrives() | Where-Object { $_.Name -eq ($SourceMount.TrimEnd('\') + '\') }) {
            $script:EffectiveSource = $RemotePath
        }
        else {
            $script:PsDriveName = ('GMD' + [guid]::NewGuid().ToString('N').Substring(0, 8))
            $credential = $null
            if (-not [string]::IsNullOrWhiteSpace($Username)) {
                $securePassword = [System.Security.SecureString]::new()
                    $passwordValue = if ($null -eq $Password) { '' } else { $Password }
                    foreach ($character in $passwordValue.ToCharArray()) {
                    $securePassword.AppendChar($character)
                }
                $credential = [System.Management.Automation.PSCredential]::new($Username, $securePassword)
            }

            $driveParameters = @{
                Name = $script:PsDriveName
                PSProvider = 'FileSystem'
                Root = $RemotePath
                Scope = 'Script'
                ErrorAction = 'Stop'
            }
            if ($null -ne $credential) {
                $driveParameters.Credential = $credential
            }

            New-PSDrive @driveParameters | Out-Null
            $script:EffectiveSource = $script:PsDriveName + ':\'
            $script:MountedByScript = $true
        }
    }
    catch {
        Stop-Emergency -Reason "SMB mount failed using $CifsConfig`: $($_.Exception.Message)"
    }

    Show-Beep -Pattern @(1000, 200)
    Write-Log -Level INFO -Message 'Mount command completed successfully'
}

function Invoke-CrystalSync {
    $logDirectory = Split-Path -Parent $LogFile
    if (-not [string]::IsNullOrWhiteSpace($logDirectory)) {
        [System.IO.Directory]::CreateDirectory($logDirectory) | Out-Null
    }

    $script:MaxLogSizeKb = if ($MaxLogSizeKb -match '^[0-9]+$') { [int]$MaxLogSizeKb } else { 10000 }
    $script:MaxLogSizeBytes = [long]$script:MaxLogSizeKb * 1024

    if ($MaxUsedPercent -notmatch '^[0-9]+$' -or [int]$MaxUsedPercent -lt 1 -or [int]$MaxUsedPercent -gt 100) {
        Stop-Emergency -Reason 'MAX_USED_PERCENT must be an integer from 1 to 100'
    }
    if ($MountWaitTime -notmatch '^[0-9]+$') {
        Stop-Emergency -Reason 'MOUNT_WAIT_TIME must be a non-negative integer'
    }
    if ($MaxLogSizeKb -notmatch '^[0-9]+$') {
        Stop-Emergency -Reason 'MAX_LOG_SIZE_KB must be a non-negative integer'
    }

    $script:MaxLogSizeKb = [int]$MaxLogSizeKb
    $script:MaxLogSizeBytes = [long]$MaxLogSizeKb * 1024
    Write-Log -Level INFO -Message '=== Crystal Sync Script Started ==='

    if (-not (Test-Path -LiteralPath $CifsConfig -PathType Leaf)) {
        Stop-Emergency -Reason "CIFS config file not found: $CifsConfig"
    }

    $config = Read-CifsConfig -Path $CifsConfig

    [System.IO.Directory]::CreateDirectory($TargetDir) | Out-Null

    Mount-CifsSource -RemotePath $config.RemotePath -Username $config.Username -Password $config.Password

    if (-not (Test-Path -LiteralPath $script:EffectiveSource -PathType Container)) {
        Stop-Emergency -Reason "Source is unavailable: $script:EffectiveSource"
    }

    $sourceFiles = Get-ChildItem -LiteralPath $script:EffectiveSource -File -ErrorAction Stop |
        Where-Object { Test-ValidArchiveName -Name $_.Name } |
        Sort-Object -Property Name -Descending |
        Select-Object -First 4

    if ($null -eq $sourceFiles -or @($sourceFiles).Count -eq 0) {
        Stop-Emergency -Reason 'Source contains no valid crystal_YYYYMMDD_HHMM.7z archives'
    }

    $sourceFiles = @($sourceFiles)
    $copiedCount = 0
    $skippedCount = 0
    $missingCount = 0
    Show-Beep -Pattern @(800, 100, 800, 100)

    foreach ($sourceFile in $sourceFiles) {
        $name = $sourceFile.Name
        $targetFile = Join-Path -Path $TargetDir -ChildPath $name
        $sourceSize = $sourceFile.Length
        if ($sourceSize -le 0) {
            Stop-Emergency -Reason "Source archive is unavailable or empty: $name"
        }

        if (Test-Path -LiteralPath $targetFile -PathType Leaf) {
            $targetSize = (Get-Item -LiteralPath $targetFile).Length
            if ($targetSize -eq $sourceSize) {
                $skippedCount++
                Write-Log -Level INFO -Message "Archive already present with matching size: $name"
                continue
            }
        }

        $missingCount++
        $tempFile = "$targetFile.tmp.$PID"
        if (Test-Path -LiteralPath $tempFile) {
            Remove-Item -LiteralPath $tempFile -Force
        }
        Write-Log -Level INFO -Message "Copying missing archive: $name"

        try {
            Copy-Item -LiteralPath $sourceFile.FullName -Destination $tempFile -Force -ErrorAction Stop
            $copiedSize = (Get-Item -LiteralPath $tempFile).Length
            if ($copiedSize -ne $sourceSize) {
                throw "Copied size $copiedSize does not match source size $sourceSize"
            }
            Move-Item -LiteralPath $tempFile -Destination $targetFile -Force -ErrorAction Stop
            $copiedCount++
            Write-Log -Level INFO -Message "Copied archive successfully: $name ($sourceSize bytes)"
        }
        catch {
            if (Test-Path -LiteralPath $tempFile) {
                Remove-Item -LiteralPath $tempFile -Force -ErrorAction SilentlyContinue
            }
            Stop-Emergency -Reason "Failed to copy or install archive $name`: $($_.Exception.Message)"
        }
    }

    Write-Log -Level INFO -Message "Sync summary: latest=$($sourceFiles.Count), missing=$missingCount, copied=$copiedCount, skipped=$skippedCount"

    $usedPercent = Get-DestinationUsedPercent
    if ($null -eq $usedPercent) {
        Stop-Emergency -Reason 'Could not determine destination used-space percentage'
    }
    Write-Log -Level INFO -Message "Destination used space: $usedPercent% (limit $MaxUsedPercent%)"

    $deletedCount = 0
    while ($usedPercent -ge [int]$MaxUsedPercent) {
        $oldestFile = Get-ChildItem -LiteralPath $TargetDir -File -ErrorAction Stop |
            Where-Object { Test-ValidArchiveName -Name $_.Name } |
            Sort-Object -Property Name |
            Select-Object -First 1

        if ($null -eq $oldestFile) {
            Stop-Emergency -Reason "Quota remains at $usedPercent% but no valid archives remain in $TargetDir"
        }

        Write-Log -Level WARNING -Message "Removing oldest archive for quota: $($oldestFile.Name)"
        try {
            Remove-Item -LiteralPath $oldestFile.FullName -Force -ErrorAction Stop
            $deletedCount++
            Write-Log -Level INFO -Message "Removed oldest archive: $($oldestFile.Name)"
        }
        catch {
            Stop-Emergency -Reason "Could not remove oldest archive: $($oldestFile.Name)"
        }

        $usedPercent = Get-DestinationUsedPercent
    }

    if ($deletedCount -gt 0) {
        Write-Log -Level INFO -Message "Quota summary: deleted=$deletedCount, used=$usedPercent%, limit=$MaxUsedPercent%"
    }
    else {
        Write-Log -Level INFO -Message "Quota satisfied: used=$usedPercent%, limit=$MaxUsedPercent%"
    }

    Show-Beep -Pattern @(1200, 100, 1500, 100, 1800, 150)
    Remove-ScriptMount
    Write-Log -Level INFO -Message '=== Crystal Sync Script Completed ==='
}

if ($MyInvocation.InvocationName -ne '.') {
    try {
        Invoke-CrystalSync
        exit 0
    }
    catch {
        if ($_.Exception -is [System.ApplicationException]) {
            exit 1
        }
        try {
            Write-Log -Level ERROR -Message "Emergency halt: $($_.Exception.Message)"
            Remove-ScriptMount
            Write-Log -Level INFO -Message '=== Crystal Sync Script Halted ==='
        }
        catch {
        }
        exit 1
    }
}
