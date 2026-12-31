# GemMirrorD deployment

## Dependencies

- Windows PowerShell 7 or later
- Access to an SMB/CIFS share
- NTFS or SMB destination storage

The script does not use `rsync`, Linux mount tools, coreutils, or third-party archive tools.

## Installation

Copy `newsync.ps1` to the Windows host, for example:

```powershell
New-Item -ItemType Directory -Force 'C:\Program Files\GemMirrorD'
Copy-Item .\newsync.ps1 'C:\Program Files\GemMirrorD\newsync.ps1'
```

Create `C:\ProgramData\GemMirrorD\cifs.conf` in one of these formats:

```text
UNC=\\192.168.0.6\Crystal
Username=DOMAIN\USER
Password=PASSWORD
```

Or use a single UNC line:

```text
\\192.168.0.6\Crystal
```

The script also accepts a legacy-style line:

```text
//192.168.0.6/Crystal /mnt/crystal -o username=USER,password=PASSWORD,ro
```

Protect the config file with NTFS ACLs so only the scheduled-task account can read it.

```powershell
$acl = Get-Acl 'C:\ProgramData\GemMirrorD\cifs.conf'
$acl.SetAccessRuleProtection($true, $false)
$rule = New-Object System.Security.AccessControl.FileSystemAccessRule(
    'SYSTEM',
    'FullControl',
    'Allow'
)
$acl.AddAccessRule($rule)
Set-Acl 'C:\ProgramData\GemMirrorD\cifs.conf' $acl
```

The script selects only source files matching `crystal_YYYYMMDD_HHMM.7z` and copies at most the newest four. It never mirrors or deletes source data.

## Configuration

The script accepts parameters and falls back to these environment variables:

| Parameter | Environment variable | Windows default |
|---|---|---|
| `-CifsConfig` | `CIFS_CONFIG` | `C:\ProgramData\GemMirrorD\cifs.conf` |
| `-SourceMount` | `SOURCE_MOUNT` | `C:\GemMirrorD\Crystal` |
| `-TargetDir` | `TARGET_DIR` | `C:\GemMirrorD\CrystalArchives` |
| `-LogFile` | `LOG_FILE` | `C:\ProgramData\GemMirrorD\crystal-sync.log` |
| `-MaxUsedPercent` | `MAX_USED_PERCENT` | `90` |
| `-MountWaitTime` | `MOUNT_WAIT_TIME` | `15` |
| `-MaxLogSizeKb` | `MAX_LOG_SIZE_KB` | `10000` |

Run it directly:

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File 'C:\Program Files\GemMirrorD\newsync.ps1'
```

Run with overrides:

```powershell
pwsh -NoProfile -File 'C:\Program Files\GemMirrorD\newsync.ps1' `
  -CifsConfig 'D:\GemMirrorD\cifs.conf' `
  -TargetDir 'D:\CrystalArchives'
```

For a Scheduled Task, create a task running as a dedicated Windows account and use the following action:

```text
Program: C:\Program Files\PowerShell\7\pwsh.exe
Arguments: -NoProfile -ExecutionPolicy Bypass -File "C:\Program Files\GemMirrorD\newsync.ps1"
Start in: C:\Program Files\GemMirrorD
```

When destination usage reaches or exceeds `MAX_USED_PERCENT`, quota cleanup starts only after the archive sync phase succeeds. The script removes the oldest valid `.7z` archive and repeats until usage is below the limit or no valid archives remain.

## Log rotation

The log is created automatically. When it exceeds `MAX_LOG_SIZE_KB`, the script writes its previous log to `.1`, rolls older copies to `.2` and `.3`, truncates the active log, and adds a rotation entry.

## Failure behavior

The script exits with code `1` and logs an emergency halt for:

- missing or empty CIFS configuration
- SMB mount failure
- no valid source archives
- unavailable or empty source archives
- copy or archive-installation failure
- inability to determine or satisfy quota state

No archive deletion is performed for mount, source, or copy failures. Quota deletion occurs only after at least one complete sync pass succeeds.
