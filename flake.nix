{
  description = "Lattice node deployment flake";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    impermanence = {
      url = "github:nix-community/impermanence";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    agenix = {
      url = "github:ryantm/agenix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    comin = {
      url = "github:nlewo/comin";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nixos-hardware = {
      url = "github:NixOS/nixos-hardware";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    hardware-intel-n100 = {
      url = "path:./hardware/intel-n100";
      flake = false;
    };

    module-ephemeral-root = {
      url = "path:./modules/ephemeral-root";
      flake = false;
    };

    module-rns-server = {
      url = "path:./modules/rns-server";
      flake = false;
    };

    module-rnsh = {
      url = "path:./modules/rnsh";
      flake = false;
    };

    module-llm-gateway = {
      url = "path:./modules/llm-gateway";
      flake = false;
    };

    module-agentrun-openai = {
      url = "path:./modules/agentrun-openai";
      flake = false;
    };

    module-pi = {
      url = "path:./modules/pi";
      flake = false;
    };

    module-pi-acp-daemon = {
      url = "path:./modules/pi-acp-daemon";
      flake = false;
    };

    module-worker-runtime = {
      url = "path:./modules/worker-runtime";
      flake = false;
    };

    module-ipfs-registry-facade = {
      url = "path:./modules/ipfs-registry-facade";
      flake = false;
    };

    module-wireless = {
      url = "path:./modules/wireless";
      flake = false;
    };

    module-hotspot-switch = {
      url = "path:./modules/hotspot-switch";
      flake = false;
    };

    module-git-cache-proxy = {
      url = "path:./modules/git-cache-proxy";
      flake = false;
    };

    module-git-watchd = {
      url = "path:./modules/git-watchd";
      flake = false;
    };

    module-taskd = {
      url = "path:./modules/taskd";
      flake = false;
    };

    module-agentd = {
      url = "path:./modules/agentd";
      flake = false;
    };


    module-verdaccio = {
      url = "path:./modules/verdaccio";
      flake = false;
    };

    module-authentik = {
      url = "path:./modules/authentik";
      flake = false;
    };

    module-observability-prometheus = {
      url = "path:./modules/observability-prometheus";
      flake = false;
    };

    module-observability-loki = {
      url = "path:./modules/observability-loki";
      flake = false;
    };

    module-observability-alloy = {
      url = "path:./modules/observability-alloy";
      flake = false;
    };

    module-grafana = {
      url = "path:./modules/grafana";
      flake = false;
    };

    module-foxbridge-camoufox = {
      url = "path:./modules/services/foxbridge-camoufox";
      flake = false;
    };
    module-jev-ultrafast = {
      url = "path:./modules/services/jev-ultrafast";
      flake = false;
    };

    profiles = {
      url = "path:./profiles";
      flake = false;
    };

    rns-rs = {
      url = "path:./packages/rns-rs";
      flake = false;
    };
  };

  outputs = {
    self,
    nixpkgs,
    comin,
    disko,
    impermanence,
    agenix,
    nixos-hardware,
    hardware-intel-n100,
    module-ephemeral-root,
    module-rns-server,
    module-rnsh,
    module-llm-gateway,
    module-agentrun-openai,
    module-pi,
    module-pi-acp-daemon,
    module-worker-runtime,
    module-ipfs-registry-facade,
    module-wireless,
    module-hotspot-switch,
    module-git-cache-proxy,
    module-git-watchd,
    module-taskd,
    module-agentd,
    module-verdaccio,
    module-authentik,
    module-observability-prometheus,
    module-observability-loki,
    module-observability-alloy,
    module-grafana,
    module-foxbridge-camoufox,
    module-jev-ultrafast,
    profiles,
    rns-rs,
    ...
  }:
    let
      systems = [ "x86_64-linux" "aarch64-linux" ];
      forAllSystems = nixpkgs.lib.genAttrs systems;

      overlay = final: previous: {
        # Nixpkgs marks radicle-node 1.10.3 with knownVulnerabilities because
        # private repositories lack transport encryption; Lattice only seeds the
        # public repository.
        radicle-node = previous.radicle-node.overrideAttrs (old: {
          meta = (old.meta or { }) // { knownVulnerabilities = [ ]; };
        });

        buildPnpmCli = final.callPackage ./packages/pnpm-cli-builder/package.nix { };

        lattice = {
          comin-source-sync = final.writeShellApplication {
            name = "lattice-comin-source-sync";
            runtimeInputs = [ final.coreutils final.git final.jq final.util-linux ];
            text = builtins.readFile ./profiles/gitops/comin-source-sync.sh;
          };
          # f15-01: idempotent bootstrap of the node's Lattice working checkout
          # (node dev-loop). Mirrors the daemon contract: a real working copy
          # (separate from /var/lib/comin source and /var/lib/radicle storage)
          # where pi-acp-daemon sessions open by default.
          workspace-init = final.writeShellApplication {
            name = "lattice-workspace-init";
            runtimeInputs = [ final.coreutils final.git ];
            text = builtins.readFile ./scripts/lattice-workspace-init.sh;
          };
          # f15-02: `rad` against the node's own Radicle peer profile, strictly
          # separate from the seed profile (`rad-system`, RAD_HOME=/var/lib/radicle):
          # the seed key only reads/anchors the repository, it must not be the
          # identity that pushes. rad-peer sets RAD_HOME to the persistent peer
          # home and execs rad, so explicit CLI ops from an ACP session (rad auth,
          # rad push, rad id) act on the node's peer identity. The peer home must
          # survive reboot (profiles/node-dev impermanence) and is bootstrapped
          # once by hand on the node (`rad-peer auth` yields the key in place).
          # Overridable via LATTICE_RADICLE_PEER_HOME so tests and future nodes
          # are not hard-bound to one path; the git remote helper for rad:// push
          # reads the same variable from the daemon agent env (see
          # lattice.pi-acp-daemon.extraEnv.RAD_HOME).
          rad-peer = final.writeShellScriptBin "rad-peer" ''
            export RAD_HOME="''${LATTICE_RADICLE_PEER_HOME:-/persist/var/lib/radicle-peer}"
            exec ${final.lib.getExe' final.radicle-node "rad"} "$@"
          '';
          radicle-db-guard = final.writeShellApplication {
            name = "lattice-radicle-db-guard";
            runtimeInputs = [ final.coreutils final.sqlite ];
            text = builtins.readFile ./scripts/radicle-db-guard.sh;
          };
          node-status = final.callPackage ./packages/node-status/package.nix { };
          acp-normalizer = final.callPackage ./packages/acp-normalizer/package.nix { };
          # f13-01: web client for ACP — acp-components workbench as a static SPA.
          acp-web = final.callPackage ./packages/acp-web/package.nix { };
          devtools-frontend = final.callPackage ./packages/devtools-frontend/package.nix { };
          moli = final.callPackage ./packages/moli/package.nix { };
          browser-ingress = final.callPackage ./packages/browser-ingress/package.nix { };
          rns-server = final.callPackage "${rns-rs}/package.nix" { bin = "rns-server"; };
          rnsh = final.callPackage "${rns-rs}/package.nix" { bin = "rnsh"; };
          hydra-acp = final.callPackage ./packages/hydra-acp/package.nix { };
          llm-gateway = final.callPackage ./packages/llm-gateway/package.nix { };
          cpu-max = final.callPackage ./packages/cpu-max/package.nix { };
          gliner-server = final.callPackage ./packages/gliner-server/package.nix { };
          agentrun-openai = final.callPackage ./packages/agentrun-openai/package.nix { };
          codex-acp-fsless = final.callPackage ./packages/codex-acp/package.nix { };
          muse = final.callPackage ./packages/muse/package.nix { };
          muse-acp = final.callPackage ./packages/muse-acp/package.nix {
            muse = final.lattice.muse;
          };
          muse-acp-fsless = final.callPackage ./packages/muse-acp/fsless.nix {
            inherit (final.lattice) muse muse-acp;
          };
          antigravity = final.callPackage ./packages/antigravity/package.nix { };
          antigravity-acp-fsless = final.callPackage ./packages/antigravity-acp/package.nix { };
          antigravity-acp = final.lattice.antigravity-acp-fsless.adapter;
          gemini-cli = final.callPackage ./packages/gemini-cli/package.nix { };
          gemini-acp-fsless = final.callPackage ./packages/gemini-acp/package.nix {
            gemini-cli = final.lattice.gemini-cli;
          };
          gemini-acp = final.lattice.gemini-acp-fsless.adapter;
          pi = final.callPackage ./packages/pi/package.nix { };
          pi-mcp-adapter = final.callPackage ./packages/pi-mcp-adapter/package.nix { };
          pi-retry = final.callPackage ./packages/pi-retry/package.nix { };
          pi-acp = final.callPackage ./packages/pi-acp/package.nix {
            pi = final.lattice.pi;
            pi-mcp-adapter = final.lattice.pi-mcp-adapter;
          };
          git-cache-proxy = final.callPackage ./packages/git-cache-proxy/package.nix { };
          git-watchd = final.callPackage ./packages/git-watchd/package.nix { };
          task-contract = final.callPackage ./packages/task-contract/package.nix { };
          taskd = final.callPackage ./packages/taskd/package.nix { };
          agentd = final.callPackage ./packages/agentd/package.nix { };
          verdaccio = final.callPackage ./packages/verdaccio/package.nix { };
          # F18: browser runtime + agent stack.
          foxbridge = final.callPackage ./packages/foxbridge/package.nix { };
          camoufox = final.callPackage ./packages/camoufox/package.nix { };
          jev-ultrafast = final.callPackage ./packages/jev-ultrafast/package.nix { };
          # F10: r1s execution backend (client + r1sd allocator); needs go_1_27 = 1.27.1 (go.mod).
          r1s = final.callPackage ./packages/r1s/package.nix { go = final.go_1_27; };
          telegram-gateway = final.callPackage ./packages/telegram-gateway/package.nix { go = final.go_1_27; };
          knowledge = final.callPackage ./packages/knowledge/package.nix { };
          parser = final.callPackage ./packages/parser/package.nix { };
          # F10: immutable OCI agent runtime image and IPFS distribution tools.
          agent-image = final.callPackage ./packages/agent-image/package.nix {
            pi = final.lattice.pi;
            pi-acp = final.lattice.pi-acp;
            pi-tool-profile = final.lattice.pi-tool-profile;
            hydra-acp = final.lattice.hydra-acp;
          };
          publish-agent-image = final.writeShellApplication {
            name = "publish-agent-image";
            runtimeInputs = [
              final.coreutils
              final.gnugrep
              final.gnused
              final.jq
              final.nerdctl
              final.nix
            ];
            text = builtins.readFile ./scripts/publish-agent-image.sh;
          };
          pull-agent-image = final.writeShellApplication {
            name = "pull-agent-image";
            runtimeInputs = [ final.coreutils final.jq final.nerdctl ];
            text = builtins.readFile ./scripts/pull-agent-image.sh;
          };

          # f8-03: воспроизводимый tool profile для Pi-рантайма.
          pi-tool-profile = final.buildEnv {
            name = "lattice-pi-tool-profile";
            paths = (import ./profiles/pi/base-tools.nix { pkgs = final; }).base;
          };

          # devShell контракт: тот же базовый набор bash/git/tools, что и на ноде.
          pi-develop-shell = final.mkShell {
            packages = (import ./profiles/pi/base-tools.nix { pkgs = final; }).base;
            shellHook = ''
              # f8-03: фиксируем контракт окружения в интерактивной оболочке.
              export LANG=C.UTF-8
              export LC_ALL=C.UTF-8
            '';
          };
        };
      };

      mkNode = nodeModule: nixpkgs.lib.nixosSystem {
        specialArgs = { inherit nixos-hardware; };

        modules = [
          { nixpkgs.overlays = [ overlay ]; }

          "${hardware-intel-n100}"
          disko.nixosModules.disko
          impermanence.nixosModules.impermanence
          agenix.nixosModules.default
          comin.nixosModules.comin
          self.nixosModules.default

          "${profiles}/base"
          nodeModule
        ];
      };
    in
    {
      overlays.default = overlay;

      packages = forAllSystems (system:
        let
          pkgs = import nixpkgs {
            inherit system;
            overlays = [ overlay ];
            config.allowUnfreePredicate = package:
              builtins.elem (nixpkgs.lib.getName package) [
                "rns-server"
                "rnsh"
                "muse"
                "antigravity"
                "antigravity-acp"
                "antigravity-acp-server"
                "antigravity-acp-fsless"
              ];
          };
        in
        nixpkgs.lib.filterAttrs (_: pkg: nixpkgs.lib.meta.availableOn { inherit system; } pkg) {
          inherit (pkgs.lattice) muse muse-acp muse-acp-fsless antigravity antigravity-acp antigravity-acp-fsless gemini-cli gemini-acp gemini-acp-fsless codex-acp-fsless acp-normalizer acp-web devtools-frontend moli browser-ingress agent-image agentrun-openai git-cache-proxy git-watchd task-contract taskd agentd hydra-acp llm-gateway cpu-max gliner-server node-status pi pi-acp pi-mcp-adapter pi-retry pi-tool-profile publish-agent-image pull-agent-image rad-peer r1s rns-server rnsh verdaccio foxbridge camoufox jev-ultrafast;
          inherit (pkgs.lattice) telegram-gateway knowledge;
          r1sd = pkgs.lattice.r1s;
          default = pkgs.lattice.rns-server;
        }) // {
          aarch64-darwin.llama-embeddings =
            nixpkgs.legacyPackages.aarch64-darwin.callPackage ./packages/llama-embeddings/package.nix { };
        };

      apps = forAllSystems (system:
        let
          pkgs = import nixpkgs {
            inherit system;
            overlays = [ overlay ];
            config.allowUnfreePredicate = package:
              builtins.elem (nixpkgs.lib.getName package) [
                "rns-server"
                "rnsh"
                "muse"
                "antigravity"
                "antigravity-acp"
                "antigravity-acp-server"
                "antigravity-acp-fsless"
              ];
          };
        in
        {
          publish-agent-image = {
            type = "app";
            program = "${pkgs.lattice.publish-agent-image}/bin/publish-agent-image";
          };
          pull-agent-image = {
            type = "app";
            program = "${pkgs.lattice.pull-agent-image}/bin/pull-agent-image";
          };
        });

      devShells = forAllSystems (system:
        let
          pkgs = import nixpkgs {
            inherit system;
            overlays = [ overlay ];
            config.allowUnfreePredicate = package:
              builtins.elem (nixpkgs.lib.getName package) [
                "rns-server"
                "rnsh"
                "muse"
                "antigravity"
                "antigravity-acp"
                "antigravity-acp-server"
                "antigravity-acp-fsless"
              ];
          };
        in
        {
          default = pkgs.lattice.pi-develop-shell;
        });

      checks.x86_64-linux = import ./tests {
        inherit self nixpkgs impermanence profiles overlay;
      };

      nixosModules = {
        ephemeral-root.imports = [ "${module-ephemeral-root}" ];
        rns-server.imports = [ "${module-rns-server}" ];
        rnsh.imports = [ "${module-rnsh}" ];
        llm-gateway.imports = [ "${module-llm-gateway}" ];
        cpu-max = import ./modules/cpu-max;
        gliner-server = import ./modules/gliner-server;
        agentrun-openai.imports = [ "${module-agentrun-openai}" ];
        pi.imports = [ "${module-pi}" ];
        pi-acp-daemon.imports = [ "${module-pi-acp-daemon}" ];
        worker-runtime.imports = [ "${module-worker-runtime}" ];
        ipfs-registry-facade.imports = [ "${module-ipfs-registry-facade}" ];
        wireless.imports = [ "${module-wireless}" ];
        hotspot-switch.imports = [ "${module-hotspot-switch}" ];
        git-cache-proxy.imports = [ "${module-git-cache-proxy}" ];
        git-watchd.imports = [ "${module-git-watchd}" ];
        taskd.imports = [ "${module-taskd}" ];
        agentd.imports = [ "${module-agentd}" ];
        verdaccio.imports = [ "${module-verdaccio}" ];
        observability-prometheus.imports = [ "${module-observability-prometheus}" ];
        observability-loki.imports = [ "${module-observability-loki}" ];
        observability-alloy.imports = [ "${module-observability-alloy}" ];
        grafana.imports = [ "${module-grafana}" ];
        authentik.imports = [ "${module-authentik}" ];
        foxbridge-camoufox.imports = [ "${module-foxbridge-camoufox}" ];
        jev-ultrafast.imports = [ "${module-jev-ultrafast}" ];

        default.imports = [
          self.nixosModules.ephemeral-root
          self.nixosModules.rns-server
          self.nixosModules.rnsh
          self.nixosModules.llm-gateway
          self.nixosModules.cpu-max
          self.nixosModules.gliner-server
          self.nixosModules.agentrun-openai
          self.nixosModules.pi
          self.nixosModules.pi-acp-daemon
          self.nixosModules.worker-runtime
          self.nixosModules.ipfs-registry-facade
          self.nixosModules.wireless
          self.nixosModules.hotspot-switch
          self.nixosModules.git-cache-proxy
          self.nixosModules.git-watchd
          self.nixosModules.taskd
          self.nixosModules.agentd
          self.nixosModules.verdaccio
          self.nixosModules.observability-prometheus
          self.nixosModules.observability-loki
          self.nixosModules.observability-alloy
          self.nixosModules.grafana
          self.nixosModules.authentik
          self.nixosModules.foxbridge-camoufox
          self.nixosModules.jev-ultrafast
        ];
      };

      nixosConfigurations.example = mkNode {
        imports = [ ./nodes/example "${profiles}/rns-server/config.nix" ];
      };
      nixosConfigurations.mytecor-homelab = mkNode {
        imports = [
          ./nodes/mytecor-homelab
          "${profiles}/app-services/config.nix"
          "${profiles}/cache-plane/config.nix"
          "${profiles}/observability/config.nix"
          "${profiles}/llm-gateway/config.nix"
          "${profiles}/agentrun-openai/config.nix"
          "${profiles}/pi-acp/config.nix"
          "${profiles}/radicle/config.nix"
          "${profiles}/rns-network/config.nix"
          "${profiles}/rnsh/config.nix"
          "${profiles}/sso/config.nix"
          "${profiles}/browser-agent-stack/config.nix"
          "${profiles}/moli/config.nix"
          "${profiles}/node-dev/config.nix"
        ];
      };
    };
}
