# Crystal Sync PowerShell Upgrade Plan

## Problem
The repository contains a Bash/OpenWRT sync script that uses `mount.cifs`, Unix paths, coreutils, and Linux mount/stat semantics. It needs to become a PowerShell 7+ Windows script while preserving the current archive safety, latest-four selection, quota cleanup, logging, and failure behavior.

## Proposed approach
- Replace the Unix-oriented implementation with `newsync.ps1`, retaining environment-variable compatibility through PowerShell parameter and environment resolution.
- Use Windows-native configuration and paths:
  - defaults for a Windows NAS deployment, with sensible PowerShell path defaults;
  - `CIFS_CONFIG` remains the external credentials/config path;
  - the config file contains one UNC share line plus optional Windows credential fields, rather than shell-specific `mount.cifs` arguments;
  - source mapping uses `New-SmbMapping`/`Remove-SmbMapping` or a scoped PSDrive only when the source is not already accessible.
- Add strict validation for numeric settings, paths, config contents, archive filenames, source availability, and destination usage.
- Discover only `crystal_YYYYMMDD_HHMM.7z` files, sort descending by filename, and process at most four.
- Copy each missing or differently sized archive to a deterministic `.tmp.<process-id>` sibling file, verify source/destination lengths, atomically replace the target, and stop on any copy/install failure before quota cleanup.
- Use Windows volume free-space/size measurements for destination usage and remove the oldest valid target archive only after the full sync pass has succeeded.
- Preserve structured log rotation, start/halt/completion markers, success/quota summaries, and optional `[Console]::Beep` alerts.
- Ensure cleanup runs on normal completion and exceptional/terminating exits, including removing only mappings created by the script.
- Update [README.md](README.md) with PowerShell 7+ installation, scheduled-task usage, UNC/config format, Windows permissions, environment overrides, and recovery behavior.
- Remove or clearly deprecate Unix-specific deployment instructions while preserving `newsync.sh` only if a compatibility decision requires it.

## Validation
- Run PowerShell syntax parsing and the smallest relevant Pester test suite if Pester is available.
- Add focused tests for latest-four selection, matching/changed archive sizes, missing source, copy failure no-quota deletion, oldest-first quota removal, quota satisfaction, and SMB cleanup.
- Exercise the script with isolated temporary directories and dependency injection/mockable SMB/copy operations where practical.
- Verify that the script returns a non-zero process exit code on emergency halt and that its log contains the expected emergency marker.
