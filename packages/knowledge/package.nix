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
    rev = "5fab769310a85e7e1a9316d4b5aad78e4132582d";
    hash = "sha256-qHrBgv0+caOadgVlmCpkie7nWiTnhzNdVzVFc49ycio=";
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
