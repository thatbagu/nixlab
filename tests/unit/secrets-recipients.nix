# nixlab secrets add-recipient/remove-recipient and backup-key, for real
# (age, sops) in the build sandbox: a second way to decrypt secrets.yaml and
# secrets/k8s/ (docs/secrets.md: "Don't lose your key"), so losing the lab's
# own age key doesn't lose them for good; and `nixlab doctor`'s check for it.
#
# The lab's own age key comes from `nixlab init` (freshly generated, lives
# only in this sandbox, never committed). The "second" identity is the
# published test key (tests/vm/age-key.txt), used read-only throughout --
# never written to, so nothing here needs a secret committed to the repo.
{
  pkgs,
  testLib,
  tools,
}:

let
  SECOND = ../vm/age-key.txt;
  # sops with only the given key (it would also try ~/.config/sops/age/keys.txt).
  # A plain bash path (the setup copies ${SECOND} to ../second.key: toString
  # on a path loses its store context, so it must be copied in, not
  # referenced in place, the way the other sandbox tests copy their keys).
  alone = key: "HOME=/nonexistent XDG_CONFIG_HOME=/nonexistent SOPS_AGE_KEY_FILE=${key} sops -d";
  k8sFile = "secrets/k8s/pihole-system/pihole-admin.yaml";
  sums = "sha256sum .sops.yaml | cut -d' ' -f1";
in
{
  tool-secrets-recipients = testLib.mkSandboxTest {
    name = "secrets-recipients";
    runtimeInputs = [
      tools.init
      tools.secrets
      tools.doctor
    ]
    ++ (with pkgs; [
      age
      sops
    ]);
    setup = ''
      cp -r ${../../template} repo && chmod -R u+w repo
      cp ${SECOND} second.key
      cd repo
      printf 'pw-test-1\npw-test-1\n' | nixlab-init >/dev/null
      second_pub=$(age-keygen -y ../second.key)
      primary_pub=$(age-keygen -y "$HOME/.config/sops/age/keys.txt")
      cluster_pub=$(sops -d --extract '["cluster_age_key"]' secrets.yaml | age-keygen -y)
    '';
    steps = [
      {
        desc = "before: doctor warns (one recipient, no confirmed backup)";
        succeed = "nixlab-doctor > doc1.txt 2>&1 || [ $? = 1 ]; grep -c 'losing the age key would lose secrets.yaml and its backups for good' doc1.txt >/dev/null";
      }
      {
        desc = "the published test key doesn't decrypt secrets.yaml yet";
        fail = "${alone "../second.key"} secrets.yaml >/dev/null 2>&1";
      }
      {
        desc = "add-recipient refuses something that isn't an age recipient";
        succeed = "! nixlab-secrets add-recipient not-a-key 2>err.txt && grep -c 'Not an age recipient' err.txt >/dev/null";
      }
      {
        desc = "add-recipient: added to every rule, every secret rekeyed";
        succeed = ''
          nixlab-secrets add-recipient "$second_pub" --no-commit > out.txt 2>&1 || { cat out.txt >&2; false; }
          grep -c "added $second_pub to every rule in .sops.yaml" out.txt >/dev/null
          grep -c "Done: " out.txt >/dev/null
        '';
      }
      {
        desc = "either key now decrypts secrets.yaml";
        succeed = "${alone "../second.key"} secrets.yaml >/dev/null && sops -d secrets.yaml >/dev/null";
      }
      {
        desc = "either key now decrypts a cluster Secret too";
        succeed = "${alone "../second.key"} ${k8sFile} >/dev/null && sops -d ${k8sFile} >/dev/null";
      }
      {
        desc = "doctor: a second recipient is enough, even without a confirmed backup";
        succeed = ''
          nixlab-doctor > doc2.txt 2>&1 || [ $? = 1 ]
          ! grep -c 'losing the age key would lose secrets.yaml' doc2.txt >/dev/null
          grep -c 'a second recipient in .sops.yaml can decrypt if the age key is lost' doc2.txt >/dev/null
        '';
      }
      {
        desc = "add-recipient again: already there, .sops.yaml unchanged";
        succeed = ''
          before=$(${sums})
          nixlab-secrets add-recipient "$second_pub" --no-commit | grep -c "already has $second_pub" >/dev/null
          [ "$(${sums})" = "$before" ]
        '';
      }
      {
        desc = "remove-recipient refuses the key you're running it with";
        succeed = "! nixlab-secrets remove-recipient \"$primary_pub\" --no-commit 2>err.txt && grep -c \"That's the key you're running this with\" err.txt >/dev/null";
      }
      {
        desc = "remove-recipient refuses the cluster's own key";
        succeed = "! nixlab-secrets remove-recipient \"$cluster_pub\" --no-commit 2>err.txt && grep -c \"That's the cluster's own key\" err.txt >/dev/null";
      }
      {
        desc = "remove-recipient: out of every rule, every secret rekeyed";
        succeed = ''
          nixlab-secrets remove-recipient "$second_pub" --no-commit > out2.txt 2>&1 || { cat out2.txt >&2; false; }
          grep -c "removed $second_pub from .sops.yaml" out2.txt >/dev/null
        '';
      }
      {
        desc = "the published test key no longer decrypts anything";
        succeed = "! ${alone "../second.key"} secrets.yaml >/dev/null 2>&1 && ! ${alone "../second.key"} ${k8sFile} >/dev/null 2>&1";
      }
      {
        desc = "your own key still decrypts everything";
        succeed = "sops -d secrets.yaml >/dev/null && sops -d ${k8sFile} >/dev/null";
      }
      {
        desc = "doctor warns again: back to one recipient";
        succeed = "nixlab-doctor > doc3.txt 2>&1 || [ $? = 1 ]; grep -c 'losing the age key would lose secrets.yaml' doc3.txt >/dev/null";
      }
      {
        desc = "remove-recipient again: not there, no-op, .sops.yaml unchanged";
        succeed = ''
          before=$(${sums})
          nixlab-secrets remove-recipient "$second_pub" --no-commit | grep -c "doesn't have $second_pub" >/dev/null
          [ "$(${sums})" = "$before" ]
        '';
      }
      {
        desc = "backup-key refuses when stdout isn't a terminal, by default";
        succeed = ''
          ! nixlab-secrets backup-key < /dev/null > key.out 2>err.txt
          grep -c "Refusing: stdout isn't a terminal" err.txt >/dev/null
          [ ! -s key.out ]
          [ ! -e "$HOME/.config/sops/age/keys.txt.backup-confirmed" ]
        '';
      }
      {
        desc = "backup-key, declined: nothing recorded";
        succeed = ''
          printf 'no\n' | nixlab-secrets backup-key --force-stdout > key.out 2>err.txt && exit 1
          grep -c 'Not confirmed' err.txt >/dev/null
          [ ! -e "$HOME/.config/sops/age/keys.txt.backup-confirmed" ]
        '';
      }
      {
        desc = "backup-key, confirmed: the key and its QR code on stdout, never the key in the marker";
        succeed = ''
          printf 'yes\n' | nixlab-secrets backup-key --force-stdout > key.out 2>err.txt
          grep -c "$primary_pub" key.out >/dev/null
          grep -c 'AGE-SECRET-KEY' key.out >/dev/null
          f="$HOME/.config/sops/age/keys.txt.backup-confirmed"
          [ -e "$f" ]
          grep -c '^confirmed: ' "$f" >/dev/null
          ! grep -c 'AGE-SECRET-KEY' "$f" >/dev/null
        '';
      }
      {
        desc = "doctor: a confirmed backup is enough too, even with one recipient";
        succeed = ''
          nixlab-doctor > doc4.txt 2>&1 || [ $? = 1 ]
          ! grep -c 'losing the age key would lose secrets.yaml' doc4.txt >/dev/null
          grep -c 'an offline backup of the age key is confirmed' doc4.txt >/dev/null
        '';
      }
    ];
  };
}
