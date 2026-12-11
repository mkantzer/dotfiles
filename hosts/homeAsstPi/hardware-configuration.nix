# Disk layout of the NixOS aarch64 SD image (also when flashed to a USB SSD).
{
  fileSystems."/" = {
    device = "/dev/disk/by-label/NIXOS_SD";
    fsType = "ext4";
  };

  # USB SSD boot; nixos-hardware adds usb-storage, but without uas UAS-capable drives fall back to the slower driver.
  boot.initrd.availableKernelModules = [ "uas" ];
}
