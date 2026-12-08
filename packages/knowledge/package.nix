{
  lib,
  buildGo127Module,
  fetchFromGitHub,
}:
buildGo127Module {
  pname = "knowledge";
  version = "unstable-2026-12-07";

  src = fetchFromGitHub {
    owner = "mytecor";
    repo = "knowledge";
    rev = "a2e8e51c43db59d4afb0d767bd426134fbd21d82";
    hash = "sha256-U7jNzD8ZRfYAFDNPPCUW5u/vVPJfW+j2JXRrlYvhkI8=";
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
