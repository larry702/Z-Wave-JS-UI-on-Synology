#!/bin/bash
# =============================================================================
# Z-WAVE JS UI — ISOLATED RESTORE SCRIPT TEST
# Revision: R01
# Revision date: 27 December 2026
# SPDX-License-Identifier: MIT
# =============================================================================
# PURPOSE
#   Exercise zwave_js_ui_restore.sh in all three modes with synthetic data.
#   Docker, id and sleep are simulated. Never touches real containers,
#   Stores, snapshots or Synology paths. No root required.
# USAGE
#   bash tests/restore_test.sh scripts/zwave_js_ui_restore.sh
#   Requires Bash, rsync, flock, python3 and GNU core utilities.
# LIMITS
#   Proves the script's logic and safety checks, not a real restore on DSM.
# =============================================================================
set -uo pipefail
SOURCE=${1:-scripts/zwave_js_ui_restore.sh}
[[ -f "$SOURCE" ]] || { echo 'FAIL: restore script missing' >&2; exit 1; }
SOURCE=$(cd "$(dirname "$SOURCE")" && pwd)/$(basename "$SOURCE")
pass=0; failed=0
ok()  { echo "PASS: $*"; pass=$((pass + 1)); }
bad() { echo "FAIL: $*"; failed=$((failed + 1)); [[ -f "$ROOT/out.txt" ]] && tail -6 "$ROOT/out.txt" | sed 's/^/      /'; }

setup() {
  [[ -n "${ROOT:-}" && -d "$ROOT" ]] && rm -rf -- "$ROOT"
  ROOT=$(mktemp -d); export ROOT
  B="$ROOT/base"
  mkdir -p "$ROOT/bin" "$B/store/logs" "$B/store/sessions" "$B/recovery/snapshots"
  echo live-settings > "$B/store/settings.json"; echo u > "$B/store/users.json"; echo s > "$B/store/.session-secret"
  echo keep > "$B/store/logs/app.log"; echo keep > "$B/store/sessions/s1"; echo stale > "$B/store/only-live.json"
  : > "$B/recovery/backup.lock"
  make_snapshot 20261226T011500 2026-12-26 old-settings
  make_snapshot 20261227T011500 2026-12-27 snap-settings
  mkdir -p "$B/recovery/snapshots/.pending.abc"            # unpublished: must be ignored
  mkdir -p "$B/recovery/snapshots/20261227T020000"          # no SUCCESS: must be ignored
  echo running > "$ROOT/state"; : > "$ROOT/docker.log"; echo 0 > "$ROOT/uid"

  cat > "$ROOT/bin/docker" <<'MOCK'
#!/bin/bash
echo "$*" >> "$ROOT/docker.log"
case "$1" in
  inspect)
    case "$3" in
      *Config.Image*) echo 'zwavejs/zwave-js-ui@sha256:test' ;;
      *Mounts*)       echo "$ROOT/base/store:true" ;;
      *State.Status*) cat "$ROOT/state" ;;
      *State.Running*) [[ $(cat "$ROOT/state") == running ]] && echo true || echo false ;;
    esac ;;
  stop)  echo exited > "$ROOT/state" ;;
  start) echo running > "$ROOT/state" ;;
  ps)    [[ -f "$ROOT/test-container" ]] && echo zwave_js_ui_restore_test; echo zwave_js_ui ;;
  rm)    rm -f "$ROOT/test-container" ;;
  exec)
    if [[ "$2" == zwave_js_ui_restore_test ]]; then [[ -f "$ROOT/web-down" ]] && exit 1; exit 0; fi
    [[ -f "$ROOT/unhealthy" ]] && exit 1; exit 0 ;;
  run)
    if [[ "$2" == --rm ]]; then
      vol=$(sed -n 's/.*-v \([^ ]*\):\/s .*/\1/p' <<< "$*")
      [[ -f "$ROOT/clear-fails" ]] && { echo 'serial port was: SET'; echo 'serial port now: ERROR'; exit 0; }
      python3 - "$vol/settings.json" <<'PY'
import json,sys
p=sys.argv[1]
try: s=json.load(open(p))
except Exception: s={}
print("serial port was:", "SET" if s.get("zwave",{}).get("port") else "EMPTY")
s.setdefault("zwave",{})["port"]=""
json.dump(s,open(p,"w"))
print("serial port now:", "EMPTY" if json.load(open(p))["zwave"]["port"]=="" else "ERROR")
PY
      echo "$vol" > "$ROOT/test-copy-path"
    else
      [[ -f "$ROOT/port-busy" ]] && exit 125
      touch "$ROOT/test-container"
    fi ;;
esac
MOCK
  printf '#!/bin/bash\ncat "$ROOT/uid"\n' > "$ROOT/bin/id"
  printf '#!/bin/bash\nexit 0\n' > "$ROOT/bin/sleep"
  chmod +x "$ROOT/bin/"*
  awk -v base="$B" -v lock="$ROOT/restore.lock" '
    /^BASE=\/volume1\/docker\/monitoring\/zwave-js-ui / {print "BASE=" base; b++; next}
    /^LOCK_FILE=\/tmp\/zwave_js_ui_restore.lock$/      {print "LOCK_FILE=" lock; l++; next}
    {print}
    END {if (b != 1 || l != 1) exit 1}
  ' "$SOURCE" > "$ROOT/subject.sh" || { echo 'FAIL: could not redirect paths' >&2; exit 1; }
}

make_snapshot() {   # name date settings-content
  local s="$B/recovery/snapshots/$1"
  mkdir -p "$s/store/backups/nvm" "$s/store/backups/store"
  printf '{"zwave":{"port":"esphome://10.0.0.1:6053/?key=SECRET"},"tag":"%s"}' "$3" > "$s/store/settings.json"
  echo u2 > "$s/store/users.json"; echo s2 > "$s/store/.session-secret"; echo cache > "$s/store/f8989176.jsonl"
  head -c 40960 /dev/zero > "$s/store/backups/nvm/NVM_${1:0:8}011500.bin"
  echo zip > "$s/store/backups/store/store-backup_${1:0:8}011500.zip"
  printf 'backups/nvm/NVM_%s011500.bin\nbackups/store/store-backup_%s011500.zip\n' "${1:0:8}" "${1:0:8}" > "$s/backup-files.txt"
  echo '{}' > "$s/backup-result.json"; echo "$2" > "$s/SUCCESS"
}

run() { PATH="$ROOT/bin:$PATH" bash "$ROOT/subject.sh" > "$ROOT/out.txt" 2>&1 <<< "$1"; echo $?; }
live() { cat "$B/store/settings.json"; }
no_test_leftovers() { [[ ! -f "$ROOT/test-container" ]] && [[ -z "$(ls -A "$B/restore-test" 2>/dev/null)" ]]; }

# 1 REVIEW (all defaults)
setup; rc=$(run $'\n\n\nY')
r=$(ls -d "$B"/restore-review/20261227T011500_* 2>/dev/null)
[[ $rc == 0 && -s "$r/store/settings.json" && $(stat -c %a "$r") == 700 && $(live) == live-settings && ! -s "$ROOT/docker.log" ]] \
  && ok 'review: newest snapshot copied root-only, live and Docker untouched' || bad "review rc=$rc"
grep -q '1) 20261227T011500' "$ROOT/out.txt" && ! grep -q 'pending\|20261227T020000' "$ROOT/out.txt" \
  && ok 'listing: newest first; unpublished and incomplete snapshots hidden' || bad 'listing'

# 2 REVIEW of an older snapshot, then cancelled review
setup; rc=$(run $'\n2\n1\nY'); [[ $rc == 0 && -d $(ls -d "$B"/restore-review/20261226T011500_* 2>/dev/null) ]] && ok 'review: older snapshot selectable' || bad "older rc=$rc"
setup; rc=$(run $'\n\n1\nN'); [[ $rc != 0 && ! -d "$B/restore-review" ]] && ok 'review: N cancels with nothing copied' || bad "cancel rc=$rc"

# 3 TEST passes
setup; rc=$(run $'\n\n2\nY\nY')
copy=$(cat "$ROOT/test-copy-path" 2>/dev/null)
[[ $rc == 0 ]] && grep -q 'RESTORE TEST PASSED' "$ROOT/out.txt" && no_test_leftovers && [[ -n "$copy" && ! -e "$copy" && $(live) == live-settings && $(cat "$ROOT/state") == running ]] \
  && ok 'test: passes, then removes container and copy; live untouched' || bad "test pass rc=$rc"
grep -q 'serial port now: EMPTY' "$ROOT/out.txt" && ! grep -q SECRET "$ROOT/out.txt" \
  && ok 'test: serial port cleared in copy; key never printed' || bad 'serial/key'
grep -q -- '-p 8093:8091' "$ROOT/docker.log" && ! grep -q 'stop\|start' "$ROOT/docker.log" \
  && ok 'test: port 8093 used; live container never stopped' || bad 'port/live'

# 4 TEST not confirmed by user
setup; rc=$(run $'\n\n2\nY\nN')
[[ $rc != 0 ]] && grep -q 'NOT CONFIRMED' "$ROOT/out.txt" && no_test_leftovers && ok 'test: N reported as not confirmed; cleaned up' || bad "test N rc=$rc"

# 5 TEST safety stops
setup; touch "$ROOT/clear-fails"; rc=$(run $'\n\n2\nY\nY')
[[ $rc != 0 ]] && grep -q 'stopped for safety' "$ROOT/out.txt" && ! grep -q -- '-p 8093' "$ROOT/docker.log" && no_test_leftovers \
  && ok 'test: refuses to start if serial port not cleared' || bad "clear-fails rc=$rc"
setup; touch "$ROOT/web-down"; rc=$(run $'\n\n2\nY\nY')
[[ $rc != 0 ]] && grep -q 'did not answer' "$ROOT/out.txt" && no_test_leftovers && ok 'test: web page never up -> failure, cleaned up' || bad "web-down rc=$rc"
setup; touch "$ROOT/port-busy"; rc=$(run $'\n\n2\nY\nY')
[[ $rc != 0 ]] && grep -q 'port 8093 free' "$ROOT/out.txt" && no_test_leftovers && ok 'test: busy port reported, cleaned up' || bad "port-busy rc=$rc"
setup; touch "$ROOT/test-container"; rc=$(run $'\n\n2\nY\nY')
[[ $rc != 0 && -f "$ROOT/test-container" ]] && grep -q 'already exists' "$ROOT/out.txt" && ok 'test: existing test container is not overwritten' || bad "exists rc=$rc"

# 6 OVERLAY succeeds
setup; rc=$(run $'\n\n3\nOVERLAY')
L="$B/store"
[[ $rc == 0 && $(live) == *snap-settings* && -f "$L/f8989176.jsonl" && ! -e "$L/only-live.json" && $(cat "$L/logs/app.log") == keep && -f "$L/sessions/s1" && $(cat "$ROOT/state") == running ]] \
  && ok 'overlay: Store restored, stale files removed, logs/sessions kept, restarted' || bad "overlay rc=$rc"
sf=$(ls -d "$B"/restore-safety/*/store 2>/dev/null)
[[ $(cat "$sf/settings.json" 2>/dev/null) == live-settings && $(stat -c %a "$B/restore-safety") == 700 ]] && ok 'overlay: root-only safety copy of previous Store' || bad 'safety copy'
grep -q 'NVM was NOT restored' "$ROOT/out.txt" && ok 'overlay: NVM-not-restored notice' || bad 'NVM notice'

# 7 OVERLAY refusals and failures
setup; ( flock -x 7; sleep 3 ) 7<"$B/recovery/backup.lock" & sleep 0.3
rc=$(run $'\n\n3\nOVERLAY'); wait
[[ $rc != 0 && $(live) == live-settings && $(cat "$ROOT/state") == running ]] && grep -q 'backup is running' "$ROOT/out.txt" \
  && ok 'overlay: refused while backup holds lock; nothing stopped' || bad "lock rc=$rc"
setup; rc=$(run $'\n\n3\noverlay')
[[ $rc != 0 && $(live) == live-settings && $(cat "$ROOT/state") == running ]] && ok 'overlay: wrong confirmation cancels' || bad "confirm rc=$rc"
setup; touch "$ROOT/unhealthy"; rc=$(run $'\n\n3\nOVERLAY')
[[ $rc != 0 ]] && grep -q 'not healthy' "$ROOT/out.txt" && ok 'overlay: unhealthy controller reported' || bad "unhealthy rc=$rc"
setup; echo exited > "$ROOT/state"; rc=$(run $'\n\n3\nOVERLAY')
[[ $rc == 0 && $(cat "$ROOT/state") == exited && $(live) == *snap-settings* ]] && ok 'overlay: stopped container restored and left stopped' || bad "stopped rc=$rc"

# 8 Snapshot validation and source choices
setup; truncate -s 100 "$B"/recovery/snapshots/20261227T011500/store/backups/nvm/*.bin; rc=$(run $'\n\n3\nOVERLAY')
[[ $rc != 0 && $(live) == live-settings && ! -s "$ROOT/docker.log" ]] && grep -q 'NVM is not' "$ROOT/out.txt" \
  && ok 'validation: bad NVM rejected before any action' || bad "nvm rc=$rc"
setup; rc=$(run "$B/recovery/snapshots/20261226T011500"$'\n\n1\nY')
[[ $rc == 0 && -d $(ls -d "$B"/restore-review/20261226T011500_* 2>/dev/null) ]] && ok 'source: a single snapshot folder can be typed in' || bad "single rc=$rc"
setup; rc=$(run "$ROOT/nowhere"$'\n')
[[ $rc != 0 ]] && grep -q 'Folder not found' "$ROOT/out.txt" && ok 'source: missing folder reported' || bad "nowhere rc=$rc"
setup; echo 1000 > "$ROOT/uid"; rc=$(run $'\n')
[[ $rc != 0 ]] && grep -q 'Run as root' "$ROOT/out.txt" && ok 'safety: refuses to run without root' || bad "root rc=$rc"

rm -rf -- "$ROOT"
echo "Result: $pass passed, $failed failed"
(( failed == 0 ))
