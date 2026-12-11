# homeAsstPi

Raspberry Pi 4 running Home Assistant as the hub for the house. Apple Home and Google Home are the apps people use
day to day. Home Assistant is the single place devices are integrated and automations are kept.

Statements marked [I] are inferred and [U] are unverified; check them on the first install. Everything else describes
what this repository configures.

- [§1 Overview](#1-overview)
- [§2 Glossary](#2-glossary)
- [§3 First install](#3-first-install)
- [§4 Home Assistant setup](#4-home-assistant-setup)
- [§5 Secrets](#5-secrets)
- [§6 Backups](#6-backups)
- [§7 Day-to-day management](#7-day-to-day-management)
- [§8 Updates and long-term maintenance](#8-updates-and-long-term-maintenance)
- [§9 Recovery](#9-recovery)
- [§10 Troubleshooting](#10-troubleshooting)

## 1. Overview

| Service | Runs as | systemd unit | Port | State |
|---|---|---|---|---|
| Home Assistant | Podman container, host network | `podman-homeassistant` | TCP 8123 (web UI) | `/var/lib/home-assistant` |
| Matter server (matterjs-server) | Native, from nixpkgs | `matterjs-server` | TCP 5580, localhost only | `/var/lib/private/matterjs-server` |
| Matter Hub (bridge) | Native, from nixpkgs | `home-assistant-matter-hub` | UDP/TCP 5540 (Matter), TCP 8482 (web UI, firewalled) | `/var/lib/private/home-assistant-matter-hub` |
| Backup (restic) | Native, nightly timer | `restic-backups-home-assistant` | none | `/var/cache/restic-backups-home-assistant` |

What is declared where:

| Part | Source | Changed by |
|---|---|---|
| OS, services, firewall, networking | `hosts/homeAsstPi/default.nix`, `modules/nixos/home-assistant.nix` | Editing the repo and rebuilding (§7.1) |
| Home Assistant version | `my.homeAssistant.image` in `default.nix`, pinned by digest | §8.2 |
| `configuration.yaml` | Generated in `modules/nixos/home-assistant.nix`, mounted read-only | Editing the module |
| YAML packages (automations, scripts, helpers kept in git) | `hosts/homeAsstPi/home-assistant/*.yaml`, mounted read-only at `/config/packages` | Editing the repo (§7.2) |
| Integrations, devices, users, dashboards, UI-made automations | `/var/lib/home-assistant` (`.storage/`, `automations.yaml`, …) | The Home Assistant UI; protected by backups only |
| Matter fabric and pairings | `/var/lib/private/matterjs-server`, `/var/lib/private/home-assistant-matter-hub` | The Matter integration and Hub UI; protected by backups only |
| Secrets | 1Password; templates with references only in `hosts/homeAsstPi/secrets/` | `push-secrets.sh` from a Mac (§5) |

Device paths into Home Assistant:

| Devices | Integration | Exposed to Apple Home and Google Home through |
|---|---|---|
| Matter devices (Wi-Fi or Thread) | Matter | Matter multi-admin: shared from Home Assistant to each app |
| Hue | Hue (local, through the Hue Bridge) | Matter Hub bridge |
| Nest | Nest (Google Device Access, cloud) | Already in Google Home; Matter Hub bridge for Apple Home |
| Abode lights | Abode | Matter Hub bridge |
| Roborock vacuum | Roborock | Matter Hub bridge |
| Levoit humidifiers | VeSync | Matter Hub bridge |

## 2. Glossary

| Term | Meaning |
|---|---|
| Border router | Device that routes between Thread and the home network. Here: the Apple TV. |
| Bridge | A Matter Hub bridge: a virtual Matter device that presents a set of Home Assistant entities to Apple Home and Google Home. |
| Fabric | One Matter controller's network of paired devices. A device can join several fabrics (multi-admin). |
| Package | A Home Assistant YAML file under `/config/packages`, holding any mix of automations, scripts, helpers and sensors. |
| Rebuild | `sudo nixos-rebuild switch --flake ~/.config/dotfiles` on the Pi. |
| Secret template | A file in `hosts/homeAsstPi/secrets/` holding 1Password references instead of values. |

## 3. First install

### 3.1 Hardware

- Raspberry Pi 4 with Ethernet on the same LAN and VLAN as the Apple TV and the Hue Bridge. Matter discovery uses
  link-local multicast, which does not cross VLANs.
- Boot disk: a USB SSD rather than an SD card. The Home Assistant database and restic cache write constantly.
  [I] Pi 4 boards with a 2020-or-later bootloader EEPROM boot from USB without changes.
- Router: a DHCP reservation for the Pi, created after the first boot.

### 3.2 Build the image

On a Mac with `nix.linux-builder.enable` (set on `mikeBook`), from the repo:

```bash
nix build .#packages.aarch64-linux.homeAsstPi-sdImage
```

Expected result: `result/sd-image/` holds one `.img` file: the full `homeAsstPi` system, with the 1Password SSH key
authorized for `mk5r`. The first build starts the Linux builder VM and downloads most of the system from the cache.

### 3.3 Flash and boot

Find the SSD or SD card's disk number:

```bash
diskutil list external
```

Expected result: the target disk as `/dev/diskN`. Check the size; everything on it is erased.

```bash
diskutil unmountDisk /dev/diskN && sudo dd if="$(echo result/sd-image/*.img)" of=/dev/rdiskN bs=4m && diskutil eject /dev/diskN
```

Expected result: `dd` reports the bytes copied, then the disk is ejected.

Connect the disk and Ethernet, then power on. [I] The first boot grows the root partition to fill the disk.

### 3.4 First login

```bash
ssh mk5r@homeasstpi
```

Expected result: a shell on `homeAsstPi`. Use the IP address from the router if the name does not resolve.

Set the password `sudo` will ask for after the first rebuild. Until then, the image's `sudo` needs no password:

```bash
sudo passwd mk5r
```

Expected result: `passwd: password updated successfully`.

Clone the repo to the path the rebuild commands use (§7.1):

```bash
mkdir -p ~/.config && git clone https://github.com/mkantzer/dotfiles.git ~/.config/dotfiles
```

Expected result: `~/.config/dotfiles` exists.

## 4. Home Assistant setup

All of this happens in apps and the Home Assistant UI. None of it is in Nix; backups cover it (§6).

1. **Onboarding:** open `http://<pi-address>:8123`, create the owner account, set the home location and units.
2. **Companion app:** install Home Assistant on an iPhone and sign in.
   [U] In the app, use the option to send the Apple Thread network credentials to Home Assistant. Home Assistant can
   then commission Thread devices through the Apple TV.
3. **Matter integration:** Settings → Devices & services → Add integration → Matter, server URL
   `ws://localhost:5580/ws`.
4. **Matter Hub token:** in Home Assistant, Profile → Security → Long-lived access tokens → Create. Save it in
   1Password as the field the template `secrets/home-assistant-matter-hub-token.tpl` references, then push it (§5.2):

   ```bash
   hosts/homeAsstPi/push-secrets.sh home-assistant-matter-hub-token
   ```

   Expected result: `wrote /var/lib/secrets/home-assistant-matter-hub-token` and
   `restarted home-assistant-matter-hub.service`.
5. **Integrations:** add Hue (press the bridge button when asked), Nest, Abode, Roborock and VeSync. For the Hue Bridge
   that came with the house, factory-reset it first so the previous owner's account and lights are gone.
6. **Bridge:** open the Hub UI through a tunnel from a laptop:

   ```bash
   ssh -L 8482:localhost:8482 homeasstpi
   ```

   Expected result: the Hub UI loads at `http://localhost:8482`. Create one bridge on port 5540. Filter out devices that
   are already Matter devices shared directly from Home Assistant, or they appear twice. Pair the bridge's QR code in
   Apple Home, then in Google Home.
7. **Matter devices:** pair new Matter devices in the Home Assistant app first, then share each from Home Assistant to
   Apple Home and Google Home (device page → Share device).
8. **People:** add household members in Apple Home and Google Home for everyday control. Only people who write
   Home Assistant automations need Home Assistant accounts. [I] The automation editor is admin-only, so they need admin.

## 5. Secrets

Secret values live only in 1Password and on the Pi. The repo holds templates with 1Password secret references
(`{{ op://vault/item/field }}`), never values. Nix never reads them, so nothing secret reaches `/nix/store`.

### 5.1 Pieces

| Piece | Where | Role |
|---|---|---|
| Templates | `hosts/homeAsstPi/secrets/<name>.tpl` | One per secret file; `<name>` selects the target |
| `push-secrets.sh` | `hosts/homeAsstPi/`, run on a Mac | Renders each template with `op inject` (1Password app integration) and pipes it over SSH. Values stay in memory. |
| `install-home-assistant-secret` | On the Pi, from `modules/nixos/home-assistant.nix` | Writes stdin to the allowlisted target (mode 600), refusing empty input; restarts the unit that reads it. `mk5r` may run it through `sudo` without a password. |

| Template | Target on the Pi | Restarts |
|---|---|---|
| `restic-home-assistant-repository.tpl` | `/var/lib/secrets/restic-home-assistant-repository` | None (next backup) |
| `restic-home-assistant-password.tpl` | `/var/lib/secrets/restic-home-assistant-password` | None (next backup) |
| `restic-home-assistant-env.tpl` (add for S3/B2) | `/var/lib/secrets/restic-home-assistant-env` | None (next backup) |
| `home-assistant-matter-hub-token.tpl` | `/var/lib/secrets/home-assistant-matter-hub-token` | `home-assistant-matter-hub` |
| `secrets.yaml.tpl` | `/var/lib/home-assistant/secrets.yaml` | `podman-homeassistant` |

The templates ship with `<vault>` and `homeAsstPi-*` item names as placeholders. Replace them with the real vault,
item and field names before the first push; `op inject` rejects `<vault>`.

### 5.2 Pushing

From the repo on a Mac with the 1Password app unlocked:

```bash
hosts/homeAsstPi/push-secrets.sh
```

Expected result: one `wrote …` line per template, plus `restarted …` for those with a unit, and a 1Password approval
prompt on first use. Name templates (without `.tpl`) to push only those, for example
`hosts/homeAsstPi/push-secrets.sh secrets.yaml`. `PI_HOST=<address>` overrides the SSH destination.

- Rotation: change the value in 1Password, push that template.
- Adding a secret file: add the target to `secretTargets` in `modules/nixos/home-assistant.nix`, rebuild, add the
  template.
- Comments in templates must not contain secret-reference syntax: `op inject` resolves references anywhere in the file.
- [I] Anyone holding `mk5r`'s SSH key can overwrite these files without the sudo password, for example to point
  backups at another repository. The key is in 1Password and needs approval to use.

## 6. Backups

Nightly at 03:30 restic backs up the three state directories in §1, keeping 7 daily, 5 weekly and 12 monthly
snapshots. Home Assistant, the Matter server and the Hub are stopped while it runs, so the database and Matter state are
copied consistently. Until the repository and password files exist, the backup is skipped.

1. In 1Password, create the item the restic templates reference, with:
   - the repository location, for example `sftp:backup@nas.lan:/backups/homeAsstPi`;
   - a generated password.
2. For S3 or B2, add `secrets/restic-home-assistant-env.tpl` with one `VARIABLE=` line per credential, each value a
   reference, for example `AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY`.
3. Push them:

   ```bash
   hosts/homeAsstPi/push-secrets.sh restic-home-assistant-repository restic-home-assistant-password
   ```

   Expected result: two `wrote /var/lib/secrets/…` lines. Add `restic-home-assistant-env` to the list for S3/B2.

For SFTP, root's SSH key on the Pi must be authorized on the target.

Run the first backup, which also creates the repository:

```bash
sudo systemctl start restic-backups-home-assistant
```

Expected result: returns after the backup; `journalctl -u restic-backups-home-assistant` ends with a snapshot summary.

The `restic-home-assistant` command runs restic with the service's repository and password:

```bash
sudo restic-home-assistant snapshots
```

Expected result: a table of snapshots, each covering the three paths.

## 7. Day-to-day management

### 7.1 Changing the system

1. Edit the repo on a laptop, commit, push.
2. On the Pi, pull and rebuild:

   ```bash
   git -C ~/.config/dotfiles pull && sudo nixos-rebuild switch --flake ~/.config/dotfiles
   ```

   Expected result: ends with `Done. The new configuration is …`. Services whose definition changed restart.

Use `nixos-rebuild build` instead of `switch` to check a change without activating it.

### 7.2 YAML in git

- Put package files in `hosts/homeAsstPi/home-assistant/`, one topic per file (for example `climate.yaml`). Each file
  can hold any mix of `automation:`, `script:`, `input_boolean:`, `template:` and so on.
- A rebuild remounts the directory and restarts Home Assistant [I: the container definition changes with the
  directory's store path].
- Automations from packages show in the UI as read-only. To move a UI-made automation into git, copy its YAML from the
  editor into a package file, delete it in the UI, then rebuild.
- `!secret` looks up `/var/lib/home-assistant/secrets.yaml`, rendered from `secrets/secrets.yaml.tpl` (§5). Add the
  key to the template, push `secrets.yaml`, then rebuild if a package changed too.

### 7.3 Logs and service control

```bash
journalctl -u podman-homeassistant -f
```

Expected result: the live Home Assistant log. The same works for `matterjs-server`, `home-assistant-matter-hub` and
`restic-backups-home-assistant`.

```bash
sudo systemctl restart podman-homeassistant
```

Expected result: Home Assistant is back on port 8123 within about a minute.

### 7.4 People and access

| Who | Access |
|---|---|
| Household | Apple Home and Google Home household members. No Home Assistant account. |
| Automation authors | Home Assistant admin accounts. Their changes are UI state, covered by backups; promote lasting ones to git (§7.2). |
| Remote access | Not configured. Add Tailscale or Nabu Casa before exposing anything; never forward port 8123. |

## 8. Updates and long-term maintenance

### 8.1 Schedule

| When | Task | Section |
|---|---|---|
| Monthly, after the first week (`.1`/`.2` patch releases) | Update Home Assistant | §8.2 |
| Monthly | Update flake inputs (NixOS, Matter server, Matter Hub) | §8.3 |
| Monthly | Check the last backup and run `restic check` | §8.5 |
| Twice a year | Test a full restore into a scratch directory | §8.5 |
| Twice a year (May, November) | Move to the new NixOS release; check release notes | §8.4 |
| Yearly | Check the Pi bootloader EEPROM, SSD health and the Thread setup | §8.6 |

### 8.2 Home Assistant

1. Read the release notes' "Backward-incompatible changes" for every integration in use.
2. Back up: `sudo systemctl start restic-backups-home-assistant`.
3. Get the new digest on any machine with Nix:

   ```bash
   nix run nixpkgs#crane -- digest ghcr.io/home-assistant/home-assistant:2027.1.1
   ```

   Expected result: one line, `sha256:<64 hex characters>`. This is the multi-architecture digest; Podman picks the
   arm64 image from it.
4. Set `my.homeAssistant.image` to `ghcr.io/home-assistant/home-assistant:<version>@<digest>`, commit, rebuild (§7.1).
5. Check the log (§7.3) and Settings → System → Repairs.

Rollback: set the previous image line and rebuild. [I] Home Assistant migrates its database forward on upgrade and does
not migrate it back. After a rollback across a schema change, restore the pre-update snapshot (§9.2).

### 8.3 Flake inputs

`flake.lock` pins nixpkgs, home-manager and nixos-hardware for every host, including the Macs.

```bash
nix flake update --flake ~/.config/dotfiles
```

Expected result: `flake.lock` changes. Build each host before committing: `darwin-rebuild build` on each Mac,
`nixos-rebuild build` on the Pi.

- matterjs-server and Matter Hub versions come from nixpkgs. Home Assistant's Matter integration requires
  matterjs-server 1.4.0 or newer. Check what a lock gives:

  ```bash
  nix eval --raw ~/.config/dotfiles#nixosConfigurations.homeAsstPi.pkgs.matterjs-server.version
  ```

  Expected result: a version string such as `1.4.0`.
- Rollback: `sudo nixos-rebuild switch --rollback` returns to the previous generation. Older generations are listed by
  `sudo nix-env -p /nix/var/nix/profiles/system --list-generations`; garbage collection removes those older than
  30 days.

### 8.4 NixOS releases

- nixpkgs follows `nixpkgs-unstable`, so a new release needs no channel change. Read the release notes
  (`nixos/doc/manual/release-notes/` in nixpkgs) for changes to restic, Podman, systemd-networkd and the
  home-automation modules.
- Never change `system.stateVersion` or `my.user.homeStateVersion` (`26.11`). They record the release the Pi was first
  installed with.

### 8.5 Backups

```bash
sudo restic-home-assistant snapshots --latest 1
```

Expected result: a snapshot from the last night. An older date means the timer or a secret is missing (§5, §10).

```bash
sudo restic-home-assistant check --read-data-subset=5%
```

Expected result: `no errors were found`.

Restore test:

```bash
sudo restic-home-assistant restore latest --target /tmp/ha-restore-test
```

Expected result: `/tmp/ha-restore-test/var/lib/home-assistant/.storage/` exists. Delete the directory afterwards.

### 8.6 Hardware and platform

- **Kernel:** mainline Linux from nixpkgs (`boot.kernelPackages = pkgs.linuxPackages`), updated with the flake inputs.
- **Bootloader EEPROM:** [U] not updated by NixOS. Check and update it with `rpi-eeprom-update` from the
  `raspberrypi-eeprom` package.
- **Disk:** check SSD health with `nix-shell -p smartmontools --run 'sudo smartctl -a /dev/sda'` (USB adapters must
  pass SMART through).
- **Thread:** the Apple TV is the only border router. Adding a second (HomePod, Nest hub) keeps Thread devices
  reachable when the Apple TV is off.

## 9. Recovery

### 9.1 Rebuild on new hardware or a new disk

1. Build, flash and log in as in §3.2–§3.4.
2. Push all secrets from a Mac: `hosts/homeAsstPi/push-secrets.sh` (§5.2).
3. Restore (§9.2). The restored Home Assistant still accepts the Matter Hub token in 1Password, because it issued it.

### 9.2 Restore state

```bash
sudo systemctl stop podman-homeassistant matterjs-server home-assistant-matter-hub
```

Expected result: no output.

```bash
sudo restic-home-assistant restore latest --target /
```

Expected result: a summary of restored files. Use a snapshot ID instead of `latest` for an older state.

```bash
sudo systemctl start podman-homeassistant matterjs-server home-assistant-matter-hub
```

Expected result: Home Assistant and its Matter devices come back without re-pairing.
[I] systemd fixes ownership of the restored `/var/lib/private` directories on start.

## 10. Troubleshooting

| Symptom | Check | Fix |
|---|---|---|
| Thread devices unavailable, Wi-Fi Matter devices fine | `ip -6 route` lists a route for the Thread prefix via the Apple TV | Apple TV awake and on the same LAN; networkd running (`networkctl`) |
| Matter integration cannot connect | `systemctl status matterjs-server` | URL is `ws://localhost:5580/ws` |
| Bridge missing in Apple or Google Home | `systemctl status home-assistant-matter-hub`: "condition failed" | Token not pushed: `push-secrets.sh home-assistant-matter-hub-token` (§5.2) |
| Bridged devices unavailable | Hub log: authentication errors | Token revoked: create a new one, update 1Password, push it |
| No recent snapshot | `systemctl list-timers restic-backups-home-assistant`; unit status "condition failed" | Repository or password not pushed (§6) |
| Home Assistant down every night around 03:30 | Expected while the backup runs | None; move `services.restic.backups.home-assistant.timerConfig` in `default.nix` if the time matters |
| A YAML change has no effect | `journalctl -u podman-homeassistant` for config errors | Settings → System → Repairs lists invalid packages |
