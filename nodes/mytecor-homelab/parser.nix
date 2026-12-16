{ config, lib, pkgs, ... }:

let
  service = "parser";
  ports = import ../../profiles/networking/ports.nix;
  port = ports.parser;
  enabled = (pkgs.lattice ? parser);
  jevEnvFile = ./secrets/parser-jev-env.age;
  hasJevEnv = builtins.pathExists jevEnvFile;
in
lib.mkIf enabled {
  age.secrets = lib.optionalAttrs hasJevEnv {
    parser-jev-env = {
      file = jevEnvFile;
      mode = "0400";
    };
  };

  users.groups.${service} = { };
  users.users.${service} = {
    isSystemUser = true;
    group = service;
  };

  environment.persistence."/persist".directories = [
    { directory = "/var/lib/${service}"; user = service; group = service; mode = "0700"; }
  ];

  systemd.services.${service} = {
    description = "HTML AST parser service (relocateok + batdongsan rulesets)";
    wantedBy = [ "multi-user.target" ];
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    serviceConfig = {
      User = service;
      Group = service;
      StateDirectory = service;
      StateDirectoryMode = "0700";
      WorkingDirectory = "/var/lib/${service}";
      UMask = "0077";
      EnvironmentFile = lib.optional hasJevEnv config.age.secrets.parser-jev-env.path;
      ExecStart = "${pkgs.lattice.parser}/bin/parser-service ${pkgs.lattice.parser}/share/parser/config.example.json";
      NoNewPrivileges = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateTmp = true;
      PrivateDevices = true;
      RestrictAddressFamilies = [ "AF_INET" "AF_INET6" ];
      Restart = "on-failure";
      RestartSec = 5;
    };
    environment = {
      PARSER_BIND_ADDRESS = "127.0.0.1:${toString port}";
    };
  };
}
