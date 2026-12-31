{
  config,
  lib,
  pkgs,
  ...
}:

let

  cfg = config.zswap;

in

{
  ###### interface

  options = {

    zswap = {

      enable = lib.mkOption {
        default = false;
        type = lib.types.bool;
        description = ''
          Enable zswap, a lightweight compressed cache for swap pages.
          See [
          https://www.kernel.org/doc/Documentation/vm/zswap.txt
          ] (https://www.kernel.org/doc/Documentation/vm/zswap.txt)
        '';
      };

      maxPoolPercent = lib.mkOption {
        default = 20;
        type = lib.types.int;
        description = ''
          The maximum percentage of memory that the compressed pool can occupy.
        '';
      };

      compressor = lib.mkOption {
        default = "zstd";
        example = "lzo";
        type =
          with lib.types;
          either (enum [
            "842"
            "lzo"
            "lz4"
            "lz4hc"
            "zstd"
          ]) str;
        description = ''
          Compression algorithm. `lzo` has good compression,
          but is slow. `lz4` has bad compression, but is fast.
          `zstd` is both good compression and fast.
        '';
      };

      # NOTE: the `zpool` option was removed: kernel 6.15 dropped the
      # zbud/z3fold backends and kernel 6.18 removed the zpool layer
      # entirely ("mm: zswap: interact directly with zsmalloc").
      # zsmalloc is the only (and default) backend now, and
      # /sys/module/zswap/parameters/zpool no longer exists on >= 6.18.

      acceptThresholdPercent = lib.mkOption {
        default = 90;
        type = lib.types.int;
        description = ''
          Sets the threshold at which zswap would start accepting pages again
          after it became full.
        '';
      };
    };

  };

  #  warnings = lib.optional (config.swapDevices == []) "WARNING: zswap is enabled but no active swap device found.";

  config = lib.mkMerge [

    (lib.mkIf cfg.enable {
      boot.kernelParams = [ "zswap.enabled=1" ];

      system.activationScripts.zswap-activate = ''
        echo ${toString cfg.maxPoolPercent} > /sys/module/zswap/parameters/max_pool_percent
        echo ${cfg.compressor} > /sys/module/zswap/parameters/compressor
        echo ${toString cfg.acceptThresholdPercent} > /sys/module/zswap/parameters/accept_threshold_percent
        echo "Y" > /sys/module/zswap/parameters/enabled
      '';
    })

    (lib.mkIf (!cfg.enable) {
      system.activationScripts.zswap-activate = ''
        echo N > /sys/module/zswap/parameters/enabled
      '';
    })

  ];

}
