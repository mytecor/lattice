{
  lib,
  buildGo127Module,
  fetchFromGitHub,
}:
buildGo127Module {
  pname = "knowledge";
  version = "unstable-2026-12-08";

  src = fetchFromGitHub {
    owner = "mytecor";
    repo = "knowledge";
    rev = "01c37c1ece1e80383d387753d3eb620ee35c35c1";
    hash = "sha256-LXdHO7Tw+Mu0xcCXSg4KFsDHlPxwa2KLtyu59wYK+a8=";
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
