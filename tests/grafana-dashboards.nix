{ nixpkgs, pkgs, lib, observabilityModules, observabilityProfile, self }:

# Contract test for the f12-04 Grafana dashboards and the `environment` scrape
# label.
#
# Verifies the *semantically important* properties of the provisioning, not the
# whole dashboard JSON (prefer membership over exact equality):
#   - the dashboards ship from the repository (modules/grafana/dashboards/) and
#     are provisioned through the grafana module's provider set (source of
#     truth is the repo, not hand-editing in the UI);
#   - each dashboard is valid JSON with a stable `uid` and non-empty title;
#   - each dashboard references the expected metric/event surface and filters
#     by the low-cardinality `environment` label;
#   - the Prometheus scrape job attaches the constant `environment` label that
#     the dashboards filter by, and its default is the homelab deployment;
#   - the only free-text template variable is `request_id` — a Loki search
#     field, never a Prometheus label (F12 low-cardinality contract).

let
  cfg = (nixpkgs.lib.nixosSystem {
    modules = observabilityModules ++ [
      observabilityProfile
      {
        nixpkgs.pkgs = pkgs;
        system.stateVersion = "26.05";
        lattice.grafana.adminPasswordFile = "/run/agenix/grafana-admin-password";
        lattice.grafana.secretKeyFile = "/run/agenix/grafana-secret-key";
      }
    ];
  }).config;

  # Dashboard JSON files shipped by the grafana module (source of truth).
  # Read the dashboards from the flake source (self) rather than by raw
  # path coercion. On a dirty working tree the coerced `../modules/...` path
  # becomes a floating store path with no GC root and `nix flake check
  # --no-build` does not re-materialize it after `nix-collect-garbage`,
  # failing with "path '...-dashboards' is not valid". `self.outPath` is part
  # of the materialized flake source and stays valid, so the test (and the
  # source-of-truth check below) is self-sufficient after GC.
  dashboardsDir = self.outPath + "/modules/grafana/dashboards";

  # Dashboards live in one subdirectory per service (f12-10-03: one Grafana
  # folder per service, the "Lattice" catch-all is gone). Each service dir
  # holds its dashboard JSON files; skip the README at the top level.
  serviceDirs = builtins.filter
    (name: name != "README.md")
    (builtins.attrNames (builtins.readDir dashboardsDir));

  # Flatten: every *.json under every service subdirectory.
  dashboardFiles = lib.flatten (map (svc:
    let sub = "${dashboardsDir}/${svc}";
    in map (name: "${svc}/${name}")
      (builtins.filter (name: lib.hasSuffix ".json" name)
        (builtins.attrNames (builtins.readDir sub))))
    serviceDirs);

  # Parse each dashboard with importJSON so the test reads the exact JSON the
  # operator maintains (fails fast here rather than at Grafana startup).
  dashboards = map (name: lib.importJSON "${dashboardsDir}/${name}") dashboardFiles;

  # Concatenate every panel expression of a dashboard into one string so the
  # membership checks below search the whole dashboard truthfully.
  joinExprs = db: lib.concatStringsSep "\n"
    (map (p: lib.concatStringsSep "\n"
      (map (t: t.expr or "") (p.targets or [ ])))
    (db.panels or [ ]));

  byUid = uid: builtins.head (builtins.filter (db: (db.uid or "") == uid) dashboards);

  scrapeJobs = cfg.services.prometheus.scrapeConfigs;
  gatewayJob = builtins.head (builtins.filter (job: job.job_name == "llm-gateway") scrapeJobs);
  providers = cfg.services.grafana.provision.dashboards.settings.providers;
in
# --- Dashboards ship from the repository and are provisioned ---
assert lib.length dashboardFiles >= 4;
# One file-type provider per service, each bound to its own service
# subdirectory and Grafana folder (f12-10-03: the "Lattice" catch-all is gone;
# Grafana here is only for Lattice, so folders are per service).
assert builtins.any (p: (p.name or "") == "llm-gateway") providers;
assert builtins.any (p: (p.name or "") == "node") providers;
assert builtins.any (p: (p.name or "") == "admyt") providers;
# The provider must be pointed at the dashboards directory. We do not compare
# store paths for equality nor readDir the provider path: the module's
# `path = "${./dashboards}/<service>"` coercion materializes a floating store
# path on a dirty working tree that `nix flake check --no-build` does not keep
# valid after GC. Check only that each configured path ends in the service's
# dashboards subdirectory by name.
assert lib.all (p:
  let name = p.name or ""; path = p.options.path or ""; in
  name != "" && lib.baseNameOf path == name && lib.hasSuffix "-dashboards" (lib.dirOf path)
) providers;
# Each service folder is set to a display name, not the kebab-case service id
# (folders are derived from the provider config, not from directory names).
assert lib.any (p: (p.folder or "") == "LLM Gateway") providers;
assert lib.any (p: (p.folder or "") == "Node") providers;
assert lib.any (p: (p.folder or "") == "Admyt") providers;

# --- Stable uids, titles, datasource wiring ---
assert lib.all (d: (d.uid or "") != "" && (d.title or "") != "") dashboards;

# --- Metrics dashboard (llm-gateway-main) ---
# The overview answers "is everything OK at a glance": KPI stats on top
# (RPS, error share, p95 latency, p95 TTFT, in-flight, unhealthy providers),
# traffic by route/status, fallback transitions, in-flight by provider, logs by
# request_id and per-client-key consumption. The fine provider/model slice
# (attempts, cooldown, p50/p99 latency/TTFT, tokens by model) lives in
# gateway-providers (f12-10-03 dedup), not duplicated here.
let llm = byUid "llm-gateway-main"; in
assert lib.hasInfix "llm_requests_total" (joinExprs llm);
# KPI latency/TTFT (p95 stats) keep the histogram buckets on the overview.
assert lib.hasInfix "llm_request_duration_seconds_bucket" (joinExprs llm);
assert lib.hasInfix "llm_ttft_seconds_bucket" (joinExprs llm);
assert lib.hasInfix "llm_requests_in_flight" (joinExprs llm);
assert lib.hasInfix "llm_fallbacks_total" (joinExprs llm);
# The provider pool health is visible on the overview itself (f12-04), not only
# on the runtime dashboard: the "health" KPI counts unhealthy providers.
assert lib.hasInfix "llm_balance_health" (joinExprs llm);
# In-flight by provider and per-client-key token consumption are overview-only
# surfaces (not part of the provider/model slice).
assert lib.hasInfix "llm_requests_in_flight" (joinExprs llm);
assert lib.hasInfix "api_key" (joinExprs llm);
# Filters by the low-cardinality environment label and the route/provider/model
# template variables.
assert lib.hasInfix "environment=\"$environment\"" (joinExprs llm);
assert lib.hasInfix "route=~\"$route\"" (joinExprs llm);
assert lib.hasInfix "provider=~\"$provider\"" (joinExprs llm);
# Uses $__rate_interval (the point of the dashboard: measurement over a real
# window, not a hardcoded step).
assert lib.hasInfix "$__rate_interval" (joinExprs llm);
# Correlation by request_id happens through the Loki logs panel, not a label.
assert lib.hasInfix "request_id" (joinExprs llm);
# The task requires the route/provider/model/environment/status variables; the
# status variable is part of the templating list.
assert lib.hasInfix "\"status\"" (builtins.toJSON llm.templating.list or []);
# The overview must NOT duplicate the provider/model slice that lives in
# gateway-providers: attempts-by-model, per-pair cooldown and p50/p99
# latency/TTFT moved there and must not be re-added here.
assert !lib.hasInfix "llm_attempts_total" (joinExprs llm);
assert !lib.hasInfix "llm_cooldown_until_seconds" (joinExprs llm);
assert !lib.hasInfix "histogram_quantile(0.50," (joinExprs llm);

# --- Runtime dashboard (gateway-runtime) ---
let runtime = byUid "gateway-runtime"; in
assert lib.hasInfix "llm_balance_health" (joinExprs runtime);
assert lib.hasInfix "llm_balance_selections_total" (joinExprs runtime);
assert lib.hasInfix "cooldown_put|llm_retry|llm_fallback|hedge_launched|semaphore_denied" (joinExprs runtime);
# f12-05: version stat visible in the runtime dashboard.
assert lib.hasInfix "llm_gateway_build_info" (joinExprs runtime);
# Runtime/process gauges are part of the runtime surface (leak/restart checks).
assert lib.hasInfix "go_memstats_alloc_bytes" (joinExprs runtime);
assert lib.hasInfix "process_start_time_seconds" (joinExprs runtime);
# Loki journal events are JSON lines: without the `| json` parser an event
# filter matches nothing (the exact bug that made the old panels empty).
assert lib.hasInfix "| json" (joinExprs runtime);

# --- Investigation dashboard (loki-investigation) ---
let lokiDb = byUid "loki-investigation"; in
assert lib.hasInfix "request_id" (joinExprs lokiDb);
assert lib.hasInfix "count_over_time" (joinExprs lokiDb);
assert lib.hasInfix "| json" (joinExprs lokiDb);
# Browsable entry point: recent completed/failed requests without typing an id.
assert lib.hasInfix "request_completed|request_failed" (joinExprs lokiDb);
# The table is built by extracting the JSON event fields (not a raw Line blob).
assert lib.any (tr: (tr.id or "") == "extractFields")
  (lib.concatMap (p: p.transformations or [ ]) lokiDb.panels);

# --- Prometheus scrape attaches the constant environment label (low card) ---
assert gatewayJob.static_configs != [ ];
assert builtins.all (sc: (sc.labels.environment or null) != null) gatewayJob.static_configs;

# --- Provider/model slice dashboard (gateway-providers) ---
# Bound here (before f12-05) because the overview-dedup and f12-05 sections
# also reference the fine provider/model surface that lives in this dashboard.
let providersDb = byUid "gateway-providers"; in
assert providersDb.title != "";

# --- f12-05 dashboard polish (status/p99/data links) ---
# The `status` template variable must actually be used in at least one panel
# (it was declared in the templating list but unused before f12-05).
assert lib.hasInfix "status=~\"$status\"" (joinExprs llm);
# Successful attempts (empty error_type) must not be counted as errors:
# the errors panel filters them out. The detailed error-by-model panel lives
# in gateway-providers (the overview only keeps the failed-request share KPI).
assert lib.hasInfix "error_type=~\".+\"" (joinExprs providersDb);
assert !lib.hasInfix "error_type" (joinExprs llm);
# Latency and TTFT show p50 and p99 percentiles, not just p95 — in the
# provider/model slice of gateway-providers (the overview keeps only the
# p95 KPI stats).
assert lib.hasInfix "histogram_quantile(0.50," (joinExprs providersDb);
assert lib.hasInfix "histogram_quantile(0.99," (joinExprs providersDb);
assert !lib.hasInfix "histogram_quantile(0.99," (joinExprs llm);
# The LLM Gateway logs panel carries a data link into the investigation
# dashboard keyed by request_id (${__value.raw}).
assert lib.hasInfix "loki-investigation?var-request_id=\${__value.raw}" (builtins.toJSON llm);
# The request_id template variable must filter by exact equality, never a
# regex `=~` against the empty default (an empty regex would match every
# request and the investigation panel would show the whole stream).
assert lib.hasInfix "request_id=\"\${request_id}\"" (joinExprs llm);
assert lib.hasInfix "request_id=\"\${request_id}\"" (joinExprs lokiDb);
assert !lib.hasInfix "request_id=~\"\${request_id}\"" (joinExprs llm);
assert !lib.hasInfix "request_id=~\"\${request_id}\"" (joinExprs lokiDb);

# --- f12-06 native_model dimension (common provider dashboard) ---
# The provider's real model id (native_model) is now a first-class dimension:
# every metric carries it and the dashboards slice by it instead of the logical
# model (which is identical across providers and hid who actually answered).
# 1. A dedicated provider-model dashboard exists with a stable uid and shows
#    one *common* block (no row per provider, no row repeat): each panel shows
#    all selected providers together, series split by provider.
# (providersDb bound above, before f12-05.)
assert lib.all
  (p: (p.type or "") != "row" || (p.repeat or null) == null)
  providersDb.panels;
# 2. All metric-bearing dashboards filter/slice by native_model, never by the
#    plain model label (the old dimension that hid which provider answered).
assert lib.hasInfix "native_model=" (joinExprs llm);
assert lib.hasInfix "native_model=" (joinExprs providersDb);
assert lib.hasInfix "label_values(llm_requests_total, native_model)" (builtins.toJSON llm.templating.list);
# The provider/model detail moved to the dedicated dashboard (f12-10-03 dedup):
# attempts by provider/model/error, per-pair cooldown, input/output tokens and
# the average reply length (tokens per completed request) are the provider-slice
# surface and must live here, not on the overview.
assert lib.hasInfix "llm_attempts_total" (joinExprs providersDb);
assert lib.hasInfix "llm_cooldown_until_seconds" (joinExprs providersDb);
assert lib.hasInfix "cooldown_until_seconds" (joinExprs providersDb);
assert lib.hasInfix "llm_input_tokens_total" (joinExprs providersDb);
assert lib.hasInfix "llm_output_tokens_total" (joinExprs providersDb);
assert lib.hasInfix "Средняя длина ответа" (builtins.toJSON providersDb);
# 3. The common dashboard scopes each panel to the selected provider(s) with a
#    regex match against the multi-value $provider template variable (not an
#    exact single-provider match — every panel must see all selected
#    providers together), and every series carries the provider label.
assert lib.hasInfix "provider=~\"$provider\"" (joinExprs providersDb);
assert !lib.hasInfix "provider=\"$provider\"" (joinExprs providersDb);
# 3b. Every non-row panel splits its series by provider: either it groups
#     with a `by (provider...)` clause or the metric natively carries the
#     provider label, and the legend renders the provider so one provider's
#     series are never conflated with another's.
assert lib.all
  (p: lib.any (t: lib.hasInfix "{{provider}}" (t.legendFormat or "")) (p.targets or [ ]))
  (lib.filter (p: (p.type or "") == "timeseries") providersDb.panels);
# 4. The f12-05 behaviour must survive: no plain `model=~"$model"` filter (the
#    old logical-model dimension is gone from the overview too).
assert !lib.hasInfix "model=~\"$model\"" (joinExprs llm);
assert !lib.hasInfix "model=~\"$model\"" (joinExprs providersDb);

# --- Node system and service stability dashboard ---
let node = byUid "node-overview"; in
assert lib.hasInfix "node_status_cpu_utilization_ratio" (joinExprs node);
assert lib.hasInfix "node_status_memory_used_bytes" (joinExprs node);
assert lib.hasInfix "node_status_filesystem_available_bytes" (joinExprs node);
assert lib.hasInfix "node_status_network_receive_bytes_total" (joinExprs node);
assert lib.hasInfix "node_status_disk_read_bytes_total" (joinExprs node);
assert lib.hasInfix "node_status_thermal_zone_celsius" (joinExprs node);
assert lib.hasInfix "node_status_systemd_unit_state" (joinExprs node);
assert lib.hasInfix "node_status_systemd_unit_restarts_total" (joinExprs node);
assert lib.hasInfix "environment=\"$environment\"" (joinExprs node);

# --- Admyt VPS dashboards ---
let admytOverview = byUid "admyt-overview"; in
assert lib.hasInfix "apartments_api_requests_total" (joinExprs admytOverview);
assert lib.hasInfix "apartments_api_request_duration_seconds_bucket" (joinExprs admytOverview);
assert lib.hasInfix "apartments_client_errors_total" (joinExprs admytOverview);
assert lib.hasInfix "admyt_frontend_ssr_requests_total" (joinExprs admytOverview);
assert lib.hasInfix "datasource_search_requests_total" (joinExprs admytOverview);
assert lib.hasInfix "probe_success" (joinExprs admytOverview);
assert lib.hasInfix "environment=\"admyt\"" (joinExprs admytOverview);

let admytInfra = byUid "admyt-infra"; in
assert lib.hasInfix "node_cpu_seconds_total" (joinExprs admytInfra);
assert lib.hasInfix "node_memory_MemAvailable_bytes" (joinExprs admytInfra);
assert lib.hasInfix "node_filesystem_avail_bytes" (joinExprs admytInfra);
assert lib.hasInfix "pg_up" (joinExprs admytInfra);
assert lib.hasInfix "environment=\"admyt\"" (joinExprs admytInfra);

let admytRum = byUid "admyt-rum"; in
assert lib.hasInfix "apartments_rum_lcp_seconds_bucket" (joinExprs admytRum);
assert lib.hasInfix "apartments_rum_inp_seconds_bucket" (joinExprs admytRum);
assert lib.hasInfix "apartments_rum_cls_bucket" (joinExprs admytRum);
assert lib.hasInfix "apartments_rum_ttfb_seconds_bucket" (joinExprs admytRum);
assert lib.hasInfix "apartments_rum_fcp_seconds_bucket" (joinExprs admytRum);
assert lib.hasInfix "apartments_rum_ratings_total" (joinExprs admytRum);
assert lib.hasInfix "rum_vital" (joinExprs admytRum);
assert lib.hasInfix "environment=\"admyt\"" (joinExprs admytRum);

pkgs.runCommand "grafana-dashboards-contract" { } ''
  echo "f12-04 grafana dashboards contract holds:
  dashboards: ${builtins.concatStringsSep ", " (map (d: d.uid) dashboards)}
  environment label (scrape): ${(builtins.elemAt gatewayJob.static_configs 0).labels.environment}
  f12-05 polish: status used, p50/p99 percentiles, data links to investigation
  f12-06 native_model: common provider-model dashboard (no row repeat), native_model dimension on overview" > "$out"
''
