#!/bin/bash
# =============================================================================
# Z-WAVE JS UI — RESTORE AND RESTORE TEST
# Filename: zwave_js_ui_restore.sh
# Revision: R02
# Revision date: 27 December 2026
# SPDX-License-Identifier: MIT
# See repository LICENSE for licence terms.
# =============================================================================
#
# PURPOSE
#   Use the recovery snapshots made by zwave_js_ui_backup.sh:
#     1) REVIEW  - copy a snapshot to a private folder to look at.   (default)
#     2) TEST    - prove a snapshot works, without touching the live system.
#     3) OVERLAY - restore a snapshot over the live Z-Wave JS UI Store.
#
# HOW EACH MODE WORKS
#   REVIEW
#     Checks the snapshot, then copies it to:
#       <BASE>/restore-review/<snapshot>_<run time>/
#     Nothing live is changed.
#
#   TEST
#     1) Copies the snapshot's Store to a private temporary folder.
#     2) Clears the serial port in the COPY, so the test server can never
#        connect to the real Z-Wave radio. The key is never printed.
#     3) Starts a temporary container (same image as live) on TEST_PORT.
#     4) Waits while you log in and compare settings in a web browser.
#     5) Removes the temporary container and copy, even after an error.
#     The live container, Store and Z-Wave network are not touched.
#     No devices are shown: the test server has no radio.
#
#   OVERLAY
#     1) Checks the snapshot and the live container's Store mount.
#     2) Holds the backup lock so the nightly backup cannot start.
#     3) Stops the live container (the Z-Wave network is offline meanwhile).
#     4) Copies the live Store to a safety folder:
#          <BASE>/restore-safety/<run time>/store/
#     5) Restores the snapshot's Store, keeping live logs/ and sessions/.
#     6) Checks the result, starts the container, waits until healthy.
#     If anything fails after step 5 begins, the container is LEFT STOPPED
#     so a half-restored Store is never used. Recover from the safety folder.
#
# WHAT IS NEVER DONE
#   The controller NVM (the radio's own memory) is never written. Restoring
#   it is a separate, deliberate step in the Z-Wave JS UI interface, using the
#   NVM file this script names. Docker images and compose files are not
#   restored.
#
# SNAPSHOT SOURCE
#   Default: <BASE>/recovery/snapshots/ (made by zwave_js_ui_backup.sh).
#   At the first prompt you may enter another folder instead, for example a
#   copy kept on another NAS. Accepted layouts:
#     - a folder of snapshots, each containing SUCCESS, or
#     - a single snapshot folder that itself contains SUCCESS.
#
# SAFETY
#   Run as root. Snapshots contain Z-Wave security keys and login secrets:
#   every folder this script creates is root-only (mode 700).
#   Pressing Enter always chooses the safe option. OVERLAY requires typing
#   OVERLAY exactly. Only one copy of this script runs at a time.
#
# REQUIREMENTS
#   Bash, Docker, rsync, flock, stat, mktemp and standard shell utilities.
#   Settings below must match zwave_js_ui_backup.sh and your compose file.
#
# USAGE
#   /bin/bash /volume1/docker/scripts/zwave_js_ui_restore.sh
#
# VALIDATION
#   Isolated tests with simulated Docker (tests/restore_test.sh): 23 PASS.
#   27 December 2026, Synology DS1522+, Z-Wave JS UI 11.28.1:
#     Manual TEST steps (user guide section 13): PASS.
#     Script installed from GitHub with curl; revision and syntax: PASS.
#     REVIEW: 7 snapshots listed, checks passed, root-only copy: PASS.
#     TEST: serial port cleared in copy, temporary copy on 8093, current
#           password, security keys and settings matched live: PASS.
#           "RESTORE TEST PASSED"; container and copy removed: PASS.
#   OVERLAY: simulation only, deliberately not practised on a live network.
#   Controller NVM restore remains untested (planned on a spare ZWA-2).
#
# REVISION HISTORY
#   R01 - Initial standalone restore script: REVIEW, TEST and OVERLAY modes.
#   R02 - Record DSM validation of REVIEW and TEST modes (27 December 2026).
#         Documentation only; executable code unchanged.
# =============================================================================
set -Eeuo pipefail
umask 077

# -----------------------------------------------------------------------------
# SETTINGS — review before first use
# -----------------------------------------------------------------------------
C=zwave_js_ui                                   # live container name
BASE=/volume1/docker/monitoring/zwave-js-ui     # same BASE as the backup script
STORE="$BASE/store"                             # live Store (bind mount source)
SNAPSHOT_DIR="$BASE/recovery/snapshots"         # default snapshot source
BACKUP_LOCK="$BASE/recovery/backup.lock"        # lock used by the backup script
REVIEW_BASE="$BASE/restore-review"
SAFETY_BASE="$BASE/restore-safety"
TEST_BASE="$BASE/restore-test"
TEST_CONTAINER=zwave_js_ui_restore_test
TEST_PORT=8093                                  # web page of the test copy
NVM_SIZE=40960                                  # expected NVM size; see guide
LOCK_FILE=/tmp/zwave_js_ui_restore.lock
HEALTH_URL='http://127.0.0.1:8091/health/zwave'

RUN_TS=$(date '+%Y%m%dT%H%M%S')
SCRIPT_REVISION=$(sed -n 's/^# Revision: //p' "$0" | head -n 1)

# -----------------------------------------------------------------------------
# HELPERS
# -----------------------------------------------------------------------------
log() { printf '%s %s\n' "$(date '+%F %T')" "$*"; }
die() { log "FAIL: $*" >&2; exit 1; }

# Validate one snapshot folder. Same checks as the central backup collector.
validate_snapshot() {
  local src=$1 f day nvm zip
  local -a files
  [[ -d "$src" && ! -L "$src" ]] || die "Snapshot folder missing or unsafe: $src"
  [[ -s "$src/SUCCESS" ]] || die "Snapshot has no SUCCESS marker (incomplete): $src"
  day=$(cat "$src/SUCCESS")
  [[ "$day" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || die "SUCCESS marker invalid: $src"
  for f in store/settings.json store/users.json store/.session-secret backup-files.txt backup-result.json; do
    [[ -s "$src/$f" ]] || die "Snapshot missing or empty: $f"
  done
  mapfile -t files < "$src/backup-files.txt"
  [[ ${#files[@]} == 2 ]] || die 'Backup manifest invalid (backup-files.txt)'
  nvm=${files[0]}; zip=${files[1]}
  [[ "$nvm" =~ ^backups/nvm/NVM_[0-9]{14}\.bin$ ]] || die "NVM path invalid: $nvm"
  [[ "$zip" =~ ^backups/store/store-backup_[0-9]{14}\.zip$ ]] || die "Store ZIP path invalid: $zip"
  [[ $(stat -c %s "$src/store/$nvm") == "$NVM_SIZE" ]] || die "NVM is not $NVM_SIZE bytes: $nvm"
  [[ -s "$src/store/$zip" ]] || die "Store ZIP missing or empty: $zip"
  SNAP_DAY=$day
  SNAP_NVM="$src/store/$nvm"
  log "Snapshot checks passed (backup date $day)"
}

# Health check inside a container: HTTP 200 and body "Ok".
container_healthy() {
  docker exec "$1" node -e "fetch('$HEALTH_URL',{headers:{Accept:'text/plain'},signal:AbortSignal.timeout(5000)}).then(async r=>{if(r.status!==200||(await r.text()).trim()!=='Ok')process.exitCode=1}).catch(()=>process.exitCode=1)" >/dev/null 2>&1
}

# Web page answering inside a container (any reply below HTTP 500).
container_web_up() {
  docker exec "$1" node -e "fetch('http://127.0.0.1:8091/',{signal:AbortSignal.timeout(5000)}).then(r=>{if(r.status>=500)process.exitCode=1}).catch(()=>process.exitCode=1)" >/dev/null 2>&1
}

# -----------------------------------------------------------------------------
# CHOOSE SOURCE, SNAPSHOT AND MODE
# -----------------------------------------------------------------------------
choose_snapshot() {
  local answer dir choice d i=1
  local -a snaps=()
  echo
  echo "Snapshot folder [$SNAPSHOT_DIR]"
  read -r -p "Press Enter for the default, or type another folder: " answer
  dir=${answer:-$SNAPSHOT_DIR}
  [[ -d "$dir" ]] || die "Folder not found: $dir"

  if [[ -f "$dir/SUCCESS" ]]; then
    snaps=("$dir")
  else
    while IFS= read -r d; do
      [[ -f "$d/SUCCESS" && ! -L "$d" ]] && snaps+=("$d")
    done < <(find "$dir" -mindepth 1 -maxdepth 1 -type d ! -name '.*' | sort -r)
  fi
  [[ ${#snaps[@]} -gt 0 ]] || die "No completed snapshots found in: $dir"

  echo
  echo "Snapshots (newest first):"
  for d in "${snaps[@]}"; do
    printf '  %2d) %s   (backup date %s)\n' "$i" "${d##*/}" "$(cat "$d/SUCCESS")"
    i=$((i + 1))
  done
  echo
  read -r -p "Select snapshot [1]: " choice
  choice=${choice:-1}
  [[ "$choice" =~ ^[0-9]+$ && $choice -ge 1 && $choice -le ${#snaps[@]} ]] || die "Invalid selection: $choice"
  SNAP="${snaps[$((choice - 1))]}"
  log "Selected snapshot: $SNAP"
}

choose_mode() {
  local choice
  echo
  echo "What do you want to do?"
  echo "  1) REVIEW  - copy the snapshot to a private folder to look at (safe)"
  echo "  2) TEST    - start a temporary copy to prove the backup works (safe)"
  echo "  3) OVERLAY - restore over the LIVE Store (network offline briefly)"
  echo
  read -r -p "Select mode [1]: " choice
  case "${choice:-1}" in
    1) MODE=review ;;
    2) MODE=test ;;
    3) MODE=overlay ;;
    *) die "Invalid mode: $choice" ;;
  esac
  log "Selected mode: ${MODE^^}"
}

# -----------------------------------------------------------------------------
# MODE 1: REVIEW
# -----------------------------------------------------------------------------
do_review() {
  local dst="$REVIEW_BASE/${SNAP##*/}_$RUN_TS" answer
  echo
  echo "REVIEW copies the snapshot to: $dst"
  echo "Nothing live is changed."
  read -r -p "Continue? [Y/N]: " answer
  [[ "$answer" == [Yy] ]] || die 'Review cancelled'
  mkdir -p -m 700 "$REVIEW_BASE"
  rsync -a "$SNAP/" "$dst/"
  chmod 700 "$dst"
  log "Review copy complete: $dst"
  log 'It contains security keys: keep it root-only and delete it when finished.'
  log "Matching controller NVM file: $SNAP_NVM"
}

# -----------------------------------------------------------------------------
# MODE 2: TEST
# -----------------------------------------------------------------------------
do_test() (
  local img work out answer i up=0 created=0

  cleanup_test() {
    local rc=$?
    trap - EXIT
    if (( created )); then
      docker rm -f "$TEST_CONTAINER" >/dev/null 2>&1 || { log "WARNING: remove manually: docker rm -f $TEST_CONTAINER"; rc=1; }
    fi
    if [[ -n "${work:-}" && -d "$work" ]]; then
      rm -rf -- "$work" || { log "WARNING: remove manually: $work"; rc=1; }
    fi
    log 'Test container and test copy removed'
    exit "$rc"
  }

  img=$(docker inspect -f '{{.Config.Image}}' "$C" 2>/dev/null) || die "Live container $C not found (TEST uses its image)"
  if docker ps -a --format '{{.Names}}' | grep -Fxq "$TEST_CONTAINER"; then
    die "A container named $TEST_CONTAINER already exists. Remove it first: docker rm -f $TEST_CONTAINER"
  fi

  echo
  echo "TEST starts a temporary copy on port $TEST_PORT. The live system is not touched."
  read -r -p "Continue? [Y/N]: " answer
  [[ "$answer" == [Yy] ]] || die 'Test cancelled'

  mkdir -p -m 700 "$TEST_BASE"
  work=$(mktemp -d "$TEST_BASE/test.XXXXXXXX")
  trap cleanup_test EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM

  rsync -a "$SNAP/store/" "$work/store/"
  log 'Private test copy made'

  # Clear the serial port in the COPY only. Prints SET/EMPTY, never the value.
  out=$(docker run --rm -v "$work/store:/s" --entrypoint node "$img" -e '
const fs=require("fs"),f="/s/settings.json",s=JSON.parse(fs.readFileSync(f));
console.log("serial port was:", s.zwave && s.zwave.port ? "SET" : "EMPTY");
s.zwave=s.zwave||{}; s.zwave.port=""; fs.writeFileSync(f, JSON.stringify(s,null,2));
console.log("serial port now:", JSON.parse(fs.readFileSync(f)).zwave.port===""?"EMPTY":"ERROR");') \
    || die 'Could not edit the test copy settings'
  printf '%s\n' "$out"
  grep -qx 'serial port now: EMPTY' <<< "$out" || die 'Serial port not cleared: test stopped for safety'

  docker run -d --name "$TEST_CONTAINER" -p "$TEST_PORT:8091" -e TZ="${TZ:-Europe/London}" \
    -v "$work/store:/usr/src/app/store" "$img" >/dev/null || die "Test container did not start (is port $TEST_PORT free?)"
  created=1
  for ((i = 0; i < 24; i++)); do
    if container_web_up "$TEST_CONTAINER"; then up=1; break; fi
    sleep 5
  done
  (( up )) || die 'Test web page did not answer within 2 minutes'

  cat <<EOF_TEST

=============================================================================
TEST COPY RUNNING  -  check it in your web browser
=============================================================================
Open:   http://<your NAS address>:$TEST_PORT
        Type http:// yourself. If the browser says the connection is not
        secure or offers HTTPS, continue to the HTTP site.

Check:
  [ ] You see a LOGIN screen and your CURRENT username and password work.
  [ ] Settings -> Z-Wave: Serial port is EMPTY (cleared on purpose).
  [ ] Settings -> Z-Wave: security keys are filled in and the first few
      characters match your live system.
  [ ] RF region, Home Assistant (WS server) and Backup settings match live.

Expected: no devices are listed. The test copy has no radio connected.
Do not change or save anything in the test copy.
=============================================================================

EOF_TEST
  read -r -p "Did every check match? Type Y or N (the test copy is then deleted): " answer
  if [[ "$answer" == [Yy] ]]; then
    log "RESTORE TEST PASSED for snapshot ${SNAP##*/} (backup date $SNAP_DAY)"
  else
    log "RESTORE TEST NOT CONFIRMED for snapshot ${SNAP##*/}: investigate before relying on it"
    exit 1
  fi
)

# -----------------------------------------------------------------------------
# MODE 3: OVERLAY
# -----------------------------------------------------------------------------
do_overlay() (
  local safety="$SAFETY_BASE/$RUN_TS/store" state mount_info diff f i answer
  local was_running=0 restart_required=0 safe_to_start=1 ready=0

  cleanup_overlay() {
    local rc=$?
    trap - EXIT
    if (( restart_required )); then
      if (( safe_to_start )); then
        docker start "$C" >/dev/null || { log 'FAIL: restart failed; check the container'; rc=1; }
      else
        log 'Container LEFT STOPPED: the live Store may be incomplete.'
        log "Recover by copying back from: $safety"
      fi
    fi
    exit "$rc"
  }

  [[ -d "$STORE" ]] || die "Live Store missing: $STORE"
  mount_info=$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/usr/src/app/store"}}{{.Source}}:{{.RW}}{{end}}{{end}}' "$C") \
    || die "Live container $C not found"
  [[ "$mount_info" == "$STORE:true" ]] || die "Unexpected Store mount: $mount_info"
  state=$(docker inspect -f '{{.State.Status}}' "$C")
  case "$state" in running|exited|created) ;; *) die "Unexpected container state: $state" ;; esac

  echo
  echo "============================================================================="
  echo "OVERLAY RESTORE - LIVE CHANGE"
  echo "============================================================================="
  echo "Snapshot   : $SNAP (backup date $SNAP_DAY)"
  echo "Live Store : $STORE"
  echo "Safety copy: $safety"
  echo
  echo "The Z-Wave network is OFFLINE while $C is stopped."
  echo "Live logs/ and sessions/ are kept. The controller NVM is NOT written."
  echo
  read -r -p "Type OVERLAY exactly to continue: " answer
  [[ "$answer" == OVERLAY ]] || die 'Overlay cancelled'

  [[ -f "$BACKUP_LOCK" && ! -L "$BACKUP_LOCK" ]] || die "Backup lock missing or unsafe: $BACKUP_LOCK"
  exec 8<"$BACKUP_LOCK"
  flock -n -x 8 || die 'The backup is running. Try again when it has finished.'
  log 'Backup lock held'

  trap cleanup_overlay EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  if [[ "$state" == running ]]; then
    was_running=1
    restart_required=1
    log "Stopping $C"
    docker stop -t 60 "$C" >/dev/null
  fi
  [[ $(docker inspect -f '{{.State.Running}}' "$C") == false ]] || die 'Container did not stop'

  mkdir -p -m 700 "$SAFETY_BASE" "$SAFETY_BASE/$RUN_TS"
  rsync -a "$STORE/" "$safety/"
  for f in settings.json users.json .session-secret; do
    [[ -s "$safety/$f" ]] || die "Safety copy incomplete: $f"
  done
  log "Safety copy made: $safety"

  safe_to_start=0
  # Checksums: never skip a file just because its size and time match.
  rsync -ac --delete --exclude='/logs/' --exclude='/sessions/' "$SNAP/store/" "$STORE/"
  diff=$(rsync -acni --delete --exclude='/logs/' --exclude='/sessions/' "$SNAP/store/" "$STORE/")
  [[ -z "$diff" ]] || die 'Restored Store differs from the snapshot'
  for f in settings.json users.json .session-secret; do
    [[ -s "$STORE/$f" ]] || die "Restored Store missing: $f"
  done
  safe_to_start=1
  log 'Store restored and checked (logs/ and sessions/ kept)'

  if (( was_running )); then
    docker start "$C" >/dev/null
    restart_required=0
    for ((i = 0; i < 60; i++)); do
      if container_healthy "$C"; then ready=1; break; fi
      sleep 5
    done
    (( ready )) || die 'Controller not healthy within 5 minutes: check the container and the radio'
    log 'Z-Wave JS UI is healthy. Check the Home ID, devices and Home Assistant.'
  else
    log 'Store restored. The container was stopped before and remains stopped.'
  fi
  log 'The controller NVM was NOT restored. If needed, restore it in Z-Wave JS UI'
  log "using: $SNAP_NVM"
)

# -----------------------------------------------------------------------------
# MAIN
# -----------------------------------------------------------------------------
log "Z-Wave JS UI restore starting | Revision: ${SCRIPT_REVISION:-UNKNOWN}"
[[ $(id -u) == 0 ]] || die 'Run as root'
for cmd in docker rsync flock stat mktemp find sort; do
  command -v "$cmd" >/dev/null || die "Missing command: $cmd"
done
exec 9>"$LOCK_FILE"
flock -n 9 || die 'Another restore is already running'

choose_snapshot
validate_snapshot "$SNAP"
log "Matching controller NVM file: $SNAP_NVM"
choose_mode
case "$MODE" in
  review)  do_review ;;
  test)    do_test ;;
  overlay) do_overlay ;;
esac
log 'Restore script finished'
