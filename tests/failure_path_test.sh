#!/bin/bash
# =============================================================================
# ISOLATED FAILURE-PATH TEST — Z-WAVE JS UI HYBRID BACKUP
# Revision: R01
# Revision date: 24 December 2026
# SPDX-License-Identifier: MIT
# =============================================================================
# Run: bash tests/failure_path_test.sh [path-to-hybrid-script]
# Uses a temporary copy of R06 with redirected paths and simulated commands.
# Never runs real Docker, rsync or Synology ACL commands. No root required.
# Tests application failure (17) and Store copy failure (23).
# Does not validate actual controller recovery, ACLs or archive contents.
# Requires Bash and GNU/Linux core utilities, flock and awk.
# =============================================================================
set -euo pipefail
umask 077
SOURCE=${1:-$(dirname "$0")/../scripts/zwave_js_ui_backup.sh}
[[ -f "$SOURCE" ]] || { echo 'Missing hybrid script' >&2; exit 1; }
ROOT=$(mktemp -d)
trap 'rm -rf -- "$ROOT"' EXIT
export ROOT
mkdir "$ROOT/bin"
# Redirect only the known configuration assignments; reject unexpected source.
awk '
  /^BASE=\/volume1\/docker\/monitoring\/zwave-js-ui$/ {print "BASE=\"$ROOT/base\""; b++; next}
  /^CLIENT=\/volume1\/docker\/scripts\/zwave-backup.mjs$/ {print "CLIENT=\"$ROOT/client\""; c++; next}
  {print}
  END {if(b!=1 || c!=1) exit 1}
' "$SOURCE" > "$ROOT/subject.sh"
# Simulate platform-specific commands and record lifecycle operations.
cat > "$ROOT/bin/mock" <<'MOCK'
#!/bin/bash
set -eu
case ${0##*/} in
  id) echo 0 ;;
  stat)
    case "$2" in
      %u) echo 0 ;;
      %u:%a) echo 0:600 ;;
      *) exec /usr/bin/stat "$@" ;;
    esac ;;
  synoacltool)
    if [[ $1 == -get ]]; then
      printf '%s\n' 'group:administrators:allow:r-x---a-R-c--:----' 'group:administrators:allow:r-----a-R-c--:----'
    fi ;;
  df) printf 'Filesystem 1024-blocks Used Available Capacity Mounted\nmock 999999999 1 999999998 1%% /\n' ;;
  7z) exit 0 ;;
  docker)
    printf '%s\n' "$1" >> "$ROOT/trace"
    case $1 in
      inspect)
        if [[ $3 == *State.Running* ]]; then cat "$ROOT/state"; else echo "$ROOT/base/store"; fi ;;
      exec)
        if [[ $* == *ZUI_ACTION=all* ]]; then
          cat >/dev/null
          [[ $CASE != application ]] || exit 17
          echo '{}'
        else
          cat >/dev/null
          printf '%s\n' backups/nvm/NVM_20261224000000.bin backups/store/store-backup_20261224000000.zip
        fi ;;
      stop) echo false > "$ROOT/state" ;;
      start) echo true > "$ROOT/state" ;;
      *) exit 99 ;;
    esac ;;
  rsync) echo rsync >> "$ROOT/trace"; exit 23 ;;
  *) exit 99 ;;
esac
MOCK
chmod +x "$ROOT/bin/mock"
for cmd in id stat synoacltool df 7z docker rsync; do
  ln -s mock "$ROOT/bin/$cmd"
done
export PATH="$ROOT/bin:$PATH"
for CASE in application copy; do
  export CASE
  rm -rf -- "$ROOT/base"
  mkdir -p "$ROOT/base/store/backups/"{nvm,store} "$ROOT/base/recovery/snapshots/20261223T010000"
  printf 'dummy\ndummy\n' > "$ROOT/base/.backup-credentials"
  touch "$ROOT/client"
  truncate -s 40960 "$ROOT/base/store/backups/nvm/NVM_20261224000000.bin"
  echo dummy > "$ROOT/base/store/backups/store/store-backup_20261224000000.zip"
  echo 20261223T010000 > "$ROOT/base/recovery/current"
  echo preserved > "$ROOT/base/recovery/snapshots/20261223T010000/SUCCESS"
  echo true > "$ROOT/state"
  : > "$ROOT/trace"
  expected=17
  [[ $CASE != copy ]] || expected=23
  rc=0
  bash "$ROOT/subject.sh" > "$ROOT/output" 2>&1 || rc=$?
  if [[ $rc != "$expected" ]]; then cat "$ROOT/output"; echo "FAIL: $CASE exit $rc expected $expected"; exit 1; fi
  [[ $(cat "$ROOT/base/recovery/current") == 20261223T010000 ]]
  [[ $(cat "$ROOT/base/recovery/snapshots/20261223T010000/SUCCESS") == preserved ]]
  [[ $(find "$ROOT/base/recovery/snapshots" -mindepth 1 -maxdepth 1 | wc -l) == 1 ]]
  [[ -z $(find "$ROOT/base/recovery" -maxdepth 1 -name '.pending.*' -print) ]]
  [[ $(cat "$ROOT/state") == true ]]
  grep -q 'Overall result: FAILED' "$ROOT/base/logs/"*.log
  if [[ $CASE == copy ]]; then
    grep -qx stop "$ROOT/trace"
    grep -qx rsync "$ROOT/trace"
    grep -qx start "$ROOT/trace"
    grep -q 'Attempting recovery restart' "$ROOT/base/logs/"*.log
  else
    ! grep -Eq '^(stop|start|rsync)$' "$ROOT/trace" || exit 1
  fi
  echo "PASS: $CASE failure (exit $rc), snapshot preserved, staging cleaned, failure logged"
done
echo 'PASS: both isolated failure scenarios'
