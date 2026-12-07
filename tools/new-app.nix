# nixlab new-app <name> <image> <port> [--no-commit]: scaffold apps/<name>.nix.
# The template and the reserved names are Nix; the script fills them in,
# pins the image digest (crane), writes the file and commits and pushes it
# (in a terminal it asks first; --no-commit: not).
{
  pkgs,
  lib,
  vars,
  mkTool,
  saveHelpers,
  ...
}:

let
  # Names nixlab itself uses (rendered directories, namespaces).
  reserved = [
    "apps"
    "argocd"
  ];

  # @NAME@, @IMAGE@ and @PORT@ are filled in by the script.
  templateText = ''
    # @NAME@: https://@NAME@.<your domain> (your LAN and the VPN: exposure = "lan").
    # All options: nixlab's docs/adding-charts.md (nixlab.webApp).
    { nixlab, ... }:

    nixlab.webApp {
      name = "@NAME@";
      image = "@IMAGE@";
      port = @PORT@;

      # Persistent storage (Longhorn, backed up with everything else):
      # storage."/data" = "1Gi";

      # Environment variables:
      # env.TZ = "UTC";

      # Values from a Kubernetes Secret (pushed from SOPS, see docs/secrets.md):
      # secretEnv.API_KEY = { secret = "@NAME@"; key = "api-key"; };

      # Another hostname, or null for no Ingress (cluster-internal only):
      # host = "something.''${nixlab.vars.domain}";
    }
  '';
  template = pkgs.writeText "app-template.nix" templateText;
in
(mkTool {
  name = "new-app";
  runtimeInputs = with pkgs; [
    crane
    git
    gnused
  ];
  text = ''
    no_commit=0 positional=()
    for a in "$@"; do
      case "$a" in
        --no-commit) no_commit=1 ;;
        *) positional+=("$a") ;;
      esac
    done
    if [[ ''${#positional[@]} -ne 3 ]]; then
      echo "Usage: nixlab new-app <name> <image> <port> [--no-commit]" >&2
      echo "Example: nixlab new-app uptime-kuma docker.io/louislam/uptime-kuma:1.23.16 3001" >&2
      exit 1
    fi
    name=''${positional[0]} image=''${positional[1]} port=''${positional[2]}
    ${saveHelpers}

    [[ "$name" =~ ^[a-z]([-a-z0-9]{0,40}[a-z0-9])?$ ]] \
      || { echo "Name must be lowercase letters, digits and dashes (it becomes a namespace and hostname)." >&2; exit 1; }
    case "$name" in
      ${lib.concatStringsSep "|" reserved}) echo "\"$name\" is reserved by nixlab, pick another name." >&2; exit 1 ;;
    esac
    [[ "$port" =~ ^[0-9]+$ ]] || { echo "Port must be a number." >&2; exit 1; }
    mkdir -p apps
    file="apps/$name.nix"
    [[ -e "$file" || -e "apps/$name" ]] && { echo "$file already exists." >&2; exit 1; }

    # Pin the image to its current digest, so the app only changes when you
    # change this file.
    if [[ "$image" != *@sha256:* ]]; then
      if digest=$(crane digest "$image" 2>/dev/null); then
        image="$image@$digest"
        echo "Pinned to $digest"
      else
        echo "Couldn't resolve a digest for $image (offline, private or misspelled?); using the tag as is."
      fi
    fi

    sed -e "s|@NAME@|$name|g" -e "s|@IMAGE@|$image|g" -e "s|@PORT@|$port|g" ${template} > "$file"
    # Flakes only see files git knows about, so register it right away.
    git add --intent-to-add "$file" 2>/dev/null || true

    echo "Created $file."
    echo "Preview it: nixlab render   (output in ./result/$name)"
    # In a terminal you may want to adjust it first (storage, env, ...).
    if [[ $no_commit == 0 && -t 0 ]]; then
      read -r -p "Commit and push now? [Y/n] " answer
      [[ ''${answer:-y} == [yY]* ]] || no_commit=1
    fi
    if [[ $no_commit == 1 ]]; then
      echo "Adjust it (storage, env, ...), then commit and push it: CI renders it, Argo CD deploys it."
      exit 0
    fi
    save "apps: add $name" "$file"
    echo "CI renders it, Argo CD deploys it within a few minutes."
  '';
})
// {
  # For the tests: the scaffold must render (tests/labs.nix).
  inherit templateText;
}
