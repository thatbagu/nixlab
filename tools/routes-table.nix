# The routes table (nixlab status --offline, and nixlab routes): every app
# reachable over HTTPS, from your repository's render: host, who reaches it
# (exposure: public, lan, vpn), app, where it runs (Kubernetes, a NixOS image
# there, or a node), its volumes and whether they're backed up; then each app
# namespace's isolation: on or off, and who gets in (modules/k8s/isolation.nix).
# Offline: it reads no cluster. routes_table [--json] (NIXLAB_APPS_DATA: the
# tests' render).
{
  pkgs,
  appsData ? null,
}:

{
  runtimeInputs = with pkgs; [
    jq
    util-linux
  ];
  shell = ''
    routes_table() {
      local data=''${NIXLAB_APPS_DATA:-${
        if appsData == null then "" else pkgs.writeText "nixlab-apps.json" (builtins.toJSON appsData)
      }}
      [[ -n "$data" ]] || { echo "This needs your lab's render (run it from your homelab repo)." >&2; return 1; }
      if [[ "''${1:-}" == --json ]]; then jq '.routes' "$data"; return; fi
      {
        echo "HOST	REACH	APP	RUNS ON	DATA"
        jq -r '.routes | sort_by(.hosts[0] // "") | .[] |
          (.hosts | join(",")) + "\t" + (.exposure // "-") + "\t" + .app + "\t" +
          (if .runtime == "native" then "node " + .node
           elif .kind == "nixos-image" then "kubernetes (NixOS image)" else "kubernetes" end) + "\t" +
          (if (.volumes | length) == 0 then "-"
           else "\(.volumes | length) volume(s), " + (if .backedUp then "backed up" else "NOT backed up" end) end)' "$data"
      } | column -t -s $'\t'
      # Isolation (networkPolicies), per namespace with an app of nixlab's.
      if [[ "$(jq '.isolation // [] | length' "$data")" -gt 0 ]]; then
        echo
        {
          echo "NAMESPACE	APPS	ISOLATION	LETS IN"
          jq -r '.isolation[] | .namespace + "\t" + (.apps | join(",")) + "\t" +
            (if .isolated then "on" else "off" end) + "\t" + (.letsIn | join("; "))' "$data"
        } | column -t -s $'\t'
      fi
    }
  '';
}
