# Raspberry Pi 4 home server
{ inputs, pkgs, ... }:
{
  imports = [
    inputs.nixos-hardware.nixosModules.raspberry-pi-4
    ./hardware-configuration.nix
  ];

  # Mainline kernel comes from the binary cache; nixos-hardware's default Raspberry Pi kernel is built from source.
  boot.kernelPackages = pkgs.linuxPackages;

  # The firmware chainloads U-Boot, which reads the extlinux.conf NixOS writes. Used when building the SD image.
  hardware.raspberry-pi.firmware.uboot.enable = true;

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

  system.stateVersion = "26.11";
}
