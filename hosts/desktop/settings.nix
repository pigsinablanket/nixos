{
  pkgs,
  lib,
  config,
  inputs,
  unstable,
  llmAgent,
  ...
}:

let
  latestLlamaCpp =
    (pkgs.llama-cpp.override {
      cudaSupport = true;
      blasSupport = true;
    }).overrideAttrs
      (oldAttrs: rec {
        # version = "10588";
        # b13694: first pin new enough for Muse Glimmer 1.5 (Inkling 2 tokenizer,
        # merged 2026-11-15; b10588 fails with "unknown pre-tokenizer type: 'inkling2'")
        version = "13694";
        src = pkgs.fetchFromGitHub {
          owner = "ggml-org";
          repo = "llama.cpp";
          tag = "b${version}";
          hash = "sha256-FSgm5J+vv8g2ekRwJMU3poUQsYv8s+QhKMf8IyOZXnc=";
          leaveDotGit = true;
          postFetch = ''
            git -C "$out" rev-parse --short HEAD > $out/COMMIT
            find "$out" -name .git -print0 | xargs -0 rm -rf
          '';
        };
        # b13694's ui/apps/chat lockfile differs from the package's v1.1.1 pin.
        npmDepsHash = "sha256-DTRhawes52okfj8z8F5fhrU7KeAOUoxyAcb1xaaRyiw=";
        # Skip the upstream test suite — we only need the server binaries.
        doCheck = false;
        cmakeFlags =
          # The package hardcodes v1.1.1's build number/commit (informational only:
          # llama-server --version, /props) — rewrite them to match the real pin.
          builtins.map (f: builtins.replaceStrings [ "12977" "1579b02" ] [ version "e859fd9" ] f) (
            builtins.filter (f: !(lib.hasPrefix "-DGGML_NATIVE=" f)) (oldAttrs.cmakeFlags or [ ])
          )
          ++ [ (lib.cmakeBool "GGML_NATIVE" true) ];
        preConfigure = ''
          export NIX_ENFORCE_NO_NATIVE=0
          ${oldAttrs.preConfigure or ""}
        '';
      });

  llamaServer = lib.getExe' latestLlamaCpp "llama-server";
  # Basalt engine (sm_86 fork), single-model build via the path: flake input;
  # its own flake.lock makes the derivation match a local nix build there.
  basaltServe = "${inputs.basalt.packages.x86_64-linux.qwen4exp}/bin/basalt";
  # vllmServer = lib.getExe' pkgs.python313Packages.vllm "vllm";
in
{
  imports = [
    ./hardware.nix

    ../../modules/gui/steam.nix
    ../../modules/gui/xmonad.nix
    ../../modules/services/docker.nix
    ../../modules/services/ssh.nix
    ../../modules/system/boot.nix
    ../../modules/system/core.nix
    ../../modules/system/nix.nix
    ../../modules/system/users.nix
    ../../modules/system/zswap.nix
    ../../modules/services/searxng.nix
    ../../modules/services/crawl4ai
    ../../modules/services/porkbun-ddns.nix
    # ../../modules/services/readmeabook.nix
    #    ../../modules/services/headscale.nix
  ];

  # Agenix secrets
  age.secrets."searxng-secret" = {
    file = ./secrets/searxng-secret.age;
    owner = "searx";
    group = "searx";
  };

  age.secrets."crawl4ai-secret" = {
    file = ./secrets/crawl4ai-secret.age;
    owner = "root";
  };

  age.secrets."grafana-secret" = {
    file = ./secrets/grafana-secret.age;
    owner = "grafana";
    group = "grafana";
  };

  age.secrets."porkbun-api-key" = {
    file = ./secrets/porkbun-api-key.age;
    owner = "root";
  };

  age.secrets."porkbun-secret-key" = {
    file = ./secrets/porkbun-secret-key.age;
    owner = "root";
  };

  age.secrets."tailscale-auth-key" = {
    file = ./secrets/tailscale-auth-key.age;
    owner = "root";
  };

  # readmeabook secrets — re-enable together with services.readmeabook
  # (the readmeabook user/group only exists while the service is enabled)
  # age.secrets."readmeabook-env" = {
  #   file = ./secrets/readmeabook-env.age;
  #   owner = "readmeabook";
  #   group = "readmeabook";
  # };
  #
  # age.secrets."readmeabook-pg-passwd" = {
  #   file = ./secrets/readmeabook-pg-passwd.age;
  #   owner = "root";
  # };

  # Inject searxng secret via environment file
  services.searx.environmentFile = config.age.secrets."searxng-secret".path;

  # crawl4ai: LAN-facing crawler API, token-gated (CRAWL4AI_API_TOKEN in the
  # secret). Reuses the overlay-applied python313Packages (shared CUDA torch).
  services.crawl4ai = {
    enable = true;
    listenAddress = "0.0.0.0";
    port = 11500;
    openFirewall = true;
    tokenFile = config.age.secrets."crawl4ai-secret".path;
  };

  system.stateVersion = "24.11";
  networking.hostName = "pigs-desktop";

  # Headscale tailnet (control plane + local tailscale client)
  # services.headscale-setup.enable = true;

  zramSwap = {
    enable = true;

    # Single device is recommended and sufficient
    swapDevices = 1;

    # 22% of 128GB ≈ 28GB of zram — enough to absorb compilation bursts
    # without wasting address space. zstd on compiler memory gets ~3-4x
    # compression so effective headroom is ~80-100GB of burst.
    memoryPercent = 22;

    # Hard cap as a safety net — zstd can be CPU-hungry under extreme
    # pressure, and you don't want zram itself becoming a bottleneck
    memoryMax = 30 * 1024 * 1024 * 1024; # 30GB in bytes

    # zstd: best compression ratio for compiler workloads (AST, IR, etc.)
    # lz4 would be faster to compress/decompress but worse ratio — not
    # worth it here since you're not swap-bound during inference
    algorithm = "zstd";

    # High priority so zram is always preferred over any disk swap
    # Default is 5; keeping it explicit
    priority = 100;

    # No writeback device — as discussed, disk swap isn't worth it
    # for your use case
    writebackDevice = null;
  };

  # zswap.enable = true;

  nixpkgs.config.problems.handlers = {
    flashinfer.broken = "ignore"; # or "warn" if you want to see a warning
    # crawl4ai lists patchright as a dependency but it is marked broken
    # upstream (and is removed from the install via pythonRemoveDeps)
    patchright.broken = "warn";
  };

  nixpkgs.config = {
    allowUnfree = true;
    cudaSupport = true;
    cudaCapabilities = [ "8.6" ];
    cudaForwardCompat = false;
  };

  nix.settings = {
    cores = 64; # per-job parallelism (make -j)
    max-jobs = 16; # only 1 derivation building at a time
    substituters = [
      "https://cache.nixos-cuda.org"
    ];
    trusted-public-keys = [
      "cache.nixos-cuda.org:74DUi4Ye579gUqzH4ziL9IyiJBlDpMRn9MBN8oNan9M="
    ];
  };

  nixpkgs.overlays = [
    (
      final: prev:
      let
        mineruVlUtils = prev.python313.pkgs.buildPythonPackage {
          pname = "mineru_vl_utils";
          version = "0.2.6";
          src = prev.fetchFromGitHub {
            owner = "opendatalab";
            repo = "mineru-vl-utils";
            rev = "mineru_vl_utils-0.2.7-released";
            sha256 = "3066a66bd3786d98742eb5bfa5847e8f6f43e2078f83b168d4012899f372e237";
          };
          format = "pyproject";
          nativeBuildInputs = with prev.python313.pkgs; [
            setuptools
            wheel
          ];
          dependencies = with prev.python313.pkgs; [
            httpx
            httpx-retries
            aiofiles
            pillow
            pydantic
            loguru
          ];
          doCheck = true;
        };
      in
      {
        # Flaky timing test (test_process_delayed_stdio__not_paused__no_stdin) fails
        # under the sandbox on python3.14; blocks the searxng dependency chain.
        uvloop = prev.uvloop.overridePythonAttrs (old: {
          doCheck = false;
        });
        "cuda12.9-libnvshmem" = prev."cuda12.9-libnvshmem".overrideAttrs (old: {
          cmakeFlags = (old.cmakeFlags or [ ]) ++ [
            "-DNVSHMEM_BUILD_EXAMPLES=OFF"
            "-DNVSHMEM_BUILD_TESTS=OFF"
          ];
        });
        magma = prev.magma.overrideAttrs (_: {
          doCheck = false;
        });
        magma-cuda = prev.magma-cuda.overrideAttrs (_: {
          doCheck = false;
        });
        bind = prev.bind.overrideAttrs (_: {
          doCheck = false;
        });
        # D-Bus test suite cannot pass in the Nix sandbox. Pulled in via
        # crawl4ai -> alphashape -> geopandas -> pyarrow -> arrow-cpp (check input)
        # -> azurite -> libsecret.
        libsecret = prev.libsecret.overrideAttrs (_: {
          doCheck = false;
        });
        tdb = prev.tdb.override { python3 = final.python313; };
        ldb = prev.ldb.override { python3 = final.python313; };
        talloc = prev.talloc.override { python3 = final.python313; };
        tevent = prev.tevent.override { python3 = final.python313; };

        python313 = prev.python313.override {
          packageOverrides = pyFinal: pyPrev: {
            coloredlogs = pyPrev.coloredlogs.overridePythonAttrs (old: {
              doCheck = false;
            });
            sse-starlette = pyPrev.sse-starlette.overridePythonAttrs (old: {
              doCheck = false;
              dependencies = (old.dependencies or [ ]) ++ [ pyFinal.starlette ];
            });
            cuda-pathfinder = pyPrev.cuda-pathfinder.overridePythonAttrs (old: {
              doCheck = false;
            });
            jupyter-server = pyPrev.jupyter-server.overridePythonAttrs (old: {
              doCheck = false;
            });
            jupyterlab = pyPrev.jupyterlab.overridePythonAttrs (old: {
              doCheck = false;
              dependencies = (old.dependencies or [ ]) ++ [ pyFinal.jupyterlab-server ];
            });
            torch =
              let
                torchWithCuda = pyPrev.torch.override {
                  cudaSupport = true;
                  cudaPackages = final.cudaPackages;
                };
              in
              torchWithCuda.overridePythonAttrs (old: {
                doCheck = false;
                doInstallCheck = false;
                env = (old.env or { }) // {
                  TORCH_CUDA_ARCH_LIST = "8.6";
                };
              });
            # vllm = let
            #   vllmFast = pyPrev.vllm.override {
            #     cudaSupport = true;
            #     cudaPackages = final.cudaPackages;
            #   };
            #   triton-src = final.fetchFromGitHub {
            #     owner = "triton-lang";
            #     repo = "triton";
            #     rev = "v3.5.0";
            #     hash = "sha256-F6T0n37Lbs+B7UHNYzoIQHjNNv3TcMtoXjNrT8ZUlxY=";
            #   };
            # in
            #   vllmFast.overridePythonAttrs (old: {
            #     dependencies = (old.dependencies or []) ++ [ pyFinal.triton mineruVlUtils ];
            #     env.NIX_BUILD_CORES = "48";
            #     env.MAX_JOBS = "48";
            #     env.VLLM_TARGET_DEVICE = "cuda";
            #     env.CMAKE_ARGS = builtins.concatStringsSep " " [
            #       "-DFETCHCONTENT_SOURCE_DIR_TRITON_KERNELS=${triton-src}"
            #       "-DFETCHCONTENT_FULLY_DISCONNECTED=ON"
            #     ];
            #   });
            triton = pyPrev.triton.overridePythonAttrs (old: {
              doCheck = false;
              preConfigure = ''
                export MAX_JOBS=1
              '';
              passthru = (old.passthru or { }) // {
                override = attrs: pyPrev.triton.override attrs;
              };
            });
            # triton-cuda = pyPrev.triton-cuda.overridePythonAttrs (old: {
            #   doCheck = false;
            #   preConfigure = ''
            #     export MAX_JOBS=1
            # '';
            # });
            mistral-common = pyPrev.mistral-common.overridePythonAttrs (old: rec {
              doCheck = false;
              version = "1.10.0";
              src = prev.fetchPypi {
                pname = "mistral_common";
                inherit version;
                sha256 = "sha256-5Fb/EB7b38CUA57Gwm99D3M1Zyl5jWKKbm6Ww5FxR7w=";
              };
            });
            # check suite drags in datasets -> pyarrow -> arrow-cpp -> azurite ->
            # libsecret (whose D-Bus tests are broken on this rev); not needed
            # for crawl4ai, which only uses tokenizers at runtime.
            tokenizers = pyPrev.tokenizers.overridePythonAttrs (old: {
              doCheck = false;
            });
            # Flaky concurrency test (test_strict_soft_doorway_preserves_every_claim_cleanup_error)
            filelock = pyPrev.filelock.overridePythonAttrs (old: {
              doCheck = false;
            });
            # Sandbox-incompatible cached-filesystem tests (test_filecache_with_checks, test_expiry)
            fsspec = pyPrev.fsspec.overridePythonAttrs (old: {
              doCheck = false;
            });
          };
        };
        python313Packages = final.python313.pkgs;
        # Ensure python3Packages (used by open-webui and other packages) points to
        # the same overridden set so they share torch/vllm/triton builds.
        python3Packages = final.python313.pkgs;
      }
    )
  ];

  environment.systemPackages = with pkgs; [
    nvtop
    lsfg-vk
    lsfg-vk-ui
    mangohud
    vulkan-tools
  ];

  # Define VPN network namespace
  vpnNamespaces.wg = {
    enable = true;
    wireguardConfigFile = "/media/data/.secret/wg.conf";
    accessibleFrom = [
      "192.168.1.0/24"
    ];
    portMappings = [
      {
        from = 9091;
        to = 9091;
      }
    ];
    openVPNPorts = [
      {
        port = 60729;
        protocol = "both";
      }
    ];
  };

  # Add systemd service to VPN network namespace
  systemd.services.transmission.vpnConfinement = {
    enable = true;
    vpnNamespace = "wg";
  };

  # Watchdog: the wg tunnel can silently die (e.g. after power events) and
  # wg.service only runs at boot. Ping from the namespace periodically and
  # restart wg.service if there's no connectivity.
  # Commented out: `systemd.timers.*.unit` / `onUnitActiveSec` no longer exist on nixos-unstable.
  # systemd.services.wg-watchdog-check = {
  #   description = "Check wg namespace connectivity";
  #   serviceConfig.ExecStart = ''
  #     ! ip netns exec wg ping -c 2 -W 3 1.1.1.1 && systemctl restart wg.service
  #   '';
  # };
  #
  # systemd.timers.wg-watchdog-check = {
  #   wantedBy = [ "timers.target" ];
  #   onUnitActiveSec = "15min";
  #   unit = "wg-watchdog-check.service";
  # };

  services.transmission = {
    enable = true;
    package = pkgs.transmission_4;
    settings.download-dir = "/media/data/torrents";
    settings.incomplete-dir = "/media/data/torrents/incomplete";
    group = "media";
    settings = {
      "rpc-bind-address" = "192.168.15.1"; # "10.2.0.2"; # Bind RPC/WebUI to VPN network namespace address

      "rpc-whitelist" = "127.0.0.1,192.168.1.*,192.168.15.5"; # Access from other machines on specific subnet

      # Transmission category: files land straight in the audiobook library
      audiobooks = {
        download-dir = "/media/data/media/audiobooks";
        incomplete-dir = "/media/data/media/audiobooks/incomplete";
      };
      category-order = [ "audiobooks" ];
    };
  };

  services.radarr = {
    enable = true;
    openFirewall = true;
    group = "media";
  };

  services.sonarr = {
    enable = true;
    openFirewall = true;
    group = "media";
  };

  services.prowlarr = {
    enable = true;
    openFirewall = true;
  };

  services.seerr = {
    enable = true;
    openFirewall = true;
  };

  services.flaresolverr = {
    enable = true;
    openFirewall = true;
  };

  services.jellyfin = {
    enable = true;
    openFirewall = true;
    group = "media";
  };

  services.audiobookshelf = {
    enable = true;
    host = "0.0.0.0";
    port = 13556;
    openFirewall = true;
  };

  # ReadMeABook — audiobook request manager (Prowlarr -> transmission -> Audiobookshelf)
  # services.readmeabook = {
  #   enable               = true;
  #   openFirewall         = true;
  #   environmentFile      = config.age.secrets."readmeabook-env".path;
  #   postgresPasswordFile = config.age.secrets."readmeabook-pg-passwd".path;
  # };

  # Let the audiobookshelf service user read the media disk
  users.users.audiobookshelf.extraGroups = [ "media" ];

  users.groups.media = { };

  systemd.tmpfiles.rules = [
    "d /media/data 2775 root media - -"
    "d /media/data/torrents 2775 root media - -"
    "d /media/data/torrents/movies 2775 root media - -"
    "d /media/data/torrents/tv 2775 root media - -"
    "d /media/data/torrents/incomplete 2775 root media - -"
    "d /media/data/media 2775 root media - -"
    "d /media/data/media/movies 2775 root media - -"
    "d /media/data/media/tv 2775 root media - -"
    "d /media/data/media/sports 2775 root media - -"
    "d /media/data/media/audiobooks 2775 root media - -"
    "d /media/data/media/audiobooks/incomplete 2775 root media - -"
  ];

  #services.immich = {
  #  enable = true;
  #  openFirewall = true;
  #  host = "0.0.0.0";
  #};

  hardware.graphics = {
    enable = true;
    enable32Bit = true;
  };

  services.xserver.videoDrivers = [ "nvidia" ];
  hardware.nvidia.open = true;

  # Pin X to the RTX 3090 (PCI 42:00.0, monitor side) so the RTX 3080
  # (PCI 41:00.0) stays a clean compute-only GPU for llama-server.
  # AutoAddGPU/AutoBindGPU=false stops the nvidia driver from creating a
  # phantom X screen on the headless GPU.
  # mkBefore: the xserver module adds its own default ServerLayout
  # ("Layout[all]", no BusID), and per xorg.conf(5) the FIRST
  # ServerLayout section in the file is the one X uses — so ours must
  # come before it.
  #  services.xserver.config = lib.mkBefore ''
  #    Section "ServerLayout"
  #       Identifier     "layout"
  #       Screen 0       "Screen0" 0 0
  #       Option         "AutoAddGPU" "false"
  #       Option         "AutoBindGPU" "false"
  #   EndSection

  #   Section "Device"
  #       Identifier     "Screen0"
  #       Driver         "nvidia"
  #       BusID          "PCI:42:0:0"
  #   EndSection

  #   Section "Screen"
  #       Identifier     "Screen0"
  #       Device         "Screen0"
  #   EndSection
  # '';

  services.xserver.deviceSection = ''
    BusID "PCI:66:0:0"
  '';

  services.nfs.server.enable = true;
  services.nfs.server.exports = ''
    /srv/nfs      192.168.1.0/24(rw,fsid=0,no_subtree_check)
    /srv/nfs/pigs 192.168.1.0/24(rw,fsid=12345,nohide,insecure,no_subtree_check)
    /srv/nfs/stardew 192.168.1.0/24(rw,sync,no_root_squash,anonuid=1000,anongid=1000)
  '';

  #networking.firewall.allowedTCPPorts = [ 2049 ];

  boot.zfs.forceImportRoot = false;
  boot.supportedFilesystems = [ "zfs" ];
  # boot.zfs.extraPools = [ "tank/storage" ];

  networking.hostId = "d82ba9f7"; # REQUIRED for ZFS (any 8 hex chars)

  services.zfs = {
    autoScrub.enable = true;
  };

  services.llama-swap = {
    enable = true;
    listenAddress = "0.0.0.0";
    port = 11444;
    openFirewall = true;

    settings = {
      # The Basalt entries load their pack from the rotational /media disk at
      # startup (~200 s NVFP4, ~305 s Q5_K_XL-dflash, measured 2026-12-27) and
      # llama-swap waits for /health through this timeout. 420 covers both.
      healthCheckTimeout = 420;
      logLevel = "debug";
      logToStdout = "both";
      models = {
        "Qwen3.6-27B-UD-Q4_K_XL" = {
          proxy = "http://0.0.0.0:11445";
          cmd = ''
            ${llamaServer} --port 11445 \
              -m /fast/llama-cpp/models/Qwen3.6-27B-UD-Q4_K_XL.gguf \
              --api-key piggy \
              --no-webui \
              --metrics \
              -ngl 999 \
              --main-gpu 0 \
              --split-mode layer \
              --tensor-split 0.80,0.20 \
              --parallel 2 \
              --no-mmap --mlock \
              -b 2048 -ub 2048 \
              --temp 0.6 \
              --top-p 0.95 \
              --top-k 20 \
              --min-p 0.0 \
              --presence-penalty 0.0 \
              --repeat-penalty 1.0 \
              --reasoning-budget -1 \
              --chat-template-kwargs "{\"preserve_thinking\": true}" \
              --cache-type-k q8_0 --cache-type-v q8_0 \
              --flash-attn on \
              --no-mmproj-offload \
              -c 300000
          '';
        };
        "Qwen3.8-27B-UD-Q5_K_XL" = {
          proxy = "http://0.0.0.0:11446";
          cmd = ''
            ${llamaServer} --port 11446 \
              -m /fast/llama-cpp/models/Qwen3.8-27B-UD-Q5_K_XL.gguf \
              --api-key piggy \
              --no-webui \
              --metrics \
              -ngl 999 \
              --main-gpu 0 \
              --split-mode layer \
              --tensor-split 0.84,0.16 \
              --parallel 1 \
              --load-mode mmap \
              --load-mode mlock \
              -b 2048 -ub 2048 \
              --temp 0.6 \
              --top-p 0.95 \
              --top-k 20 \
              --min-p 0.0 \
              --presence-penalty 0.0 \
              --repeat-penalty 1.0 \
              --spec-type draft-mtp --spec-draft-n-max 2 --spec-draft-n-min 0 \
              --cache-type-k q8_0 --cache-type-v q8_0 \
              --flash-attn on \
              --no-mmproj-offload \
              -c 200000
          '';
        };
        "Qwen3.8-27B-UD-Q6_K_XL" = {
          proxy = "http://0.0.0.0:11446";
          cmd = ''
            ${llamaServer} --port 11446 \
              -m /fast/llama-cpp/models/Qwen3.8-27B-UD-Q6_K_XL.gguf \
              --api-key piggy \
              --no-webui \
              --metrics \
              -ngl 999 \
              --main-gpu 0 \
              --split-mode layer \
              --tensor-split 0.83,0.17 \
              --parallel 1 \
              --load-mode mmap \
              --load-mode mlock \
              -b 2048 -ub 2048 \
              --temp 0.6 \
              --top-p 0.95 \
              --top-k 20 \
              --min-p 0.0 \
              --presence-penalty 0.0 \
              --repeat-penalty 1.0 \
              --spec-type draft-mtp --spec-draft-n-max 2 --spec-draft-n-min 0 \
              --cache-type-k q8_0 --cache-type-v q8_0 \
              --flash-attn on \
              --no-mmproj-offload \
              -c 100000
          '';
        };
        # Muse Glimmer 1.5 (Meta, Dec 2026) — sampling per Meta's recommendation
        # (same as 1.0): temp 1.0, top_p 0.95, top_k 64.
        # --jinja is REQUIRED (chat template is embedded in the GGUF).
        # This GGUF has NO MTP head. Official spec path is the DFlash-2 drafter:
        # -md dflash-Muse-Glimmer-1.5-30B-Q4_K_M.gguf -ngld 99 (~1.9GB, ~3x decode).
        # 1.5 supports 1M context; KV cache is cheap (GQA 2 KV heads, 3/4 sliding-window).
        "Muse-Glimmer-1.5-30B-UD-Q5_K_XL" = {
          proxy = "http://0.0.0.0:11446";
          cmd = ''
            ${llamaServer} --port 11446 \
              -m /fast/llama-cpp/models/Muse-Glimmer-1.5-30B-UD-Q5_K_XL.gguf \
              --api-key piggy \
              --no-webui \
              --metrics \
              -ngl 999 \
              --main-gpu 0 \
              --split-mode layer \
              --tensor-split 0.84,0.16 \
              --parallel 1 \
              --load-mode mmap \
              --load-mode mlock \
              -b 2048 -ub 2048 \
              --jinja \
              --temp 1.0 \
              --top-p 0.95 \
              --top-k 64 \
              --cache-type-k q8_0 --cache-type-v q8_0 \
              --flash-attn on \
              --no-mmproj-offload \
              -c 250000
          '';
        };
        # Qwen4-35B-A3B (MoE, 35B total / 3B active) — settings per HF model card
        # + r/LocalLLaMA Dec 2026 threads (16GB/12GB VRAM configs, 195 t/s guide):
        # - shard 2 is the PLE/engram (n-gram embedding) file, streamed from SSD via --ple
        # - -ncmoe 0: 34GB total VRAM fits the 26GB main model; raise (8, 16, ...) if OOM
        # - --moe-cache-mib 4096: VRAM expert cache, consistently +decode speed
        # - --moe-cache-cpu-share 0.95: compute cache-miss experts on CPU instead of PCIe copy
        # - -b 4096 -ub 2048: big prefill speedup (400 -> 1000+ t/s reported)
        # - -ot per_layer_token_embd=CPU: frees VRAM for KV/moe cache
        # - MTP is baked into the quant; 2 draft tokens is the reported sweet spot for MoE
        # - sampling = official thinking-mode params
        "Qwen4-35B-A3B-UD-Q5_K_XL" = {
          proxy = "http://0.0.0.0:11446";
          cmd = ''
                        ${llamaServer} --port 11446 \
                          -m /fast/llama-cpp/models/UD-Q5_K_XL/Qwen4-35B-A3B-UD-Q5_K_XL-00001-of-00002.gguf \
                          --ple /fast/llama-cpp/models/UD-Q5_K_XL/Qwen4-35B-A3B-UD-Q5_K_XL-00002-of-00002.gguf \
                          --api-key piggy \
                          --no-webui \
                          --metrics \
                          -ngl 999 \
                          --main-gpu 0 \
                          --split-mode layer \
                          --tensor-split 0.76,0.24 \
            #              -ncmoe 0 \
            #              --moe-cache-mib 4096 \
            #              --moe-cache-cpu-share 0.95 \
                          --parallel 1 \
                          --load-mode mmap \
                          --lazy-mode on \
                          --fit off \
                          -ot per_layer_token_embd=CPU \
                          -b 4096 -ub 2048 \
                          --temp 1.0 \
                          --top-p 0.95 \
                          --top-k 20 \
                          --min-p 0.0 \
                          --presence-penalty 0.0 \
                          --repeat-penalty 1.0 \
                          --spec-type draft-mtp --spec-draft-n-max 2 --spec-draft-n-min 0 \
                          --cache-type-k q8_0 --cache-type-v q8_0 \
                          --flash-attn on \
                          --no-mmproj-offload \
                          -c 200000
          '';
        };
        # Basalt engine (sm_86 fork) — peer mode across both cards. llama-swap
        # basic mode keeps one model loaded and swaps on request, so these and
        # the llama.cpp entries above never share VRAM. Measured 2026-12-27
        # (docs/qwen4-dual-gpu-context.md in the Basalt repo): NVFP4 = speed
        # ceiling (all experts on the 3090; 242/462/197 tok/s conv/struct/prose;
        # ~200 s load); Q5_K_XL-dflash = precision pick with DFlash 2 drafting
        # and vision (191/348/170 tok/s; ~305 s load). --health-loading 503
        # keeps swap from routing into the load; --ple-io ram because /media is
        # rotational; --vision dynamic costs no standing VRAM but reloads the
        # vision weights from the pack on the first image, so the pack file
        # must stay present and unchanged while the service runs.
        "Qwen4-35B-A3B-Basalt-NVFP4" = {
          proxy = "http://127.0.0.1:11447";
          cmd = ''
            ${basaltServe} serve \
              --model /media/models/Qwen4-35B-A3B-NVFP4.basalt \
              --alias Qwen4-35B-A3B-Basalt-NVFP4 \
              --host 127.0.0.1 --port 11447 \
              --api-key piggy \
              --health-loading 503 \
              --gpu 1,0 --gpu-mode peer \
              --kv int8 --max-context 200000 --ple-io ram \
              --vision dynamic \
              --temperature 1.0 --top-p 0.95 --top-k 20 \
              --min-p 0.0 --presence-penalty 0.0 --repetition-penalty 1.0
          '';
        };
        "Qwen4-35B-A3B-Basalt-Q5_K_XL" = {
          proxy = "http://127.0.0.1:11448";
          cmd = ''
            ${basaltServe} serve \
              --model /media/models/Qwen4-35B-A3B-UD-Q5_K_XL-dflash.basalt \
              --alias Qwen4-35B-A3B-Basalt-Q5_K_XL \
              --host 127.0.0.1 --port 11448 \
              --api-key piggy \
              --health-loading 503 \
              --gpu 1,0 --gpu-mode peer \
              --kv int8 --max-context 200000 --ple-io ram \
              --vision dynamic \
              --temperature 1.0 --top-p 0.95 --top-k 20 \
              --min-p 0.0 --presence-penalty 0.0 --repetition-penalty 1.0
          '';
        };
        # "MinerU2.5-Pro-2604-1.2B" = {
        #   proxy = "http://0.0.0.0:11445";
        #   cmd = ''
        #     env VLLM_CACHE_ROOT=/tmp \
        #     ${vllmServer} serve \
        #       /fast/llama-cpp/models/MinerU2.5-Pro-2604-1.2B \
        #       --served-model-name MinerU2.5-Pro-2604-1.2B \
        #       --port 11445 \
        #       --host 0.0.0.0 \
        #       --logits-processors mineru_vl_utils:MinerULogitsProcessor
        #   '';
        # };
      };
    };
  };

  systemd.services.llama-swap = {
    serviceConfig = {
      ProtectProc = lib.mkForce "default";
      ProcSubset = lib.mkForce "all";
      ProtectSystem = lib.mkForce "false";
      PrivateTmp = lib.mkForce false;
      PrivateMounts = lib.mkForce false;
      RestrictNamespaces = lib.mkForce false;
      MemoryDenyWriteExecute = lib.mkForce false;
      ProtectHome = lib.mkForce "false";
      PrivateUsers = lib.mkForce false;
      RestrictAddressFamilies = lib.mkForce [
        "AF_INET"
        "AF_INET6"
        "AF_UNIX"
        "AF_NETLINK"
      ];
      Environment = [
        # "VLLM_CACHE_ROOT=/tmp"
        "HOME=/tmp"
        "HF_HOME=/tmp/huggingface"
        "VLLM_CACHE_ROOT=/tmp/vllm"
        "XDG_CACHE_HOME=/tmp/cache"
        "TRITON_CACHE_DIR=/tmp/triton"
      ];
    };
  };

  services.prometheus = {
    enable = true;
    retentionTime = "90d";
    scrapeConfigs = [
      {
        job_name = "llama-server";
        static_configs = [ { targets = [ "localhost:11445" ]; } ];
        metrics_path = "/metrics";
        scrape_interval = "1m";
      }
    ];
  };

  services.grafana = {
    enable = true;
    openFirewall = true;
    settings = {
      server = {
        http_addr = "0.0.0.0";
        http_port = 3001;
      };
    };
    # $__file{} is a Grafana runtime directive — reads the file at startup, not build time
    settings.security.secret_key = "$__file{${config.age.secrets."grafana-secret".path}}";

    provision = {
      enable = true;
      datasources.settings.datasources = [
        {
          name = "Prometheus";
          type = "prometheus";
          url = "http://localhost:9090";
          isDefault = true;
        }
      ];
    };
  };

  security.acme = {
    acceptTerms = true;
    defaults.email = "acme@pigs.dev";
  };

  networking.firewall.allowedTCPPorts = [
    80
    9092
  ];
  services.nginx = {
    enable = true;
    virtualHosts."home.pigs.dev" = {
      enableACME = true;
      forceSSL = true;
      listen = [
        {
          addr = "0.0.0.0";
          port = 80;
        }
        {
          addr = "0.0.0.0";
          port = 9092;
          ssl = true;
        }
      ];

      locations."/shared/" = {
        root = "/var/www";
        extraConfig = ''
          autoindex on;
          try_files $uri $uri/ =404;
        '';
      };
    };
  };
}
