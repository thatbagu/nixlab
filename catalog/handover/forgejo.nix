# Forgejo's own overrides (docs/catalog-entries.md): its chart's claim (no
# `persistence.create` of its own: nixlab makes the claim, the chart's
# values take it at `persistence.claimName`), and the owner its restored
# data is given to on Kubernetes (the rootless image's uid; natively its
# systemd service's own user already owns it). No `convert`: the chart's
# database and repository settings (catalog/forgejo.nix) put them at the
# same relative paths under /data as the NixOS module's under
# /var/lib/forgejo, so a plain restore already lands them right.
{
  claims.var-lib-forgejo = "persistence.claimName";
  volumes.var-lib-forgejo.owner.kubernetes = "1000:1000";
}
