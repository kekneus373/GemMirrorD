#!/usr/bin/env bash
# OpenWRT Crystal Sync Script
# Syncs only missing archives from the latest four Crystal backups.

# Configuration
LOG_FILE="${LOG_FILE:-/var/log/crystal-sync.log}"
MAX_LOG_SIZE_KB="${MAX_LOG_SIZE_KB:-10000}"
MOUNT_WAIT_TIME="${MOUNT_WAIT_TIME:-15}"
CIFS_CONFIG="${CIFS_CONFIG:-/mnt/rsync/cifs.conf}"
SOURCE_MOUNT="${SOURCE_MOUNT:-/mnt/crystal}"
TARGET_DIR="${TARGET_DIR:-/mnt/rsync/crystal}"
MAX_USED_PERCENT="${MAX_USED_PERCENT:-90}"

mounted_by_script=0

log() {
    local level="$1"
    shift
    local message="$*"
    local timestamp
    timestamp=$(date '+%Y-%m-%d %H:%M:%S')

    rotate_log_if_needed
    echo "[$timestamp] [$level]: $message" | tee -a "$LOG_FILE"
}

rotate_log_if_needed() {
    [ -f "$LOG_FILE" ] || return 0

    local file_size_kb
    file_size_kb=$(du -k "$LOG_FILE" 2>/dev/null | cut -f1)

    if [ "${file_size_kb:-0}" -gt "$MAX_LOG_SIZE_KB" ]; then
        [ -f "${LOG_FILE}.2" ] && mv "${LOG_FILE}.2" "${LOG_FILE}.3"
        [ -f "${LOG_FILE}.1" ] && mv "${LOG_FILE}.1" "${LOG_FILE}.2"
        cp "$LOG_FILE" "${LOG_FILE}.1"
        truncate -s 0 "$LOG_FILE"
        echo "[$(date '+%Y-%m-%d %H:%M:%S')] [INFO]: Log rotated (exceeded ${MAX_LOG_SIZE_KB}KB)" >> "$LOG_FILE"
    fi
}

beep_alert() {
    command -v beep >/dev/null 2>&1 || return 0
    beep "$@" 2>/dev/null
}

cleanup() {
    if [ "$mounted_by_script" -eq 1 ]; then
        log "INFO" "Unmounting $SOURCE_MOUNT"
        if umount "$SOURCE_MOUNT"; then
            mounted_by_script=0
            log "INFO" "Successfully unmounted $SOURCE_MOUNT"
        else
            log "ERROR" "Failed to unmount $SOURCE_MOUNT"
        fi
    fi
}

emergency_exit() {
    local reason="$1"
    beep_alert -f 200 -l 1000
    log "ERROR" "Emergency halt: $reason"
    cleanup
    log "INFO" "=== Crystal Sync Script Halted ==="
    exit 1
}

valid_archive_name() {
    [[ "$1" =~ ^crystal_[0-9]{8}_[0-9]{4}\.7z$ ]]
}

get_used_percent() {
    df -P "$TARGET_DIR" 2>/dev/null | awk 'NR == 2 { gsub(/%/, "", $5); print $5 }'
}

mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null
log "INFO" "=== Crystal Sync Script Started ==="

if [[ ! "$MAX_USED_PERCENT" =~ ^[0-9]+$ ]] || (( MAX_USED_PERCENT < 1 || MAX_USED_PERCENT > 100)); then
    emergency_exit "MAX_USED_PERCENT must be an integer from 1 to 100"
fi

if [ ! -f "$CIFS_CONFIG" ]; then
    emergency_exit "CIFS config file not found: $CIFS_CONFIG"
fi

IFS= read -r cifs_line < "$CIFS_CONFIG"
if [ -z "${cifs_line//[[:space:]]/}" ]; then
    emergency_exit "CIFS config file is empty: $CIFS_CONFIG"
fi

mkdir -p "$SOURCE_MOUNT" "$TARGET_DIR" || emergency_exit "Could not create source or target directories"

if grep -qs " $SOURCE_MOUNT " /proc/mounts 2>/dev/null; then
    log "INFO" "Source mount $SOURCE_MOUNT is already active"
else
    log "INFO" "Waiting ${MOUNT_WAIT_TIME} seconds for mount stability..."
    sleep "$MOUNT_WAIT_TIME"
    log "INFO" "Mounting NAS using $CIFS_CONFIG"
    read -r -a cifs_args <<< "$cifs_line"
    if mount.cifs "${cifs_args[@]}"; then
        mounted_by_script=1
        beep_alert -f 1000 -l 200
        log "INFO" "Mount command completed successfully"
    else
        emergency_exit "mount.cifs failed using $CIFS_CONFIG"
    fi
fi

trap cleanup EXIT

latest_files=()
while IFS= read -r -d '' archive; do
    name=$(basename "$archive")
    valid_archive_name "$name" || continue
    latest_files+=("$archive")
done < <(find "$SOURCE_MOUNT" -mindepth 1 -maxdepth 1 -type f -name 'crystal_*.7z' -print0 2>/dev/null)

if [ "${#latest_files[@]}" -eq 0 ]; then
    emergency_exit "Source contains no valid crystal_YYYYMMDD_HHMM.7z archives"
fi

mapfile -t sorted_files < <(printf '%s\n' "${latest_files[@]}" | sort -r)

latest_count=${#sorted_files[@]}
if [ "$latest_count" -gt 4 ]; then
    latest_count=4
fi

copied_count=0
skipped_count=0
missing_count=0

beep_alert -f 800 -l 100 -r 2 -d 150

for (( i=0; i<latest_count; i++)); do
    source_file="${sorted_files[$i]}"
    name=$(basename "$source_file")
    target_file="$TARGET_DIR/$name"

    source_size=$(stat -c %s "$source_file" 2>/dev/null || stat -f %z "$source_file" 2>/dev/null)
    if [ -z "$source_size" ] || [ "$source_size" -le 0 ]; then
        emergency_exit "Source archive is unavailable or empty: $name"
    fi

    target_size=""
    if [ -f "$target_file" ]; then
        target_size=$(stat -c %s "$target_file" 2>/dev/null || stat -f %z "$target_file" 2>/dev/null)
    fi

    if [ -n "$target_size" ] && [ "$target_size" -eq "$source_size" ]; then
        skipped_count=$((skipped_count + 1))
        log "INFO" "Archive already present with matching size: $name"
        continue
    fi

    missing_count=$((missing_count + 1))
    temp_file="${target_file}.tmp.$$"
    log "INFO" "Copying missing archive: $name"

    if cp "$source_file" "$temp_file" >> "$LOG_FILE" 2>&1; then
        copied_size=$(stat -c %s "$temp_file" 2>/dev/null || stat -f %z "$temp_file" 2>/dev/null)
        if [ -n "$copied_size" ] && [ "$copied_size" -eq "$source_size" ] && mv -f "$temp_file" "$target_file"; then
            copied_count=$((copied_count + 1))
            log "INFO" "Copied archive successfully: $name ($source_size bytes)"
        else
            rm -f "$temp_file"
            emergency_exit "Copied archive failed size validation or could not be installed: $name"
        fi
    else
        rm -f "$temp_file"
        emergency_exit "Failed to copy archive: $name"
    fi
done

log "INFO" "Sync summary: latest=${latest_count}, missing=${missing_count}, copied=${copied_count}, skipped=${skipped_count}"

used_percent=$(get_used_percent)
if [ -n "$used_percent" ] && [[ "$used_percent" =~ ^[0-9]+$ ]]; then
    log "INFO" "Destination used space: ${used_percent}% (limit ${MAX_USED_PERCENT}%)"
else
    emergency_exit "Could not determine destination used-space percentage"
fi

deleted_count=0
while [ "$used_percent" -ge "$MAX_USED_PERCENT" ]; do
    oldest_file=""
    mapfile -t target_files < <(find "$TARGET_DIR" -mindepth 1 -maxdepth 1 -type f -name 'crystal_*.7z' -print 2>/dev/null | sort)
    for archive in "${target_files[@]}"; do
        name=$(basename "$archive")
        if valid_archive_name "$name"; then
            oldest_file="$archive"
            break
        fi
    done

    if [ -z "$oldest_file" ]; then
        emergency_exit "Quota remains at ${used_percent}% but no valid archives remain in $TARGET_DIR"
    fi

    oldest_name=$(basename "$oldest_file")
    log "WARNING" "Removing oldest archive for quota: $oldest_name"
    if rm -f -- "$oldest_file"; then
        deleted_count=$((deleted_count + 1))
        log "INFO" "Removed oldest archive: $oldest_name"
    else
        emergency_exit "Could not remove oldest archive: $oldest_name"
    fi

    used_percent=$(get_used_percent)
    if [ -z "$used_percent" ] || ! [[ "$used_percent" =~ ^[0-9]+$ ]]; then
        emergency_exit "Could not recheck destination used-space percentage"
    fi
done

if [ "$deleted_count" -gt 0 ]; then
    log "INFO" "Quota summary: deleted=${deleted_count}, used=${used_percent}%, limit=${MAX_USED_PERCENT}%"
else
    log "INFO" "Quota satisfied: used=${used_percent}%, limit=${MAX_USED_PERCENT}%"
fi

beep_alert -f 1200 -l 100 -D 150 -n -f 1500 -l 100 -D 150 -n -f 1800 -l 150
cleanup
log "INFO" "=== Crystal Sync Script Completed ==="
trap - EXIT
