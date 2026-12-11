# homeAsstPi

Raspberry Pi 4 running Home Assistant as the hub for the house. Apple Home and Google Home are the everyday apps.

- [§1 Overview](#1-overview)
- [§2 Install](#2-install)
- [§3 Home Assistant setup](#3-home-assistant-setup)
- [§4 Secrets](#4-secrets)
- [§5 Backups](#5-backups)
- [§6 Day-to-day](#6-day-to-day)
- [§7 Updates](#7-updates)
- [§8 Recovery](#8-recovery)
- [§9 Troubleshooting](#9-troubleshooting)

## 1. Overview

| Service | systemd unit | Port | State |
|---|---|---|---|
| Home Assistant (Podman, host network) | `podman-homeassistant` | 8123 | `/var/lib/home-assistant` |
| Matter server (matterjs-server) | `matterjs-server` | 5580, localhost | `/var/lib/private/matterjs-server` |
| Matter Hub (bridge to Apple/Google) | `home-assistant-matter-hub` | 5540; UI 8482, firewalled | `/var/lib/private/home-assistant-matter-hub` |
| Backup (restic, 03:30) | `restic-backups-home-assistant` | — | — |

Nix declares the OS, services, `configuration.yaml` and the YAML packages in `home-assistant/`. Everything set in the
Home Assistant UI (integrations, devices, users, dashboards) and the Matter pairings is state, covered by backups only.

## 2. Install

Requirements: Ethernet on the same LAN/VLAN as the Apple TV and Hue Bridge (Matter discovery doesn't cross VLANs); a
USB SSD rather than an SD card.

On a Mac with `nix.linux-builder.enable`, build and flash the image (it has the 1Password SSH key for `mk5r`):

```bash
nix build .#packages.aarch64-linux.homeAsstPi-sdImage
diskutil list external   # find /dev/diskN; it is erased
diskutil unmountDisk /dev/diskN && sudo /bin/dd if="$(echo result/sd-image/*.img)" of=/dev/rdiskN bs=4m && diskutil eject /dev/diskN
```

Boot the Pi, then:

```bash
ssh mk5r@homeasstpi   # or its IP
sudo passwd mk5r      # the image's sudo needs no password until the first rebuild
git clone https://github.com/mkantzer/dotfiles.git ~/.config/dotfiles
```

Add a DHCP reservation for the Pi on the router.

## 3. Home Assistant setup

Done in the apps and the UI; not in Nix.

1. Onboard at `http://homeasstpi:8123`.
2. Companion app on an iPhone: send the Apple Thread credentials to Home Assistant, so it can use the Apple TV as
   border router. [U] Option name unverified.
3. Add the Matter integration with server `ws://localhost:5580/ws`.
4. Create a long-lived access token (Profile → Security), save it in 1Password, push it:
   `hosts/homeAsstPi/push-secrets.sh home-assistant-matter-hub-token`.
5. Add Hue (factory-reset the house's bridge first), Nest, Abode, Roborock and VeSync.
6. Open the Hub UI (`ssh -L 8482:localhost:8482 homeasstpi`, then `http://localhost:8482`). Create one bridge on port
   5540, excluding devices already shared over Matter. Pair it in Apple Home and Google Home.
7. Pair Matter devices in Home Assistant first, then share them to Apple Home and Google Home.
8. Household members join Apple Home and Google Home. Only automation authors need Home Assistant accounts (admin).

## 4. Secrets

Values live in 1Password and on the Pi only. `secrets/<name>.tpl` holds 1Password references; `push-secrets.sh` (run
on a Mac) renders them with `op inject` and pipes each over SSH to `install-home-assistant-secret`, which writes the
target (mode 600) and restarts the unit that reads it. `mk5r` may run that helper via `sudo` without a password.

| Template | Target | Restarts |
|---|---|---|
| `restic-home-assistant-repository` | `/var/lib/secrets/…` | — |
| `restic-home-assistant-password` | `/var/lib/secrets/…` | — |
| `restic-home-assistant-env` (`GOOGLE_PROJECT_ID`) | `/var/lib/secrets/…` | — |
| `restic-home-assistant-gcs-key.json` | `/var/lib/secrets/…` | — |
| `home-assistant-matter-hub-token` | `/var/lib/secrets/…` | `home-assistant-matter-hub` |
| `secrets.yaml` | `/var/lib/home-assistant/secrets.yaml` | `podman-homeassistant` |

```bash
hosts/homeAsstPi/push-secrets.sh                 # all templates
hosts/homeAsstPi/push-secrets.sh secrets.yaml    # only these; PI_HOST=<address> overrides the host
```

- Replace the `<vault>` and `homeAsstPi-*` placeholders in the templates before the first push.
- Rotate: change the value in 1Password, push. New target: add it to `secretTargets` in
  `modules/nixos/home-assistant.nix`, rebuild, add the template.
- `op inject` resolves `op://` references anywhere, including comments.
- Anyone with `mk5r`'s SSH key can overwrite these files without the sudo password.

## 5. Backups

Nightly at 03:30, restic backs up the three state directories in §1 to a GCS bucket (7 daily, 5 weekly, 12 monthly).
Home Assistant and the Matter services stop while it runs. It is skipped until all four restic secrets are pushed.

1. In GCP: a bucket, and a service account with Storage Object Admin on it; create a JSON key.
2. In 1Password, item `homeAsstPi-restic`: `bucket`, `gcp-project-id`, `gcs-key` (the JSON) and a generated
   `password`. The repository path inside the bucket is `/homeAsstPi`.
3. Push the four `restic-home-assistant-*` templates, by name or with all others (§4).
4. First run, which creates the repository:

```bash
sudo systemctl start restic-backups-home-assistant
sudo restic-home-assistant snapshots
```

## 6. Day-to-day

```bash
git -C ~/.config/dotfiles pull && sudo nixos-rebuild switch --flake ~/.config/dotfiles   # apply repo changes
journalctl -u podman-homeassistant -f                                                     # logs (any unit in §1)
```

- YAML packages: one topic per file in `home-assistant/`; a rebuild restarts Home Assistant. Package automations are
  read-only in the UI; to keep a UI automation in git, move its YAML into a package and delete it in the UI.
- `!secret` reads `secrets.yaml`: add the key to `secrets/secrets.yaml.tpl` and push it.
- Remote access is not configured. Use Tailscale or Nabu Casa; never forward port 8123.

## 7. Updates

| When | Task |
|---|---|
| Monthly | Home Assistant image; flake inputs; check last backup and `restic check` |
| Twice a year | Restore test; read NixOS release notes (restic, Podman, networkd, home-automation modules) |
| Yearly | Pi bootloader EEPROM (`rpi-eeprom-update`, not done by NixOS), SSD health (`smartctl`) |

Home Assistant: read the release's backward-incompatible changes, back up, then set `my.homeAssistant.image` to
`ghcr.io/home-assistant/home-assistant:<version>@<digest>` and rebuild. Get the digest with:

```bash
nix run nixpkgs#crane -- digest ghcr.io/home-assistant/home-assistant:<version>
```

Rolling back the image after a database schema change needs the pre-update snapshot (§8).

Flake inputs: `nix flake update` affects every host, including the Macs; build each before committing. The Matter
server and Hub versions come from nixpkgs (Home Assistant needs matterjs-server ≥ 1.4.0). Roll back with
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

| Symptom | Cause / fix |
|---|---|
| Thread devices unavailable | `ip -6 route` should show the Thread prefix via the Apple TV; check the Apple TV and `networkctl` |
| Matter integration can't connect | `systemctl status matterjs-server`; URL `ws://localhost:5580/ws` |
| Bridge missing / "condition failed" | Hub token not pushed (§3 step 4) |
| Bridged devices unavailable | Token revoked: create, store, push a new one |
| No recent snapshot / "condition failed" | Restic repository or password not pushed (§5) |
| Home Assistant down around 03:30 | Expected during the backup |
| YAML change has no effect | Config errors in the log; Settings → System → Repairs |
