{
  lib,
  buildGo127Module,
  fetchFromGitHub,
}:
buildGo127Module {
  pname = "knowledge";
  version = "unstable-2026-12-27";

  src = fetchFromGitHub {
    owner = "mytecor";
    repo = "knowledge";
    rev = "bcabca07bc89b490ea025f9a04366088d8ff15b9";
    hash = "sha256-hu+T1jqoLa2RkErUTSeM1My85OTTVRV5JewTVoRbKNA=";
  };

  modRoot = "backend";
  vendorHash = "sha256-PT+/zYih7v8q/X4dUrUpSGI4WuOLCke3gJVDye8QUuY=";
  subPackages = [ "cmd/knowledge" ];
  env.GOMEMLIMIT = "2100MiB";
  enableParallelBuilding = false;

  doCheck = true;
  checkPhase = ''
    runHook preCheck
    go test ./internal/llmclient ./internal/metrics
    go test -run 'Test.*Auth|Test.*Metrics' ./internal/httpapi
    runHook postCheck
  '';

  meta = {
    description = "General-purpose knowledge extraction, versioning, and temporal/semantic search service";
    homepage = "https://github.com/mytecor/knowledge";
    mainProgram = "knowledge";
    platforms = lib.platforms.unix;
  };
}
