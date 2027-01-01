{
  pkgs,
  pkg,
  lib,
  ...
}:

{
  programs.steam.enable = true;
  nixpkgs.config.allowUnfreePredicate =
    pkg:
    builtins.elem (lib.getName pkg) [
      "steam"
      "steam-original"
      "steam-runtime"
    ];

  programs.steam = {
    remotePlay.openFirewall = true; # Open ports in the firewall for Steam Remote Play
    dedicatedServer.openFirewall = true; # Open ports in the firewall for Source Dedicated Server
  };

  programs.steam.extraCompatPackages = with pkgs; [
    proton-ge-bin
  ];

  programs.gamemode.enable = true;
}
