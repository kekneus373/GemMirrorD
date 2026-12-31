# GemMirrorD deployment

## Dependencies

The script requires Bash, `mount.cifs`, `cp`, `mv`, `rm`, `find`, `sort`, `df`, `stat`, and standard coreutils. It does not use `rsync`.

`beep` is optional. If the executable is absent, the script continues silently.

## Installation

Copy `newsync.sh` to the host and make it executable:

```sh
install -m 0755 newsync.sh /usr/local/bin/crystal-sync
```

Create `/mnt/rsync/cifs.conf` with one complete CIFS mount argument line:

```text
//192.168.0.6/Crystal /mnt/crystal -o username=USER,password=PASSWORD,ro
```

Protect the credentials file:

```sh
chmod 600 /mnt/rsync/cifs.conf
```

The target directory is `/mnt/rsync/crystal` by default. The script selects only source files matching `crystal_YYYYMMDD_HHMM.7z` and copies at most the newest four. It does not mirror or delete source data.

## Configuration

The script supports these environment variables:

| Variable | Default |
|---|---|
| `CIFS_CONFIG` | `/mnt/rsync/cifs.conf` |
| `SOURCE_MOUNT` | `/mnt/crystal` |
| `TARGET_DIR` | `/mnt/rsync/crystal` |
| `LOG_FILE` | `/var/log/crystal-sync.log` |
| `MAX_USED_PERCENT` | `90` |
| `MOUNT_WAIT_TIME` | `15` |
| `MAX_LOG_SIZE_KB` | `10000` |

When destination usage reaches or exceeds `MAX_USED_PERCENT`, quota cleanup starts only after the archive sync phase succeeds. It removes the oldest valid `.7z` archive and repeats until usage is below the limit or no valid archives remain.

## Cron

Example for a daily sync at 01:30:

```cron
30 1 * * * /usr/local/bin/crystal-sync
```

Use an absolute script path and ensure cron can execute `mount.cifs`. For CIFS credentials, keep `/mnt/rsync/cifs.conf` readable only by root.

## Failure behavior

The script exits non-zero and logs an emergency halt for:

- missing or empty CIFS configuration
- mount failure
- no valid source archives
- unavailable or empty source archives
- copy or archive-installation failure
- inability to determine or satisfy quota state

No archive deletion is performed for mount, source, or copy failures. Quota deletion occurs only after at least one complete sync pass succeeds.
