#!/bin/sh

# Retention and pool name parameters
RETENTION_DAYS=7
POOL="zroot"
BACKUP_POOL="backupusb"
BACKUP_DATASET="${BACKUP_POOL}/zroot-backup"

DATE=$(date +%F)
SNAPNAME="daily-${DATE}"

# Log file location
LOGFILE="/var/log/zfs_daily_snapshot.log"
MAX_LOG_LINES=1000

# Function to trim log file to last $MAX_LOG_LINES lines
trim_log() {
  if [ -f "$LOGFILE" ]; then
    # Only trim if log is longer than MAX_LOG_LINES
    LINECOUNT=$(wc -l < "$LOGFILE")
    if [ "$LINECOUNT" -gt "$MAX_LOG_LINES" ]; then
      tail -n "$MAX_LOG_LINES" "$LOGFILE" > "$LOGFILE.tmp" && mv "$LOGFILE.tmp" "$LOGFILE"
    fi
  fi
}

# Output to both terminal and log file
{
  echo "==== $(date '+%Y-%m-%d %H:%M:%S') Starting daily snapshot run ===="

  # Create snapshots for all datasets in the pool
  DATASETS=$(zfs list -H -o name -r "$POOL")
  for ds in $DATASETS; do
    SNAP="${ds}@${SNAPNAME}"
    if ! zfs list -t snapshot -o name | grep -q "^${SNAP}$"; then
      echo "Creating snapshot: $SNAP"
      zfs snapshot "$SNAP"
    else
      echo "Snapshot ${SNAP} already exists, skipping."
    fi

    # Prune old snapshots for this dataset
    SNAPSHOTS=$(zfs list -t snapshot -o name -s creation | grep "^${ds}@daily-")
    COUNT=$(echo "$SNAPSHOTS" | wc -l)
    if [ "$COUNT" -gt "$RETENTION_DAYS" ]; then
      NUM_TO_DELETE=$((COUNT - RETENTION_DAYS))
      echo "$SNAPSHOTS" | head -n "$NUM_TO_DELETE" | while read OLD_SNAP; do
        echo "Deleting old snapshot: $OLD_SNAP"
        zfs destroy -r "$OLD_SNAP"
      done
    fi
  done

  # Replicate to USB backup pool
  echo "=== Starting replication to USB backup pool ($BACKUP_POOL) ==="
  if zpool list "$BACKUP_POOL" >/dev/null 2>&1; then
    # Initial replication if target dataset does not exist yet
    if ! zfs list "$BACKUP_DATASET" >/dev/null 2>&1; then
      echo "Performing initial full send..."
      zfs send -R "${POOL}@${SNAPNAME}" | zfs receive -F "$BACKUP_DATASET"
    else
      # Incremental replication from last snapshot available on USB
      LAST_BACKUP_SNAP=$(zfs list -t snapshot -o name -s creation | grep "^${BACKUP_DATASET}@daily-" | tail -n 1 | sed "s|${BACKUP_DATASET}@||")
      if [ -n "$LAST_BACKUP_SNAP" ]; then
        echo "Performing incremental send from $LAST_BACKUP_SNAP..."
        zfs send -R -i "${POOL}@${LAST_BACKUP_SNAP}" "${POOL}@${SNAPNAME}" | zfs receive -F "$BACKUP_DATASET"
      else
        echo "No previous backup snapshots found, performing full send..."
        zfs send -R "${POOL}@${SNAPNAME}" | zfs receive -F "$BACKUP_DATASET"
      fi
    fi
  else
    echo "Backup pool $BACKUP_POOL not found. Skipping replication."
  fi

  echo "==== $(date '+%Y-%m-%d %H:%M:%S') Snapshot run complete ===="
  echo " "
} 2>&1 | tee -a "$LOGFILE"

# Trim the log file to last $MAX_LOG_LINES lines
trim_log
