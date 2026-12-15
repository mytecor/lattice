{
  lib,
  buildGo127Module,
  fetchFromGitHub,
}:
buildGo127Module {
  pname = "knowledge";
  version = "unstable-2026-12-15";

  src = fetchFromGitHub {
    owner = "mytecor";
    repo = "knowledge";
    rev = "12181c69cc30a41fde6261c78d0913e0fa21fc2c";
    hash = "sha256-PLvIGydde6kwcD1RvSrm2kkzax/aYpgBltw2cRaebck=";
  };

  modRoot = "backend";
  vendorHash = "sha256-bAMegvN1Bsnnee9+D4pjf3i2kkDl/LzZWKYCBq7SZX0=";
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
