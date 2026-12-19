{ pkgs, lib, config, unstable, llmAgent, ... }:

let
  latestLlamaCpp = (pkgs.llama-cpp.override {
    cudaSupport = true;
    blasSupport = true;
  }).overrideAttrs (oldAttrs: rec {
    # version = "9084";
    version = "10588";
    src = pkgs.fetchFromGitHub {
      owner = "ggml-org";
      repo = "llama.cpp";
      tag = "b${version}";
      hash = "sha256-/TNfTLLLycAETN+2RKuBiajKSGEV4dOAzLRV1fSSatI=";
      leaveDotGit = true;
      postFetch = ''
        git -C "$out" rev-parse --short HEAD > $out/COMMIT
        find "$out" -name .git -print0 | xargs -0 rm -rf
      '';
    };
    npmDepsHash = "sha256-2Q7XhaLAArmviOLdQsNbYTfdyDE5pW9lR26cRHEVl9k=";
    cmakeFlags = builtins.filter
      (f: !(lib.hasPrefix "-DGGML_NATIVE=" f))
      (oldAttrs.cmakeFlags or [])
    ++ [ (lib.cmakeBool "GGML_NATIVE" true) ];
    preConfigure = ''
      export NIX_ENFORCE_NO_NATIVE=0
      ${oldAttrs.preConfigure or ""}
    '';
  });

  llamaServer = lib.getExe' latestLlamaCpp "llama-server";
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

  # Inject searxng secret via environment file
  services.searx.environmentFile = config.age.secrets."searxng-secret".path;

  # crawl4ai: LAN-facing crawler API, token-gated (CRAWL4AI_API_TOKEN in the
  # secret). Reuses the overlay-applied python313Packages (shared CUDA torch).
  services.crawl4ai = {
    enable        = true;
    listenAddress = "0.0.0.0";
    port          = 11500;
    openFirewall  = true;
    tokenFile     = config.age.secrets."crawl4ai-secret".path;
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
  cores = 2;        # per-job parallelism (make -j)
  max-jobs = 16;     # only 1 derivation building at a time
  substituters = [
    "https://cache.nixos-cuda.org"
  ];
  trusted-public-keys = [
    "cache.nixos-cuda.org:74DUi4Ye579gUqzH4ziL9IyiJBlDpMRn9MBN8oNan9M="
  ];
};

nixpkgs.overlays = [
  (final: prev: let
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
      nativeBuildInputs = with prev.python313.pkgs; [ setuptools wheel ];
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
  in {
    "cuda12.9-libnvshmem" = prev."cuda12.9-libnvshmem".overrideAttrs (old: {
      cmakeFlags = (old.cmakeFlags or []) ++ [
        "-DNVSHMEM_BUILD_EXAMPLES=OFF"
        "-DNVSHMEM_BUILD_TESTS=OFF"
      ];
    });
    magma = prev.magma.overrideAttrs (_: { doCheck = false; });
    magma-cuda = prev.magma-cuda.overrideAttrs (_: { doCheck = false; });
    bind = prev.bind.overrideAttrs (_: { doCheck = false; });
    # D-Bus test suite cannot pass in the Nix sandbox. Pulled in via
    # crawl4ai -> alphashape -> geopandas -> pyarrow -> arrow-cpp (check input)
    # -> azurite -> libsecret.
    libsecret = prev.libsecret.overrideAttrs (_: { doCheck = false; });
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
          dependencies = (old.dependencies or []) ++ [ pyFinal.starlette ];
        });
        cuda-pathfinder = pyPrev.cuda-pathfinder.overridePythonAttrs (old: {
          doCheck = false;
        });
        jupyter-server = pyPrev.jupyter-server.overridePythonAttrs (old: {
          doCheck = false;
        });
        jupyterlab = pyPrev.jupyterlab.overridePythonAttrs (old: {
          doCheck = false;
          dependencies = (old.dependencies or []) ++ [ pyFinal.jupyterlab-server ];
        });
        torch =   let
          torchWithCuda = pyPrev.torch.override {
            cudaSupport = true;
            cudaPackages = final.cudaPackages;
          };
        in
          torchWithCuda.overridePythonAttrs (old: {
            doCheck = false;
            doInstallCheck = false;
            env = (old.env or {}) // {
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
          passthru = (old.passthru or {}) // {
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
      };
    };
    python313Packages = final.python313.pkgs;
    # Ensure python3Packages (used by open-webui and other packages) points to
    # the same overridden set so they share torch/vllm/triton builds.
    python3Packages = final.python313.pkgs;
  })
];

environment.systemPackages = with pkgs; [
  nvtopPackages.nvidia

    (pkgs.writeShellScriptBin "pi-node" ''
      export PATH=${nodejs}/bin:${python3}/bin:$PATH
      exec ${pi-coding-agent}/bin/pi "$@"
    '')
    # pi-coding-agent
    # (pkgs.pi-coding-agent.overrideAttrs (oldAttrs: rec {
    #   version = "0.73.1";
    #   src = pkgs.fetchurl {
    #     url = "https://registry.npmjs.org/@mariozechner/pi-coding-agent/-/pi-coding-agent-${version}.tgz";
    #     hash = "sha256-e/XUkmcMBP18WZ3ufm6qv/lkCEr/0hZ2YQfmdB33ouE=";
    #   };
    #   # npmDepsHash = "sha256-...";
    # }))
  ];

  # Define VPN network namespace
  vpnNamespaces.wg = {
    enable = true;
    wireguardConfigFile = "/media/data/.secret/wg.conf";
    accessibleFrom = [
      "192.168.1.0/24"
    ];
    portMappings = [
      { from = 9091; to = 9091; }
    ];
    openVPNPorts = [{
      port = 60729;
      protocol = "both";
    }];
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
      "rpc-bind-address" = "192.168.15.1"; #"10.2.0.2"; # Bind RPC/WebUI to VPN network namespace address

      "rpc-whitelist" = "127.0.0.1,192.168.1.*,192.168.15.5";  # Access from other machines on specific subnet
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

  users.groups.media = {};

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
      healthCheckTimeout = 300;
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
  #services.open-webui = {
  #  enable = true;
  #  openFirewall = true;
  #  port = 11446;
  #  host = "0.0.0.0";
  #};

  services.prometheus = {
    enable = true;
    retentionTime = "90d";
    scrapeConfigs = [
      {
        job_name = "llama-server";
        static_configs = [{ targets = [ "localhost:11445" ]; }];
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

  networking.firewall.allowedTCPPorts = [ 80 9092 ];
  services.nginx = {
    enable = true;
    virtualHosts."home.pigs.dev" = {
      enableACME = true;
      forceSSL = true;
      listen = [
        { addr = "0.0.0.0"; port = 80; }
        { addr = "0.0.0.0"; port = 9092; ssl = true; }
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
