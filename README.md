# Z-Wave JS UI on Synology

Run an independent **Z-Wave JS UI** server in Docker on a Synology NAS, connect it to
**Home Assistant** as an additional Z-Wave network to reach hard to access sensors, and back it up automatically with
verified nightly recovery snapshots.

The Z-Wave radio does not have to be plugged into the NAS. In the tested installation a
**Home Assistant Connect ZWA-2** sits on a **Home Assistant Connect AUX-2** elsewhere on
the network, and the container reaches it over Ethernet using `esphome://`.

> **Status:** working in one home installation since December 2026. Backups are created
> and verified nightly. On 27 December 2026 the restore script's **REVIEW** and **TEST**
> modes were run on the DS1522+ and passed: a backup came back with its login, security
> keys and settings ([details](#tested-on-real-hardware)). **Restoring the controller NVM
> has not yet been tested.** Read [Limitations](#limitations) before relying on this for
> your own network.

---

## Contents

- [Why this exists](#why-this-exists)
- [How it fits together](#how-it-fits-together)
- [What is in this repository](#what-is-in-this-repository)
- [Tested environment](#tested-environment)
- [Part 1: Deploy Z-Wave JS UI](#part-1-deploy-z-wave-js-ui)
- [Part 2: Connect Home Assistant](#part-2-connect-home-assistant)
- [Part 3: Automated backups](#part-3-automated-backups)
- [Part 4: Restore and prove your backups](#part-4-restore-and-prove-your-backups)
- [Running the tests](#running-the-tests)
- [Security](#security)
- [Limitations](#limitations)
- [Licence and acknowledgements](#licence-and-acknowledgements)

---

## Why this exists

Home Assistant OS can run each Z-Wave server app only once. The tested home already uses
both of them:

| Network | Server | Where it runs |
|---|---|---|
| House | Z-Wave JS UI app | Home Assistant (NUC) |
| Garage | Z-Wave JS app | Home Assistant (NUC) |
| **Office** | **Z-Wave JS UI container** | **Synology DS1522+** |

A third network therefore needs a server outside Home Assistant. A container on an
existing NAS is warm, dry, already backed up and needs no extra hardware. This repository
documents that setup and adds the backup tooling that Home Assistant would otherwise
provide for its own apps.

## How it fits together

```mermaid
flowchart TB
    devices["Z-Wave devices"]

    subgraph site["Office"]
        zwa2["Home Assistant Connect ZWA-2<br/>Z-Wave radio"]
        aux2["Home Assistant Connect AUX-2<br/>ESPHome network adapter"]
        poe["PoE switch port<br/>untagged VLAN"]
    end

    subgraph nas["Synology NAS"]
        zui["Docker container<br/>zwave_js_ui (Z-Wave JS UI)"]
    end

    ha["Home Assistant<br/>additional Z-Wave hub"]

    devices -. "Z-Wave radio" .- zwa2
    zwa2 -- "USB" --- aux2
    aux2 -- "Ethernet + PoE" --- poe
    zui -- "esphome://AUX-2:6053" --> aux2
    ha -- "ws://NAS-IP:3002" --> zui

    classDef default fill:#ECECFF,stroke:#9370DB,color:#333333
    style site fill:#FFFFDE,stroke:#AAAA33,color:#333333
    style nas fill:#FFFFDE,stroke:#AAAA33,color:#333333
```

- **Radio:** the ZWA-2 stays near the devices it serves. The AUX-2 handles the
  timing-sensitive serial traffic locally and forwards it over the network.
- **Server:** Z-Wave JS UI runs on the NAS. It can be anywhere on the LAN; only the
  network path to the AUX-2 matters.
- **Home Assistant:** connects to the container's WebSocket server as an additional
  Z-Wave hub. Devices, automations and dashboards work as normal.

## What is in this repository

| Path | Purpose |
|---|---|
| [`examples/docker-compose.yaml`](examples/docker-compose.yaml) | Compose service for Z-Wave JS UI, image pinned by digest |
| [`scripts/zwave-backup.mjs`](scripts/zwave-backup.mjs) | Backup client run inside the container: authenticates, waits for readiness, creates a controller **NVM** backup and a **Store** ZIP |
| [`scripts/zwave_js_ui_backup.sh`](scripts/zwave_js_ui_backup.sh) | Nightly wrapper for Synology Task Scheduler: runs the client, verifies the archives, takes a consistent copy of the Store with the container stopped, restarts it, publishes a snapshot and applies retention |
| [`scripts/zwave_js_ui_restore.sh`](scripts/zwave_js_ui_restore.sh) | Restore menu: **REVIEW** a snapshot, **TEST** it safely in a temporary copy, or **OVERLAY** it onto the live Store |
| [`examples/central-backup-integration.sh`](examples/central-backup-integration.sh) | Example of collecting the latest verified snapshot into a wider Docker backup job |
| [`examples/backup-credentials.example`](examples/backup-credentials.example) | Template for the credential file used by the wrapper |
| [`tests/retention_test.sh`](tests/retention_test.sh) | Isolated test of the retention logic, synthetic data only |
| [`tests/failure_path_test.sh`](tests/failure_path_test.sh) | Isolated test of failure handling, with Docker and Synology commands simulated |
| [`tests/restore_test.sh`](tests/restore_test.sh) | Isolated test of all three restore modes, with Docker simulated |
| [`documentation/`](documentation/) | User guide |
| [`LICENSE`](LICENSE) | MIT licence |

## Tested environment

| Component | Version / model |
|---|---|
| NAS | Synology DS1522+ (DSM with Container Manager) |
| Z-Wave JS UI | 11.28.1 (Node.js 24.22.1 inside the container) |
| Controller | Home Assistant Connect ZWA-2 |
| Network adapter | Home Assistant Connect AUX-2 (ESPHome) |
| Home Assistant | Home Assistant OS, 2026.12 |

Paths, container name, ports and the expected NVM size (40,960 bytes) in the scripts
reflect this installation. Review them before using the scripts elsewhere.

---

## Part 1: Deploy Z-Wave JS UI

### 1.1 Prepare the network

- Give the AUX-2 a switch port with **PoE** (802.3af or better), untagged on the VLAN
  that Home Assistant and the NAS can reach. Reserve its IP address in DHCP.
- Make sure the NAS can reach the AUX-2 on **TCP 6053** and Home Assistant can reach the
  NAS on the WebSocket port (**TCP 3002** in the example).

### 1.2 Add the AUX-2 to Home Assistant first

The container needs the AUX-2's **API encryption key**, which Home Assistant creates when
it adopts the device.

1. Power on the AUX-2 with the ZWA-2 connected. Home Assistant discovers it through the
   **ESPHome** integration. Add it soon after power-on: the device only accepts adoption
   for a short setup window. If adoption fails with "closed its setup window",
   power-cycle the PoE port and try again.
2. On the AUX-2 device page, select **Show encryption key** and keep it somewhere safe.
3. Home Assistant will then also show a **Z-Wave** discovery card for the ZWA-2.
   **Select Ignore.** Adding it there would try to run the network with Home Assistant's
   own Z-Wave app instead of the container.

### 1.3 Create the container

1. Create the Store folder, for example `/volume1/docker/monitoring/zwave-js-ui/store`.
2. Add the service from [`examples/docker-compose.yaml`](examples/docker-compose.yaml) to
   your compose file. Check that the host ports (8091 and 3002) are free on your NAS and
   change the left-hand side of each mapping if they are not.
3. Validate and start only this service:

   ```bash
   docker compose config --quiet
   docker compose up -d zwave_js_ui
   docker compose logs --tail=50 zwave_js_ui
   ```

### 1.4 Configure Z-Wave JS UI

Open `http://<NAS_IP>:8091`, then in **Settings**:

1. **Z-Wave → Serial port:**
   `esphome://<AUX-2_IP>:6053/?key=<URL-encoded encryption key>`
   Encode the key's special characters: `+` as `%2B`, `/` as `%2F`, `=` as `%3D`.
2. **Z-Wave → Security keys:** generate new keys for this network and store them
   securely. Do not reuse another network's keys.
3. **Z-Wave → RF region:** set your region (for example Europe, with Long Range if
   used).
4. **Home Assistant → WS Server:** enable it on port 3000 (mapped to 3002 on the host).
5. **MQTT:** disable it. Home Assistant uses the WebSocket server, so no MQTT broker is
   needed.
6. **General → Authentication:** enable it. The backup client needs these credentials.

Save, then check that the control panel shows the controller and a new **Home ID**.

## Part 2: Connect Home Assistant

1. **Settings → Devices & services → Z-Wave → Add hub.**
2. Choose the option to connect to an **existing / custom server**, not the app.
3. Enter `ws://<NAS_IP>:3002`.
4. Rename the new hub to something clear, for example **Office Z-Wave**.

When you add devices with Home Assistant's **Add device** button, it asks which Z-Wave
network to use. Clear hub names make that choice easy.

Optional: create a **Webpage** dashboard pointing at `http://<NAS_IP>:8091` so the control
panel is one click away in the sidebar.

---

## Part 3: Automated backups

Home Assistant's own backups do **not** include this container. The scripts here create a
nightly recovery snapshot instead.

### What a snapshot contains

```
/volume1/docker/monitoring/zwave-js-ui/recovery/
  backup.lock
  current                       name of the latest verified snapshot
  snapshots/YYYYMMDDTHHMMSS/
    store/                      copy of the persistent Store
    backup-files.txt            fresh NVM and Store ZIP archives from this run
    backup-result.json          client response
    SUCCESS                     backup date
```

### Backup flow

```mermaid
flowchart TB
    subgraph primary["Primary Synology NAS"]
        sched["DSM Task Scheduler<br/>daily 01:15"] --> wrapper["zwave_js_ui_backup.sh<br/>backup wrapper"]
        wrapper -- "docker exec" --> client["zwave-backup.mjs<br/>inside the container"]
        client --> archives["Controller NVM backup<br/>+ Store ZIP"]
        wrapper -- "stop, copy, compare, restart" --> store["Persistent Store copy"]
        archives --> snap["Verified recovery snapshot<br/>recovery/snapshots/"]
        store --> snap
        wrapper --> logs["Execution logs<br/>readable in File Station"]
        snap --> central["Central Docker backup<br/>02:00"]
    end

    subgraph secondary["Secondary Synology NAS"]
        second["Replicated backup storage<br/>(planned)"]
    end

    central --> second

    classDef default fill:#ECECFF,stroke:#9370DB,color:#333333
    style primary fill:#FFFFDE,stroke:#AAAA33,color:#333333
    style secondary fill:#FFFFDE,stroke:#AAAA33,color:#333333
```

### Nightly sequence

1. Check requirements, paths and credential file permissions, and take the lock.
2. Run the client inside the container: **Store ZIP**, then **controller NVM**.
3. Verify the archives: paths, freshness, sizes and ZIP integrity.
4. Stop the container and copy the Store, then compare the copy with the source.
5. Restart the container and wait until the controller reports healthy.
6. Publish the snapshot, update `current`, and keep the latest 45 runs.

The container is stopped for a short time and the NVM read briefly interrupts radio
traffic. Schedule the job for a quiet time and avoid inclusion, exclusion or configuration
changes during it.

### Install the scripts

1. Put the three files from [`scripts/`](scripts/) into `/volume1/docker/scripts/`
   (`zwave_js_ui_backup.sh`, `zwave-backup.mjs` and `zwave_js_ui_restore.sh`). Either:

   - **Option A (File Station):** download them from GitHub to your PC, then upload them
     to the `docker/scripts` folder. Do not open and re-save them in Windows Notepad.
   - **Option B (one command over SSH):** download them straight from this repository
     onto the NAS:

     ```bash
     cd /volume1/docker/scripts
     for f in zwave_js_ui_backup.sh zwave-backup.mjs zwave_js_ui_restore.sh; do
       curl -fsSL -o "$f" \
         "https://raw.githubusercontent.com/larry702/Z-Wave-JS-UI-on-Synology/main/scripts/$f"
     done
     grep -m1 '^# Revision:' zwave_js_ui_backup.sh zwave_js_ui_restore.sh
     bash -n zwave_js_ui_backup.sh && bash -n zwave_js_ui_restore.sh && echo SYNTAX-OK
     ```

     `curl` prints nothing when a download succeeds. The last two lines show each
     script's revision and confirm the files arrived complete (`SYNTAX-OK`).
2. Create the credential file from
   [`examples/backup-credentials.example`](examples/backup-credentials.example): exactly
   two lines, the Z-Wave JS UI username and then the password.

   ```bash
   sudo install -o root -g root -m 600 /dev/null \
     /volume1/docker/monitoring/zwave-js-ui/.backup-credentials
   sudo vi /volume1/docker/monitoring/zwave-js-ui/.backup-credentials
   ```

3. Review the configuration block near the top of `zwave_js_ui_backup.sh` (container
   name, paths, retention count) and the expected NVM size.
4. Run it once by hand and read the summary:

   ```bash
   sudo /bin/bash /volume1/docker/scripts/zwave_js_ui_backup.sh
   ```

5. In **Control Panel → Task Scheduler**, create a scheduled task, user **root**, daily
   (tested at 01:15):

   ```
   /bin/bash /volume1/docker/scripts/zwave_js_ui_backup.sh
   ```

6. Once you have confirmed several successful runs, consider turning off the scheduled
   backups inside Z-Wave JS UI so there is one schedule to monitor.
   Keep **Backup on event** switched on. When you add a device, wait until Z-Wave JS UI
   says **"put your device in INCLUSION MODE"** before pressing the device's button. The
   pairing countdown only starts after its short NVM backup
   ([user guide 3.6](documentation/Z-Wave_JS_UI_Backup_User_Guide.md#36-backup-on-event-keep-it-on-but-wait-before-pairing)).

Execution logs are written to `/volume1/docker/monitoring/zwave-js-ui/logs/` and can be
read by DSM administrators in File Station. Recovery data stays root-only.

### Off-NAS copies

[`examples/central-backup-integration.sh`](examples/central-backup-integration.sh) shows
how a later job (tested at 02:00) can collect the current verified snapshot under the same
lock, rejecting stale or incomplete snapshots. Copy the result to another device as well:
a snapshot on the same NAS does not protect against losing that NAS.

---

## Part 4: Restore and prove your backups

A backup you have never restored is only a hope. `zwave_js_ui_restore.sh` lets you use
the snapshots the nightly job creates:

| Mode | What it does | Live system |
|---|---|---|
| **1) REVIEW** (default) | Checks a snapshot and copies it to a private folder to look at | Not touched |
| **2) TEST** | Starts the snapshot as a temporary copy on port 8093, with its radio connection removed, so you can log in and compare settings. Cleans up afterwards | Not touched |
| **3) OVERLAY** | Restores the snapshot over the live Store, with a safety copy first | Z-Wave network offline for a short time |

```bash
sudo /bin/bash /volume1/docker/scripts/zwave_js_ui_restore.sh
```

Pressing Enter always chooses the safe option, and OVERLAY only runs if you type
`OVERLAY`. The controller NVM is never written automatically.

### Restore flow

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

**Run a TEST every few months and after every upgrade.** The
[user guide](documentation/Z-Wave_JS_UI_Backup_User_Guide.md#10-prove-your-backup-works)
walks through it step by step, including the manual commands the script runs for you.

### Why TEST shows no devices

TEST mode deliberately **disconnects the copy from the Z-Wave radio**, so it can never
compete with your live system for it. Without a radio there are no devices to show, so
the device list is empty. That is expected, not a missing backup.

Think of a phone: the **Store** is your contacts list (names, settings, passwords), and
the **controller (ZWA-2)** is the SIM card that actually connects to the network. TEST
restores the contacts onto a spare phone **with the SIM taken out**. You can log in and
check everything, but no calls come through.

Your devices are kept in two places, and both are in every snapshot:

| Where | What it holds | Comes back with |
|---|---|---|
| The controller's memory | Which devices belong to the network, the Home ID, routes | Nothing to do if the same controller is still working; an **NVM restore** if it was replaced |
| The Z-Wave JS UI Store | Device names, locations, cached details, keys, settings | **OVERLAY** (or the check in **TEST**) |

After an **OVERLAY** onto your working controller, devices reappear with their names.

### Tested on real hardware

On 27 December 2026, on the Synology DS1522+ described above:

1. The restore script was downloaded straight from this repository with `curl`, the same
   way as Option B, and reported `# Revision: R01` and `SYNTAX-OK`.
2. **REVIEW** listed all seven snapshots newest first, passed the snapshot checks,
   named the matching NVM file and made a root-only copy. Nothing live changed.
3. **TEST** made a private copy, reported `serial port was: SET` and
   `serial port now: EMPTY`, and started the copy on port 8093. In the browser:
   - a login screen appeared, and the **current** password worked
   - the serial port was empty and the **security keys** matched the live system
   - RF region, WS server (port 3000), MQTT off and the backup settings all matched
4. The script reported:

   ```
   RESTORE TEST PASSED for snapshot 20261227T011501 (backup date 2026-12-27)
   Test container and test copy removed
   ```

5. Afterwards, no test container, test copy or review copy was left on the NAS.

Earlier the same morning, the same steps were carried out **by hand** (the commands are
in the [user guide's appendix](documentation/Z-Wave_JS_UI_Backup_User_Guide.md#13-appendix-the-restore-test-by-hand)),
with the same result.

**OVERLAY** is tested only in simulation, on purpose: it is not practised on a working
network. **NVM restore** will be tested on a spare controller.

---

## Running the tests

The tests use temporary directories and simulated commands. They never touch Docker,
your Store or Synology ACLs, and do not need root.

```bash
bash tests/retention_test.sh scripts/zwave_js_ui_backup.sh
bash tests/failure_path_test.sh scripts/zwave_js_ui_backup.sh
bash tests/restore_test.sh scripts/zwave_js_ui_restore.sh
```

All three should finish with `PASS`. They check the scripts' logic and safety rules with
simulated data. They do not replace a real restore TEST on your NAS.

## Security

- **Never commit** credential files, Store contents, NVM backups or snapshots. They contain
  Z-Wave security keys, session secrets and details of your network.
- Keep ports 8091 and 3002 on trusted networks only. Never expose them to the internet.
  If your NAS has an address on the Z-Wave VLAN, you can bind the ports to it, for
  example `"192.168.15.10:3002:3000"`.
- Enable Z-Wave JS UI authentication.
- Keep the AUX-2 encryption key private. It appears in the serial port setting and in
  logs that show the connection string.

## Limitations

- **Controller NVM restore has not been tested.** Restoring a controller NVM is a
  separate controller operation, not a file copy. It is planned on a spare ZWA-2.
- The restore script's **REVIEW** and **TEST** modes passed on DSM on 27 December 2026.
  **OVERLAY** has been tested only in simulation, deliberately, so a working network is
  never put at risk.
- Store backups use an undocumented Z-Wave JS UI endpoint. Re-check after upgrades.
- The image is pinned by digest. Review release notes before updating, and re-run a
  manual backup after any upgrade.
- The expected NVM size is specific to the tested controller and firmware.
- One authentication failure was seen during testing (succeeded on retry). The client
  does not retry automatically.
- The standalone compose example is derived from a working deployment that used an
  existing Docker network; the standalone variant itself has not been deployed.

## Licence and acknowledgements

Released under the [MIT Licence](LICENSE).

The original backup client was written by a family member, who gave permission on
24 December 2026 to publish it under the MIT Licence. Documentation, integration and
validation were added as part of this project.

Built on [Z-Wave JS UI](https://github.com/zwave-js/zwave-js-ui) and the Home Assistant
Connect ZWA-2 and AUX-2 from Nabu Casa. This project is not affiliated with either.
