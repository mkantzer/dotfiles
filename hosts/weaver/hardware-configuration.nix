# Drivers and disk layout. The installer labels the partitions `boot` and `nixos` (README §2).
{
  boot.initrd.availableKernelModules = [
    "nvme"
    "xhci_pci"
    "ahci"
    "usbhid"
    "usb_storage"
    "sd_mod"
  ];
  boot.kernelModules = [ "kvm-amd" ];

  # AMD microcode and NIC firmware (Realtek r8169).
  hardware.enableRedistributableFirmware = true;

  # Wake-on-LAN (magic packet) on the onboard NIC, matched by driver so the interface name doesn't matter. A matching
  # .link file replaces 99-default.link, so its naming policies are repeated here.
  systemd.network.links."40-onboard-wol" = {
    matchConfig.Driver = "r8169";
    linkConfig = {
      NamePolicy = "keep kernel database onboard slot path";
      AlternativeNamesPolicy = "database onboard slot path mac";
      MACAddressPolicy = "persistent";
      WakeOnLan = "magic";
    };
  };

  fileSystems."/" = {
    device = "/dev/disk/by-label/nixos";
    fsType = "ext4";
  };
  fileSystems."/boot" = {
    device = "/dev/disk/by-label/boot";
    fsType = "vfat";
    options = [
      "fmask=0077"
      "dmask=0077"
    ];
  };
}
