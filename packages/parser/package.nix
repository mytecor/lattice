{
  lib,
  rustPlatform,
  fetchFromGitHub,
}:
rustPlatform.buildRustPackage {
  pname = "parser";
  version = "unstable-2026-12-16";

  src = fetchFromGitHub {
    owner = "mytecor";
    repo = "parser";
    rev = "1707f1546929b88689095c7f99db12192577faf8";
    hash = "sha256-cWQ2gA4NA0Pby38Cb4KhQCZvv5vM/CYj6PTk1oMYp1I=";
  };

  cargoHash = "sha256-SSzwLQ52MHKYoSJoaetdB1fTKBliQNCttnJ2g1gSbhk=";

  cargoBuildFlags = [
    "-p"
    "parser-service"
    "--bin"
    "parser-service"
  ];

  # Unit tests cover parser rulesets offline; live Jev tests are #[ignore].
  doCheck = true;
  cargoTestFlags = [ "--test" "parser" ];

  postInstall = ''
    install -Dm644 config.example.json $out/share/parser/config.example.json
  '';

  meta = {
    description = "Self-healing HTML AST parser service";
    homepage = "https://github.com/mytecor/parser";
    mainProgram = "parser-service";
    platforms = lib.platforms.unix;
  };
}
