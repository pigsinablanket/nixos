{ pkgs, ... }:

{
  time.timeZone = "America/Los_Angeles";

  fonts = {
    enableDefaultPackages = true;
    packages = with pkgs; [
      nerd-fonts.inconsolata
      powerline-fonts
    ];
  };

  programs.fish.enable = true;

  networking.networkmanager.enable = true;

  environment.systemPackages = with pkgs; [
    coreutils
    dig
    fd
    fish
    git
    gnumake
    htop
    jq
    lshw
    lsof
    mosh
    pciutils
    rlwrap
    silver-searcher-ng
    unzip
    usbutils
    wget
    zip
    tcpdump
    iftop
    home-manager
    net-tools
    lm_sensors
    dmidecode
    disko
    smartmontools
    tmux
    rip2
    openssl
    agenix-cli

    # pi coding agent: wrapped so node/python are on PATH for extensions
    # that shell out to them
    (writeShellScriptBin "pi" ''
      export PATH=${nodejs}/bin:${python3}/bin:$PATH
      exec ${pi-coding-agent}/bin/pi "$@"
    '')
  ];
}
