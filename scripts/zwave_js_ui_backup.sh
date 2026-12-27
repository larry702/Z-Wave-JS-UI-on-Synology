#!/bin/bash
# =============================================================================
# Synology Z-Wave JS UI — Office Recovery Snapshot
# Filename: zwave_js_ui_backup.sh
# Revision: R06
# Revision date: 24 December 2026
# Status: GitHub publication candidate — R05 executable logic retained
# =============================================================================
# SPDX-License-Identifier: MIT
# See repository LICENSE for licence terms.
#
# PURPOSE
#   Creates a verified recovery snapshot of the Office Z-Wave JS UI persistent
#   Store, including fresh controller NVM and application Store ZIP backups.
#   Synology Task Scheduler controls the nightly backup schedule.
#
# DESIGN BACKGROUND
#   The configured internal NVM schedule did not produce the expected backup
#   on 23 December. The cause remains unconfirmed. Manual and programmatic
#   backups succeeded. External scheduling provides a common operational
#   schedule and explicit success/failure reporting.
#
# BACKUP SEQUENCE
#   1) Check requirements, source paths and credential file permissions.
#   2) Acquire the exclusive lock; check container, mount and free space.
#   3) Run the JavaScript client (all action: Store ZIP followed by NVM).
#   4) Verify returned paths, freshness, sizes and ZIP integrity.
#   5) Stop the Office container and confirm it is stopped.
#   6) Copy the Store and compare the copy with the stopped source.
#   7) Restart the container and wait for controller readiness.
#   8) Publish the snapshot and atomically replace the current pointer.
#
# RESULTING STRUCTURE
#   /volume1/docker/monitoring/zwave-js-ui/recovery/
#     backup.lock
#     current                         (snapshot directory name, plain text)
#     snapshots/YYYYMMDDTHHMMSS/
#       store/                        (persistent Store copy)
#       backup-files.txt              (relative paths of fresh archives)
#       backup-result.json            (client response)
#       SUCCESS                       (local backup start date, YYYY-MM-DD)
#   Example snapshot name: 20261223T011500
#   Temporary .pending.* directories are not published recovery snapshots.
#
# LOG DIRECTORY STRUCTURE
#   START R03 — Automatic execution logging (manual and scheduled).
#     /volume1/docker/monitoring/zwave-js-ui/logs/
#     zwave_js_ui_backup_YYYY_MM_DD_HH_MM_SS.log
#   START R05 — Root-owned logs with explicit DSM administrators read ACL.
#   Directory grants traversal; files grant read access. No inherited ACL
#   is requested, so the execution lock remains root-only.
#   Authorised DSM administrators can review logs through File Station.
#   Output is also displayed in the SSH terminal.
#   STOP R05
#   Separate logging lock serializes invocations; backup lock remains unchanged.
#   START R04 — Self-identifying logs and final execution summary.
#   Log retention runs after successful or failed backup attempts.
#   R22 does not copy this log directory; central log preservation is deferred.
#   STOP R04
#   STOP R03
#
# CONCURRENCY / LOCKING
#   Uses a non-blocking exclusive flock on recovery/backup.lock.
#   Prevents overlapping manual and scheduled executions of this script.
#   R22 must acquire the same lock before reading/copying a snapshot.
#   R21 does not participate in this lock; avoid overlapping manual tests.
#   This lock does not prevent application UI operations or internal cron jobs.
#
# AUTHENTICATION
#   Credentials are read from:
#     /volume1/docker/monitoring/zwave-js-ui/.backup-credentials
#   Root-owned mode 600, regular file, two newline-terminated lines:
#     Line 1: Office Z-Wave JS UI username
#     Line 2: Office Z-Wave JS UI password
#   Keep outside the scripts directory because the central backup copies it.
#   Credentials are passed through environment variables to the client and
#   unset after use. Privileged processes can still inspect runtime secrets.
#   Provision the credential file separately before execution.
#
# BACKUP CONTENTS
#   Included: /volume1/docker/monitoring/zwave-js-ui/store, including settings,
#   users, session secret, node data and existing application backup archives.
#   Excluded: logs/ and sessions/ within the Store. Service-local execution
#   logs are separate and are not included in this snapshot.
#   The credential file is outside the Store and is not copied by this script.
#   Docker images, container definitions and other services are not copied.
#
# CONTAINER STOP / RESTART
#   Only zwave_js_ui is stopped. NVM extraction also interrupts Office radio
#   operation temporarily. House and Garage controllers are not targeted.
#   The stopped copy reduces inconsistency from concurrent application writes.
#   docker stop allows 60 seconds before Docker may force termination.
#   An exit trap attempts restart if a failure occurs after stop begins.
#   Power loss, SIGKILL or Docker failure can prevent recovery by the trap.
#
# BACKUP VALIDATION
#   Checks fresh archive paths, reported byte counts and non-empty files.
#   Office NVM size must equal the observed 40960 bytes; review after upgrades.
#   7z t checks Store ZIP integrity, not restore compatibility.
#   rsync checksum dry run compares the stopped Store and copied contents.
#   Required settings.json, users.json and .session-secret must be non-empty.
#   Controller health must return HTTP 200 and body Ok before publication.
#   These checks do not prove that a full recovery will succeed.
#
# FAILURE HANDLING
#   Nonzero exit on failure; previous current pointer remains unchanged until
#   successful publication. The exit trap removes the pending directory and
#   attempts restart when required. A failure after snapshot rename may leave
#   an unreferenced snapshot. A restart attempt is not proof of readiness.
#   Inspect logs and container status following any failure.
#   R05: If the required directory or new log ACL cannot be applied and
#   verified, execution exits nonzero before application backups or container
#   stop. The error is printed to stderr; a complete execution log may not
#   exist because logging initialization has not completed.
#
# R22 INTEGRATION (MANUALLY VERIFIED)
#   The 02:00 main Docker backup will consume the verified snapshot under the
#   shared lock, check the current pointer, SUCCESS date and required files,
#   and reject stale or incomplete snapshots. Manual R22 verification passed.
#   DS1813+ replication is planned for 02:30, subject to separate validation.
#
# RETENTION — START R02
#   Keep 45 successful published snapshots, 45 NVM archives, 45 Store ZIP
#   archives and 45 scheduler logs. Count-based, not guaranteed 45 days.
#   Prune recovery data only after publication, under the existing backup lock.
#   Execution logs are pruned separately under the execution lock (R04).
#   Preserve the current snapshot and the fresh archives from this run.
#   Unknown filenames, symlinks and incomplete snapshots are not removed.
#   Internal event backups can occur independently of this script.
#   Main Docker backup retention remains 45 runs.
# RETENTION — STOP R02
#
# SECURITY
#   START R05 — Execution log access policy.
#   R04 used root-only log permissions (directory 700, files 600), which
#   prevented the authorised DSM administrator from opening logs in File Station.
#   R05 grants explicit, non-inheriting Synology ACL entries to the DSM
#   administrators group: directory read/traversal and file read access.
#   The script does not grant additional everyone permissions or administrator
#   write access. Existing unrelated ACL entries are not removed by this script.
#   The execution lock remains outside the log-file ACL grant; no inherited
#   administrator entry is requested. Private files are created with umask 077.
#   Keep execution locks, backup credentials and recovery snapshots root-only.
#   Recovery snapshots contain controller NVM, security keys, session secrets
#   and private network information. Log access must not extend to these data.
#   Review Synology ACLs as well as Unix modes; Unix mode alone is not a full
#   description of effective access on DSM. Live Store and replicated recovery
#   data permissions require separate verification.
#   Never write passwords, encryption keys or authentication tokens to logs.
#   STOP R05
#   Recovery directories use mode 700. rsync -a preserves source modes but
#   does not explicitly preserve ACLs/xattrs.
#   Never publish actual backup payloads or credential files on GitHub.
#
# IMPORTANT SCOPE / LIMITATIONS
#   - Not a full disaster recovery or container/image restore solution.
#   - NVM and Store ZIP operations precede the stopped Store copy; avoid
#     inclusion, exclusion and configuration changes during the backup window.
#   - Disable internal scheduled Store/NVM backups only after controlled
#     replacement validation. Retain event-driven NVM backup if supported.
#     The tested installation disabled internal schedules after acceptance.
#   - The combined client all action and R01 hybrid execution passed on DSM.
#   - Authentication failed once during testing and succeeded on retry;
#     cause unknown. No automatic authentication retry is implemented.
#   - Actual restore and physical failure recovery remain untested.
#   - First unattended execution results are not recorded here.
#   - Paths, container name, health port and 40960-byte NVM size reflect
#     the tested installation; review before use on other systems.
#
# REQUIREMENTS
#   Root execution, Bash, Docker, rsync, flock, 7z, timeout, stat, df, du,
#   awk, mktemp, mv, synoacltool and standard shell utilities. synoacltool
#   is required to apply and verify the restricted DSM administrator log ACLs.
#   Requires compatible GNU-style options (including mv -T) and Bash mapfile; verify on Synology before use.
#   Tested client: /volume1/docker/scripts/zwave-backup.mjs (R01).
#   Repository client R02 is a documentation-only publication revision.
#   Container: zwave_js_ui; Z-Wave JS UI v11.28.1; Node.js v24.22.1.
#
# SYNOLOGY TASK SCHEDULER (CONFIGURED IN TESTED INSTALLATION)
#   Task: Z-Wave JS UI Backup - Office; account: root; daily 01:15 local time.
#   START R03 — Scheduler command (enable only after acceptance):
#     /bin/bash /volume1/docker/scripts/zwave_js_ui_backup.sh
#   STOP R03
#
# RECOVERY
#   Preserve the existing Store before any restore. Restore only with the
#   Office container stopped and compatible software/controller firmware.
#   NVM restoration is a separate controller operation, not a file copy.
#   A detailed, tested recovery procedure is pending. Do not restore as a
#   routine backup validation step on the production controller.
#
# VALIDATION HISTORY — 23 December 2026
#   T01 Node.js runtime compatibility                         PASS
#   T02 Controller health endpoint                           PASS
#   T03 JavaScript syntax                                    PASS
#   T04 Authenticated NVM backup                             PASS
#   T05 Persistent NVM file (40960 bytes)                     PASS
#   T06 Store ZIP backup (8690 bytes; authentication retry)   PASS
#   T07 Persistent Store archive existence                   PASS
#   T08 Container running, zero restarts, HTTP 200 / Ok       PASS
#   T09 Home Assistant physical controller LED OFF/ON         PASS
#   R01 hybrid backup and R22 independent verification also passed on DSM.
#   R04 controlled execution and persistent log verification passed.
#   R04 directory and file ACLs applied and verified using synoacltool: PASS.
#   Existing R04 log opened through File Station: PASS.
#   Execution lock remained root:root, mode 600: PASS.
#   R05 controlled execution: PASS (19 seconds; all exit codes zero).
#   Automatic administrator log ACL and File Station access: PASS.
#   Recovery directories mode 700; credential and lock files mode 600: PASS.
#   Isolated retention test: PASS (50 to 45 in each of four categories).
#   Scheduled task configured; internal Store/NVM schedules disabled.
#   First unattended cycle, replication and actual restore not verified here.
#   Physical failure recovery remains untested.
#
# REVISION HISTORY
#   R01 - Initial hybrid recovery snapshot controller; documentation expanded
#         before acceptance. Credential path moved outside backed-up scripts.
#         Use DSM host 7z for ZIP integrity testing (unzip unavailable).
#   R02 - Add count-based retention for snapshots, archives and scheduler logs.
#   R03 - Automatic logging in service-local logs directory; preserve exit status.
#   R04 - Gickup-style revision header, final summary and failed-run log retention.
#   R05 - Correct R04 File Station access restriction using explicit DSM
#         administrator read ACLs for execution logs; document security policy,
#         ACL dependency, failure handling and manual validation.
#   R06 - Publication documentation, MIT licence reference, validation
#         history and deployment limitations; executable logic unchanged.
# =============================================================================
# Shell safety and private file creation.
set -Eeuo pipefail
umask 077

# Configuration paths and container identity.
C=zwave_js_ui
BASE=/volume1/docker/monitoring/zwave-js-ui
SRC="$BASE/store"
DEST="$BASE/recovery"
CLIENT=/volume1/docker/scripts/zwave-backup.mjs
CREDS="$BASE/.backup-credentials"

# START R02 — Common retention standard.
KEEP_RUNS=45
LOG_DIR="$BASE/logs"
# STOP R02

log() { printf '%s %s\n' "$(date '+%F %T')" "$*"; }

# START R02 — Retention helpers.
# Timestamp filenames sort chronologically in the C locale.
# Protected entries count toward the limit; unknown entries are untouched.
prune_backups() {
  local dir=$1 kind=$2 protected=$3 path name count=0 j
  local LC_ALL=C
  local -a entries=()

  [[ -d "$dir" && ! -L "$dir" ]] || return 1

  for path in "$dir"/*; do
    [[ ! -L "$path" ]] || continue
    name=${path##*/}

    case "$kind" in
      snapshot)
        [[ -d "$path" && "$name" =~ ^[0-9]{8}T[0-9]{6}$ && -f "$path/SUCCESS" ]] || continue ;;
      nvm)
        [[ -f "$path" && "$name" =~ ^NVM_[0-9]{14}\.bin$ ]] || continue ;;
      store)
        [[ -f "$path" && "$name" =~ ^store-backup_[0-9]{14}\.zip$ ]] || continue ;;
      log)
        [[ -f "$path" && "$name" =~ ^zwave_js_ui_backup_[0-9]{4}_[0-9]{2}_[0-9]{2}_[0-9]{2}_[0-9]{2}_[0-9]{2}\.log$ ]] || continue ;;
      *) return 1 ;;
    esac

    entries+=("$path")
  done

  # Keep the protected current entry even if its timestamp is not newest.
  for path in "${entries[@]}"; do
    if [[ ${path##*/} == "$protected" ]]; then count=1; break; fi
  done

  for ((j=${#entries[@]}-1; j>=0; j--)); do
    path=${entries[j]}
    [[ ${path##*/} != "$protected" ]] || continue

    if (( count < KEEP_RUNS )); then
      count=$((count + 1))
      continue
    fi

    if [[ "$kind" == snapshot ]]; then
      rm -rf -- "$path" || return 1
    else
      rm -f -- "$path" || return 1
    fi
    log "Retention: removed $kind ${path##*/}"
  done

  log "Retention: $kind retained $count (limit $KEEP_RUNS)"
}
# STOP R02

# START R03 — Private execution log and serialized logging lifecycle.
[[ $(id -u) == 0 ]] || { echo 'FAIL: Run as root' >&2; exit 1; }
for cmd in tee flock stat date sed head synoacltool; do
  command -v "$cmd" >/dev/null || { echo "FAIL: Missing command: $cmd" >&2; exit 1; }
done
[[ ! -L "$LOG_DIR" ]] || { echo 'FAIL: Unsafe log directory' >&2; exit 1; }
mkdir -p "$LOG_DIR"
[[ $(stat -c '%u' "$LOG_DIR") == 0 ]] || { echo 'FAIL: Log directory not root-owned' >&2; exit 1; }
# START R05 — Preserve the tested ACL on existing directories; initialize
# a new Linux-mode directory privately before granting administrator access.
ensure_log_acl() {
  local path="$1" rights="$2" acl entry
  entry="group:administrators:allow:${rights}:----"
  acl=$(synoacltool -get "$path" 2>&1) || true
  if [[ "$acl" != *"$entry"* ]]; then
    synoacltool -add "$path" "$entry" >/dev/null || return 1
  fi
  acl=$(synoacltool -get "$path") || return 1
  [[ "$acl" == *"$entry"* ]]
}
ensure_log_acl "$LOG_DIR" 'r-x---a-R-c--' || {
  echo 'FAIL: Unable to configure administrator log directory ACL' >&2
  exit 1
}
# STOP R05
exec 8>"$LOG_DIR/.execution.lock"
flock -x 8
LOG_FILE="$LOG_DIR/zwave_js_ui_backup_$(date +%Y_%m_%d_%H_%M_%S).log"
# Avoid overwriting an existing log, even on a timestamp collision.
while [[ -e "$LOG_FILE" || -L "$LOG_FILE" ]]; do
  sleep 1
  LOG_FILE="$LOG_DIR/zwave_js_ui_backup_$(date +%Y_%m_%d_%H_%M_%S).log"
done
(set -o noclobber; : > "$LOG_FILE")
chmod 600 "$LOG_FILE"
# START R05 — Apply the tested non-inheriting ACL to each new log.
ensure_log_acl "$LOG_FILE" 'r-----a-R-c--' || {
  echo 'FAIL: Unable to configure administrator execution log ACL' >&2
  exit 1
}
# STOP R05

# START R04 — Read revision metadata from the running script header.
SCRIPT_NAME="${0##*/}"
SCRIPT_REVISION=$(sed -n 's/^# Revision: //p' "$0" | head -n 1)
SCRIPT_REVISION_DATE=$(sed -n 's/^# Revision date: //p' "$0" | head -n 1)
SCRIPT_REVISION="${SCRIPT_REVISION:-UNKNOWN}"
SCRIPT_REVISION_DATE="${SCRIPT_REVISION_DATE:-UNKNOWN}"
EXECUTION_START=$(date +%s)
{
  echo "=== OFFICE Z-WAVE JS UI BACKUP ==="
  echo "Script: $SCRIPT_NAME"
  echo "Revision: $SCRIPT_REVISION"
  echo "Revision date: $SCRIPT_REVISION_DATE"
  echo "Execution started: $(date '+%Y-%m-%d %H:%M:%S %Z')"
  echo
} | tee -a "$LOG_FILE"
# STOP R04

# Run backup in a subshell so its EXIT trap completes before tee closes.
# Capture both exit statuses; never report success if logging failed.
set +e
(
set -Eeuo pipefail
# STOP R03

# Runtime state.
STAGE=''
RESTART=0

# Logging and failure helpers.
fail() { log "FAIL: $*" >&2; exit 1; }



# Exit cleanup and restart protection.
cleanup() {
  local rc=$?
  trap - EXIT

  if (( RESTART )); then
    log 'Attempting recovery restart'
    docker start "$C" >/dev/null || rc=1
  fi

  if [[ -n "$STAGE" && -d "$STAGE" ]]; then rm -rf -- "$STAGE" || rc=1; fi

  if (( rc != 0 )); then log 'FAIL: backup or retention incomplete; inspect container and logs' >&2; fi

  exit "$rc"
}

# Register cleanup and signal handlers.
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# Preflight requirements.
[[ $(id -u) == 0 ]] || fail 'Run as root'
for cmd in docker rsync flock 7z timeout stat df du awk mktemp mv; do
  command -v "$cmd" >/dev/null || fail "Missing command: $cmd"
done

# Validate source and credential paths.
[[ -r "$CLIENT" && -d "$SRC" ]] || fail 'Client or Store missing'
[[ -f "$CREDS" && ! -L "$CREDS" ]] || fail 'Credential file missing or unsafe'
[[ $(stat -c '%u:%a' "$CREDS") == 0:600 ]] || fail 'Credential file must be root-owned mode 600'

# Prepare recovery directories and acquire lock.
mkdir -p "$DEST/snapshots"
chmod 700 "$DEST" "$DEST/snapshots"
exec 9>"$DEST/backup.lock"
flock -n 9 || fail 'Another backup holds the lock'

# Verify container state and Store mount.
[[ $(docker inspect -f '{{.State.Running}}' "$C") == true ]] || fail 'Container not running'
[[ $(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/usr/src/app/store"}}{{.Source}}{{end}}{{end}}' "$C") == "$SRC" ]] || fail 'Unexpected Store mount'

# Check available storage.
need=$(du -sk "$SRC" | awk '{print $1}')
free=$(df -Pk "$DEST" | awk 'END {print $4}')
(( free > need * 2 + 102400 )) || fail 'Insufficient free space'

# Load runtime credentials.
{ IFS= read -r ZUI_USER; IFS= read -r ZUI_PASS; } < "$CREDS"
[[ -n "$ZUI_USER" && -n "$ZUI_PASS" ]] || fail 'Empty credentials'
export ZUI_USER ZUI_PASS

# Prepare snapshot identity and staging directory.
STAMP=$(date '+%Y%m%dT%H%M%S')
START_EPOCH=$(date +%s)
DAY=$(date '+%F')
STAGE=$(mktemp -d "$DEST/.pending.XXXXXXXX")

# Create fresh application backups.
log 'Creating application backups'
# One authentication for both operations; bounded execution time.
RESULT=$(timeout 1500 docker exec -i -e ZUI_USER -e ZUI_PASS -e ZUI_ACTION=all "$C" node --input-type=module - < "$CLIENT")

unset ZUI_USER ZUI_PASS
# Validate response, exact expected paths, byte counts and freshness inside container.
printf '%s\n' "$RESULT" | docker exec -i -e START_EPOCH="$START_EPOCH" "$C" node -e '
const fs=require("node:fs"); const r=JSON.parse(fs.readFileSync(0,"utf8"));
if(r.ok!==true) process.exit(1);
for(const [key,pattern] of [["nvm",/^\/usr\/src\/app\/store\/backups\/nvm\/NVM_\d{14}\.bin$/],["store",/^\/usr\/src\/app\/store\/backups\/store\/store-backup_\d{14}\.zip$/]]) {
 const b=r[key]; if(!b || !pattern.test(b.file)) process.exit(1);
 const s=fs.statSync(b.file); if(!s.isFile() || s.size!==b.bytes || s.size<=0 || s.mtimeMs/1000<Number(process.env.START_EPOCH)) process.exit(1);
 console.log(b.file.replace("/usr/src/app/store/",""));
}' > "$STAGE/backup-files.txt"

# Verify backup files and archive integrity.
mapfile -t FILES < "$STAGE/backup-files.txt"
[[ ${#FILES[@]} == 2 ]] || fail 'Invalid backup manifest'
[[ $(stat -c %s "$SRC/${FILES[0]}") == 40960 ]] || fail 'Unexpected Office NVM size'
7z t "$SRC/${FILES[1]}" >/dev/null || fail 'Store ZIP integrity check failed'

# Stop container for consistent copy.
log 'Stopping Office container for consistent snapshot'
RESTART=1
docker stop -t 60 "$C" >/dev/null
[[ $(docker inspect -f '{{.State.Running}}' "$C") == false ]] || fail 'Container did not stop'

# Copy persistent Store.
mkdir "$STAGE/store"
rsync -a --exclude='/logs/' --exclude='/sessions/' "$SRC/" "$STAGE/store/"
# Check file contents and metadata against the stopped source.
DIFF=$(rsync -acni --delete --exclude='/logs/' --exclude='/sessions/' "$SRC/" "$STAGE/store/")
[[ -z "$DIFF" ]] || fail 'Snapshot differs from stopped source'

# Verify required recovery files.
for f in settings.json users.json .session-secret "${FILES[@]}"; do
  [[ -s "$STAGE/store/$f" ]] || fail "Missing snapshot file: $f"
done

# Restart container and verify readiness.
log 'Restarting Office container'
docker start "$C" >/dev/null
# The tested ready action also authenticates; health-only check avoids extra login.
ready=0
for ((i=0;i<60;i++)); do
  if docker exec "$C" node -e 'fetch("http://127.0.0.1:8091/health/zwave",{headers:{Accept:"text/plain"},signal:AbortSignal.timeout(5000)}).then(async r=>{if(r.status!==200||(await r.text()).trim()!=="Ok")process.exitCode=1}).catch(()=>process.exitCode=1)' >/dev/null 2>&1; then ready=1; break; fi
  sleep 5
done

(( ready )) || fail 'Controller did not become ready'
RESTART=0
printf '%s\n' "$DAY" > "$STAGE/SUCCESS"
printf '%s\n' "$RESULT" > "$STAGE/backup-result.json"

# Publish verified snapshot.
FINAL="$DEST/snapshots/$STAMP"
[[ ! -e "$FINAL" ]] || fail 'Snapshot name collision'
mv -T "$STAGE" "$FINAL"

# Runtime state.
STAGE=''
# Atomic pointer file (not a symlink); consumer reads under shared lock.
printf '%s\n' "$STAMP" > "$DEST/.current.tmp"
mv -fT "$DEST/.current.tmp" "$DEST/current"

# START R02 — Prune only after the new snapshot is safely published.
# A cleanup failure is reported separately; the published snapshot remains valid.
retention_ok=1
prune_backups "$DEST/snapshots" snapshot "$STAMP" || retention_ok=0
prune_backups "$SRC/backups/nvm" nvm "${FILES[0]##*/}" || retention_ok=0
prune_backups "$SRC/backups/store" store "${FILES[1]##*/}" || retention_ok=0

if (( ! retention_ok )); then
  log "FAIL: retention incomplete; published snapshot remains valid: $FINAL" >&2
  exit 1
fi
# STOP R02

log "SUCCESS: $FINAL"

# START R03 — Finish logging and propagate backup or logging failure.
) 2>&1 | tee -a "$LOG_FILE"
RESULT_CODES=("${PIPESTATUS[@]}")
# STOP R03

# START R04 — Retain execution logs even when the backup fails.
# The outer execution lock remains held until the final summary is written.
prune_backups "$LOG_DIR" log "${LOG_FILE##*/}" 2>&1 | tee -a "$LOG_FILE"
LOG_RETENTION_CODES=("${PIPESTATUS[@]}")
BACKUP_STATUS=${RESULT_CODES[0]}
LOG_STATUS=${RESULT_CODES[1]}
LOG_RETENTION_STATUS=${LOG_RETENTION_CODES[0]}
if (( LOG_RETENTION_CODES[1] != 0 )); then LOG_STATUS=1; fi
OVERALL_STATUS=$BACKUP_STATUS
if (( OVERALL_STATUS == 0 && (LOG_STATUS != 0 || LOG_RETENTION_STATUS != 0) )); then
  OVERALL_STATUS=1
fi
OVERALL_RESULT=SUCCESS
if (( OVERALL_STATUS != 0 )); then OVERALL_RESULT=FAILED; fi

{
  echo
  echo "=== SCHEDULED TASK SUMMARY ==="
  echo "Script revision: $SCRIPT_REVISION"
  echo "Execution finished: $(date '+%Y-%m-%d %H:%M:%S %Z')"
  echo "Execution duration: $(( $(date +%s) - EXECUTION_START )) seconds"
  echo "Backup and recovery retention exit code: $BACKUP_STATUS"
  echo "Log retention exit code: $LOG_RETENTION_STATUS"
  echo "Log write exit code: $LOG_STATUS"
  echo "Maximum retained copies: $KEEP_RUNS"
  echo "Overall result: $OVERALL_RESULT"
} | tee -a "$LOG_FILE"
SUMMARY_STATUS=$?
if (( SUMMARY_STATUS != 0 )); then
  echo 'FAIL: Execution summary write failed' >&2
  if (( OVERALL_STATUS == 0 )); then OVERALL_STATUS=1; fi
fi
exit "$OVERALL_STATUS"
# STOP R04

