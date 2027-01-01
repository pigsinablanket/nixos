# ReadMeABook (https://github.com/kikootwo/ReadMeABook) — native (non-Docker) deployment.
#
# RMAB is a Next.js 16 app (standalone output) + Prisma/PostgreSQL + Redis (bull queue).
# Upstream only ships a unified Docker image; this module reproduces its build
# (dockerfile.unified) as nix derivations and runs it as a plain systemd service
# against system PostgreSQL and Redis.
#
# nix >= 2.34 runs sandboxed builds in a private network namespace (no network),
# but fixed-output derivations keep network access. So the network phases
# (npm ci, prisma engine downloads) are FODs with pinned hashes, and the main
# build (prisma generate, next build) is fully offline.
#
# Host-side requirements (set in the host config):
#   age.secrets."readmeabook-env"       — env file: CONFIG_ENCRYPTION_KEY, DATABASE_URL, ...
#   age.secrets."readmeabook-pg-passwd" — plain postgres password (one line)
#   services.readmeabook = {
#     enable = true;
#     openFirewall = true;
#     environmentFile = config.age.secrets."readmeabook-env".path;
#     postgresPasswordFile = config.age.secrets."readmeabook-pg-passwd".path;
#   };
{
  config,
  pkgs,
  lib,
  ...
}:

let
  cfg = config.services.readmeabook;
  version = "1.4.0";

  src = pkgs.fetchFromGitHub {
    owner = "kikootwo";
    repo = "ReadMeABook";
    # v1.4.0 (the tag has been re-pointed upstream at least once — pin the commit)
    rev = "82e895dfd1b1760ccfeecd048446e58bedb80a56";
    hash = "sha256-JPiVWFT/J9Z2uSZk/vqSwun0zVjFkKR2nGK5z9GMbww=";
  };

  # FODs are built with runCommand (a raw derivation). Two sandbox constraints
  # shape the scripts below:
  #  - FOD *outputs* must not reference store paths (nix scans $out), so we
  #    never write store paths into node_modules (no shebang rewriting).
  #  - The sandbox has no /usr/bin/env, so npm .bin shims
  #    (`#!/usr/bin/env node`) can't be executed; install scripts are invoked
  #    directly via `node <script>` instead.
  #
  # FOD: full `npm ci` (incl. dev deps needed for the build). Install scripts
  # are run explicitly afterwards (npm ci --ignore-scripts): the Prisma engines
  # are downloaded by @prisma/engines' postinstall (network is allowed in
  # FODs), and bcrypt 6 picks up its prebuilt binary via node-gyp-build
  # (no compiler needed).
  npmDeps =
    pkgs.runCommand "readmeabook-node-modules-${version}"
      {
        outputHashMode = "recursive";
        outputHash = "sha256-GVPUPqH1n9XUz8hTK9/ifUNydKrT3DwSFJxAZOyq9u8=";
      }
      ''
        set -eu
        # FOD sandboxes get /etc/ssl/certs/ca-certificates.crt mounted by nix.
        # This node build ignores SSL_CERT_FILE, but honors NODE_EXTRA_CA_CERTS.
        export PATH=${pkgs.nodejs}/bin:${pkgs.coreutils}/bin:$PATH
        export NODE_EXTRA_CA_CERTS=/etc/ssl/certs/ca-certificates.crt
        WORK=$(mktemp -d)
        export HOME=$WORK/home
        mkdir -p $HOME
        cp -a ${src}/. $WORK/src
        chmod -R u+w $WORK/src
        cd $WORK/src
        npm ci --ignore-scripts --no-audit --fund=false
        # Run the install scripts that do real work, directly via node (the .bin
        # shims they'd normally use have `#!/usr/bin/env` shebangs, which don't
        # exist in the sandbox):
        #  - @prisma/engines: download the query/schema engines (not in tarball)
        #  - esbuild: verify the @esbuild/linux-x64 platform binary is usable
        (cd node_modules/@prisma/engines && node scripts/postinstall.js)
        node node_modules/esbuild/install.js
        # Prebuild-based native modules (bcrypt, msgpackr-extract, unrs-resolver)
        # ship their .node in the tarball and resolve it at require time; their
        # install scripts only verify (or compile a fallback). Verify bcrypt —
        # the one actually used at runtime — loads.
        node -e "require('./node_modules/bcrypt'); console.log('bcrypt prebuild OK')"
        mkdir -p $out
        cp -a node_modules $out/node_modules
      '';

  # FOD: the Prisma CLI closure, extracted from the app lockfile with the repo's
  # own docker/unified/prisma-cli-lock.js (same approach as dockerfile.unified).
  # Needed at runtime for `prisma db push` / `db execute` in the service preStart.
  prismaCli =
    pkgs.runCommand "readmeabook-prisma-cli-${version}"
      {
        outputHashMode = "recursive";
        outputHash = "sha256-tQcu2tfgnvm8w9t62+JeEsfWJM9ehsMch36uAOKNmdw=";
      }
      ''
        set -eu
        export PATH=${pkgs.nodejs}/bin:${pkgs.coreutils}/bin:$PATH
        export NODE_EXTRA_CA_CERTS=/etc/ssl/certs/ca-certificates.crt
        WORK=$(mktemp -d)
        export HOME=$WORK/home
        mkdir -p $HOME
        cp -a ${src}/. $WORK/src
        chmod -R u+w $WORK/src
        cd $WORK/src
        mkdir -p $WORK/work
        cd $WORK/work
        node $WORK/src/docker/unified/prisma-cli-lock.js $WORK/src/package-lock.json .
        npm ci --ignore-scripts --no-audit --fund=false
        # Run install scripts directly (bypasses .bin shims with env shebangs)
        (cd node_modules/prisma && node scripts/preinstall-entry.js)
        (cd node_modules/@prisma/engines && node scripts/postinstall.js)
        mkdir -p $out
        cp -a node_modules $out/node_modules
      '';

  # Offline main build: mirrors the builder + runtime stages of dockerfile.unified.
  package = pkgs.stdenvNoCC.mkDerivation {
    pname = "readmeabook";
    inherit version;
    inherit src;
    nativeBuildInputs = [
      pkgs.nodejs
      pkgs.coreutils
    ];
    dontConfigure = true;

    # `prisma generate` needs a DATABASE_URL to exist (value unused at generate time);
    # NEXT_PUBLIC_* are inlined into the client bundle (VersionBadge).
    env = {
      DATABASE_URL = "postgresql://dummy:dummy@localhost:5432/dummy?schema=public";
      NEXT_PUBLIC_APP_VERSION = version;
      NEXT_PUBLIC_GIT_COMMIT = "nix";
      NEXT_PUBLIC_BUILD_DATE = "nix";
      NEXT_TELEMETRY_DISABLED = "1";
      NODE_ENV = "production";
      TURBOPACK = "0";
    };

    buildPhase = ''
      runHook preBuild
      export HOME=$NIX_BUILD_TOP/home
      mkdir -p $HOME
      cp -a ${npmDeps}/node_modules node_modules
      # Invoke CLIs directly: .bin shims use `#!/usr/bin/env` shebangs, which
      # don't exist in the build sandbox.
      node node_modules/prisma/build/index.js generate
      node node_modules/next/dist/bin/next build
      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall

      # Standalone runtime (same copies as the dockerfile.unified runtime stage)
      cp -r .next/standalone $out
      cp -r .next/static $out/.next/static
      cp -r public $out/public
      cp package.json $out/package.json
      cp -r prisma $out/prisma
      cp -r src/generated $out/src/generated
      cp -r scripts $out/scripts

      # Merge the Prisma CLI closure into the runtime tree (the standalone trace
      # already ships a subset; same lockfile entries, so no version mixing)
      cp -a ${prismaCli}/node_modules/. $out/node_modules/

      runHook postInstall
    '';
  };
in
{
  options.services.readmeabook = {
    enable = lib.mkEnableOption "ReadMeABook, audiobook request manager for Audiobookshelf/Plex";

    package = lib.mkOption {
      type = lib.types.package;
      default = package;
      description = "ReadMeABook application package (built from source).";
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 3030;
      description = "TCP port for the web UI and API.";
    };

    openFirewall = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Open the firewall port for the web UI.";
    };

    environmentFile = lib.mkOption {
      type = lib.types.path;
      description = ''
        Environment file for the service. Must at least define
        `CONFIG_ENCRYPTION_KEY` and `DATABASE_URL`
        (`postgresql://readmeabook:<password>@127.0.0.1:5432/readmeabook`).
        Optionally `PUBLIC_URL` (only needed for Plex/OIDC sign-in).
      '';
    };

    postgresPasswordFile = lib.mkOption {
      type = lib.types.path;
      description = "File containing the PostgreSQL password for the `readmeabook` role (one line).";
    };
  };

  config = lib.mkIf cfg.enable {
    services.postgresql = {
      enable = true;
      ensureDatabases = [ "readmeabook" ];
      ensureUsers = [
        {
          name = "readmeabook";
          ensureDBOwnership = true;
        }
      ];
    };

    services.redis.enable = true;

    users.users.readmeabook = {
      isSystemUser = true;
      group = "readmeabook";
      # writes imported books into the shared media tree
      extraGroups = [ "media" ];
    };
    users.groups.readmeabook = { };

    systemd.tmpfiles.rules = [
      "d /var/lib/readmeabook 0750 readmeabook readmeabook -"
    ];

    # The postgresql module cannot take a plaintext password file, so the role
    # password is applied at runtime (root, after postgresql is up, before the app).
    systemd.services."readmeabook-pg-password" = {
      description = "Set the ReadMeABook PostgreSQL role password";
      after = [ "postgresql.service" ];
      wants = [ "postgresql.service" ];
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        SQLFILE=$(mktemp /run/.rmab-pg.XXXXXX)
        trap 'rm -f "$SQLFILE"' EXIT
        printf "ALTER USER readmeabook WITH PASSWORD '%s';\n" \
          "$(tr -d '\n' < ${cfg.postgresPasswordFile})" > "$SQLFILE"
        chmod 600 "$SQLFILE"
        su -s /bin/sh postgres -c "${pkgs.postgresql}/bin/psql -qf $SQLFILE"
      '';
    };

    systemd.services.readmeabook = {
      description = "ReadMeABook (audiobook request manager)";
      after = [
        "network.target"
        "postgresql.service"
        "redis.service"
        "readmeabook-pg-password.service"
      ];
      wants = [
        "postgresql.service"
        "redis.service"
        "readmeabook-pg-password.service"
      ];
      wantedBy = [ "multi-user.target" ];
      # nixos inlines preStart into the ExecStart wrapper shell, so the final
      # `cd` is inherited by `node server.js` (Prisma resolves its query engine
      # via process.cwd()). No WorkingDirectory= on purpose: the directory does
      # not exist before the first preStart run.
      preStart = ''
        set -euo pipefail

        APP=/var/lib/readmeabook/app
        PKG=${cfg.package}
        VERSION=${cfg.package.version}
        PSQL=${pkgs.postgresql}/bin/psql

        # The nix store is read-only but the app needs a writable tree at
        # runtime (Next writes to .next/cache). Sync on version change.
        if [ "$(cat "$APP/.rmab-version" 2>/dev/null || true)" != "$VERSION" ]; then
          echo "readmeabook: syncing app $VERSION into $APP"
          rm -rf "$APP"
          cp -a "$PKG" "$APP"
          echo "$VERSION" > "$APP/.rmab-version"
        fi
        cd "$APP"

        # Schema sync (idempotent; upstream does not fail boot on error either)
        "$APP/node_modules/.bin/prisma" db push --skip-generate --accept-data-loss \
          || echo "readmeabook: WARNING: prisma db push failed, continuing"

        # Run-once data migrations tracked in the _data_migrations table
        for sql_file in "$APP"/prisma/data-migrations/*.sql; do
          [ -f "$sql_file" ] || continue
          migration_name=$(basename "$sql_file")
          if [ "$("$PSQL" "$DATABASE_URL" -tA -c "SELECT 1 FROM _data_migrations WHERE name = '$migration_name' LIMIT 1;" 2>/dev/null || true)" = "1" ]; then
            continue
          fi
          echo "readmeabook: running data migration $migration_name"
          if "$APP/node_modules/.bin/prisma" db execute --schema prisma/schema.prisma --file "$sql_file"; then
            "$PSQL" "$DATABASE_URL" -c "INSERT INTO _data_migrations (name) VALUES ('$migration_name');"
          else
            echo "readmeabook: WARNING: data migration $migration_name failed, will retry on next start"
          fi
        done
      '';
      serviceConfig = {
        Type = "simple";
        User = "readmeabook";
        Group = "readmeabook";
        SupplementaryGroups = [ "media" ];
        EnvironmentFile = cfg.environmentFile;
        Environment = [
          "NODE_ENV=production"
          "NEXT_TELEMETRY_DISABLED=1"
          "TURBOPACK=0"
          "PORT=${toString cfg.port}"
          "TEMP_DIR=/run/readmeabook"
        ];
        StateDirectory = "readmeabook";
        RuntimeDirectory = "readmeabook";
        ExecStart = "${pkgs.nodejs}/bin/node /var/lib/readmeabook/app/server.js";
        Restart = "on-failure";
        RestartSec = 5;
      };
    };

    networking.firewall.allowedTCPPorts = lib.optionals cfg.openFirewall [ cfg.port ];
  };
}
