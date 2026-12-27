# Z-Wave JS UI Backup — User Guide

A step-by-step guide to setting up, checking and maintaining the automated backups for a
Z-Wave JS UI container on a Synology NAS.

For what the project is and how it fits together, start with the
[README](../README.md). This guide assumes Z-Wave JS UI is already running in Docker and
connected to Home Assistant (README Parts 1 and 2).

> **Important:** the backups are created and verified every night, but a **full restore
> has not yet been tested**. Treat the restore section as an outline, not a tested
> procedure.

---

## Contents

1. [What the backup does](#1-what-the-backup-does)
2. [Before you start](#2-before-you-start)
3. [One-time setup](#3-one-time-setup)
4. [Checking that backups are working](#4-checking-that-backups-are-working)
5. [Reading a log](#5-reading-a-log)
6. [When a backup fails](#6-when-a-backup-fails)
7. [After an upgrade](#7-after-an-upgrade)
8. [Disk space and retention](#8-disk-space-and-retention)
9. [Running the tests](#9-running-the-tests)
10. [Restoring (outline, not yet tested)](#10-restoring-outline-not-yet-tested)
11. [Security reminders](#11-security-reminders)

---

## 1. What the backup does

Every night, Synology Task Scheduler runs `zwave_js_ui_backup.sh`. In about 20 seconds it:

1. Asks Z-Wave JS UI for a fresh **Store ZIP** and a fresh **controller NVM** backup.
2. Checks both archives.
3. Stops the container briefly, copies the whole Store, and checks the copy.
4. Starts the container again and waits until the controller is healthy.
5. Saves everything as a dated **recovery snapshot** and marks it as the current one.
6. Deletes the oldest snapshots, archives and logs beyond the latest 45.

| Backup | What it holds | Why you need it |
|---|---|---|
| **NVM** | The controller's own memory: Home ID, which devices belong to the network, routes | Rebuilding the network on a replacement ZWA-2 |
| **Store ZIP** | Z-Wave JS UI's settings, security keys, device names and locations | Getting Z-Wave JS UI back as it was |
| **Store copy** | A full copy of the Store folder, taken with the container stopped | A complete, consistent fallback |

During the run, the Z-Wave network is briefly unavailable. Devices that report at that
moment may need a second try, so the job runs at night.

## 2. Before you start

Check you have:

- [ ] Z-Wave JS UI running as container `zwave_js_ui`, with its Store at
      `/volume1/docker/monitoring/zwave-js-ui/store`
- [ ] **Authentication enabled** in Z-Wave JS UI (Settings → General), with a username
      and password you know
- [ ] **SSH enabled** on the NAS (Control Panel → Terminal & SNMP), and an administrator
      account you can log in with
- [ ] Both files from the repository's `scripts/` folder downloaded to your PC

If your container name or Store path differ, edit the configuration lines near the top of
`zwave_js_ui_backup.sh` (`C=`, `BASE=`) before going further.

## 3. One-time setup

### 3.1 Copy the scripts to the NAS

1. Open **File Station** and go to the `docker` shared folder.
2. Create a folder called `scripts` if it does not exist.
3. Upload `zwave_js_ui_backup.sh` and `zwave-backup.mjs` into it.

The scripts must keep Unix line endings. Upload them as downloaded from GitHub; do not
open and re-save them in Windows Notepad.

### 3.2 Create the credential file

Log in to the NAS over SSH (for example with PuTTY or Windows Terminal), then run:

```bash
sudo install -o root -g root -m 600 /dev/null \
  /volume1/docker/monitoring/zwave-js-ui/.backup-credentials
sudo vi /volume1/docker/monitoring/zwave-js-ui/.backup-credentials
```

In the editor, press `i`, type exactly two lines, then press `Esc` and type `:wq` and
`Enter`:

```
your-zwave-js-ui-username
your-zwave-js-ui-password
```

The file must stay **owned by root with mode 600**. The script refuses to run otherwise.
See `examples/backup-credentials.example` for the layout.

### 3.3 Run it once by hand

```bash
sudo /bin/bash /volume1/docker/scripts/zwave_js_ui_backup.sh
```

You should see progress lines, then a summary ending in:

```
Overall result: SUCCESS
```

If you see `FAIL:` instead, go to [section 6](#6-when-a-backup-fails).

### 3.4 Schedule it

1. **Control Panel → Task Scheduler → Create → Scheduled Task → User-defined script.**
2. **General:** task name `Z-Wave JS UI Backup`, user **root**.
3. **Schedule:** daily, at a quiet time (tested at 01:15).
4. **Task Settings → Run command:**

   ```
   /bin/bash /volume1/docker/scripts/zwave_js_ui_backup.sh
   ```

5. Optionally tick **Send run details by email** and **Send run details only when the
   script terminates abnormally**, so you hear about failures.
6. Click **OK**.

### 3.5 Turn off duplicate schedules (later)

After a week or so of successful runs, consider turning off the scheduled backups inside
Z-Wave JS UI (Settings → Backup), so there is one schedule to keep an eye on. Keep any
event-based NVM backups if your version offers them.

## 4. Checking that backups are working

A quick weekly check:

1. **File Station →** `docker/monitoring/zwave-js-ui/logs/`
2. Open the newest `zwave_js_ui_backup_YYYY_MM_DD_HH_MM_SS.log`.
3. Scroll to the end. You want:

   ```
   Overall result: SUCCESS
   ```

To see which snapshot is current (over SSH):

```bash
sudo cat /volume1/docker/monitoring/zwave-js-ui/recovery/current
```

It should show today's date, for example `20261227T011500`.

Logs can be read by DSM administrators. The recovery snapshots themselves are root-only
and do not appear in File Station.

## 5. Reading a log

Each log ends with a summary like this:

```
=== SCHEDULED TASK SUMMARY ===
Script revision: R06
Execution finished: 2026-12-27 01:15:19 GMT
Execution duration: 19 seconds
Backup and recovery retention exit code: 0
Log retention exit code: 0
Log write exit code: 0
Maximum retained copies: 45
Overall result: SUCCESS
```

| Line | What it means |
|---|---|
| Execution duration | Usually under a minute. Much longer suggests a slow controller or NAS |
| Backup and recovery retention exit code | `0` = the backup and its clean-up succeeded |
| Log retention exit code | `0` = old logs were tidied up |
| Log write exit code | `0` = the log was written completely |
| Overall result | `SUCCESS` only if all of the above are `0` |

Above the summary, look for `SUCCESS: /volume1/.../snapshots/<name>`. That is the
snapshot this run created.

## 6. When a backup fails

The log shows a line starting with `FAIL:`. A failed run **never replaces** the last good
snapshot, so you still have yesterday's backup.

| Message | Likely cause | What to do |
|---|---|---|
| `Run as root` | Task not set to run as root | Set the Task Scheduler user to **root** |
| `Missing command: …` | A tool the script needs is not installed | Install it or check the NAS's PATH |
| `Client or Store missing` | Script or Store not where expected | Check `CLIENT=` and `BASE=` in the script |
| `Credential file missing or unsafe` | File missing, or a link | Recreate it (section 3.2) |
| `Credential file must be root-owned mode 600` | Wrong owner or permissions | `sudo chown root:root …` and `sudo chmod 600 …` |
| `Empty credentials` | A line in the credential file is blank | Recreate the file with two lines |
| `Another backup holds the lock` | A previous run is still going, or you ran it by hand at the same time | Wait and try again |
| `Container not running` | Z-Wave JS UI is stopped | Start it in Container Manager, then re-run |
| `Unexpected Store mount` | Container's Store folder has changed | Check the `volumes:` line in your compose file |
| `Insufficient free space` | Volume nearly full | Free space (see section 8) |
| `Invalid backup manifest` | Z-Wave JS UI did not return both backups (often a login problem) | Re-run; check the username and password |
| `Unexpected Office NVM size` | NVM backup not 40,960 bytes | See section 7; after a firmware update this can be expected |
| `Store ZIP integrity check failed` | Store ZIP damaged | Re-run; if it repeats, check the disk |
| `Container did not stop` / `Snapshot differs from stopped source` | Store changed during the copy | Re-run at a quieter time |
| `Missing snapshot file: …` | Key Store file empty or missing | Check Z-Wave JS UI is healthy before re-running |
| `Controller did not become ready` | Container restarted but the controller did not come back | Check the container log and the AUX-2 / ZWA-2; restart the container |

After fixing the cause, run the script by hand (section 3.3) and confirm `SUCCESS`.

**One known quirk:** during testing, a login failed once and worked on the next try. If you
see a one-off failure that clears on the next night, note it; if it repeats, investigate.

## 7. After an upgrade

Whenever you update **Z-Wave JS UI** or the **ZWA-2 firmware**:

1. Run the backup by hand (section 3.3) the same day.
2. If it fails with **`Unexpected Office NVM size`**, check the size of the newest NVM
   backup in `store/backups/`. If the new size is consistent across runs and the
   controller is healthy, update the expected size (`40960`) in the script.
3. The Store backup uses an undocumented Z-Wave JS UI interface. If Store backups start
   failing after an upgrade, that interface may have changed.
4. The container image is pinned by digest in the compose file. Update it deliberately,
   after reading the release notes, not automatically.

## 8. Disk space and retention

- The script keeps the **latest 45** of each: snapshots, NVM archives, Store ZIPs and
  logs. That is 45 runs, not necessarily 45 days, if you also run it by hand.
- Before each run it checks there is free space of at least **twice the size of the
  Store, plus 100 MB**.
- It never deletes the current snapshot, files it does not recognise, links or incomplete
  snapshots.

## 9. Running the tests

On any Linux machine, or the NAS, from the repository folder:

```bash
bash tests/retention_test.sh scripts/zwave_js_ui_backup.sh
bash tests/failure_path_test.sh scripts/zwave_js_ui_backup.sh
```

Both should end with `PASS`. They use temporary files and simulated commands, never touch
Docker or your real backups, and do not need root. Run them after editing the script.

## 10. Restoring (outline, not yet tested)

> This section describes the intended approach. It has **not** been tested end to end.
> Do not try it on your working controller as a test.

What you have in each snapshot:

```
recovery/snapshots/<YYYYMMDDTHHMMSS>/
  store/              full copy of the Store
  backup-files.txt    names of that night's NVM backup and Store ZIP
  backup-result.json
  SUCCESS
```

**Z-Wave JS UI settings lost or damaged (controller fine):**

1. Stop the `zwave_js_ui` container.
2. Rename the current Store folder (keep it, do not delete it).
3. Copy `store/` from the chosen snapshot back to the Store path, as root.
4. Start the container and check the control panel shows the expected Home ID and devices.

**Controller (ZWA-2) replaced:**

1. Restore the Store as above, so the security keys are back.
2. Connect the replacement ZWA-2.
3. In Z-Wave JS UI, use the controller's **NVM restore** option with the NVM file listed
   in `backup-files.txt`.
4. Check the Home ID matches the old network, then check devices respond.

The software version and controller firmware should match what was running when the
backup was made.

## 11. Security reminders

- Snapshots contain the **network security keys** and session secrets. Keep them
  root-only and never upload them anywhere public, including GitHub.
- Keep the credential file outside the scripts folder, root-owned, mode 600.
- Logs never contain passwords or keys. Keep it that way if you edit the script.
- Copy snapshots off the NAS as well. A backup on the same NAS does not survive losing the
  NAS.
