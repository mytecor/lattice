{
  lib,
  buildGo127Module,
  fetchFromGitHub,
}:
buildGo127Module {
  pname = "knowledge";
  version = "unstable-2026-12-20";

  src = fetchFromGitHub {
    owner = "mytecor";
    repo = "knowledge";
    rev = "e74a194e4c18143796556fac53b0d18e803457a2";
    hash = "sha256-suI6vING1TiZBxpa5ESec3i8QV7rnWFHNsHirsugRMQ=";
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
