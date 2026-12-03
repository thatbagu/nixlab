# Commands that finish the job: what they change is committed and pushed
# (here to a bare repository standing in for GitHub), --no-commit leaves it
# for you, and they run from anywhere in the repo. add-wg-user writes the
# user into vars.nix itself, --show prints the config again, --remove takes
# the user out, and an edit it can't make safely is refused. Also: nixlab.sh
# doctor runs the repo's doctor. (add-node, replace-node: lifecycle.nix;
# rekey: rekey.nix.)
{
  pkgs,
  testLib,
  tools,
}:

let
  # Nix for nixlab.sh: records what it's asked to run.
  fakeNix = pkgs.writeShellScriptBin "nix" ''
    echo "$*" >> "$HOME/nix.log"
    case " $* " in *" --version "*) echo "nix (fake) 2.0" ;; esac
  '';
  key = "SOPS_AGE_KEY_FILE=$HOME/.config/sops/age/keys.txt";
  # vars.nix as the flake reads it: one value.
  eval = expr: "nix-instantiate --eval -E '(import ./vars.nix).${expr}' 2>/dev/null";
  # HEAD is on the remote too.
  pushed = ''[ "$(git rev-parse HEAD)" = "$(git --git-dir=../remote.git rev-parse main)" ]'';
  files = ''git show --format= --name-only HEAD | sort | tr '\n' ' ' '';
in
{
  tool-commit = testLib.mkSandboxTest {
    name = "tools-commit";
    runtimeInputs = [
      tools.init
      tools.add-wg-user
      tools.new-app
      tools.nixlab
    ]
    ++ (with pkgs; [
      sops
      wireguard-tools
      git
      nix
    ]);
    setup = ''
      cp -r ${../../template} repo && chmod -R u+w repo && cd repo
      git init -q -b main && git config user.email t@t && git config user.name t
      printf 'pw-test-1\npw-test-1\n' | nixlab-init >/dev/null
      # (The sandbox has no /usr/bin/env, for the leak guard init turned on.)
      sed -i "1s|.*|#!$(command -v bash)|" .githooks/pre-commit
      git add -A && git commit -qm init
      git init -q --bare ../remote.git && git remote add origin ../remote.git && git push -q -u origin main
      export ${key}
    '';
    steps = [
      {
        desc = "add-wg-user writes the user into vars.nix (group and address), stores the keys, commits exactly that and pushes";
        succeed = ''
          nixlab-add-wg-user alice --group admin > alice.out
          [ "$(${eval "wireguardUsers.alice.ip"})" = '"10.0.100.2"' ]
          [ "$(${eval "wireguardUsers.alice.group"})" = '"admin"' ]
          [ "$(${eval "wireguardUsers.alice.publicKeySecret"})" = '"alice_wg_public_key"' ]
          [ "$(${eval "wireguardUsers.alice.enabled"})" = true ]
          sops -d secrets/k8s/wireguard-system/wireguard-secrets.yaml | grep -c '^    alice_wg_public_key: ' >/dev/null
          sops -d secrets.yaml | grep -c '^alice_wg_private_key: ' >/dev/null
          [ "$(git log -1 --format=%s)" = "VPN: add alice" ]
          [ "$(${files})" = "secrets.yaml secrets/k8s/wireguard-system/wireguard-secrets.yaml vars.nix " ]
          ${pushed}
          [ -z "$(git status --porcelain --untracked-files=no)" ]
        '';
      }
      {
        desc = "it prints the config and a QR code, and saves the config as ./alice.conf (0600, ignored by git)";
        succeed = ''
          grep -c 'Address = 10.0.100.2/32' alice.out >/dev/null
          grep -c '█' alice.out >/dev/null
          [ "$(stat -c %a alice.conf)" = 600 ]
          grep -c 'Address = 10.0.100.2/32' alice.conf >/dev/null
          git check-ignore -q alice.conf
        '';
      }
      {
        desc = "the key pair matches: the config's private key belongs to the public key the VPN server gets";
        succeed = ''[ "$(grep -oP '^PrivateKey = \K.*' alice.conf | wg pubkey)" = "$(sops -d --extract '["stringData"]["alice_wg_public_key"]' secrets/k8s/wireguard-system/wireguard-secrets.yaml)" ]'';
      }
      {
        desc = "from a subdirectory, with --no-commit: the next free address (vars.nix as it is now), the config saved there, nothing committed";
        succeed = ''
          mkdir -p apps/sub && cd apps/sub
          nixlab-add-wg-user bob --no-commit > ../../bob.out
          cd ../..
          test -f apps/sub/bob.conf
          [ "$(${eval "wireguardUsers.bob.ip"})" = '"10.0.100.3"' ]
          [ "$(${eval "wireguardUsers.bob.group"})" = '"family"' ]
          [ "$(git log -1 --format=%s)" = "VPN: add alice" ]
          grep -c 'Not committed (--no-commit)' bob.out >/dev/null
          ! git diff --quiet -- vars.nix
          git checkout -q -- vars.nix secrets.yaml secrets/k8s
        '';
      }
      {
        desc = "an existing user is refused, nothing changed";
        succeed = ''
          before=$(sha256sum vars.nix secrets.yaml)
          ! nixlab-add-wg-user alice 2>err
          grep -c 'alice is already in vars.nix wireguardUsers' err >/dev/null
          [ "$(sha256sum vars.nix secrets.yaml)" = "$before" ]
        '';
      }
      {
        desc = "a wireguardUsers it doesn't know how to edit is refused, nothing changed";
        succeed = ''
          sed -i 's/^  wireguardUsers = {$/  wireguardUsers = { } \/\/ {/' vars.nix
          before=$(sha256sum vars.nix secrets.yaml)
          ! nixlab-add-wg-user carol 2>err
          grep -c "Can't find wireguardUsers" err >/dev/null
          [ "$(sha256sum vars.nix secrets.yaml)" = "$before" ]
          git checkout -q -- vars.nix
        '';
      }
      {
        desc = "an unknown group or a taken address is refused";
        succeed = ''
          ! nixlab-add-wg-user carol --group nosuch 2>err && grep -c 'not a VPN group' err >/dev/null
          ! nixlab-add-wg-user carol --ip 10.0.100.2 2>err && grep -c 'another user has it' err >/dev/null
          git diff --quiet
        '';
      }
      {
        desc = "--show prints the same config and the QR code again, from the secrets";
        succeed = ''
          rm alice.conf
          nixlab-add-wg-user --show alice > show.out
          [ "$(grep PrivateKey show.out)" = "$(grep PrivateKey alice.out)" ]
          grep -c 'Address = 10.0.100.2/32' show.out >/dev/null && grep -c '█' show.out >/dev/null
          test -f alice.conf
        '';
      }
      {
        desc = "--show of an unknown user is refused";
        fail = "nixlab-add-wg-user --show nobody >/dev/null 2>&1";
      }
      {
        desc = "--remove takes the user out of vars.nix and the secrets, deletes the config, commits and pushes";
        succeed = ''
          nixlab-add-wg-user --remove alice > rm.out
          [ "$(${eval "wireguardUsers ? alice"})" = false ]
          ! sops -d secrets.yaml | grep -c alice_wg_private_key >/dev/null
          ! sops -d secrets/k8s/wireguard-system/wireguard-secrets.yaml | grep -c alice_wg_public_key >/dev/null
          ! test -e alice.conf
          [ "$(git log -1 --format=%s)" = "VPN: remove alice" ]
          ${pushed}
          # vars.nix is back to what it was before alice.
          git diff --quiet HEAD~2 -- vars.nix
        '';
      }
      {
        desc = "--remove of an unknown user is refused";
        fail = "nixlab-add-wg-user --remove nobody >/dev/null 2>&1";
      }
      {
        desc = "new-app commits and pushes the app (no terminal: without asking), and nothing else you staged";
        succeed = ''
          echo x > unrelated.txt && git add unrelated.txt
          nixlab-new-app whoami docker.io/traefik/whoami:v1.11.0 80 > app.out
          [ "$(git log -1 --format=%s)" = "apps: add whoami" ]
          [ "$(${files})" = "apps/whoami.nix " ]
          ${pushed}
          git diff --cached --name-only | grep -cx unrelated.txt >/dev/null
          grep -c 'nixlab render' app.out >/dev/null
          git reset -q unrelated.txt && rm unrelated.txt
        '';
      }
      {
        desc = "new-app --no-commit doesn't, and nixlab new-app works from a subdirectory";
        succeed = ''
          cd apps/sub && nixlab new-app other docker.io/traefik/whoami:v1.11.0 80 --no-commit >/dev/null && cd ../..
          test -f apps/other.nix && ! test -e apps/sub/apps
          [ "$(git log -1 --format=%s)" = "apps: add whoami" ]
          rm apps/other.nix && git reset -q -- apps/other.nix
        '';
      }
      {
        desc = "a push that fails keeps the commit and says how to push";
        succeed = ''
          git remote set-url origin ../nowhere.git
          nixlab-new-app third docker.io/traefik/whoami:v1.11.0 80 > out
          [ "$(git log -1 --format=%s)" = "apps: add third" ]
          grep -c "Couldn't push" out >/dev/null && grep -c 'git push' out >/dev/null
          git remote set-url origin ../remote.git
        '';
      }
      {
        desc = "outside a homelab repository a tool says so";
        succeed = "cd / && ! nixlab-new-app x y 1 2>$HOME/err && grep -c 'Run this inside your homelab repository' $HOME/err >/dev/null";
      }
      {
        desc = "a file with changes of yours isn't swept into the commit: the others are, and it says so";
        succeed = ''
          echo "# mine" >> vars.nix
          nixlab-add-wg-user carol > carol.out
          grep -cF "vars.nix had changes of yours before this, so it isn't committed: review and commit it yourself" carol.out >/dev/null
          [ "$(git log -1 --format=%s)" = "VPN: add carol" ]
          [ "$(${files})" = "secrets.yaml secrets/k8s/wireguard-system/wireguard-secrets.yaml " ]
          ${pushed}
          grep -c '^# mine$' vars.nix >/dev/null && grep -c '"carol" = {' vars.nix >/dev/null
          ! git show HEAD:vars.nix | grep -c carol >/dev/null
        '';
      }
      {
        desc = "...staged changes count too";
        succeed = ''
          git add vars.nix
          nixlab-add-wg-user dave > dave.out
          grep -cF "vars.nix had changes of yours before this" dave.out >/dev/null
          [ "$(git log -1 --format=%s)" = "VPN: add dave" ]
          ! git show HEAD:vars.nix | grep -c dave >/dev/null
        '';
      }
      {
        desc = "sh nixlab.sh doctor runs the repo's doctor (from a subdirectory too)";
        succeed = ''
          cd apps/sub
          PATH=${fakeNix}/bin:$PATH sh ${../../tools/nixlab.sh} doctor 2> err
          grep -c 'nix (fake) 2.0' err >/dev/null
          grep -cE " run $(cd ../.. && pwd)#doctor( |$)" $HOME/nix.log >/dev/null
        '';
      }
    ];
  };
}
