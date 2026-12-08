{ config, lib, pkgs, ... }:

let
  service = "knowledge";
  ports = import ../../profiles/networking/ports.nix;
  port = ports.knowledge;
  llmGatewayUrl = "http://${config.lattice.llm-gateway.settings.host}:${toString config.lattice.llm-gateway.settings.port}";
  secrets = config.age.secrets;

  startScript = pkgs.writeShellScript "knowledge-start" ''
    set -euo pipefail
    export API_KEY="$(tr -d '\r\n' < "$CREDENTIALS_DIRECTORY/api_key")"
    export LLM_API_KEY="$(tr -d '\r\n' < "$CREDENTIALS_DIRECTORY/llm_api_key")"
    export LLM_WORKER_API_KEY="$(tr -d '\r\n' < "$CREDENTIALS_DIRECTORY/llm_worker_api_key")"
    exec ${lib.getExe pkgs.lattice.knowledge}
  '';
in
{
  age.secrets.knowledge-api-key = {
    file = ./secrets/knowledge-api-key.age;
    mode = "0400";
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
      secrets.llm-gateway-client-knowledge-api.file
      secrets.llm-gateway-client-knowledge-worker.file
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
      LLM_BATCH_SIZE = "100";
      LLM_BATCH_MAX_WAIT = "5m";
      LLM_BATCH_MAX_OPEN = "4";
      LLM_BATCH_COLLECT_INTERVAL = "30s";
      LLM_BATCH_POLL_INTERVAL = "15s";
      EMBEDDING_BASE_URL = llmGatewayUrl;
      EMBEDDING_MODEL = "embedding";
      EMBEDDING_DIMS = "768";
      EMBEDDING_BATCH_SIZE = "256";
      EMBEDDING_CONCURRENCY = "2";
      SEARCH_GLINER_MODEL = "gliner";
    };
    serviceConfig = {
      User = service;
      Group = service;
      UMask = "0077";
      LoadCredential = [
        "api_key:${secrets.knowledge-api-key.path}"
        "llm_api_key:${secrets.llm-gateway-client-knowledge-api.path}"
        "llm_worker_api_key:${secrets.llm-gateway-client-knowledge-worker.path}"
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
