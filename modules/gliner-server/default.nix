{ config, lib, pkgs, ... }:
let
  cfg = config.lattice.gliner-server;
  inherit (lib) mkEnableOption mkOption types;
in {
  options.lattice.gliner-server = {
    enable = mkEnableOption "GLiNER2.5 inference on Intel GPU";
    package = mkOption { type = types.package; default = pkgs.lattice.gliner-server; };
    port = mkOption {
      type = types.port;
      default = (import ../../profiles/networking/ports.nix).gliner-server;
      description = "Loopback HTTP port.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [{
      assertion = config.hardware.graphics.enable;
      message = "lattice.gliner-server requires hardware.graphics.enable.";
    }];

    systemd.services.gliner-server = {
      description = "GLiNER2.5 Multi inference";
      wantedBy = [ "multi-user.target" ];
      environment = {
        MKL_NUM_THREADS = "2";
        OMP_NUM_THREADS = "2";
        OPENBLAS_NUM_THREADS = "2";
        XDG_CACHE_HOME = "/var/cache/gliner-server";
        HF_HOME = "/var/cache/gliner-server/huggingface";
      };
      serviceConfig = {
        ExecStart = lib.escapeShellArgs [
          (lib.getExe cfg.package)
          "--port" (toString cfg.port)
          "--threads" "2"
        ];
        DynamicUser = true;
        CacheDirectory = "gliner-server";
        SupplementaryGroups = [ "render" ];
        DevicePolicy = "closed";
        DeviceAllow = [ "/dev/dri/renderD128 rw" ];
        Restart = "on-failure";
        RestartSec = 4;
        MemoryMax = "6G";
        CPUQuota = "200%";
        NoNewPrivileges = true;
        PrivateTmp = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        RestrictAddressFamilies = [ "AF_UNIX" "AF_INET" ];
        IPAddressDeny = "any";
        IPAddressAllow = "localhost";
        UMask = "0077";
      };
    };
  };
}
