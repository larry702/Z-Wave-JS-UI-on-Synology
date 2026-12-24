#!/bin/bash
# =============================================================================
# Z-WAVE JS UI — ISOLATED RETENTION TEST
# Revision: R01
# Revision date: 24 December 2026
# SPDX-License-Identifier: MIT
# =============================================================================
# PURPOSE
#   Exercise the actual prune_backups function with synthetic data only.
#   No Docker commands, credentials or production backup paths are used.
# USAGE
#   bash tests/retention_test.sh scripts/zwave_js_ui_backup.sh
#   Run as an ordinary user. Requires Bash, awk, mktemp and standard utilities.
#   Use only a trusted copy of the companion script: its extracted function
#   is executed as shell code. Never source the complete backup script.
# VALIDATION
#   Four categories, 50 entries each, retain 45; protect an older entry,
#   ignore unrelated files, symlinks and incomplete snapshots.
#   This is a retention unit test, not a recovery or DSM integration test.
# =============================================================================
set -euo pipefail
export LC_ALL=C
umask 077

SOURCE=${1:-scripts/zwave_js_ui_backup.sh}
[[ -f "$SOURCE" ]] || { echo 'FAIL: companion script missing' >&2; exit 1; }
WORK=$(mktemp -d /tmp/zwave-retention.XXXXXXXX)
trap 'rm -rf -- "$WORK"' EXIT

# Extract only the function, never execute the production script itself.
awk '/^prune_backups\(\) \{$/{active=1} active{print} active && /^\}$/{done=1; exit} END{if(!done) exit 1}' "$SOURCE" > "$WORK/function.sh"
bash -n "$WORK/function.sh"
source "$WORK/function.sh"
KEEP_RUNS=45
log() { printf '%s\n' "$*"; }
fail() { echo "FAIL: $*" >&2; exit 1; }

for kind in snapshot nvm store log; do
  dir="$WORK/$kind"
  mkdir "$dir"
  entries=()
  for ((i=0;i<50;i++)); do
    printf -v sec '%02d' "$i"
    case "$kind" in
      snapshot) name="20261224T0100$sec"; mkdir "$dir/$name"; touch "$dir/$name/SUCCESS" ;;
      nvm) name="NVM_202612240100$sec.bin"; touch "$dir/$name" ;;
      store) name="store-backup_202612240100$sec.zip"; touch "$dir/$name" ;;
      log) name="zwave_js_ui_backup_2026_12_24_01_00_$sec.log"; touch "$dir/$name" ;;
    esac
    entries+=("$name")
  done
  touch "$dir/unrelated.txt"
  ln -s "$dir/unrelated.txt" "$dir/ignored-link"
  # A matching-name symlink must also be ignored.
  case "$kind" in
    snapshot) link=20261224T010059; mkdir "$dir/20261224T010058" ;;
    nvm) link=NVM_20261224010059.bin ;;
    store) link=store-backup_20261224010059.zip ;;
    log) link=zwave_js_ui_backup_2026_12_24_01_00_59.log ;;
  esac
  ln -s "$dir/unrelated.txt" "$dir/$link"

  # Protect the oldest entry; expect entries 1–5 removed, 6–49 retained.
  prune_backups "$dir" "$kind" "${entries[0]}" || fail "$kind pruning"
  for ((i=0;i<50;i++)); do
    if (( i>=1 && i<=5 )); then
      [[ ! -e "$dir/${entries[i]}" ]] || fail "$kind unexpected retained entry $i"
    else
      [[ -e "$dir/${entries[i]}" ]] || fail "$kind missing entry $i"
    fi
  done
  [[ -f "$dir/unrelated.txt" && -L "$dir/ignored-link" && -L "$dir/$link" ]] || fail "$kind unrelated data changed"
  if [[ "$kind" == snapshot ]]; then
    [[ -d "$dir/20261224T010058" ]] || fail 'incomplete snapshot removed'
  fi
  echo "PASS: $kind — 45 of 50 retained; protected and unrelated entries preserved"
done

echo 'PASS: all four retention categories (200 simulated entries, 20 removed)'
