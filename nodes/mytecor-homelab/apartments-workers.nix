{ config, lib, pkgs, ... }:

let
  ports = import ../../profiles/networking/ports.nix;
  secrets = config.age.secrets;
  replicaPassFile = ./secrets/apartments-replica-password.age;
  hasReplicaPass = builtins.pathExists replicaPassFile;
  enabled = builtins.pathExists ./secrets/depot-s3-env.age;
  backupDir = "/var/backup/apartments";
  backupKeepCount = 7;
  # Public Web VPS nodes allowed to subscribe to `apartments_serving` over Yggdrasil.
  replicaAllowedYggIPs = [
    "201:1d43:c646:ba07:41cd:cda6:75f5:b6bd" # admyt Contabo VPS
  ];

  apartmentsBin = "/var/lib/admyt/bin/apartments";
  apartmentsDB = "host=/run/postgresql dbname=apartments user=apartments sslmode=disable";
  natsURL = "nats://127.0.0.1:${toString ports.nats}";
  servingPublicationTables = ''
      cities,
      listings,
      apartment_cards,
      apartment_card_members,
      apartment_card_snapshots,
      apartment_card_source_links,
      apartment_description_translations,
      building_groups,
      feature_definitions,
      group_members,
      listing_fact_cities,
      listing_fact_input_revisions,
      osm_location_references,
      photos (url, sha256, processed_at, last_error),
      videos (url, sha256, mime_type, duration)'';

  workersStart = pkgs.writeShellScript "apartments-workers-start" ''
    set -euo pipefail
    export KNOWLEDGE_API_KEY="$(tr -d '\r\n' < "$CREDENTIALS_DIRECTORY/knowledge_api_key")"
    export LLM_GATEWAY_WORKER_API_KEY="$(tr -d '\r\n' < "$CREDENTIALS_DIRECTORY/llm_worker_key")"
    export MEDIA_API_TOKEN="$(tr -d '\r\n' < "$CREDENTIALS_DIRECTORY/media_token")"
    exec ${apartmentsBin} service run-workers
  '';

  backupScript = pkgs.writeShellScript "apartments-db-backup" ''
    set -euo pipefail
    export PATH="${lib.makeBinPath [ pkgs.coreutils ]}"
    ts="$(date -u +%Y%m%d-%H%M%S)"
    target="${backupDir}/apartments-''${ts}.dump"
    tmp="''${target}.tmp"
    trap 'rm -f "$tmp"' EXIT
    ${config.services.postgresql.package}/bin/pg_dump \
      --dbname=apartments --format=custom --compress=zstd:3 \
      --lock-wait-timeout=30000 --file="$tmp"
    [ -s "$tmp" ] || { echo "empty apartments backup" >&2; exit 1; }
    mv -f "$tmp" "$target"
    ln -sfn "$(basename "$target")" "${backupDir}/latest.dump"
    mapfile -t dumps < <(ls -1t "${backupDir}/apartments-"*.dump 2>/dev/null || true)
    if [ "''${#dumps[@]}" -gt ${toString backupKeepCount} ]; then
      for old in "''${dumps[@]:${toString backupKeepCount}}"; do rm -f "$old"; done
    fi
  '';
in
{
  # Enable PostgreSQL logical replication slots (supports up to 10 public Web VPS replicas).
  services.postgresql = {
    enable = true;
    enableTCPIP = lib.mkIf (enabled && hasReplicaPass) true;
    extensions = ps: [ ps.pgvector ps.postgis ];
    settings = {
      wal_level = "logical";
      max_replication_slots = 10;
      max_wal_senders = 10;
    };
    authentication = lib.mkIf (enabled && hasReplicaPass) (lib.mkAfter (
      lib.concatMapStrings (ip: ''
        host apartments apartments_replica ${ip}/128 scram-sha-256
      '') replicaAllowedYggIPs
    ));
    ensureDatabases = lib.mkIf enabled [ "apartments" ];
    ensureUsers = lib.mkIf enabled [{ name = "apartments"; ensureDBOwnership = true; }];
  };

  networking.firewall = lib.mkIf (enabled && hasReplicaPass) {
    extraCommands = lib.concatMapStrings (ip: ''
      ip6tables -A nixos-fw -i ygg0 -s ${ip}/128 -p tcp --dport 5432 -j nixos-fw-accept
    '') replicaAllowedYggIPs;
    extraStopCommands = lib.concatMapStrings (ip: ''
      ip6tables -D nixos-fw -i ygg0 -s ${ip}/128 -p tcp --dport 5432 -j nixos-fw-accept 2>/dev/null || true
    '') replicaAllowedYggIPs;
  };

  age.secrets = lib.optionalAttrs (enabled && hasReplicaPass) {
    apartments-replica-password = {
      file = replicaPassFile;
      mode = "0400";
    };
  };

  users.groups = lib.mkIf enabled { apartments = { }; };
  users.users = lib.mkIf enabled { apartments = { isSystemUser = true; group = "apartments"; }; };

  environment.persistence."/persist".directories = lib.mkIf enabled [
    { directory = "/var/lib/apartments-workers"; user = "apartments"; group = "apartments"; mode = "0700"; }
    { directory = backupDir; user = "postgres"; group = "postgres"; mode = "0700"; }
  ];

  systemd.services.apartments-db-init = lib.mkIf enabled {
    description = "Ensure PostGIS/pgvector extensions and apartments_replica role";
    wantedBy = [ "multi-user.target" ];
    requires = [ "postgresql.target" ];
    after = [ "postgresql.target" ];
    before = [ "apartments-init.service" "apartments-serving-publication.service" "apartments-workers.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      User = "postgres";
      LoadCredential = lib.optional hasReplicaPass "replica_pass:${secrets.apartments-replica-password.path}";
      ExecStart = pkgs.writeShellScript "apartments-db-init" ''
        set -euo pipefail
        PSQL="${config.services.postgresql.package}/bin/psql --dbname=apartments --set=ON_ERROR_STOP=1"
        $PSQL --command="CREATE EXTENSION IF NOT EXISTS postgis; CREATE EXTENSION IF NOT EXISTS vector;"
        if [ -r "$CREDENTIALS_DIRECTORY/replica_pass" ]; then
          PASS="$(tr -d '\r\n' < "$CREDENTIALS_DIRECTORY/replica_pass")"
          $PSQL --set=pass="$PASS" <<'SQL'
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'apartments_replica') THEN
    CREATE ROLE apartments_replica LOGIN REPLICATION;
  END IF;
END$$;
ALTER ROLE apartments_replica WITH PASSWORD :'pass';
GRANT CONNECT ON DATABASE apartments TO apartments_replica;
GRANT USAGE ON SCHEMA public TO apartments_replica;
GRANT SELECT ON ALL TABLES IN SCHEMA public TO apartments_replica;
ALTER DEFAULT PRIVILEGES FOR ROLE apartments IN SCHEMA public GRANT SELECT ON TABLES TO apartments_replica;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT SELECT ON TABLES TO apartments_replica;
SQL
        fi
      '';
    };
  };

  systemd.services.apartments-init = lib.mkIf enabled {
    description = "Ensure apartments DB migrations and NATS JetStream streams";
    wantedBy = [ "multi-user.target" ];
    requires = [ "postgresql.target" "nats.service" "apartments-db-init.service" ];
    after = [ "postgresql.target" "nats.service" "apartments-db-init.service" ];
    before = [ "apartments-serving-publication.service" "apartments-workers.service" ];
    unitConfig.ConditionPathExists = apartmentsBin;
    environment = {
      DATABASE_URL = apartmentsDB;
      NATS_URL = natsURL;
      APARTMENTS_NATS_CLI = "1";
    };
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      User = "apartments";
      Group = "apartments";
      StateDirectory = "apartments-workers";
      WorkingDirectory = "/var/lib/apartments-workers";
      ExecStart = "${apartmentsBin} service init";
      NoNewPrivileges = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateTmp = true;
    };
  };

  systemd.services.apartments-serving-publication = lib.mkIf enabled {
    description = "Converge apartments_serving logical replication publication after migrations";
    wantedBy = [ "multi-user.target" ];
    requires = [ "postgresql.target" "apartments-db-init.service" ];
    after = [ "postgresql.target" "apartments-db-init.service" "apartments-init.service" ];
    before = [ "apartments-workers.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      User = "postgres";
      ExecStart = pkgs.writeShellScript "apartments-publication-sync" ''
        set -euo pipefail
        PSQL="${config.services.postgresql.package}/bin/psql --dbname=apartments --set=ON_ERROR_STOP=1"
        $PSQL <<'SQL'
DO $$
BEGIN
  IF to_regclass('public.cities') IS NULL THEN
    RAISE NOTICE 'apartments schema not migrated yet; skipping apartments_serving publication sync';
    RETURN;
  END IF;

  IF NOT EXISTS (SELECT 1 FROM pg_publication WHERE pubname = 'apartments_serving') THEN
    CREATE PUBLICATION apartments_serving FOR TABLE
${servingPublicationTables};
  ELSE
    ALTER PUBLICATION apartments_serving SET TABLE
${servingPublicationTables};
  END IF;

  IF to_regclass('public.listing_video_frames') IS NOT NULL THEN
    ALTER PUBLICATION apartments_serving ADD TABLE listing_video_frames;
  END IF;

  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'apartments_replica') THEN
    GRANT SELECT ON ALL TABLES IN SCHEMA public TO apartments_replica;
  END IF;
END$$;
SQL
      '';
    };
  };

  systemd.services.apartments-workers = lib.mkIf enabled {
    description = "Apartments background workers (projection, grouping, clustering embeddings, descriptions)";
    wantedBy = [ "multi-user.target" ];
    requires = [ "postgresql.target" "nats.service" "apartments-db-init.service" "apartments-init.service" "apartments-serving-publication.service" ];
    after = [ "postgresql.target" "nats.service" "apartments-db-init.service" "apartments-init.service" "apartments-serving-publication.service" "knowledge.service" "depot-api.service" "llm-gateway.service" ];
    unitConfig.ConditionPathExists = apartmentsBin;
    environment = {
      DATABASE_URL = apartmentsDB;
      NATS_URL = natsURL;
      APARTMENTS_NATS_CLI = "1";
      KNOWLEDGE_URL = "http://127.0.0.1:${toString ports.knowledge}";
      MEDIA_BASE_URL = "http://127.0.0.1:${toString ports.depot-api}";
      LLM_GATEWAY_URL = "http://127.0.0.1:${toString ports.llm-gateway}/v1";
      PHOTO_CACHE_DIR = "/var/lib/apartments-workers/photos";
      EMBEDDINGS_IMAGE_CONCURRENCY = "6";
      FACTS_BATCH = "32";
      FACTS_CONCURRENCY = "6";
      FACTS_GENERATOR_BATCH = "true";
      FACTS_GENERATOR_CONCURRENCY = "6";
      FACTS_GENERATOR_MODEL = "standard";
      FACTS_GENERATOR_VERSION = "description-v1:smart:1";
      FACTS_PHOTO_CONCURRENCY = "4";
      FACTS_TEXT_MODEL = "standard";
      FACTS_VISION_MODEL = "smart";
      FACTS_VISION_REVISION = "1";
      FACTS_VISION_STRUCTURED = "false";
      TRANSLATE_CONCURRENCY = "2";
      SYNC_CITY = "Дананг";
      LOG_FORMAT = "json";
    };
    serviceConfig = {
      User = "apartments";
      Group = "apartments";
      StateDirectory = "apartments-workers";
      WorkingDirectory = "/var/lib/apartments-workers";
      UMask = "0077";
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

  systemd.services.apartments-db-backup = lib.mkIf enabled {
    description = "Daily compressed pg_dump backup of apartments PostgreSQL database";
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

  systemd.timers.apartments-db-backup = lib.mkIf enabled {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "*-*-* 04:45:00 UTC";
      RandomizedDelaySec = "15m";
      Persistent = true;
      Unit = "apartments-db-backup.service";
    };
  };
}
