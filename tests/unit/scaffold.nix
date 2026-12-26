# nix run .#new (tools/dev/new.nix): a catalog app and a platform service from
# their skeletons, in a copy of nixlab's repository: what each writes, that
# the build refuses it, naming what's left, until it's filled in, and that
# it evaluates once it is (scaffold); a homelab repo's `nixlab new app`
# (scaffold-consumer). And no skeleton left half-done in the repository
# (unfinished).
{
  expect,
  is,
  lib,
  mkTools,
  pkgs,
  testLib,
}:

let
  todo = import ../../lib/catalog/todo.nix { inherit lib; };
  vars = import ../../template/vars.nix;
  library = mkTools {
    inherit vars;
    mode = "library";
  };
  digest = "sha256:${lib.fixedWidthString 64 "0" ""}";
  # nix eval of an expression over the copy (`root`, its lib/ as `nl`,
  # nixpkgs' `lib`, its typed template vars.nix as `typed`), as JSON; its
  # errors in ../err.
  nixEval =
    expr:
    "nix eval --json --impure --expr ${lib.escapeShellArg ''
      let
        lib = import ${pkgs.path}/lib;
        root = ./.;
        nlCore = import ./modules/core { inherit lib; };
        nlNames = import ./lib/helpers/names.nix { inherit lib; };
        nl = (import ./lib {
          inherit lib;
          handover = import ./modules/apps/handover { inherit lib; names = nlNames; };
          interfaces = import ./modules/interfaces.nix { inherit lib; core = nlCore; };
        }) // { core = nlCore; };
        typedWith = more: (import ./modules/vars { inherit lib; nixlab = nl; } { vars = import ./template/vars.nix // more; }).vars;
        typed = typedWith { };
      in
      ${expr}''}";
  # The render's imports (modules/k8s/nixidy.nix), where it refuses an
  # unfinished platform service.
  renderImports = ''
    (import ./modules/k8s/nixidy.nix {
      inherit lib;
      vars = typed._nixlab.derived;
      # The catalog's apps, as mkNixlab gives them (nixlab.catalogApps).
      nixlab.catalogApps = import ./modules/apps/catalog.nix {
        inherit lib;
        userVars = typed;
      };
      # Every platform/core/ and apps/ module (nixlab.modulesIn), as
      # mkNixlab gives it too: how a new platform service is picked up.
      nixlab.modulesIn = import ./lib/helpers/modules-in.nix { inherit lib; };
      # What's left unfinished, as mkNixlab finds it (nixlab.unfinished).
      nixlab.unfinished = import ./lib/build/unfinished.nix { inherit lib; };
      # The core services (nixlab.core), as mkNixlab gives it too: the DNS
      # aspect's own nixidy modules (modules/core/dns/default.nix
      # kubernetesModules).
      nixlab.core = nlCore;
      config = { };
      appsDir = null;
    }).imports'';
  # pins/default.nix in its one layout (the pins-layout check's logic).
  pinsLayout = ''
    nix eval --raw --impure --expr 'let lib = import ${pkgs.path}/lib; in (import ./lib/pins.nix { inherit lib; }).format (import ./pins/default.nix)' | nixfmt > ../canonical.nix
    cmp ../canonical.nix pins/default.nix
  '';
  # Its image pinned through the update tool's writer, as `nix run .#fix`'s
  # author would.
  pinImage = name: ''
    nixlab-update _pins-json | jq --arg r docker.io/library/${name}:1@${digest} '.images["${name}"] = $r' | nixlab-update _write-pins
  '';
  # A changie fragment under .changes/unreleased/ has the text.
  changelogHas = text: ''
    grep -qrF ${lib.escapeShellArg text} .changes/unreleased/
  '';
in
{
  scaffold = testLib.markWholeTree (
    testLib.mkSandboxTest {
      name = "scaffold";
      runtimeInputs = [
        library.new
        library.update
        pkgs.nix
        pkgs.nixfmt
        pkgs.jq
        pkgs.gawk
        pkgs.diffutils
      ];
      setup = ''
        cp -r ${lib.cleanSource ../../.} repo && chmod -R u+w repo && cd repo
        export NIX_CONFIG='experimental-features = nix-command'
        # refuses <message> <command>...: it fails, saying that.
        refuses() {
          local msg=$1; shift
          if "$@" >../err 2>&1; then echo "it didn't refuse: $*"; return 1; fi
          grep -qF -- "$msg" ../err || { echo "not said: $msg"; cat ../err; return 1; }
        }
      '';
      steps = [
        {
          desc = "catalog-app writes catalog/<name>.nix, formatted";
          succeed = ''
            nixlab-new catalog-app foo-bar > ../out
            grep -qF 'catalog/foo-bar.nix' ../out
            nixfmt --check catalog/foo-bar.nix
            grep -qF 'image = images.foo-bar;' catalog/foo-bar.nix
          '';
        }
        {
          desc = "catalog-app: its image's stub in pins/default.nix, still in its one layout";
          succeed = ''
            grep -qF 'foo-bar = "TODO-registry/foo-bar:TAG@sha256:TODO";' pins/default.nix
            ${pinsLayout}
          '';
        }
        {
          desc = "catalog-app: a changie fragment (.changes/unreleased/), and a place in vm-catalog-1";
          succeed = ''
            ${changelogHas "**foo-bar in the catalog**"}
            awk '/^  vm-catalog-1 = /{ g = 1 } g && /^  };/{ exit } g' tests/vm/default.nix | grep -qF '"foo-bar"'
            nixfmt --check tests/vm/default.nix
          '';
        }
        {
          desc = "catalog-app: the build refuses the entry, naming each field left";
          succeed = ''
            refuses 'catalog/foo-bar.nix: fill in port, volumes, meta.category, meta.description' ${nixEval "nl.catalog.entries.foo-bar.meta"}
            grep -qF 'kubernetes, parity (see docs/catalog-entries.md)' ../err
          '';
        }
        {
          desc = "catalog-app: and its image's stub, saying how to fill it in";
          succeed = ''
            refuses 'pins/default.nix: images.foo-bar: fill in its image, as "registry/repository:tag@sha256:<digest>"' ${nixEval "nl.images.foo-bar"}
          '';
        }
        {
          desc = "catalog-app: a field still its placeholder is refused too, with no TODO line left";
          succeed = ''
            cp catalog/foo-bar.nix ../entry
            sed -i '/# TODO(new):/d' catalog/foo-bar.nix
            refuses 'catalog/foo-bar.nix: fill in meta.category, meta.description, meta.homepage (see' ${nixEval "nl.catalog.entries.foo-bar.meta"}
            cp ../entry catalog/foo-bar.nix
          '';
        }
        {
          desc = "catalog-app: filled in, it evaluates: an image on Kubernetes, both runtimes, its pin";
          succeed = ''
            sed -i '/# TODO(new):/d; s/"TODO"/"Filled in"/' catalog/foo-bar.nix
            ${pinImage "foo-bar"}
            ${pinsLayout}
            out=$(${nixEval ''
              [
                nl.catalog.kinds.foo-bar
                (nl.catalog.runtimesOf nl.catalog.entries.foo-bar)
                nl.catalog.entries.foo-bar.meta.category
                nl.images.foo-bar
              ]''})
            [ "$out" = '["image",["native","kubernetes"],"Filled in","docker.io/library/foo-bar:1@${digest}"]' ]
          '';
        }
        {
          desc = "platform-service writes its module, picked up by the render automatically (no import to add), formatted";
          succeed = ''
            nixlab-new platform-service my-svc --area core > ../out
            nixfmt --check modules/k8s/platform/core/my-svc.nix
            grep -qF 'config = lib.mkIf vars.features.mySvc' modules/k8s/platform/core/my-svc.nix
            grep -qF 'image = nixlab.images.my-svc;' modules/k8s/platform/core/my-svc.nix
            ! grep -q my-svc modules/k8s/nixidy.nix
          '';
        }
        {
          desc = "platform-service: its switch (options.nix, its docs page, vars.features), its pin's stub, its changie fragment";
          succeed = ''
            nixfmt --check modules/vars/options.nix modules/vars/derived/features.nix modules/vars/doc.nix
            grep -qE '^    mySvc = section ' modules/vars/options.nix
            grep -qxF '        "mySvc"' modules/vars/doc.nix
            grep -qF 'mySvc = bool ' modules/vars/derived/features.nix
            grep -qF 'mySvc = config.mySvc.enable;' modules/vars/derived/features.nix
            grep -qF 'my-svc = "TODO-registry/my-svc:TAG@sha256:TODO";' pins/default.nix
            ${pinsLayout}
            ${changelogHas "**my-svc, a platform service**"}
          '';
        }
        {
          desc = "platform-service: the render refuses it and its switch, naming each field left";
          succeed = ''
            refuses 'modules/k8s/platform/core/my-svc.nix: fill in description, port, exposure, resources (see docs/developing.md' ${nixEval "lib.all (i: i != null) ${renderImports}"}
            grep -qF 'modules/vars/options.nix: fill in mySvc (see' ../err
          '';
        }
        {
          desc = "platform-service: filled in, the render takes it, its switch is off by default, and on it deploys";
          succeed = ''
            sed -i '/# TODO(new):/d' modules/k8s/platform/core/my-svc.nix modules/vars/options.nix
            ${pinImage "my-svc"}
            out=$(${nixEval ''
              let
                on = typedWith { mySvc.enable = true; };
                module = import ./modules/k8s/platform/core/my-svc.nix {
                  inherit lib;
                  vars = on._nixlab.derived;
                  nixlab = import ./lib {
                    inherit lib;
                    userVars = on;
                    inherit (nl) handover interfaces;
                    core = nlCore;
                    appHandover = import ./modules/apps/handover/app.nix {
                      inherit lib;
                      names = nlNames;
                      inherit (import ./lib/images.nix { inherit lib; }) images;
                      vars = on._nixlab.derived;
                    };
                  };
                };
              in
              [
                (lib.elem ./modules/k8s/platform/core/my-svc.nix ${renderImports})
                typed.mySvc.enable
                on._nixlab.derived.features.mySvc
                (lib.attrNames module.config.content.applications)
              ]''})
            [ "$out" = '[true,false,true,["my-svc"]]' ]
          '';
        }
        {
          desc = "refuses a name that's taken: a catalog app, a platform service, a pin";
          succeed = ''
            refuses 'a catalog app already' nixlab-new catalog-app foo-bar
            refuses 'a catalog app already' nixlab-new platform-service vaultwarden
            refuses 'a platform service already (modules/k8s/platform/core/longhorn.nix)' nixlab-new platform-service longhorn
            refuses 'a setting already' nixlab-new catalog-app k3s
            refuses 'pinned already' nixlab-new catalog-app alpine
            refuses "nixlab's own name" nixlab-new platform-service default
          '';
        }
        {
          desc = "refuses a name that isn't kebab-case, an unknown area or kind, and leaves the repository as it was";
          succeed = ''
            cp pins/default.nix ../pins
            for bad in Foo foo_bar foo- -foo foo--bar 1foo; do
              refuses kebab-case nixlab-new catalog-app "$bad"
            done
            refuses '--area: one of core' nixlab-new platform-service other --area vpn
            refuses 'Usage: nix run .#new' nixlab-new nosuch thing
            cmp pins/default.nix ../pins
            [ ! -e catalog/Foo.nix ] && [ ! -e modules/k8s/platform/vpn/other.nix ]
          '';
        }
      ];
    }
  );

  # A homelab repo's `nixlab new app`: nixlab new-app, as it is.
  scaffold-consumer = testLib.mkSandboxTest {
    name = "scaffold-consumer";
    runtimeInputs = [ (mkTools { inherit vars; }).new ];
    setup = "mkdir repo && cd repo && touch flake.nix vars.nix";
    steps = [
      {
        desc = "new app is new-app";
        succeed = "if nixlab-new app 2>../err; then exit 1; fi; grep -qF 'Usage: nixlab new-app' ../err";
      }
      {
        desc = "catalog apps and platform services are nixlab's own repository's";
        succeed = "! nixlab-new catalog-app foo 2>../err && grep -qF \"in nixlab's own repository\" ../err";
      }
    ];
  };

  # No skeleton from `nix run .#new` left half-done: every `# TODO(new):`
  # line gone (the build refuses the file anyway), and the changie fragment
  # it wrote filled in.
  unfinished = expect "unfinished" (
    map (p: is false p) (
      todo.unfinished {
        root = ../..;
        paths = [
          ../../catalog
          ../../modules
          ../../pins
        ];
        doc = "nix run .#new left it";
      }
      ++ (
        let
          fragments = lib.filter (f: lib.hasSuffix ".yaml" (toString f)) (
            lib.filesystem.listFilesRecursive ../../.changes/unreleased
          );
        in
        lib.concatMap (
          f:
          lib.optional (todo.hasMarker (builtins.readFile f)) "${lib.removePrefix "${toString ../..}/" (toString f)}: fill in the line `nix run .#new` wrote (its ${todo.marker})"
        ) fragments
      )
    )
  );
}
