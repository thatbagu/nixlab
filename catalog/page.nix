# docs/catalog.md, generated from the catalog's entries (tests/unit/docs.nix
# checks the page is up to date).
{ lib }:

let
  nixlabLib = import ../lib { inherit lib; };
  cat = nixlabLib.catalog;
  catalog = cat.entries;
  byCategory = builtins.groupBy (n: catalog.${n}.meta.category) (lib.attrNames catalog);
  row =
    n:
    let
      m = catalog.${n}.meta;
    in
    "| [${n}](${m.homepage}) | ${lib.replaceStrings [ "<" ">" ] [ "&lt;" "&gt;" ] m.description}${
      lib.optionalString (m ? guide) " See [${n}](${m.guide})."
    } | ${
      lib.concatMapStringsSep ", " (
        r: if r == "kubernetes" && cat.kindOf n != "module" then "kubernetes (${cat.kindOf n})" else r
      ) (cat.runtimesOf catalog.${n})
    } | ${m.exposure or "lan"} | ${if m ? sso then "yes" else ""} | ${
      lib.concatStringsSep "<br>" (
        lib.mapAttrsToList (
          s: o:
          "`${s}` (${o.type.description}, default `${builtins.toJSON o.default}`): ${escape o.description}"
        ) (catalog.${n}.settings or { })
      )
    } |";
  escape = lib.replaceStrings [ "<" ">" "|" ] [ "&lt;" "&gt;" "\\|" ];
in
''
  <!-- Generated from catalog/ by catalog/page.nix: don't edit by hand.
       Regenerate: nix build .#checks.x86_64-linux.catalog-reference -o result && cp result docs/catalog.md -->
  # App Catalog

  Popular self-hosted apps, each turned on with one line in `vars.nix`:

  ```nix
  apps.jellyfin.enable = true;
  ```

  Each app is then at `https://<name>.<domain>` through the gateway (or the `host` you give it), with its data kept and backed up like any app. How it runs follows your lab:

  - **With Kubernetes** (`kubernetes.enable`, the default): as a pod, with failover and replicated storage.
  - **Without Kubernetes:** natively, as a NixOS service on your first master (or the `node` you give it).

  An app with a Kubernetes side of its own (`chart` or `image` in the Runs column) runs its upstream Helm chart or official image there, with the same defaults as its NixOS form. Every other one is the same NixOS configuration either way: on Kubernetes, nixlab turns the app's NixOS service into a container image (`translated`: built on your nodes, from the same package and settings; no registry), with its data at the same paths. So the same version runs both ways, and switching an app is moving its data (`nixlab move-app`). It updates with nixpkgs.

  `apps.<name>.runtime` picks the other one for an app (e.g. a native Jellyfin on the node with the GPU, in a Kubernetes lab). An app that runs only natively runs natively next to k3s by itself (no failover: `nixlab status` notes it); one that runs only on Kubernetes needs `kubernetes.enable`.

  Every app here is tested: it comes up, answers over HTTPS through the gateway, and again after a restart (`vm-catalog-*`).

  | Setting | What it does |
  |---|---|
  | `apps.<name>.enable` | Run it. |
  | `apps.<name>.host` | Where it's reached (default `<name>.<domain>`). |
  | `apps.<name>.runtime` | `"kubernetes"` or `"native"` (default: kubernetes when the lab runs k3s). |
  | `apps.<name>.node` | The node it runs on, by hostname (natively: default the first master; on Kubernetes: pins it). |
  | `apps.<name>.native` | Your NixOS settings for it, over the entry's: natively, and in its image when it's translated (the Runs column). |
  | `apps.<name>.kubernetes` | For an app with a Kubernetes side of its own (`chart` or `image` in the Runs column): your Helm values, or `nixlab.webApp` arguments (`env`, `args`, ...), over the entry's. |
  | `apps.<name>.exposure` | Who can reach it: `"public"` (anyone), `"lan"` (your LAN and the VPN), `"vpn"` (only VPN users, through the VPN: needs `vpn.enable`) or `"none"` (no route). Default: the app's own (the "Reached by" column below), or `"public"` for a host under one of `edge.domains`. See [Who can reach an app](./adding-charts.md#who-can-reach-an-app-exposure). |
  | `apps.<name>.vpnGroups` | With `exposure = "vpn"`: only these VPN groups' users (`[ "family" ]`); default every VPN user. |
  | `apps.<name>.auth` | `true`: a login page in front ([vars.nix `auth`](./adding-charts.md#requiring-a-login)), on Kubernetes. For apps without a login of their own, reached only from a browser. |
  | `apps.<name>.sso` | For the apps with "yes" in the SSO column: with [single sign-on](./sso.md) (`sso.enable`), on Kubernetes, the app signs VPN users in through it, set up by nixlab (its client registered with Dex, its secret generated). On by default there; `false` turns it off. |

  ### Changing anything else

  Each runtime has its own overrides, in its own words, over the entry's values (which are defaults), so you set only what you want different:

  - `apps.<name>.native`: NixOS settings, merged into the app's NixOS service: natively on its node, or into its image on Kubernetes when the app is translated (the Runs column says `kubernetes (translated)`).
  - `apps.<name>.kubernetes`: for an app with a Kubernetes side of its own (`kubernetes (chart)` or `kubernetes (image)`): Helm values over the entry's for a chart, `nixlab.webApp` arguments (`env`, `args`, `resources`, ...) for an image.

  ```nix
  apps.vaultwarden = {
    enable = true;
    native.services.vaultwarden.config = { SMTP_HOST = "smtp.example.com"; SMTP_FROM = "vault@example.com"; };
  };
  ```

  An override for the side an app doesn't run on is kept (it applies once you switch) and warned about at build time. The NixOS options are the app's module's (search them at [search.nixos.org/options](https://search.nixos.org/options)). For anything beyond settings: natively, a NixOS module of your own in `flake.nix` (`extraNixosModules`); for the Kubernetes objects, an app module of your own in `apps/` (it can set `applications.<name>`).

  ### Entries of your own

  An app nixlab doesn't have, or your own take on one it has: a file in your repo's `catalog/` (mkFlake picks the directory up: `extraCatalog`), in the same format as nixlab's, wins over nixlab's entry of the same name. See [Writing a catalog entry](./catalog-entries.md).

  ### What changes on Kubernetes

  On Kubernetes, the app's systemd units run in one container, under a small supervisor that does what systemd would: each unit as its own user and group, with its environment, credentials, state directories, setup steps and timers, in order. What systemd enforces per unit beyond that, the container replaces with its own isolation. These unit settings aren't applied (and nor is any other setting not listed among those applied: ${
    lib.concatMapStringsSep ", " (k: "`${k}`") nixlabLib.oci.applied
  }):

  | Settings | What holds instead |
  |---|---|
  ${lib.concatMapStringsSep "\n" (
    g: "| ${lib.concatMapStringsSep ", " (k: "`${k}`") g.keys} | ${g.instead} |"
  ) nixlabLib.oci.notEnforced}
  ${lib.concatStrings (
    lib.mapAttrsToList (cat: names: ''

      ## ${cat}

      | App | What it is | Runs | Reached by | SSO | nixlab's settings for it |
      |---|---|---|---|---|---|
      ${lib.concatMapStringsSep "\n" row names}
    '') byCategory
  )}''
