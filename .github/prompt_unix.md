# Crystal Sync Upgrade Plan

## Problem
The current script mirrors the whole source with `rsync`, embeds CIFS credentials in the script, and can continue repository rotation or sync behavior after failures. It needs to copy only missing archives from the newest four matches and protect the local repository after a source failure.

## Approach
1. Replace the embedded CIFS configuration with an external complete mount argument file at `/mnt/rsync/cifs.conf`. The script will validate, read, and pass that file's full argument line to `mount.cifs`; it will never parse or reconstruct credentials itself.
2. Add strict configuration validation and archive discovery. Preserve the existing log rotation, mount wait, and beep behavior where practical, but remove `rsync` and its process check.
3. Identify `.7z` archives in the source and target by the filename pattern `crystal_YYYYMMDD_HHMM.7z`, sort newest first, and consider only the latest four source archives.
4. Use `/usr/bin/find`-plus-Bash or shell-native checks to copy each missing latest archive directly with `cp`/`cp --reflink` as available, validating source existence, non-zero size, destination size, and copy success. Never mirror or delete source data.
5. Treat a mount failure, empty/unavailable source, copy failure, or missing/invalid archive set as an emergency halt. Log the reason, emit the error alert, unmount when mounted, and exit non-zero; no archive deletion will occur.
6. Run quota enforcement only after at least one sync pass completes successfully. If destination usage reaches or exceeds 90%, repeatedly find the oldest valid `crystal_*.7z` archive by filename, log it, delete it, and recheck usage until usage is below 90% or no archives remain. Each pass will operate on the resolved oldest file to handle independent directory changes safely.
7. Report source/latest/missing/copied/skipped/deleted counts and quota state in the log and deployment README. Preserve final success/error log markers.
8. Add a short deployment README covering dependencies, `/mnt/rsync/cifs.conf` format, mount and target paths, 90% threshold override, cron installation, permissions, expected filename format, and recovery behavior.

## Validation
- Run Bash syntax validation.
- Run targeted shell tests with isolated temporary source/target directories, mock `mount.cifs`, `cp`, `umount`, `beep`, and quota reporting.
- Cover: latest-four selection, missing archives, source empty/failure, copy failure with no deletion, oldest-file quota passes, quota satisfied after removal, and unmount cleanup.
