#!/bin/bash
# =============================================================================
# Z-WAVE JS UI — CENTRAL BACKUP INTEGRATION EXAMPLE
# Filename: central-backup-integration.sh
# Revision: R01
# Revision date: 24 December 2026
# SPDX-License-Identifier: MIT
# =============================================================================
# PURPOSE
#   Collect a verified recovery snapshot produced by zwave_js_ui_backup.sh.
#   Derived from the manually verified R22 central Docker backup function.
#
# USAGE
#   Run as root after the producer has completed successfully:
#     /bin/bash central-backup-integration.sh /path/to/existing/private/run
#   The destination must be an existing root-owned mode 700 directory on
#   trusted storage. A new zwave-js-ui subdirectory is created; no overwrite.
#   For integration into another script, use the function below with DEST,
#   ZWAVE_RECOVERY_DIR and log() defined, and check its return status.
#
# SECURITY AND LIMITATIONS
#   Review DSM ACLs and parent directory access separately. Unix permissions
#   alone do not establish effective DSM access. Contains sensitive recovery
#   data: never publish the resulting payload. Do not run against untrusted
#   directories. Requires Bash, flock, rsync, stat and standard utilities.
#   Same-day snapshot required; 40960-byte NVM size is specific to the tested
#   controller. Review both producer and consumer checks for other hardware.
#   A failed copy may leave an incomplete destination; reject the entire run
#   on nonzero exit and use a new destination for retry. A copied SUCCESS
#   marker alone does not prove consumer success. No live Store fallback.
#   No container restart, replication, retention or execution-log collection.
#   Schedule after the producer (tested design: 01:15 producer, 02:00 consumer).
#   The extracted function was tested within R22; this standalone wrapper
#   has not been executed on DSM. Actual recovery remains untested.
# =============================================================================
set -euo pipefail
umask 077

ZWAVE_RECOVERY_DIR=/volume1/docker/monitoring/zwave-js-ui/recovery

log() { printf '%s %s\n' "$(date '+%F %T')" "$*" >&2; }

# R22 collection function (local loop variable added; logic retained).
backup_zwave_js_ui() (
  local dst="$DEST/zwave-js-ui"
  local stamp src day diff nvm zip f
  local -a files

  # Acquire the producer lock without creating a missing recovery directory.
  if [ ! -f "$ZWAVE_RECOVERY_DIR/backup.lock" ]; then
    log "ERROR Z-Wave recovery lock missing"
    return 1
  fi

  exec 9<"$ZWAVE_RECOVERY_DIR/backup.lock" || return 1
  if ! flock -n -s 9; then
    log "ERROR Z-Wave recovery snapshot busy"
    return 1
  fi

  # Validate the publication pointer and current backup day.


  stamp=$(cat "$ZWAVE_RECOVERY_DIR/current") || return 1
  day=$(date '+%F') || return 1
  if [[ ! "$stamp" =~ ^[0-9]{8}T[0-9]{6}$ || "${stamp:0:8}" != "${day//-/}" ]]; then
    log "ERROR Z-Wave snapshot pointer invalid or stale"
    return 1
  fi

  src="$ZWAVE_RECOVERY_DIR/snapshots/$stamp"
  if [[ ! -d "$src" || -L "$src" || ! -f "$src/SUCCESS" ]] ||
    [[ $(cat "$src/SUCCESS") != "$day" ]]; then
    log "ERROR Z-Wave snapshot missing or not marked successful today"
    return 1
  fi

  # Validate required configuration and application backup manifest.
  for f in store/settings.json store/users.json store/.session-secret backup-files.txt backup-result.json; do
    if [ ! -s "$src/$f" ]; then
      log "ERROR Z-Wave snapshot missing $f"
      return 1
    fi
  done

  mapfile -t files < "$src/backup-files.txt" || return 1
  if [[ ${#files[@]} != 2 ]]; then
    log "ERROR Z-Wave backup manifest invalid"
    return 1
  fi

  nvm=${files[0]}
  zip=${files[1]}
  if [[ ! "$nvm" =~ ^backups/nvm/NVM_[0-9]{14}\.bin$ ||
        ! "$zip" =~ ^backups/store/store-backup_[0-9]{14}\.zip$ ]]; then
    log "ERROR Z-Wave archive paths invalid"
    return 1
  fi

  if [[ $(stat -c %s "$src/store/$nvm") != 40960 || ! -s "$src/store/$zip" ]]; then
    log "ERROR Z-Wave application archives missing or invalid size"
    return 1
  fi

  # Create a private destination before copying sensitive files.
  if ! mkdir -m 700 "$dst"; then
    log "ERROR cannot create private Z-Wave backup directory"
    return 1
  fi

  # Copy the complete published snapshot, including its recovery metadata.
  if ! rsync -a "$src/" "$dst/"; then
    log "ERROR Z-Wave snapshot copy failed"
    return 1
  fi

  # Independently compare contents and metadata under the producer lock.
  diff=$(rsync -acni --delete "$src/" "$dst/") || return 1
  if [[ -n "$diff" ]]; then
    log "ERROR Z-Wave snapshot verification differs from source"
    return 1
  fi

  if ! chmod 700 "$dst"; then
    log "ERROR cannot protect Z-Wave backup directory"
    return 1
  fi

  log "OK Z-Wave JS UI verified snapshot backed up: $stamp"
)

# Standalone example entry point.
if [[ $# != 1 || $(id -u) != 0 ]]; then
  log "Usage (as root): $0 /path/to/existing/private/run"
  exit 1
fi
DEST=$1
if [[ ! -d "$DEST" || -L "$DEST" || $(stat -c '%u:%a' "$DEST") != 0:700 ]]; then
  log 'ERROR destination must be an existing root-owned mode 700 directory'
  exit 1
fi
for cmd in flock rsync stat cat date; do
  command -v "$cmd" >/dev/null || { log "ERROR missing command: $cmd"; exit 1; }
done
if backup_zwave_js_ui; then
  log 'Central Z-Wave snapshot collection successful'
else
  log 'ERROR central Z-Wave collection failed; reject this backup run'
  exit 1
fi

