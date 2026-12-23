# NixOS VM test of the catalog's Immich, natively: it comes up through the
# gateway over HTTPS, its admin account is made at its first start, signs
# in, uploads one photo through its own API, and both survive a restart.
#
# No runtime switch here (catalog/handover/immich.nix, move.enable =
# false: its database isn't carried between runtimes yet), unlike
# catalog-jellyfin.nix and the others: tests/generate/catalog.nix skips
# this entry for the same reason (catalog/immich.nix, tests.vmGeneric =
# false), so this file covers what the generic one would otherwise (up,
# through the gateway, and again after a restart), plus what it never does
# for any entry (an authenticated API call).
{
  pkgs,
  mkVmLab,
  testLib,
  vmNode,
  allLayersOff,
}:

let
  inherit (pkgs) lib;
  lab = mkVmLab {
    overrides = allLayersOff // {
      nodes.tmaster.address = "192.168.1.2";
      apps.immich = {
        enable = true;
        runtime = "native";
      };
    };
  };
  native = lab.nixidyEnv.config.nixlab.nativeApps;
  host = native.immich.host;
  rootCa = "/var/lib/caddy/.local/share/caddy/pki/authorities/local/root.crt";
  base = "https://${host}";
  curl = "curl -s --max-time 10 --cacert ${rootCa} --resolve ${host}:443:127.0.0.1";
  health = "[[ $(${curl} -o /dev/null -w '%{http_code}' ${base}/api/server/ping) =~ ^[23] ]]";
  passwordFile = "/run/secrets/nixlab-immich-admin-account-password";
  # A tiny (2x2) valid JPEG: not a special case, just the one file this
  # test uploads.
  photo = pkgs.writeTextDir "photo.jpg.b64" ''
    /9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAMCAgICAgMCAgIDAwMDBAYEBAQEBAgGBgUGCQgKCgkICQkKDA8MCgsOCwkJDRENDg8QEBEQCgwSExIQEw8QEBD/2wBDAQMDAwQDBAgEBAgQCwkLEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBD/wAARCAACAAIDAREAAhEBAxEB/8QAFAABAAAAAAAAAAAAAAAAAAAAB//EABQQAQAAAAAAAAAAAAAAAAAAAAD/xAAVAQEBAAAAAAAAAAAAAAAAAAAGCP/EABQRAQAAAAAAAAAAAAAAAAAAAAD/2gAMAwEAAhEDEQA/ACRUBm//2Q==
  '';
in
testLib.mkVmTest {
  name = "nixlab-catalog-immich";
  inherit lab;
  node = {
    imports = [
      (vmNode lab "tmaster" {
        memory = 4096;
        cores = 2;
        diskSize = 8192;
        persist = 4096;
      })
    ];
    environment.systemPackages = [
      pkgs.curl
      pkgs.jq
    ];
  };

  subtests = [
    {
      name = "Immich comes up, through the gateway";
      steps = [
        {
          waitForUnit = "multi-user.target";
          timeout = 900;
        }
        {
          waitForUnit = "caddy.service";
          timeout = 300;
        }
        {
          desc = "Caddy made its internal CA";
          waitUntil = "test -s ${rootCa}";
          timeout = 120;
        }
        {
          waitForUnit = "immich-server.service";
          timeout = 900;
        }
        {
          desc = "it answers at ${base}/api/server/ping";
          waitUntil = health;
          timeout = 600;
        }
        {
          desc = "its admin account was made at its first start";
          waitUntil = "journalctl -u immich-admin --no-pager | grep -qF 'immich admin: made the account'";
          timeout = 300;
        }
      ];
    }
    {
      name = "the admin account signs in, and uploads one photo";
      steps = [
        {
          desc = "the generated password signs in";
          succeed = ''
            token=$(${curl} -X POST ${base}/api/auth/login -H 'Content-Type: application/json' \
              -d "$(jq -n --arg p "$(cat ${passwordFile})" '{email:"admin@immich.local",password:$p}')" \
              | jq -r .accessToken)
            [ -n "$token" ] && [ "$token" != null ]
            echo "$token" > /tmp/immich-token
          '';
          timeout = 180;
        }
        {
          desc = "uploads one photo";
          succeed = ''
            base64 -d ${photo}/photo.jpg.b64 > /tmp/immich-photo.jpg
            token=$(cat /tmp/immich-token)
            code=$(${curl} -o /tmp/immich-upload.json -w '%{http_code}' -X POST ${base}/api/assets \
              -H "Authorization: Bearer $token" \
              -F deviceAssetId=nixlab-vm-test -F deviceId=nixlab-vm-test \
              -F fileCreatedAt=2024-01-01T00:00:00.000Z -F fileModifiedAt=2024-01-01T00:00:00.000Z \
              -F 'assetData=@/tmp/immich-photo.jpg;type=image/jpeg')
            [ "$code" = 201 ] || { cat /tmp/immich-upload.json >&2; false; }
          '';
          timeout = 120;
        }
        {
          desc = "it's one of the account's assets now";
          succeed = ''
            token=$(cat /tmp/immich-token)
            n=$(${curl} -H "Authorization: Bearer $token" ${base}/api/assets/statistics | jq -r .images)
            [ "$n" -ge 1 ]
          '';
        }
      ];
    }
    {
      name = "and again after a restart";
      steps = [
        { succeed = "systemctl restart immich-server.service"; }
        {
          desc = "it answers again";
          waitUntil = health;
          timeout = 300;
        }
        {
          desc = "its photo is still there";
          succeed = ''
            token=$(cat /tmp/immich-token)
            n=$(${curl} -H "Authorization: Bearer $token" ${base}/api/assets/statistics | jq -r .images)
            [ "$n" -ge 1 ]
          '';
        }
      ];
    }
  ];

  onFailure = [
    "systemctl status immich-server immich-admin immich-machine-learning postgresql --no-pager | tail -15"
    "journalctl -u immich-server -u immich-admin --no-pager | tail -60"
  ];
}
