# crawl4ai web crawler service
#
# Import in configuration.nix:
#   imports = [ ./crawl4ai ];
#
# Secret setup (run once):
#   echo "CRAWL4AI_API_TOKEN=$(openssl rand -hex 32)" | age -r <recipient> > secrets/crawl4ai-secret.age
#
# Usage:
#   curl -H "Authorization: Bearer $TOKEN" \
#        -d '{"url": "https://example.com", "format": "markdown"}' \
#        http://<host>:11500/v1/crawl
{
  config,
  pkgs,
  lib,
  ...
}:

let
  cfg = config.services.crawl4ai;

  # crawl4ai prefers `patchright` when it is installed, but nixpkgs' patchright
  # (1.58) is marked broken and expects different browser revisions than the
  # playwright driver that ships with the store's browser builds. Drop it so
  # crawl4ai falls back to plain playwright, which matches the browsers
  # provided via PLAYWRIGHT_BROWSERS_PATH.
  #
  # nixpkgs also wires all of crawl4ai's optional extras (torch, transformers,
  # sentence-transformers, tokenizers, ...) into nativeCheckInputs; the service
  # only needs core crawling, so skip the test suite.
  crawl4ai = cfg.pythonPackages.crawl4ai.overridePythonAttrs (old: {
    dependencies = lib.filter (d: d.pname != "patchright") old.dependencies;
    doCheck = false;
  });

  app = cfg.pythonPackages.buildPythonApplication {
    pname = "crawl4ai-service";
    version = "0.1.0";
    src = ./.;
    pyproject = true;
    build-system = [ cfg.pythonPackages.setuptools ];
    dependencies = with cfg.pythonPackages; [
      crawl4ai
      fastapi
      uvicorn
    ];
    meta = {
      description = "FastAPI service wrapping crawl4ai";
      homepage = "https://github.com/unclecode/crawl4ai";
      license = lib.licenses.asl20;
      mainProgram = "crawl4ai-service";
    };
  };
in
{
  options.services.crawl4ai = {
    enable = lib.mkEnableOption "the crawl4ai web crawler service";

    package = lib.mkOption {
      type = lib.types.package;
      default = app;
      defaultText = lib.literalExpression "app";
      description = "Package providing the crawl4ai-service executable.";
    };

    pythonPackages = lib.mkOption {
      type = lib.types.attrs;
      default = pkgs.python313Packages;
      defaultText = lib.literalExpression "pkgs.python313Packages";
      description = ''
        Python package set used to build the service.
        Keep this the overlay-applied set (with the CUDA torch override)
        so heavy dependencies are shared with the other LLM services.
      '';
    };

    browsers = lib.mkOption {
      type = lib.types.package;
      default = pkgs.playwright-driver.passthru.selectBrowsers {
        withFirefox = false;
        withWebkit = false;
        withFfmpeg = false;
        # withChromium + withChromiumHeadlessShell stay true (headless mode
        # uses chromium-headless-shell)
      };
      description = ''
        Playwright browser builds (chromium + chromium-headless-shell) exposed
        via PLAYWRIGHT_BROWSERS_PATH. Must match the playwright driver
        version used by crawl4ai.
      '';
    };

    listenAddress = lib.mkOption {
      type = lib.types.str;
      default = "0.0.0.0";
      description = "Address to bind.";
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 11500;
      description = "TCP port to listen on.";
    };

    openFirewall = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Open the firewall for the service port.";
    };

    tokenFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = ''
        Environment file (KEY=VALUE) defining CRAWL4AI_API_TOKEN.
        When null the service runs without authentication.
        Passed with a '-' prefix so a missing file is not fatal.
      '';
    };

    maxConcurrent = lib.mkOption {
      type = lib.types.int;
      default = 4;
      description = "Maximum number of concurrent browser crawls.";
    };

    crawlTimeout = lib.mkOption {
      type = lib.types.int;
      default = 60;
      description = "Default per-crawl timeout in seconds.";
    };

    maxJobs = lib.mkOption {
      type = lib.types.int;
      default = 32;
      description = "Maximum number of queued async jobs.";
    };

    extraBrowserArgs = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "--proxy-server=http://127.0.0.1:3128" ];
      description = "Extra chromium launch flags.";
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.services.crawl4ai = {
      description = "crawl4ai web crawler service";
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      wantedBy = [ "multi-user.target" ];
      restartIfChanged = true;
      serviceConfig = {
        # Internal-network service, token-gated: minimal hardening only.
        # Runs as root; crawl4ai adds --no-sandbox itself.
        ExecStart = "${lib.getExe cfg.package}";
        Environment = [
          "CRAWL4AI_HOST=${cfg.listenAddress}"
          "CRAWL4AI_PORT=${toString cfg.port}"
          "CRAWL4AI_MAX_CONCURRENT=${toString cfg.maxConcurrent}"
          "CRAWL4AI_CRAWL_TIMEOUT=${toString cfg.crawlTimeout}"
          "CRAWL4AI_MAX_JOBS=${toString cfg.maxJobs}"
          "CRAWL4AI_BROWSER_EXTRA_ARGS=${lib.toJSON cfg.extraBrowserArgs}"
          "PLAYWRIGHT_BROWSERS_PATH=${cfg.browsers}"
          # Writable HOME for browser profile/cache (tmpfs, wiped on reboot)
          "HOME=/run/crawl4ai"
        ];
        EnvironmentFile = lib.optionals (cfg.tokenFile != null) [ "-${cfg.tokenFile}" ];
        RuntimeDirectory = "crawl4ai";
        NoNewPrivileges = true;
        PrivateTmp = true;
        ProtectHome = true;
      };
    };

    networking.firewall.allowedTCPPorts = lib.optionals cfg.openFirewall [ cfg.port ];
  };
}
