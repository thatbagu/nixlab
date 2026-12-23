# What apps.<name>'s settings become when the module system leaves them
# null: modules/apps/catalog.nix's settingsOf, ssoOn and handoverArgs, and
# lib/apps/isolation.nix's own `isolation ? true` default, read these
# instead of repeating the values, so catalog/_apps-page.nix's generated
# app pages (through lib/catalog/catalog.nix's commonDefaults, which adds
# `nodeOf` to these) can show the same resolution the module uses and
# never disagree with it.
{
  # apps.<name>.host, when null: its own name under the lab's domain.
  hostOf = name: domain: "${name}.${domain}";
  # apps.<name>.sso, when null: on, for an app with its own meta.sso (the
  # gates around that - sso.enable, Kubernetes only - decide whether sso
  # can apply at all, not what null itself becomes).
  sso = true;
  # apps.<name>.fresh, when null: false (with per-app backups to S3, a
  # runtime switch carries its data over; without them, it's warned about
  # instead of being forced fresh).
  fresh = false;
  # apps.<name>.keepOldData, when null: true (the side a runtime switch
  # leaves keeps its data, set aside once the other side has taken over).
  keepOldData = true;
  # apps.<name>.isolation, when null: true (isolated from every other
  # app's namespace: lib/apps/isolation.nix).
  isolation = true;
}
