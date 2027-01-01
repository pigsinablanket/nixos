{ pkgs, config, ... }:

{
  imports = [
    ./hardware.nix

    ../../modules/gui/steam.nix
    ../../modules/gui/xmonad.nix
    ../../modules/services/docker.nix
    # ../../modules/services/mediawiki.nix
    # ../../modules/services/proxmox.nix
    ../../modules/services/ssh.nix
    ../../modules/system/boot.nix
    ../../modules/system/core.nix
    ../../modules/system/nix.nix
    ../../modules/system/users.nix
    ../../modules/system/zswap.nix
  ];

  programs.nano = {
    enable = true;
    nanorc = ''
      set tabstospaces
      set tabsize 2
    '';
  };

  networking.hostName = "pigs-laptop";
  networking.interfaces.wlan0.useDHCP = true;

  # Disable iwlwifi power saving to prevent firmware queue-stuck crashes
  boot.extraModprobeConfig = ''
    options iwlmvm power_save=N
  '';

  zswap.enable = true;

  # nfs
  boot.supportedFilesystems = [ "nfs" ];
  fileSystems."/mnt/pigs" = {
    device = "192.168.1.140:/pigs";
    fsType = "nfs";
    options = [
      "x-systemd.automount"
      "noauto"
      "x-systemd.idle-timeout=60"
    ];
  };

  services.libinput = {
    enable = true;
    touchpad.tapping = false;
    touchpad.naturalScrolling = false;
    touchpad.scrollMethod = "twofinger";
    touchpad.disableWhileTyping = true;
    touchpad.clickMethod = "clickfinger";
  };

  # display
  services.xserver = {
    dpi = 110;
  };
  #  videoDrivers = [ "nvidia" ];

  #  config = ''
  #    Section "Device"
  #        Identifier  "Intel Graphics"
  #        Driver      "modesetting"
  #        Option      "TearFree"        "true"
  #        Option      "SwapbuffersWait" "true"
  #        BusID       "PCI:0:2:0"
  #    EndSection

  #    Section "Device"
  #        Identifier "nvidia"
  #        Driver "nvidia"
  #        BusID "PCI:1:0:0"
  #        Option "AllowEmptyInitialConfiguration"
  #    EndSection
  #  '';
  #  screenSection = ''
  #    Option         "metamodes" "nvidia-auto-select +0+0 {ForceFullCompositionPipeline=On}"
  #    Option         "AllowIndirectGLXProtocol" "off"
  #    Option         "TripleBuffer" "on"
  #  '';
  #};

  #hardware.nvidia.prime = {
  #  sync.enable = true;
  #  nvidiaBusId = "PCI:1:0:0";
  #  intelBusId = "PCI:0:2:0";
  #};

  #hardware.nvidia.package = pkgs.linuxPackages.nvidia_x11_legacy470;
  #nixpkgs.config.nvidia.acceptLicense = true;

  # Agenix secrets
  age.secrets."tailscale-auth-key" = {
    file = ./secrets/tailscale-auth-key.age;
    owner = "root";
  };

  # # Tailscale client (connects to remote Headscale)
  # services.tailscale = {
  #   enable = true;
  #   authKeyFile = config.age.secrets."tailscale-auth-key".path;
  #   extraUpFlags = [
  #     "--login-server=https://home.pigs.dev"
  #   ];
  #   openFirewall = true;
  # };

  system.stateVersion = "24.11";
}
