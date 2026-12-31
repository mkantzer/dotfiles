# weaver

AMD Ryzen 5 2600 server (GTX 1050 Ti, 49152MB DDR4) running Home Assistant as the hub for the house, and the UniFi
Network application. Apple Home and Google Home are the everyday apps.

- [weaver](#weaver)
  - [1. Overview](#1-overview)
  - [2. Install](#2-install)
  - [3. Home Assistant setup](#3-home-assistant-setup)
  - [4. Secrets](#4-secrets)
  - [5. Backups](#5-backups)
  - [6. Day-to-day](#6-day-to-day)
  - [7. Updates](#7-updates)
  - [8. Recovery](#8-recovery)
  - [9. Troubleshooting](#9-troubleshooting)

## 1. Overview

| Service                                  | systemd unit                    | Port                                       | State                                        |
|------------------------------------------|---------------------------------|--------------------------------------------|----------------------------------------------|
| Home Assistant (Podman, host network)    | `podman-homeassistant`          | 8123                                       | `/var/lib/home-assistant`                    |
| Matter server (matterjs-server)          | `matterjs-server`               | 5580, localhost                            | `/var/lib/private/matterjs-server`           |
| Matter Hub (bridge to Apple/Google)      | `home-assistant-matter-hub`     | 5540; UI 8482, firewalled                  | `/var/lib/private/home-assistant-matter-hub` |
| Backup (restic, 03:30)                   | `restic-backups-home-assistant` | —                                          | —                                            |
| UniFi Network application (with MongoDB) | `unifi`                         | UI 8443; devices 8080, 3478/udp, 10001/udp | `/var/lib/unifi`                             |

Nix declares the OS, services, `configuration.yaml` and the YAML packages in `home-assistant/`. Everything set in the
Home Assistant UI (integrations, devices, users, dashboards) and the Matter pairings is state, covered by backups only.

## 2. Install

Requirements: Ethernet on the same LAN/VLAN as the Apple TV, Hue Bridge and UniFi devices (Matter and UniFi discovery
don't cross VLANs).

BIOS: UEFI boot; Advanced → AMD CBS → Zen Common Options → Power Supply Idle Control → Typical Current Idle (prevents
Ryzen idle freezes). Keep the graphics card in: the 2600 has no integrated graphics. For Wake-on-LAN: Advanced → ACPI
Configuration → PCIE Devices Power On → Enabled, and Deep Sleep → Disabled.

Boot the NixOS minimal installer from USB, then at its console (the disk is erased; check its name with `lsblk`):

```bash
sudo parted -s /dev/nvme0n1 -- mklabel gpt mkpart boot fat32 1MiB 1GiB set 1 esp on mkpart nixos ext4 1GiB 100%
sudo mkfs.fat -F 32 -n boot /dev/nvme0n1p1
sudo mkfs.ext4 -L nixos /dev/nvme0n1p2
sudo mount /dev/disk/by-label/nixos /mnt
sudo mount --mkdir -o umask=077 /dev/disk/by-label/boot /mnt/boot
sudo nixos-install --flake github:mkantzer/dotfiles#weaver --no-root-passwd
sudo nixos-enter --root /mnt -c 'passwd mk5r'
```

Reboot, then from a Mac (the 1Password SSH key is authorized for `mk5r`):

```bash
ssh weaver   # or its IP
git clone https://github.com/mkantzer/dotfiles.git ~/.config/dotfiles
```

The first switch builds MongoDB from source (unfree, so not in the binary cache), which takes a while. Add a DHCP
reservation for weaver on the router.

Storage HDD (6 TB, mounted at `/mnt/storage`):

- `home-assistant/` is Home Assistant's `/media`
- `mk5r/` belongs to `mk5r`.

First time preparation:

```bash
sudo wipefs -a /dev/sda
nix-shell -p parted --run 'sudo parted -s /dev/sda -- mklabel gpt mkpart storage ext4 1MiB 100%'
sudo mkfs.ext4 -m 0 -L storage /dev/sda1
```

## 3. Home Assistant setup

Done in the apps and the UI; not in Nix.

1. Onboard at `http://weaver:8123`.
2. Companion app on an iPhone: send the Apple Thread credentials to Home Assistant, so it can use the Apple TV as
   border router. [U] Option name unverified.
3. Add the Matter integration with server `ws://localhost:5580/ws`.
4. Create a long-lived access token (Profile → Security), save it in 1Password, push it:
   `hosts/weaver/push-secrets.sh home-assistant-matter-hub-token`.
5. Add Hue (factory-reset the house's bridge first), Nest, Abode, Roborock and VeSync.
6. Open the Hub UI (`ssh -L 8482:localhost:8482 weaver`, then `http://localhost:8482`). Create one bridge on port
   5540, excluding devices already shared over Matter. Pair it in Apple Home and Google Home.
7. Pair Matter devices in Home Assistant first, then share them to Apple Home and Google Home.
8. Household members join Apple Home and Google Home. Only automation authors need Home Assistant accounts (admin).

UniFi: open `https://weaver:8443` (self-signed certificate) and run the setup wizard. Devices on the same LAN appear for
adoption. For others, SSH to the device and run `set-inform http://weaver:8080/inform`.

## 4. Secrets

Values live in 1Password and on weaver only. `secrets/<name>.tpl` holds 1Password references; `push-secrets.sh` (run
on a Mac) renders them with `op inject` and pipes each over SSH to `install-home-assistant-secret`, which writes the
target (mode 600) and restarts the unit that reads it. `mk5r` may run that helper via `sudo` without a password.

| Template                                          | Target                                 | Restarts                    |
|---------------------------------------------------|----------------------------------------|-----------------------------|
| `restic-home-assistant-repository`                | `/var/lib/secrets/…`                   | —                           |
| `restic-home-assistant-password`                  | `/var/lib/secrets/…`                   | —                           |
| `restic-home-assistant-env` (`GOOGLE_PROJECT_ID`) | `/var/lib/secrets/…`                   | —                           |
| `restic-home-assistant-gcs-key.json`              | `/var/lib/secrets/…`                   | —                           |
| `home-assistant-matter-hub-token`                 | `/var/lib/secrets/…`                   | `home-assistant-matter-hub` |
| `secrets.yaml`                                    | `/var/lib/home-assistant/secrets.yaml` | `podman-homeassistant`      |

```bash
hosts/weaver/push-secrets.sh                 # all templates
hosts/weaver/push-secrets.sh secrets.yaml    # only these; WEAVER_HOST=<address> overrides the host
```

- Rotate: change the value in 1Password, push. New target: add it to `secretTargets` in
  `modules/nixos/home-assistant.nix`, rebuild, add the template.
- `op inject` resolves `op://` references anywhere, including comments.
- Anyone with `mk5r`'s SSH key can overwrite these files without the sudo password.

## 5. Backups

Nightly at 03:30, restic backs up the three state directories in §1 to a GCS bucket (7 daily, 5 weekly, 12 monthly).
Home Assistant and the Matter services stop while it runs. It is skipped until all four restic secrets are pushed.

1. In GCP: a bucket, and a service account with Storage Object Admin on it; create a JSON key.
2. In 1Password, item `Home Assistant`, section `Restic Backups`: `bucket`, `gcp-project-id`,
   `service-account-key-json` and a generated `password`. The repository path inside the bucket is `/homeAsstPi`.
3. Push the four `restic-home-assistant-*` templates, by name or with all others (§4).
4. First run, which creates the repository:

```bash
sudo systemctl start restic-backups-home-assistant
sudo restic-home-assistant snapshots
```

UniFi state (`/var/lib/unifi`) is not in this backup. Use UniFi's own scheduled backups (Settings → System → Backups).

## 6. Day-to-day

```bash
weaverdrs                                # apply repo changes: on weaver, or from a Mac (builds and activates on weaver)
journalctl -u podman-homeassistant -f    # logs (any unit in §1)
nix run nixpkgs#wakeonlan -- <MAC>       # power on from the LAN; MAC from `ip link` on weaver
```

- YAML packages: one topic per file in `home-assistant/`; a rebuild restarts Home Assistant. Package automations are
  read-only in the UI; to keep a UI automation in git, move its YAML into a package and delete it in the UI.
- `!secret` reads `secrets.yaml`: add the key to `secrets/secrets.yaml.tpl` and push it.
- Remote access is not configured. Use Tailscale or Nabu Casa; never forward port 8123.

## 7. Updates

| When         | Task                                                                                       |
|--------------|--------------------------------------------------------------------------------------------|
| Monthly      | Home Assistant image; flake inputs; check last backup and `restic check`                   |
| Twice a year | Restore test; read NixOS release notes (restic, Podman, networkd, home-automation modules) |
| Yearly       | Motherboard BIOS, SSD health (`smartctl`)                                                  |

Home Assistant: read the release's backward-incompatible changes, back up, then set `my.homeAssistant.image` to
`ghcr.io/home-assistant/home-assistant:<version>@<digest>` and rebuild. Get the digest with:

```bash
nix run nixpkgs#crane -- digest ghcr.io/home-assistant/home-assistant:<version>
```

Rolling back the image after a database schema change needs the pre-update snapshot (§8).

Flake inputs: `nix flake update` affects every host, including the Macs; build each before committing. The Matter
server, Hub and UniFi versions come from nixpkgs (Home Assistant needs matterjs-server ≥ 1.4.0); a MongoDB update
rebuilds it from source. Roll back with
`sudo nixos-rebuild switch --rollback`. Never change `system.stateVersion` or `my.user.homeStateVersion`.

Old Home Assistant images are removed monthly (`podman-image-prune.timer`).

## 8. Recovery

New disk or hardware: install (§2), push all secrets (§4), then restore:

```bash
sudo systemctl stop podman-homeassistant matterjs-server home-assistant-matter-hub
sudo restic-home-assistant restore latest --target /    # or a snapshot ID
sudo systemctl start podman-homeassistant matterjs-server home-assistant-matter-hub
```

Matter devices and the Hub token keep working; nothing needs re-pairing.

## 9. Troubleshooting

| Symptom                                 | Cause / fix                                                                                       |
|-----------------------------------------|---------------------------------------------------------------------------------------------------|
| Thread devices unavailable              | `ip -6 route` should show the Thread prefix via the Apple TV; check the Apple TV and `networkctl` |
| Matter integration can't connect        | `systemctl status matterjs-server`; URL `ws://localhost:5580/ws`                                  |
| Bridge missing / "condition failed"     | Hub token not pushed (§3 step 4)                                                                  |
| Bridged devices unavailable             | Token revoked: create, store, push a new one                                                      |
| No recent snapshot / "condition failed" | Restic repository or password not pushed (§5)                                                     |
| Home Assistant down around 03:30        | Expected during the backup                                                                        |
| YAML change has no effect               | Config errors in the log; Settings → System → Repairs                                             |
| Freezes when idle                       | BIOS Power Supply Idle Control (§2)                                                               |
| UniFi device not adopting               | Same LAN as weaver; else `set-inform` (§3); ports 8080 and 10001/udp                              |
