# Single sign-on, as vars.nix sees it: declared here, not in
# modules/vars/options.nix (which only imports this file through its own
# `imports`), so the whole aspect - NixOS (providers/<p>/native.nix),
# nixidy (providers/<p>/kubernetes.nix) and these settings - stays in one
# folder (docs/architecture-direction.md, "One folder per feature"). A
# section (like every other multi-setting option in options.nix): takes
# only the settings below, any other one is a mistake, not silently
# ignored.
{
  lib,
  nixlab,
  ...
}:

let
  inherit (lib) mkOption types;
in
{
  options.sso = mkOption {
    type = types.submodule {
      options = {
        enable = mkOption {
          type = types.bool;
          default = false;
          description = "Run single sign-on.";
        };
        provider = mkOption {
          # core/sso/'s providers.
          type = types.enum (lib.attrNames nixlab.core.sso.providers);
          default = "dex";
          description = "Which identity provider: Dex (automatic login over the VPN, no password, Kubernetes only), Authelia (your own password and a second factor, MFA and passkeys; Kubernetes or native) or Kanidm (the same, with passkeys as a credential of their own, every OIDC client public). Switching is config only (docs/choices.md, Login). See modules/core/sso/.";
        };
        requireMfa = mkOption {
          type = types.bool;
          default = true;
          description = "Kanidm only (sso.provider = \"kanidm\"): require a second factor (passkey or TOTP), not a password alone, to sign in (its own credential_type_minimum = \"mfa\"). false relaxes it to a password alone (\"any\") - the test lab's own relaxation; leave it on for a real lab.";
        };
        clients = mkOption {
          type = types.listOf (types.attrsOf types.anything);
          default = [ ];
          example = [
            {
              id = "grafana";
              redirectURIs = [ "https://grafana.example.org/login/generic_oauth" ];
            }
          ];
          description = "OIDC clients of your own apps: { id; name ? id; redirectURIs; public ? false; namespace ? id; }. One that isn't public gets a generated secret, in the Secret sso-<id> (key client-secret) in its namespace.";
        };
      };
    };
    default = { };
    description = "Single sign-on (OIDC) at https://auth.<domain> (docs: SSO).";
  };
}
