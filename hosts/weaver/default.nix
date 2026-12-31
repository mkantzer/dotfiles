# AMD Ryzen 5 2600 home server: Home Assistant and the UniFi Network application.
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
