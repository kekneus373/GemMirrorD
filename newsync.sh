#!/usr/bin/env bash
# OpenWRT Crystal Sync Script
# Version 4.2 - Get rid of sleep between beeps
# Depends on: bash beep cifs-mount kmod-fs-cifs kmod-fs-netfs kmod-fs-smbfs kmod-pcspkr rsync

# Configuration
LOG_FILE="/var/log/crystal-sync.log"
MAX_LOG_SIZE_KB=10000
MOUNT_WAIT_TIME=15
cifs="//192.168.0.6/<TBD> /mnt/crystal -o user=<TBD>,pass=<TBD>,ro"
mount="/mnt/crystal/"
target="/mnt/rsync/crystal/"

# Log function with timestamp
log() {
    local level="$1"
    shift
    local message="$*"
    local timestamp=$(date '+%Y-%m-%d %H:%M:%S')
    # Rotate log if too large before appending
    rotate_log_if_needed
    echo "[$timestamp] [$level]: $message" | tee -a "$LOG_FILE"
}

rotate_log_if_needed() {
    if [ ! -f "$LOG_FILE" ]; then
        return 0
    fi

    local file_size_kb
    file_size_kb=$(du -k "$LOG_FILE" 2>/dev/null | cut -f1)

    if [ "${file_size_kb:-0}" -gt "$MAX_LOG_SIZE_KB" ]; then
        # Shift backups
        [ -f "${LOG_FILE}.2" ] && mv "${LOG_FILE}.2" "${LOG_FILE}.3"
        [ -f "${LOG_FILE}.1" ] && mv "${LOG_FILE}.1" "${LOG_FILE}.2"

        # Current becomes .1
        cp "$LOG_FILE" "${LOG_FILE}.1"
        truncate -s 0 "$LOG_FILE"

        log_msg "Log rotated (exceeded ${MAX_LOG_SIZE_KB}KB)"
    fi
}

# Initialize log directory if needed
mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null
log "INFO" "=== Crystal Sync Script Started ==="

# Wait before invoking for a successful connection
log "INFO" "Waiting ${MOUNT_WAIT_TIME} seconds for mount stability..."
sleep $MOUNT_WAIT_TIME

# Mount the server
log "INFO" "Attempting to mount NAS at $mount"
mount.cifs $cifs
if [[ $? -eq 0 ]]; then
    beep -f 1000 -l 200 # mount alert
    log "INFO" "Mount command executed successfully"
else
    log "ERROR" "Failed to execute mount command"
fi

# 1. Prevent syncing an empty directory
if [ -z "$(ls -A "$mount")" ]; then
    echo "Source folder is EMPTY. Aborting."
    beep -f 200 -l 1000 # error alert
    log "WARNING" "Source folder $mount is empty - aborting sync"
    exit 1
fi
log "INFO" "Source folder contains $(ls -1 "$mount" | wc -l) items"

# 2. SAFE sync
if ! pgrep -x "rsync" > /dev/null; then
    log "INFO" "Starting rsync sync from $mount to $target"
    beep -f 800 -l 100 -r 2 -d 150 # begin alert

    # Capture rsync output to log
    rsync -av "$mount" "$target" --update --delete >> "$LOG_FILE" 2>&1
    rsync_status=$?

    if [[ $rsync_status -eq 0 ]]; then
        log "INFO" "Rsync completed successfully"
    else
        log "ERROR" "Rsync failed with exit code $rsync_status"
    fi
else
    echo "Rsync is already running. Aborting."
    beep -f 200 -l 1000 # error alert
    log "WARNING" "Rsync process already running - aborting"
    exit 1
fi

beep -f 1200 -l 100 -D 150 -n -f 1500 -l 100 -D 150 -n -f 1800 -l 150 # done

# Unmount
log "INFO" "Unmounting $mount"
umount "$mount"
if [[ $? -eq 0 ]]; then
    log "INFO" "Successfully unmounted $mount"
else
    log "ERROR" "Failed to unmount $mount"
fi

log "INFO" "=== Crystal Sync Script Completed ==="
