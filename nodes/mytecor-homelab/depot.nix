{ config, lib, pkgs, ... }:

let
  ports = import ../../profiles/networking/ports.nix;
  secrets = config.age.secrets;
  s3EnvFile = ./secrets/depot-s3-env.age;
  ingestTokenFile = ./secrets/depot-ingest-token.age;
  tgTokenFile = ./secrets/depot-telegram-token.age;
  enabled = builtins.pathExists s3EnvFile && builtins.pathExists ingestTokenFile;
  hasTgToken = builtins.pathExists tgTokenFile;
  hasBrowserCDP = builtins.pathExists ./secrets/browser-cdp-api-keys.age;
  backupDir = "/var/backup/depot";
  backupKeepCount = 7;

  # Binaries from private repo mytecor/admyt are deployed into persisted /var/lib/admyt/bin
  # so public lattice flake checks stay self-contained without private credentials.
  admytDir = "/var/lib/admyt";
  depotBin = "${admytDir}/bin/depot";
  depotDB = "host=/run/postgresql dbname=depot user=depot sslmode=disable";
  natsURL = "nats://127.0.0.1:${toString ports.nats}";

  apiStart = pkgs.writeShellScript "depot-api-start" ''
    set -euo pipefail
    export DEPOT_MEDIA_TOKEN="$(tr -d '\r\n' < "$CREDENTIALS_DIRECTORY/media_token")"
    export INGEST_API_TOKEN="$(tr -d '\r\n' < "$CREDENTIALS_DIRECTORY/ingest_token")"
    exec ${depotBin} serve
  '';

  workersStart = pkgs.writeShellScript "depot-workers-start" ''
    set -euo pipefail
    export KNOWLEDGE_API_KEY="$(tr -d '\r\n' < "$CREDENTIALS_DIRECTORY/knowledge_api_key")"
    export LLM_GATEWAY_WORKER_API_KEY="$(tr -d '\r\n' < "$CREDENTIALS_DIRECTORY/llm_worker_key")"
    export DEPOT_MEDIA_TOKEN="$(tr -d '\r\n' < "$CREDENTIALS_DIRECTORY/media_token")"
    export MEDIA_API_TOKEN="$DEPOT_MEDIA_TOKEN"
    exec ${depotBin} service run-workers
  '';

  scrapersStart = pkgs.writeShellScript "depot-scrapers-start" ''
    set -euo pipefail
    export INGEST_API_TOKEN="$(tr -d '\r\n' < "$CREDENTIALS_DIRECTORY/ingest_token")"
    if [ -r "$CREDENTIALS_DIRECTORY/telegram_token" ]; then
      export TELEGRAM_GATEWAY_TOKEN="$(tr -d '\r\n' < "$CREDENTIALS_DIRECTORY/telegram_token")"
    fi
    if [ -r "$CREDENTIALS_DIRECTORY/browser_cdp_key" ]; then
      export BROWSER_CDP_API_KEY="$(head -n 1 "$CREDENTIALS_DIRECTORY/browser_cdp_key" | tr -d '\r\n')"
    fi
    exec ${depotBin} service run-scrapers
  '';

  backupScript = pkgs.writeShellScript "depot-db-backup" ''
    set -euo pipefail
    export PATH="${lib.makeBinPath [ pkgs.coreutils ]}"
    ts="$(date -u +%Y%m%d-%H%M%S)"
    target="${backupDir}/depot-''${ts}.dump"
    tmp="''${target}.tmp"
    trap 'rm -f "$tmp"' EXIT
    ${config.services.postgresql.package}/bin/pg_dump \
      --dbname=depot --format=custom --compress=zstd:3 \
      --lock-wait-timeout=30000 --file="$tmp"
    [ -s "$tmp" ] || { echo "empty depot backup" >&2; exit 1; }
    mv -f "$tmp" "$target"
    ln -sfn "$(basename "$target")" "${backupDir}/latest.dump"
    mapfile -t dumps < <(ls -1t "${backupDir}/depot-"*.dump 2>/dev/null || true)
    if [ "''${#dumps[@]}" -gt ${toString backupKeepCount} ]; then
      for old in "''${dumps[@]:${toString backupKeepCount}}"; do rm -f "$old"; done
    fi
  '';
in
lib.mkIf enabled {
  age.secrets = {
    depot-s3-env = { file = s3EnvFile; mode = "0400"; };
    depot-ingest-token = { file = ingestTokenFile; mode = "0400"; };
  } // lib.optionalAttrs hasTgToken {
    depot-telegram-token = { file = tgTokenFile; mode = "0400"; };
  };

  users.groups.depot = { };
  users.users.depot = { isSystemUser = true; group = "depot"; };

  services.nats = {
    enable = true;
    jetstream = true;
    serverName = "homelab-nats";
    settings = {
      listen = "127.0.0.1:${toString ports.nats}";
      jetstream.store_dir = "/var/lib/nats";
    };
  };

  environment.persistence."/persist".directories = [
    { directory = admytDir; user = "root"; group = "root"; mode = "0755"; }
    { directory = "/var/lib/depot"; user = "depot"; group = "depot"; mode = "0700"; }
    { directory = "/var/lib/nats"; user = "nats"; group = "nats"; mode = "0700"; }
    { directory = backupDir; user = "postgres"; group = "postgres"; mode = "0700"; }
  ];

  services.postgresql = {
    enable = true;
    extensions = ps: [ ps.pgvector ps.postgis ];
    ensureDatabases = [ "depot" ];
    ensureUsers = [{ name = "depot"; ensureDBOwnership = true; }];
  };

  systemd.services.depot-db-init = {
    description = "Ensure PostGIS and pgvector extensions for depot";
    wantedBy = [ "multi-user.target" ];
    requires = [ "postgresql.target" ];
    after = [ "postgresql.target" ];
    before = [ "depot-init.service" "depot-api.service" "depot-workers.service" "depot-scrapers.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      User = "postgres";
      ExecStart = pkgs.writeShellScript "depot-db-extensions" ''
        set -euo pipefail
        ${config.services.postgresql.package}/bin/psql --dbname=depot --set=ON_ERROR_STOP=1 \
          --command="CREATE EXTENSION IF NOT EXISTS postgis; CREATE EXTENSION IF NOT EXISTS vector;"
      '';
    };
  };

  systemd.services.depot-init = {
    description = "Ensure depot DB migrations and NATS JetStream streams";
    wantedBy = [ "multi-user.target" ];
    requires = [ "postgresql.target" "nats.service" "depot-db-init.service" ];
    after = [ "postgresql.target" "nats.service" "depot-db-init.service" ];
    before = [ "depot-api.service" "depot-workers.service" "depot-scrapers.service" ];
    unitConfig.ConditionPathExists = depotBin;
    environment = {
      DEPOT_DATABASE_URL = depotDB;
      NATS_URL = natsURL;
      APARTMENTS_NATS_CLI = "1";
    };
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      User = "depot";
      Group = "depot";
      StateDirectory = "depot";
      WorkingDirectory = "/var/lib/depot";
      ExecStart = "${depotBin} service init";
      NoNewPrivileges = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateTmp = true;
    };
  };

  systemd.services.depot-api = {
    description = "Depot HTTP API (Media CAS + /internal/ingest/*)";
    wantedBy = [ "multi-user.target" ];
    requires = [ "postgresql.target" "nats.service" "depot-db-init.service" "depot-init.service" ];
    after = [ "postgresql.target" "nats.service" "depot-db-init.service" "depot-init.service" ];
    unitConfig.ConditionPathExists = depotBin;
    environment = {
      DEPOT_DATABASE_URL = depotDB;
      NATS_URL = natsURL;
      DEPOT_API_ADDR = "127.0.0.1:${toString ports.depot-api}";
      PHOTO_CACHE_DIR = "/var/lib/depot/photos";
      LOG_FORMAT = "json";
    };
    serviceConfig = {
      User = "depot";
      Group = "depot";
      StateDirectory = "depot";
      WorkingDirectory = "/var/lib/depot";
      UMask = "0077";
      EnvironmentFile = secrets.depot-s3-env.path;
      LoadCredential = [
        "media_token:${secrets.depot-media-token.path}"
        "ingest_token:${secrets.depot-ingest-token.path}"
      ];
      ExecStart = apiStart;
      NoNewPrivileges = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateTmp = true;
      Restart = "on-failure";
      RestartSec = 5;
    };
  };

  systemd.services.depot-workers = {
    path = [ pkgs.ffmpeg ];
    description = "Depot background workers (ingest, PII sanitizer, knowledge-sync)";
    wantedBy = [ "multi-user.target" ];
    requires = [ "postgresql.target" "nats.service" "depot-api.service" ];
    after = [ "postgresql.target" "nats.service" "depot-api.service" "knowledge.service" "llm-gateway.service" ];
    unitConfig.ConditionPathExists = depotBin;
    environment = {
      DEPOT_DATABASE_URL = depotDB;
      NATS_URL = natsURL;
      APARTMENTS_NATS_CLI = "1";
      KNOWLEDGE_URL = "http://127.0.0.1:${toString ports.knowledge}";
      KNOWLEDGE_SYNC_CONCURRENCY = "4";
      LLM_GATEWAY_URL = "http://127.0.0.1:${toString ports.llm-gateway}/v1";
      MEDIA_BASE_URL = "http://127.0.0.1:${toString ports.depot-api}";
      PHOTO_CACHE_DIR = "/var/lib/depot/photos";
      FACTS_TEXT_MODEL = "standard";
      SOURCE_EXTRACT_BATCH = "true";
      SYNC_CITY = "Дананг";
      LOG_FORMAT = "json";
    };
    serviceConfig = {
      User = "depot";
      Group = "depot";
      StateDirectory = "depot";
      WorkingDirectory = "/var/lib/depot";
      UMask = "0077";
      EnvironmentFile = secrets.depot-s3-env.path;
      LoadCredential = [
        "knowledge_api_key:${secrets.knowledge-api-key.path}"
        "llm_worker_key:${secrets.llm-gateway-client-apartments-worker.path}"
        "media_token:${secrets.depot-media-token.path}"
      ];
      ExecStart = workersStart;
      NoNewPrivileges = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateTmp = true;
      Restart = "on-failure";
      RestartSec = 5;
    };
  };

  systemd.services.depot-scrapers = {
    description = "Depot stateless scrapers (relocateok, batdongsan, chotot, telegram)";
    wantedBy = [ "multi-user.target" ];
    requires = [ "nats.service" "depot-api.service" ];
    after = [ "nats.service" "depot-api.service" "parser.service" "telegram-gateway.service" "browser-ingress.service" ];
    unitConfig.ConditionPathExists = depotBin;
    environment = {
      DEPOT_DATABASE_URL = depotDB;
      NATS_URL = natsURL;
      APARTMENTS_NATS_CLI = "1";
      INGEST_API_URL = "http://127.0.0.1:${toString ports.depot-api}";
      PARSER_SERVICE_URL = "http://127.0.0.1:${toString ports.parser}";
      BATDONGSAN_CDP_URL = "http://127.0.0.1:${toString ports.browser-ingress}/moli";
      BATDONGSAN_CACHE_DIR = "/var/lib/depot/batdongsan";
      CHOTOT_CACHE_DIR = "/var/lib/depot/chotot";
      PHOTO_CACHE_DIR = "/var/lib/depot/photos";
      TELEGRAM_GATEWAY_URL = "http://127.0.0.1:${toString ports.telegram-gateway}";
      SYNC_CITY = "Дананг";
      LOG_FORMAT = "json";
    };
    serviceConfig = {
      User = "depot";
      Group = "depot";
      StateDirectory = "depot";
      WorkingDirectory = "/var/lib/depot";
      UMask = "0077";
      LoadCredential = [
        "ingest_token:${secrets.depot-ingest-token.path}"
      ] ++ lib.optionals hasTgToken [
        "telegram_token:${secrets.depot-telegram-token.path}"
      ] ++ lib.optionals hasBrowserCDP [
        "browser_cdp_key:${secrets.browser-cdp-api-keys.path}"
      ];
      ExecStart = scrapersStart;
      NoNewPrivileges = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateTmp = true;
      Restart = "on-failure";
      RestartSec = 10;
    };
  };

  systemd.services.depot-db-backup = {
    description = "Daily compressed pg_dump backup of depot PostgreSQL database";
    requires = [ "postgresql.target" ];
    after = [ "postgresql.target" ];
    serviceConfig = {
      Type = "oneshot";
      User = "postgres";
      Group = "postgres";
      UMask = "0077";
      ExecStart = backupScript;
      ReadWritePaths = [ backupDir ];
      PrivateNetwork = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateTmp = true;
      Nice = 10;
      IOSchedulingClass = "idle";
    };
  };

  systemd.timers.depot-db-backup = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "*-*-* 04:30:00 UTC";
      RandomizedDelaySec = "15m";
      Persistent = true;
      Unit = "depot-db-backup.service";
    };
  };
}
