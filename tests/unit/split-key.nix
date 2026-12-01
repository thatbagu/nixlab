# nixlab secrets split-key, for real (age, sops) in the build sandbox, on an
# existing lab from before the cluster's own key: the cluster's key opens
# secrets/k8s/ and NOT secrets.yaml; the nodes' key still opens both.
{
  pkgs,
  testLib,
  tools,
}:

let
  inherit (pkgs) lib;
  K = "$HOME/.config/sops/age/keys.txt";
  # sops with only the given key (it would also try ~/.config/sops/age/keys.txt).
  alone = key: "HOME=/nonexistent XDG_CONFIG_HOME=/nonexistent SOPS_AGE_KEY_FILE=${key} sops -d";
  k8sFiles = "secrets/k8s/pihole-system/pihole-admin.yaml secrets/k8s/wireguard-system/wireguard-secrets.yaml";
  # A lab as nixlab made it before (the shape of template/.sops.yaml, the
  # nodes' key for everything), in ../<dir>; $1: the .sops.yaml.
  lab = pkgs.writeShellScript "old-lab" ''
    set -euo pipefail
    mkdir -p "$2" && cd "$2" && touch flake.nix vars.nix
    pub=$(age-keygen -y ${K})
    sed "s/NODEKEY/$pub/g" "$1" > .sops.yaml
    printf 'k3s_token: "t0ken"\nprivate_ssh_key: "ssh-private"\nalice_wg_private_key: "wg-private"\n' > secrets.yaml
    sops -e -i secrets.yaml
    mkdir -p secrets/k8s/pihole-system secrets/k8s/wireguard-system
    printf 'apiVersion: v1\nkind: Secret\nmetadata:\n  name: pihole-admin\nstringData:\n  password: pihole-pw\n' > secrets/k8s/pihole-system/pihole-admin.yaml
    printf 'apiVersion: v1\nkind: Secret\nmetadata:\n  name: wireguard-secrets\nstringData:\n  server-private-key: wg-server\n' > secrets/k8s/wireguard-system/wireguard-secrets.yaml
    for f in ${k8sFiles}; do sops -e -i "$f"; done
  '';
  # The owner's shape: anchors under keys, `.*secrets\.yaml$` for the nodes.
  anchored = pkgs.writeText "sops.yaml" ''
    keys:
      - &primary NODEKEY
    creation_rules:
      - path_regex: secrets/k8s/.*\.yaml$
        unencrypted_regex: ^(apiVersion|kind|metadata|type)$
        mac_only_encrypted: true
        key_groups:
          - age:
              - *primary
      - path_regex: .*secrets\.yaml$
        key_groups:
          - age:
              - *primary
  '';
  # No anchors: recipients inline.
  inline = pkgs.writeText "sops.yaml" ''
    creation_rules:
      - path_regex: secrets/k8s/.*\.yaml$
        key_groups:
          - age:
              - NODEKEY
      - path_regex: secrets\.yaml$
        key_groups:
          - age:
              - NODEKEY
  '';
  # Shapes split-key doesn't touch: a plain age string; a rule before the
  # secrets/k8s/ one that catches its files.
  plainAge = pkgs.writeText "sops.yaml" ''
    creation_rules:
      - path_regex: secrets/k8s/.*\.yaml$
        age: NODEKEY
      - path_regex: secrets\.yaml$
        age: NODEKEY
  '';
  shadowed = pkgs.writeText "sops.yaml" ''
    creation_rules:
      - path_regex: .*\.yaml$
        age: NODEKEY
      - path_regex: secrets/k8s/.*\.yaml$
        key_groups:
          - age:
              - NODEKEY
  '';
  sums = "find .sops.yaml secrets.yaml secrets -type f -exec sha256sum {} +";
in
{
  tool-split-key = testLib.mkSandboxTest {
    name = "split-key";
    runtimeInputs = [
      tools.secrets
    ]
    ++ (with pkgs; [
      age
      sops
      yq-go
    ]);
    setup = ''
      mkdir -p $HOME/.config/sops/age && age-keygen -o ${K} 2>/dev/null
      ${lab} ${anchored} repo
      ${lab} ${inline} inline
      ${lab} ${plainAge} plain
      ${lab} ${shadowed} shadowed
      cp ${K} node.key && cd repo
    '';
    steps = [
      {
        desc = "the old lab: the nodes' key opens everything, no cluster key";
        succeed = "${alone "../node.key"} secrets.yaml >/dev/null && ! grep -q '^cluster_age_key:' secrets.yaml";
      }
      {
        desc = "split-key runs, and says what to commit and what deploying does";
        succeed = "nixlab-secrets split-key >out 2>&1 && grep -c 'git add .sops.yaml secrets.yaml secrets/k8s' out >/dev/null && grep -c 'secrets-hash' out >/dev/null || { cat out >&2; false; }";
      }
      {
        desc = "secrets.yaml has cluster_age_key, its name in plaintext (what the master's config looks for)";
        succeed = "grep -c '^cluster_age_key: ENC\\[' secrets.yaml >/dev/null && sops -d --extract '[\"cluster_age_key\"]' secrets.yaml > ../cluster.key && grep -c '^AGE-SECRET-KEY-' ../cluster.key >/dev/null";
      }
      {
        desc = "the cluster's key decrypts every secrets/k8s/ file";
        succeed = "for f in ${k8sFiles}; do ${alone "../cluster.key"} $f >/dev/null || exit 1; done && [ \"$(${alone "../cluster.key"} secrets/k8s/pihole-system/pihole-admin.yaml | yq .stringData.password)\" = pihole-pw ]";
      }
      {
        desc = "the cluster's key CANNOT decrypt secrets.yaml";
        fail = "${alone "../cluster.key"} secrets.yaml >/dev/null 2>&1";
      }
      {
        desc = "the nodes' key still decrypts both";
        succeed = "${alone "../node.key"} secrets.yaml >/dev/null && for f in ${k8sFiles}; do ${alone "../node.key"} $f >/dev/null || exit 1; done";
      }
      {
        desc = ".sops.yaml: the cluster's key (an anchor next to yours) in the secrets/k8s/ rule, not in secrets.yaml's";
        succeed = lib.concatStringsSep " && " [
          "export pub=$(age-keygen -y ../cluster.key)"
          "[ \"$(yq '.keys[1] | anchor' .sops.yaml)\" = cluster ]"
          "[ \"$(yq 'explode(.) | .creation_rules[0].key_groups[0].age | contains([strenv(pub)])' .sops.yaml)\" = true ]"
          "[ \"$(yq 'explode(.) | .creation_rules[1].key_groups[0].age | contains([strenv(pub)])' .sops.yaml)\" = false ]"
        ];
      }
      {
        desc = "a Secret made afterwards opens with the cluster's key too";
        succeed = "printf 'stringData:\\n  x: y\\n' > secrets/k8s/pihole-system/new.yaml && sops -e -i secrets/k8s/pihole-system/new.yaml && ${alone "../cluster.key"} secrets/k8s/pihole-system/new.yaml >/dev/null";
      }
      {
        desc = "twice-run safe: a second run changes nothing";
        succeed = "before=$(${sums}); nixlab-secrets split-key | grep -c 'nothing to do' >/dev/null && [ \"$(${sums})\" = \"$before\" ]";
      }
      {
        desc = "inline recipients (no keys: anchors) work too";
        succeed = lib.concatStringsSep " && " [
          "cd ../inline && nixlab-secrets split-key >/dev/null"
          "sops -d --extract '[\"cluster_age_key\"]' secrets.yaml > ../inline.key"
          "${alone "../inline.key"} secrets/k8s/wireguard-system/wireguard-secrets.yaml >/dev/null"
          "! ${alone "../inline.key"} secrets.yaml >/dev/null 2>&1"
          "[ \"$(yq '.creation_rules[1].key_groups[0].age | length' .sops.yaml)\" = 1 ]"
        ];
      }
      {
        desc = "a shape it doesn't know (a plain age string): refused, the manual steps printed, nothing changed";
        succeed = "cd ../plain && before=$(${sums}); ! nixlab-secrets split-key 2>err && grep -c 'By hand' err >/dev/null && [ \"$(${sums})\" = \"$before\" ]";
      }
      {
        desc = "another rule catching secrets/k8s/ files first: refused, nothing changed";
        succeed = "cd ../shadowed && before=$(${sums}); ! nixlab-secrets split-key 2>err && grep -c 'first' err >/dev/null && [ \"$(${sums})\" = \"$before\" ]";
      }
    ];
  };
}
