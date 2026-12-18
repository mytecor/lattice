{
  lib,
  go,
  buildGoModule,
  fetchFromGitHub,
}:
(buildGoModule.override { inherit go; }) {
  pname = "telegram-gateway";
  version = "unstable-2026-12-18";

  src = fetchFromGitHub {
    owner = "mytecor";
    repo = "telegram-gateway";
    rev = "54a860b15ef4b9a625482e8e458ce5d00bb7e0ed";
    hash = "sha256-3DI+1UdhHlG1Ok0duq8cWt+ZGticYoIolRmvuiDoeN4=";
  };

  vendorHash = "sha256-MqCYCHimc5T+Ph/P9x4FFPJUOIXiF2pJGFR3iiq8R6k=";
  subPackages = [ "cmd/telegram-gateway" ];
  env.GOMEMLIMIT = "2100MiB";
  enableParallelBuilding = false;

  meta = {
    description = "Telegram history, media streaming, and an HTTP event journal";
    homepage = "https://github.com/mytecor/telegram-gateway";
    mainProgram = "telegram-gateway";
    platforms = lib.platforms.linux;
  };
}
