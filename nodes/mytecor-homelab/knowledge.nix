{ config, lib, pkgs, ... }:

let
  service = "knowledge";
  ports = import ../../profiles/networking/ports.nix;
  port = ports.knowledge;
  llmGatewayUrl = "http://${config.lattice.llm-gateway.settings.host}:${toString config.lattice.llm-gateway.settings.port}";
  secrets = config.age.secrets;
  readOnlyKeyFile = ./secrets/knowledge-readonly-api-key.age;
  hasReadOnlyKey = builtins.pathExists readOnlyKeyFile;
  hasLocalDepot = builtins.pathExists ./secrets/depot-s3-env.age;
  mediaPort = if hasLocalDepot then ports.depot-api else ports.mac-depot-media-tunnel;
  backupDir = "/var/backup/${service}";
  backupKeepCount = 7;

  startScript = pkgs.writeShellScript "knowledge-start" ''
    set -euo pipefail
    export API_KEY="$(tr -d '\r\n' < "$CREDENTIALS_DIRECTORY/api_key")"
    if [ -r "$CREDENTIALS_DIRECTORY/readonly_api_key" ]; then
      export READONLY_API_KEYS="$(tr -d '\r\n' < "$CREDENTIALS_DIRECTORY/readonly_api_key")"
    fi
    export LLM_API_KEY="$(tr -d '\r\n' < "$CREDENTIALS_DIRECTORY/llm_api_key")"
    export LLM_WORKER_API_KEY="$(tr -d '\r\n' < "$CREDENTIALS_DIRECTORY/llm_worker_api_key")"
    export MEDIA_API_TOKEN="$(tr -d '\r\n' < "$CREDENTIALS_DIRECTORY/media_api_token")"
    exec ${lib.getExe pkgs.lattice.knowledge}
  '';

  backupScript = pkgs.writeShellScript "${service}-db-backup" ''
    set -euo pipefail
    export PATH="${lib.makeBinPath [ pkgs.coreutils ]}"

    ts="$(date -u +%Y%m%d-%H%M%S)"
    target="${backupDir}/${service}-''${ts}.dump"
    tmp="''${target}.tmp"
    trap 'rm -f "$tmp"' EXIT

    ${config.services.postgresql.package}/bin/pg_dump \
      --dbname=${service} \
      --format=custom \
      --compress=zstd:3 \
      --lock-wait-timeout=30000 \
      --file="$tmp"

    if [ ! -s "$tmp" ]; then
      echo "pg_dump produced empty backup file" >&2
      exit 1
    fi

    mv -f "$tmp" "$target"
    ln -sfn "$(basename "$target")" "${backupDir}/latest.dump"

    mapfile -t dumps < <(ls -1t "${backupDir}/${service}"-*.dump 2>/dev/null || true)
    if [ "''${#dumps[@]}" -gt ${toString backupKeepCount} ]; then
      for old in "''${dumps[@]:${toString backupKeepCount}}"; do
        rm -f "$old"
      done
    fi
  '';
in
{
  age.secrets = {
    knowledge-api-key = {
      file = ./secrets/knowledge-api-key.age;
      mode = "0400";
    };
    depot-media-token = {
      file = ./secrets/depot-media-token.age;
      mode = "0400";
    };
  } // lib.optionalAttrs hasReadOnlyKey {
    knowledge-readonly-api-key = {
      file = readOnlyKeyFile;
      mode = "0400";
    };
  };

  users.groups.${service} = { };
  users.users.${service} = {
    isSystemUser = true;
    group = service;
  };

  # Load the Bearer token via systemd credentials so Prometheus can read it
  # cleanly under its PrivateUsers=true sandbox while keeping the agenix file 0400.
  systemd.services.prometheus = {
    restartTriggers = [ secrets.knowledge-api-key.file ];
    serviceConfig.LoadCredential = [
      "knowledge_api_key:${secrets.knowledge-api-key.path}"
    ];
  };

  # Prometheus reads the Bearer token from a runtime credential path that does not
  # exist in the Nix build sandbox, so promtool validates syntax only at build time.
  services.prometheus.checkConfig = "syntax-only";

  services.postgresql = {
    enable = true;
    extensions = ps: [ ps.pgvector ];
    ensureDatabases = [ service ];
    ensureUsers = [
      {
        name = service;
        ensureDBOwnership = true;
      }
    ];
  };

  # pgvector requires superuser privileges on first creation; run as
  # postgres before knowledge auto-migrates under its non-superuser DB role.
  systemd.services."${service}-db-extensions" = {
    description = "Ensure pgvector extension exists in the knowledge database";
    wantedBy = [ "multi-user.target" ];
    requires = [ "postgresql.target" ];
    after = [ "postgresql.target" ];
    before = [ "${service}.service" ];
    partOf = [ "postgresql.target" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      User = "postgres";
      Group = "postgres";
      ExecStart = pkgs.writeShellScript "knowledge-db-extensions" ''
        set -euo pipefail
        ${config.services.postgresql.package}/bin/psql \
          --dbname=${service} \
          --set=ON_ERROR_STOP=1 \
          --command="CREATE EXTENSION IF NOT EXISTS vector;"
      '';
    };
  };

  systemd.services.${service} = {
    description = "Knowledge extraction, versioning, and temporal/semantic search service";
    wantedBy = [ "multi-user.target" ];
    wants = [ "network-online.target" "llm-gateway.service" ];
    requires = [ "postgresql.target" "${service}-db-extensions.service" ];
    after = [
      "network-online.target"
      "postgresql.target"
      "${service}-db-extensions.service"
      "llm-gateway.service"
    ];
    restartTriggers = [
      secrets.knowledge-api-key.file
      secrets.depot-media-token.file
      secrets.llm-gateway-client-knowledge-api.file
      secrets.llm-gateway-client-knowledge-worker.file
    ] ++ lib.optionals hasReadOnlyKey [
      secrets.knowledge-readonly-api-key.file
    ];
    environment = {
      DATABASE_URL = "host=/run/postgresql dbname=${service} user=${service} sslmode=disable";
      HTTP_ADDR = "127.0.0.1:${toString port}";
      KNOWLEDGE_ROLE = "all";
      AUTO_MIGRATE = "true";
      LLM_BASE_URL = llmGatewayUrl;
      LLM_MODEL = "gliner";
      LLM_MODE = "hybrid";
      LLM_SYNC_CONCURRENCY = "2";
      LLM_BATCH_MIN_SIZE = "10";
      LLM_BATCH_SIZE = "500";
      LLM_BATCH_MAX_WAIT = "5m";
      LLM_BATCH_MAX_OPEN = "8";
      LLM_BATCH_COLLECT_INTERVAL = "15s";
      LLM_BATCH_POLL_INTERVAL = "15s";
      EMBEDDING_BASE_URL = llmGatewayUrl;
      EMBEDDING_MODEL = "embedding";
      EMBEDDING_DIMS = "768";
      EMBEDDING_BATCH_SIZE = "256";
      # Each loop submits one batch at a time. Keep all three providers busy during backfill.
      EMBEDDING_CONCURRENCY = "3";
      SEARCH_GLINER_MODEL = "gliner";
      MEDIA_BASE_URL = "http://127.0.0.1:${toString mediaPort}";
    };
    serviceConfig = {
      User = service;
      Group = service;
      UMask = "0077";
      LoadCredential = [
        "api_key:${secrets.knowledge-api-key.path}"
        "media_api_token:${secrets.depot-media-token.path}"
        "llm_api_key:${secrets.llm-gateway-client-knowledge-api.path}"
        "llm_worker_api_key:${secrets.llm-gateway-client-knowledge-worker.path}"
      ] ++ lib.optionals hasReadOnlyKey [
        "readonly_api_key:${secrets.knowledge-readonly-api-key.path}"
      ];
      ExecStart = startScript;
      AmbientCapabilities = "";
      CapabilityBoundingSet = "";
      LockPersonality = true;
      NoNewPrivileges = true;
      PrivateDevices = true;
      PrivateTmp = true;
      ProtectClock = true;
      ProtectControlGroups = true;
      ProtectHome = true;
      ProtectHostname = true;
      ProtectKernelLogs = true;
      ProtectKernelModules = true;
      ProtectKernelTunables = true;
      ProtectSystem = "strict";
      RestrictAddressFamilies = [ "AF_UNIX" "AF_INET" "AF_INET6" ];
      RestrictNamespaces = true;
      RestrictRealtime = true;
      RestrictSUIDSGID = true;
      SystemCallArchitectures = "native";
      Restart = "on-failure";
      RestartSec = 5;
    };
  };

  environment.persistence."/persist".directories = [
    { directory = backupDir; user = "postgres"; group = "postgres"; mode = "0700"; }
  ];

  systemd.services."${service}-db-backup" = {
    description = "Daily compressed pg_dump backup of the knowledge PostgreSQL database";
    requires = [ "postgresql.target" ];
    after = [ "postgresql.target" ];
    serviceConfig = {
      Type = "oneshot";
      User = "postgres";
      Group = "postgres";
      UMask = "0077";
      ExecStart = backupScript;
      ReadWritePaths = [ backupDir ];
      AmbientCapabilities = "";
      CapabilityBoundingSet = "";
      LockPersonality = true;
      NoNewPrivileges = true;
      PrivateDevices = true;
      PrivateNetwork = true;
      PrivateTmp = true;
      ProtectClock = true;
      ProtectControlGroups = true;
      ProtectHome = true;
      ProtectHostname = true;
      ProtectKernelLogs = true;
      ProtectKernelModules = true;
      ProtectKernelTunables = true;
      ProtectSystem = "strict";
      RestrictAddressFamilies = [ "AF_UNIX" ];
      RestrictNamespaces = true;
      RestrictRealtime = true;
      RestrictSUIDSGID = true;
      SystemCallArchitectures = "native";
      Nice = 10;
      IOSchedulingClass = "idle";
    };
  };

  systemd.timers."${service}-db-backup" = {
    description = "Schedule daily PostgreSQL backup for knowledge";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "*-*-* 04:15:00 UTC";
      RandomizedDelaySec = "15m";
      Persistent = true;
      Unit = "${service}-db-backup.service";
    };
  };

  lattice.tcp-gateway.knowledgePort = port;

  lattice.observability-prometheus.extraScrapeConfigs = [
    {
      job_name = service;
      metrics_path = "/metrics";
      authorization = {
        type = "Bearer";
        credentials_file = "/run/credentials/prometheus.service/knowledge_api_key";
      };
      static_configs = [
        {
          targets = [ "127.0.0.1:${toString port}" ];
          labels = {
            service = service;
            environment = config.lattice.observability-prometheus.gatewayEnvironment;
          };
        }
      ];
    }
  ];
}
