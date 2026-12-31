# AMD Ryzen 5 2600 home server: Home Assistant and the UniFi Network application.
{ config, ... }:
{
  imports = [ ./hardware-configuration.nix ];

  boot.loader = {
    systemd-boot.enable = true;
    efi.canTouchEfiVariables = true;
  };

  my = {
    user.homeStateVersion = "26.11";

    homeAssistant = {
      enable = true;
      image = "ghcr.io/home-assistant/home-assistant:2026.12.1@sha256:fabc5f84d03dec802ed41cf744f6b66440d5b02a93ab5760d30e6b18d0abd630";
      packagesDir = ./home-assistant;
      matterServer.enable = true;
      matterHub.enable = true;
      backup.enable = true;
    };
  };

  # 6 TB HDD, prepared by hand. See README.
  fileSystems."/mnt/storage" = {
    device = "/dev/disk/by-label/storage";
    fsType = "ext4";
    options = [ "nofail" ];
  };
  # Without the drive these land on the system disk, under the empty mount point.
  systemd.tmpfiles.rules = [
    "d /mnt/storage/home-assistant 0750 root root -"
    "d /mnt/storage/${config.my.user.name} 0755 ${config.my.user.name} users -"
  ];
  # Home Assistant's default media directory
  virtualisation.oci-containers.containers.homeassistant.volumes = [
    "/mnt/storage/home-assistant:/media"
  ];
  systemd.services.podman-homeassistant.after = [ "mnt-storage.mount" ];

  # MongoDB is the module's default (mongodb-7_0). It is unfree, so it is built from source on the first switch.
  services.unifi = {
    enable = true;
    # Device adoption, STUN and discovery.
    openFirewall = true;
  };
  # UniFi web UI.
  networking.firewall.allowedTCPPorts = [ 8443 ];
  # Home Assistant's HomeKit Bridge: UI-created entries take ports from 21064 up, one per accessory-mode entry.
  networking.firewall.allowedTCPPortRanges = [
    {
      from = 21064;
      to = 21070;
    }
  ];

  system.stateVersion = "26.11";
}
