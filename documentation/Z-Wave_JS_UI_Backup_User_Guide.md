# Z-Wave JS UI Backup — User Guide

A step-by-step guide to setting up, checking and maintaining the automated backups for a
Z-Wave JS UI container on a Synology NAS.

For what the project is and how it fits together, start with the
[README](../README.md). This guide assumes Z-Wave JS UI is already running in Docker and
connected to Home Assistant (README Parts 1 and 2).

> **Status:** the backups are created and verified every night. On 27 December 2026 the
> restore script's **REVIEW** and **TEST** modes passed on the DS1522+ (section 10).
> **Restoring the controller NVM has not yet been tested**: treat that part of section 11
> as an outline.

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
10. [Prove your backup works](#10-prove-your-backup-works)
11. [Restoring for real](#11-restoring-for-real)
12. [Security reminders](#12-security-reminders)
13. [Appendix: the restore test by hand](#13-appendix-the-restore-test-by-hand)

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

You need three files from the repository's `scripts/` folder:
`zwave_js_ui_backup.sh`, `zwave-backup.mjs` and `zwave_js_ui_restore.sh`.

**Option A: File Station (easiest if you are new to SSH)**

1. Download the three files from GitHub to your PC.
2. Open **File Station** and go to the `docker` shared folder.
3. Create a folder called `scripts` if it does not exist.
4. Upload the three files into it.

**Option B: one command over SSH**

This downloads the files straight from GitHub onto the NAS. It only reads from GitHub
and only adds these three files; nothing else on the NAS changes.

```bash
cd /volume1/docker/scripts
for f in zwave_js_ui_backup.sh zwave-backup.mjs zwave_js_ui_restore.sh; do
  curl -fsSL -o "$f" \
    "https://raw.githubusercontent.com/larry702/Z-Wave-JS-UI-on-Synology/main/scripts/$f"
done
grep -m1 '^# Revision:' zwave_js_ui_backup.sh zwave_js_ui_restore.sh
bash -n zwave_js_ui_backup.sh && bash -n zwave_js_ui_restore.sh && echo SYNTAX-OK
```

`curl` prints nothing when a download works. You should then see each script's
revision and `SYNTAX-OK`, which means the files arrived complete.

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
event-based NVM backups if your version offers them (section 3.6).

### 3.6 "Backup on event": keep it on, but wait before pairing

In Z-Wave JS UI, **Settings → Backup → Controller (NVM) Backup → Backup on event**
saves a copy of the controller's memory **just before** you add, remove or replace a
device. If something goes wrong while the network is changing, you have a backup from
seconds before. Keep it switched on.

It changes how adding a device feels. When you click **Add device**, Z-Wave JS UI first
shows **"Waiting for NVM Backup…"** for a few seconds. During that time the controller
is **not listening for new devices yet**. The pairing countdown (for example
"28s remaining") only starts **after** the backup, when you see
**"Inclusion is started. Please put your device in INCLUSION MODE"**.

```mermaid
flowchart LR
    click["Add device<br/>in Z-Wave JS UI"] --> backup

    subgraph wait["1) Wait - do not press the device button yet"]
        backup["Waiting for NVM Backup...<br/>(a few seconds)<br/>controller NOT listening"]
    end

    backup --> listen

    subgraph now["2) Now press the device button"]
        listen["Inclusion is started<br/>Please put your device<br/>in INCLUSION MODE"] --> timer["Countdown starts here<br/>(for example 28s remaining)"]
    end

    timer --> paired["Device added<br/>name and location set"]

    classDef default fill:#ECECFF,stroke:#9370DB,color:#333333
    style wait fill:#FFFFDE,stroke:#AAAA33,color:#333333
    style now fill:#FFFFDE,stroke:#AAAA33,color:#333333
```

**So: wait for "put your device in INCLUSION MODE", then press the device's button.**
If you press it during "Waiting for NVM Backup…", the device's own pairing mode may run
out before the controller is ready, and it looks as if you ran out of time. The backup
does not shorten your pairing time.

The orange warning in that settings section ("Some 700 series controllers may stop
functioning properly") does not apply to the ZWA-2, which is an 800-series controller.

These event backups are saved with names like
`NVM_20261225120319before_start_inclusion_.bin`, in the same folder as the nightly NVM
backups (see section 8).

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

1. Run the backup by hand (section 3.3) the same day, then run a restore **TEST**
   (section 10) on that new snapshot.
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

### Where "Backup on event" NVM files are stored, how long they are kept, and what is inside them

**What is inside:** each NVM file is a copy of the controller's own memory: the Home ID,
which devices belong to the network, and their routes. It is what you would restore onto
a replacement ZWA-2.

**Where it is stored:** there is no temporary location. From the moment it is made, an
NVM backup has one permanent home:

1. Z-Wave JS UI reads the controller's memory (over the network, through the AUX-2).
2. It writes the file straight to `/usr/src/app/store/backups/nvm/` inside the
   container. Because the Store is bind-mounted, that folder **is**
   `/volume1/docker/monitoring/zwave-js-ui/store/backups/nvm/` on the NAS disk: the same
   place seen two ways, not a copy. It survives if the container is deleted and
   recreated.
3. Later, the nightly backup (01:15 in the tested setup) copies the whole Store,
   including this file, into a recovery snapshot, and the central backup (02:00) copies
   that snapshot again.

Nightly and "on event" NVM backups share this folder:

```bash
sudo ls -la /volume1/docker/monitoring/zwave-js-ui/store/backups/nvm/
```

**How long they are kept:**

- **Nightly NVM backups** (`NVM_<14 digits>.bin`) are pruned to the latest 45.
- **"On event" NVM backups** (for example `NVM_…before_start_inclusion_.bin`) are **not**
  pruned by the script, because it never deletes file names it does not recognise. They
  build up slowly. At about 40 KB each, a hundred of them is only about 4 MB. If you want
  to tidy them, delete old ones by hand, never the newest.
- Every nightly snapshot copies the whole Store, so event backups are included in the
  snapshots as well.

## 9. Running the tests

On any Linux machine, or the NAS, from the repository folder:

```bash
bash tests/retention_test.sh scripts/zwave_js_ui_backup.sh
bash tests/failure_path_test.sh scripts/zwave_js_ui_backup.sh
bash tests/restore_test.sh scripts/zwave_js_ui_restore.sh
```

Both should end with `PASS`. They use temporary files and simulated commands, never touch
Docker or your real backups, and do not need root. Run them after editing the script.

## 10. Prove your backup works

### Why bother?

A backup you have never restored is only a hope. Files can be incomplete, a password
can be out of date, or a setting can be missing, and you would only find out on the
day you need it. A **restore test** finds problems while there is still time to fix
them.

The restore script's **TEST** mode does this **without touching your live system**:

1. It makes a private copy of a snapshot.
2. It **disconnects the copy from your radio**, by clearing the serial port setting in
   the copy. Two servers must never talk to the same Z-Wave radio at once.
3. It starts the copy as a temporary second Z-Wave JS UI on port **8093**.
4. You log in and compare it with your live system in a web browser.
5. It deletes the temporary copy and container again.

Your live Z-Wave JS UI keeps running the whole time.

### When to run it

- After you first set up the backups
- After any Z-Wave JS UI upgrade or controller firmware update
- Every few months, so you know your backups still work

### Step by step

1. Log in to the NAS over SSH and run:

   ```bash
   sudo /bin/bash /volume1/docker/scripts/zwave_js_ui_restore.sh
   ```

2. Answer the prompts:

   | Prompt | Answer |
   |---|---|
   | Snapshot folder | Press **Enter** (uses the nightly snapshots) |
   | Select snapshot [1] | Press **Enter** for the newest |
   | Select mode [1] | Type **2** (TEST) |
   | Continue? [Y/N] | Type **Y** |

3. Wait for the box that says **TEST COPY RUNNING**. This usually takes under a
   minute.

4. In your web browser, open `http://<your NAS address>:8093`.

   **Type `http://` yourself.** Some browsers try `https://` and show an error such as
   "Secure Connection Failed". If the browser warns that the site is not secure, choose
   **Continue to HTTP Site**. This is normal on your home network.

5. Check each item, and change nothing:

   | Check | What it proves |
   |---|---|
   | A **login screen** appears and your **current** username and password work | Your users and login secret were backed up |
   | **Settings → Z-Wave → Serial port** is empty | The copy is safely disconnected from the radio |
   | **Settings → Z-Wave → security keys** are filled in, and the first few characters match your live system on port 8091 | Your network's keys were backed up. Without them, secure devices could not be used again |
   | **RF region**, **Home Assistant (WS server)** and **Backup** settings match live | Your settings were backed up |

   You will see **no devices**. That is expected: the copy has no radio. Device
   information comes back with the controller NVM (section 11).

6. Back in the SSH window, type **Y** if every check matched, or **N** if not.

7. The script removes the test copy and container, and prints either:

   ```
   RESTORE TEST PASSED for snapshot 20261227T011500 (backup date 2026-12-27)
   ```

   or `RESTORE TEST NOT CONFIRMED`. If it is not confirmed, run a TEST on an older
   snapshot and see section 6 to find out why.

8. Optional: check nothing was left behind. Both commands should print nothing:

   ```bash
   sudo docker ps -a --filter name=zwave_js_ui_restore_test --format '{{.Names}}'
   sudo ls /volume1/docker/monitoring/zwave-js-ui/restore-test/
   ```

### "Where are my devices?"

The TEST copy shows **no devices**, and that is correct. TEST disconnects the copy from
the radio on purpose, so it can never interfere with your live system, and without a
radio there are no devices to show.

A phone is a good comparison. The **Store** is your contacts list: names, settings and
passwords. The **controller (ZWA-2)** is the SIM card that actually connects to the
network. TEST puts your contacts onto a spare phone **with the SIM taken out**. You can
open the app and check everything, but no calls come through.

Your devices are still in the controller's memory, talking to your live system as
normal. After a real restore (**OVERLAY**, section 11) onto your working controller,
they reappear with their names. If the controller itself is ever replaced, its memory
comes back with an **NVM restore**.

To see the device names saved in a snapshot (names and locations only, nothing
secret):

```bash
sudo cat /volume1/docker/monitoring/zwave-js-ui/recovery/snapshots/<snapshot>/store/nodes.json
```

### First results

On 27 December 2026 the steps above ran on a Synology DS1522+ with Z-Wave JS UI
11.28.1. REVIEW and TEST both passed: the current password worked, the security keys
and settings matched the live system, and the script printed
`RESTORE TEST PASSED` and removed the test copy. The same test had been done by hand
earlier that morning (section 13).

> **PuTTY tip:** in PuTTY, **Ctrl+C does not copy**. It stops the running script. To
> copy, just highlight the text with the mouse. To paste, right-click.

### If the TEST stops early

| Message | What to do |
|---|---|
| `A container named zwave_js_ui_restore_test already exists` | A previous test did not finish. Run `sudo docker rm -f zwave_js_ui_restore_test` and try again |
| `Test container did not start (is port 8093 free?)` | Another program uses port 8093. Change `TEST_PORT` at the top of the script |
| `Serial port not cleared: test stopped for safety` | The script refused to start the copy, so your radio is protected. Check the snapshot's `settings.json` is valid |
| `Test web page did not answer within 2 minutes` | Try again. If it repeats, follow the appendix (section 13) by hand and check `docker logs zwave_restore_test` |

The script always removes the temporary copy and container, even when it stops early.

## 11. Restoring for real

The whole restore process at a glance. Pressing Enter at each step takes the safe
path.

```mermaid
flowchart TB
    start["Run zwave_js_ui_restore.sh<br/>as root"] --> pick["Choose a snapshot<br/>(Enter = newest)"]
    pick --> check{"Snapshot checks<br/>pass?"}
    check -- "No" --> stop1["Stopped: nothing changed<br/>try an older snapshot"]
    check -- "Yes" --> mode{"Choose a mode"}

    mode -- "1 (Enter)" --> r1
    mode -- "2" --> t1
    mode -- "3" --> o1

    subgraph review["1) REVIEW - live system not touched"]
        r1["Copy snapshot to<br/>private review folder"] --> r2["Look at the files<br/>delete the folder when done"]
    end

    subgraph test["2) TEST - live system not touched"]
        t1["Private copy of the Store"] --> t2["Clear serial port in the copy<br/>(radio disconnected)"]
        t2 --> t3["Start temporary copy<br/>on port 8093"]
        t3 --> t4["You log in and compare<br/>settings in the browser"]
        t4 --> t5["Copy and container<br/>removed automatically"]
        t5 --> t6{"Every check<br/>matched?"}
        t6 -- "Yes" --> t7["RESTORE TEST PASSED"]
        t6 -- "No" --> t8["NOT CONFIRMED<br/>investigate before relying on it"]
    end

    subgraph overlay["3) OVERLAY - live change"]
        o1["Type OVERLAY to confirm"] --> o2["Wait for backup lock<br/>stop zwave_js_ui<br/>(network offline)"]
        o2 --> o3["Safety copy of<br/>current live Store"]
        o3 --> o4["Restore Store<br/>(logs and sessions kept)"]
        o4 --> o5{"Restored Store<br/>checks pass?"}
        o5 -- "Yes" --> o6["Start container,<br/>wait until healthy"]
        o5 -- "No" --> o7["Container LEFT STOPPED<br/>undo from safety copy"]
        o6 --> o8["Check Home ID, devices<br/>and Home Assistant"]
    end

    o8 -.-> nvm["Radio replaced? Restore the NVM<br/>separately in Z-Wave JS UI"]

    classDef default fill:#ECECFF,stroke:#9370DB,color:#333333
    style review fill:#FFFFDE,stroke:#AAAA33,color:#333333
    style test fill:#FFFFDE,stroke:#AAAA33,color:#333333
    style overlay fill:#FFFFDE,stroke:#AAAA33,color:#333333
```

Run the same script and choose:

- **1) REVIEW** to copy a snapshot to a private folder and look at its files. Nothing
  live changes.
- **3) OVERLAY** to put a snapshot back as your live Store.

### OVERLAY: Z-Wave JS UI settings lost or damaged (controller fine)

The script:

1. Checks the snapshot, and checks that your live container uses the expected Store
   folder.
2. Waits if the nightly backup is running, so the two never clash.
3. Stops `zwave_js_ui`. **Your Z-Wave network is offline until step 6.**
4. Saves your current Store to `restore-safety/<time>/store/`, so you can undo.
5. Puts the snapshot's Store back. Your live `logs/` and `sessions/` are kept.
6. Checks the result, starts the container and waits until the controller is healthy.

If anything goes wrong during step 5, the container is **left stopped**, so a
half-restored Store is never used. Copy the safety folder back to undo.

To run it, type **3**, then type **OVERLAY** exactly when asked. Afterwards, check the
Home ID, a few devices, and Home Assistant.

### Controller (ZWA-2) replaced (outline, not yet tested)

> This part has **not** been tested end to end. Do not practise it on your working
> controller.

1. Restore the Store with OVERLAY, so the security keys are back.
2. Connect the replacement ZWA-2.
3. In Z-Wave JS UI, use the controller's **NVM restore** option with the NVM file the
   script names (`Matching controller NVM file: …`).
4. Check the Home ID matches the old network, then check devices respond.

The software version and controller firmware should match what was running when the
backup was made.

## 12. Security reminders

- Snapshots contain the **network security keys** and session secrets. Keep them
  root-only and never upload them anywhere public, including GitHub.
- Keep the credential file outside the scripts folder, root-owned, mode 600.
- Logs never contain passwords or keys. Keep it that way if you edit the script.
- Copy snapshots off the NAS as well. A backup on the same NAS does not survive losing the
  NAS.

## 13. Appendix: the restore test by hand

You do not need this section to use the script. It shows the commands TEST mode runs,
so you can learn what happens underneath or check the script yourself. These are the
commands used for the first manual test on 27 December 2026. Run them as root.

**1. Make a private copy of a snapshot** (replace the snapshot name):

```bash
S=/volume1/docker/monitoring/zwave-js-ui/recovery/snapshots/20261227T011500
T=/volume1/docker/zwave-restore-test
mkdir -m 700 $T && cp -a $S/store $T/store && echo COPIED
```

**2. Disconnect the copy from the radio.** This uses the same image as your live
container and prints only `SET` or `EMPTY`, never the setting itself, because it
contains the AUX-2 encryption key:

```bash
IMG=$(docker inspect -f '{{.Config.Image}}' zwave_js_ui)
docker run --rm -v $T/store:/s --entrypoint node "$IMG" -e '
const fs=require("fs"),f="/s/settings.json",s=JSON.parse(fs.readFileSync(f));
console.log("serial port was:", s.zwave && s.zwave.port ? "SET" : "EMPTY");
s.zwave.port=""; fs.writeFileSync(f, JSON.stringify(s,null,2));
console.log("serial port now:", JSON.parse(fs.readFileSync(f)).zwave.port===""?"EMPTY":"ERROR");'
```

You must see `serial port now: EMPTY`. **If you do not, stop here.**

**3. Start the temporary copy** on port 8093, with no Home Assistant port:

```bash
docker run -d --name zwave_restore_test -p 8093:8091 \
  -e TZ=Europe/London -v $T/store:/usr/src/app/store "$IMG"
docker ps --filter name=zwave_restore_test --format '{{.Names}}  {{.Status}}'
```

**4. Check it in your browser** exactly as in section 10, step 5.

**5. Clean up.** The copy contains your keys, so always remove it:

```bash
docker rm -f zwave_restore_test
rm -rf /volume1/docker/zwave-restore-test
docker ps -a --filter name=zwave_restore_test --format '{{.Names}}'
```

The last command should print nothing.

