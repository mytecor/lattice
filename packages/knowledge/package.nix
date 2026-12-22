{
  lib,
  buildGo127Module,
  fetchFromGitHub,
}:
buildGo127Module {
  pname = "knowledge";
  version = "unstable-2026-12-22";

  src = fetchFromGitHub {
    owner = "mytecor";
    repo = "knowledge";
    rev = "ddb4cd95b0ae40218b7f03f8692bdbd4f8f5c52d";
    hash = "sha256-wjUeOxX0efWiprmYAh5Kq1B3/Wo9zTcv1nubikcbdW4=";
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
