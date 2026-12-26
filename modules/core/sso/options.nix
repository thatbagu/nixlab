# Single sign-on, as vars.nix sees it: a module of nixlab's top-level
# evaluation (modules/top-level.nix), contributing these settings to
# nixlab.modules.vars.sso, which modules/vars/options.nix imports with every
# other feature's (nixlab.core.top) - not by this file's name. So the whole
# aspect - NixOS (providers/<p>/native.nix), nixidy
# (providers/<p>/kubernetes.nix) and these settings - stays in one folder
# (docs/architecture-direction.md, "One folder per feature", step F). A
# section (like every other multi-setting option in options.nix): takes
# only the settings below, any other one is a mistake, not silently
# ignored. `nixlab` is still the vars evaluation's own argument (the shared
# library: nixlab.core's providers), until that evaluation moves into the
# top-level one too.
{
  nixlab.modules.vars.sso =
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
              default = "authelia";
              description = "Which identity provider: Authelia (the default: your own password and a second factor, MFA and passkeys; Kubernetes or native) or Dex (automatic login over the VPN, no password, Kubernetes only). Switching is config only (docs/choices.md, Login). See modules/core/sso/.";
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
    };
}
