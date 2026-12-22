# docs/platform-services.md, generated from the platform services' own docs
# fields (modules/k8s/interface.nix's config.docs.services, set by each
# modules/k8s/platform/<area>/<name>.nix) and nixlab.platformServices
# (tests/unit/docs.nix checks the page is up to date).
{
  lib,
  # labs.default.nixidyEnv.config.docs.services: name -> { summary; needs; }.
  platformDocs,
  # vars.namespaces (modules/vars/derived.nix): the services whose namespace
  # is one of its, by that key.
  namespaces,
  # lib/pin-owners.nix's definitions, for "platform/<name>".pins.
  pinIndex,
  # nixlab.platformServices.services (lib/default.nix): file, owned
  # Applications, on/off lab variant, switch, namespace.
  services,
  # nixlab.strings.mdCell (lib/helpers/strings.nix).
  strings,
}:

let
  namespaceOf =
    name:
    let
      key = services.${name}.namespace or null;
    in
    if key == null then
      "—"
    else if namespaces ? ${key} then
      "`${namespaces.${key}}`"
    else
      "`${key}`";

  imagesOf =
    name:
    let
      images = pinIndex."platform/${name}".pins.images or [ ];
    in
    if images == [ ] then "—" else lib.concatMapStringsSep ", " (i: "`${i}`") images;

  switchOf =
    name:
    let
      s = services.${name}.switch or null;
    in
    if s == null then "always on (with Kubernetes)" else "`${s}`";

  row =
    name:
    let
      d =
        platformDocs.${name} or {
          summary = "(no docs)";
          needs = [ ];
        };
      needs = lib.concatStringsSep ", " (d.needs or [ ]);
    in
    "| ${name} | ${strings.mdCell d.summary} | ${switchOf name} | ${namespaceOf name} | ${imagesOf name} | ${needs} |";
in
''
  <!-- Generated from the platform services' own docs fields and
       lib/platform-services.nix by modules/k8s/platform/_page.nix: don't
       edit by hand.
       Regenerate: nix build .#checks.x86_64-linux.platform-services-reference -o result && cp result docs/platform-services.md -->
  # Platform Services Reference

  One row per platform service ([Platform Services](./services.md) has the prose; [App Catalog](./catalog.md) is the apps you turn on yourself).

  | Service | What it does | Switch | Namespace | Images | Needs |
  |---|---|---|---|---|---|
  ${lib.concatMapStringsSep "\n" row (lib.attrNames services)}
''
