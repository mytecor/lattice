{ config, lib, pkgs, ... }:

let
  ports = import ../../profiles/networking/ports.nix;

  homelabYgg = "200:e9f0:e122:7db:3bea:cf88:cdf3:fb91";
  admytYgg = "201:1d43:c646:ba07:41cd:cda6:75f5:b6bd";
  admytMetricsTarget = "[${admytYgg}]:9190";
  lokiPort = ports.loki;
  blackboxPort = ports.blackbox-exporter;

  blackboxConfig = pkgs.writeText "blackbox.yml" (builtins.toJSON {
    modules = {
      http_ready = {
        prober = "http";
        timeout = "5s";
        http = {
          method = "GET";
          valid_status_codes = [ 200 ];
          fail_if_body_not_matches_regexp = [ ''"status"\s*:\s*"ok"'' ];
        };
      };
      http_2xx = {
        prober = "http";
        timeout = "5s";
        http = {
          method = "GET";
          valid_status_codes = [ 200 ];
        };
      };
    };
  });

  mkAdmytScrape = jobName: path: service: {
    job_name = jobName;
    scrape_interval = "15s";
    metrics_path = path;
    static_configs = [{
      targets = [ admytMetricsTarget ];
      labels = {
        environment = "admyt";
        inherit service;
      };
    }];
  };
in
{
  # ─── Yggdrasil-only Loki push ingress for Admyt Alloy ────────────────────────
  # Keep services.loki bound to 127.0.0.1 (f12-03 contract), and expose a single
  # IPv6 socket proxy restricted strictly to the admyt Contabo VPS Yggdrasil IP.
  networking.firewall.extraCommands = ''
    ip6tables -A nixos-fw -i ygg0 -s ${admytYgg}/128 -d ${homelabYgg}/128 -p tcp --dport ${toString lokiPort} -j nixos-fw-accept
  '';
  networking.firewall.extraStopCommands = ''
    ip6tables -D nixos-fw -i ygg0 -s ${admytYgg}/128 -d ${homelabYgg}/128 -p tcp --dport ${toString lokiPort} -j nixos-fw-accept 2>/dev/null || true
  '';

  systemd.sockets.loki-admyt-ygg = {
    wantedBy = [ "sockets.target" ];
    listenStreams = [ "[${homelabYgg}]:${toString lokiPort}" ];
    socketConfig = {
      FreeBind = true;
      BindIPv6Only = "ipv6-only";
      IPAddressDeny = "any";
      IPAddressAllow = "${admytYgg}/128";
    };
  };

  systemd.services.loki-admyt-ygg = {
    description = "Yggdrasil-only proxy for Admyt Alloy pushes to homelab Loki";
    requires = [ "loki-admyt-ygg.socket" ];
    wants = [ "loki.service" ];
    after = [ "loki.service" ];
    serviceConfig = {
      ExecStart = "${config.systemd.package}/lib/systemd/systemd-socket-proxyd 127.0.0.1:${toString lokiPort}";
      DynamicUser = true;
      NoNewPrivileges = true;
      PrivateDevices = true;
      PrivateTmp = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      RestrictAddressFamilies = [ "AF_UNIX" "AF_INET" "AF_INET6" ];
      IPAddressDeny = "any";
      IPAddressAllow = "localhost";
    };
  };

  # ─── Blackbox exporter (loopback-only) for public + internal Admyt probes ────
  services.prometheus.exporters.blackbox = {
    enable = true;
    listenAddress = "127.0.0.1";
    port = blackboxPort;
    openFirewall = false;
    configFile = blackboxConfig;
  };

  # ─── Prometheus scrape jobs for Admyt VPS over Yggdrasil ─────────────────────
  lattice.observability-prometheus.extraScrapeConfigs = [
    (mkAdmytScrape "admyt-apartments" "/metrics/apartments" "apartments")
    (mkAdmytScrape "admyt-datasource" "/metrics/datasource" "datasource")
    (mkAdmytScrape "admyt-frontend" "/metrics/frontend" "frontend")
    (mkAdmytScrape "admyt-node" "/metrics/node" "node")
    (mkAdmytScrape "admyt-postgres" "/metrics/postgres" "postgres")
    (mkAdmytScrape "admyt-comin" "/metrics/comin" "comin")
    (mkAdmytScrape "admyt-llama" "/metrics/llama" "llama-embeddings")
    {
      job_name = "admyt-blackbox-public";
      scrape_interval = "30s";
      metrics_path = "/probe";
      params = { module = [ "http_ready" ]; };
      static_configs = [{
        targets = [
          "https://ad.myt.su/healthz"
          "https://ds.myt.su/healthz"
        ];
        labels = {
          environment = "admyt";
          service = "blackbox-public";
        };
      }];
      relabel_configs = [
        { source_labels = [ "__address__" ]; target_label = "__param_target"; }
        { source_labels = [ "__param_target" ]; target_label = "instance"; }
        { target_label = "__address__"; replacement = "127.0.0.1:${toString blackboxPort}"; }
      ];
    }
    {
      job_name = "admyt-blackbox-internal";
      scrape_interval = "30s";
      metrics_path = "/probe";
      params = { module = [ "http_2xx" ]; };
      static_configs = [{
        targets = [
          "http://${admytMetricsTarget}/probe/healthz"
          "http://${admytMetricsTarget}/probe/readyz"
          "http://${admytMetricsTarget}/probe/frontend/readyz"
          "http://${admytMetricsTarget}/probe/datasource/healthz"
          "http://${admytMetricsTarget}/probe/search-gateway/healthz"
          "http://${admytMetricsTarget}/probe/search-ml/healthz"
        ];
        labels = {
          environment = "admyt";
          service = "blackbox-internal";
        };
      }];
      relabel_configs = [
        { source_labels = [ "__address__" ]; target_label = "__param_target"; }
        { source_labels = [ "__param_target" ]; target_label = "instance"; }
        { target_label = "__address__"; replacement = "127.0.0.1:${toString blackboxPort}"; }
      ];
    }
  ];
}
