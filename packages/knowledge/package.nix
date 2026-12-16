{
  lib,
  buildGo127Module,
  fetchFromGitHub,
}:
buildGo127Module {
  pname = "knowledge";
  version = "unstable-2026-12-16";

  src = fetchFromGitHub {
    owner = "mytecor";
    repo = "knowledge";
    rev = "1cf9ab4d15fe94ddd7a826448634f8296b4b8ebf";
    hash = "sha256-ByWzSAyqSvAuIHidTE1W4qVnUgLwwj4bRtWJzGRtGWI=";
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
