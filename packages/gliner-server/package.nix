{ lib, stdenv, stdenvNoCC, fetchurl, linkFarm, runCommand, python3, makeWrapper, ocl-icd }:

let
  checkpointRevision = "7b005274e82da37dcf1f5fd9d6a2ef413c6a004c";
  checkpointFiles = {
    "config.json" = "3e4a96bf01da1094180f2d8998411c1a9fd6e2ae4b5b3e4bc6950318cee95bb7";
    "encoder_config/config.json" = "fa4f9ef2903b5369ab172333aae4574e6a476511d7465845cf59f8360ee18716";
    "model.safetensors" = "c1ff4ec0bc00031c15530b8f3c33d3677f27949e6a0cb52e1247a6224b6c5395";
    "tokenizer.json" = "c62446df87ae18ec98b133f8f84fc449a07cc89bbf8ef192a4cb5f9c53777a7a";
    "tokenizer_config.json" = "0bf3ea0873234bd9bfdd3853c440395009ac6365a925b91654daed5396d655e1";
  };
  checkpoint = linkFarm "gliner2.5-multi-checkpoint" (lib.mapAttrsToList (name: sha256: {
    inherit name;
    path = fetchurl {
      url = "https://huggingface.co/fastino/gliner2.5-multi-v1/resolve/${checkpointRevision}/${name}";
      name = builtins.baseNameOf name;
      inherit sha256;
    };
  }) checkpointFiles);
  sourceEncoder = fetchurl {
    name = "encoder.onnx";
    url = "https://huggingface.co/codesoda/gliner2-onnx/resolve/27310cd26099a387b9936a1e13b03d6a0700baf2/gliner2.5-multi-v1/encoder.onnx";
    sha256 = "345c9f767ab4ea91ac675ce7d1ad53a12941b3609539853883556e9b754a9b7a";
  };

  # The upstream wheel environment uses the CPU build of Torch and the
  # OpenVINO GPU plugin verified with this encoder on Alder Lake-N.
  wheelhouse = linkFarm "gliner-server-wheelhouse" (map ({ url, sha256 }:
    let name = lib.replaceStrings [ "%2B" ] [ "+" ] (builtins.baseNameOf url);
    in {
      inherit name;
      path = fetchurl { inherit name url sha256; };
    }
  ) (builtins.fromJSON (builtins.readFile ./wheels.json)));
  installer = python3.withPackages (p: [ p.installer ]);
  libraries = lib.makeLibraryPath [ stdenv.cc.cc.lib ocl-icd ];
  runtime = runCommand "gliner-server-python-dependencies" {
    nativeBuildInputs = [ installer ];
  } ''
    python -m installer --prefix="$out" --no-compile-bytecode ${wheelhouse}/*.whl
  '';
  encoder = runCommand "gliner2.5-multi-gpu-encoder" { } ''
    mkdir -p "$out"
    export PYTHONPATH="${runtime}/${python3.sitePackages}"
    export LD_LIBRARY_PATH="${libraries}"
    ${lib.getExe python3} ${./rewrite_encoder.py} ${sourceEncoder} "$out/encoder.onnx"
  '';
in stdenvNoCC.mkDerivation {
  pname = "gliner-server";
  version = "2.2.0";
  dontUnpack = true;
  nativeBuildInputs = [ makeWrapper ];

  installPhase = ''
    runHook preInstall
    mkdir -p "$out/bin"
    makeWrapper ${lib.getExe python3} "$out/bin/gliner-server" \
      --set PYTHONPATH "${runtime}/${python3.sitePackages}" \
      --set PYTHONNOUSERSITE 1 \
      --set PYTHONDONTWRITEBYTECODE 1 \
      --set HF_HUB_OFFLINE 1 \
      --set HF_HUB_DISABLE_TELEMETRY 1 \
      --set TOKENIZERS_PARALLELISM false \
      --prefix LD_LIBRARY_PATH : "${libraries}:/run/opengl-driver/lib" \
      --set OCL_ICD_VENDORS /run/opengl-driver/etc/OpenCL/vendors \
      --add-flags "${./server.py} --checkpoint ${checkpoint} --encoder ${encoder}/encoder.onnx"
    runHook postInstall
  '';

  meta = {
    description = "GLiNER2.5 Multi information extraction with OpenVINO GPU encoding";
    license = lib.licenses.asl20;
    mainProgram = "gliner-server";
    platforms = [ "x86_64-linux" ];
  };
}
