# The VM tests' S3 target: an S3-compatible server on a machine of its own
# (s3, 192.168.1.1 on the test network), with root's keys and the cluster's
# key (secrets.yaml's test values). A test takes it as extraNodes.s3 =
# s3.node and startFirst = s3.ready: the s3 machine boots, and its bucket
# and keys are set up, before the others start. In production the S3
# target exists before nixlab; here a node that boots alongside it would
# reach it half set up (the user there, its policy not yet attached:
# Access Denied), and a native app's takeover at boot can't write its
# handover marker then.
#
# nixpkgs dropped both minio and minio-client (abandoned upstream, with
# known security issues that won't be fixed), and with them MinIO's own
# NixOS module: rclone serves the bucket instead (as tests/vm/cold-restore.nix
# and tests/vm/native-app.nix already do), its two keys fixed at startup
# (--auth-key) rather than created through an admin API. rclone's server
# treats every key alike once it's let in, though - it has no bucket
# policies of its own - so the one thing MinIO's policy gave the cluster's
# key (write, read and list, never delete outside restic's lock files) is
# an nginx in front instead: a DELETE signed by the cluster's key, off a
# path that isn't .../locks/..., is refused before it ever reaches rclone.
{ pkgs }:

let
  # The subset of MinIO's `mc` this repo's tests use (alias set, ls, rm,
  # stat) over awscli2, so every caller of `mc` (this file's own setup,
  # and the VM tests that check what's in the bucket) is unchanged.
  # Aliases are AWS CLI named profiles; `mc`'s own "<alias>/<bucket>/<key>"
  # addressing is split the same way `mc` splits it.
  mc = pkgs.writeShellApplication {
    name = "mc";
    runtimeInputs = [ pkgs.awscli2 ];
    text = ''
      cmd=$1
      shift
      case "$cmd" in
        alias)
          shift # set
          alias=$1 url=$2 key=$3 secret=$4
          aws configure set aws_access_key_id "$key" --profile "$alias"
          aws configure set aws_secret_access_key "$secret" --profile "$alias"
          aws configure set region us-east-1 --profile "$alias"
          printf '%s' "$url" >"$HOME/.mc-shim-$alias.url"
          ;;
        ls | rm | stat)
          target=$1
          alias=''${target%%/*}
          rest=''${target#*/}
          bucket=''${rest%%/*}
          key=''${rest#*/}
          [ "$key" = "$rest" ] && key=""
          url=$(cat "$HOME/.mc-shim-$alias.url")
          case "$cmd" in
            ls) aws --profile "$alias" --endpoint-url "$url" s3 ls "s3://$bucket/$key" ;;
            rm) aws --profile "$alias" --endpoint-url "$url" s3 rm "s3://$bucket/$key" ;;
            stat) aws --profile "$alias" --endpoint-url "$url" s3api head-object --bucket "$bucket" --key "$key" ;;
          esac
          ;;
        *)
          echo "mc (shim over awscli2): unsupported: $cmd" >&2
          exit 1
          ;;
      esac
    '';
  };
in
{
  mc = "${mc}/bin/mc";

  node = {
    # rclone's own bucket: a plain directory, one level down per bucket.
    systemd.tmpfiles.rules = [ "d /srv/s3/homelab-backup 0755 root root -" ];

    # rclone, on a port of its own (9000, nginx's below, is the one the
    # cluster and this file's own mc aliases use): both keys are fixed
    # here (no admin API left to create them with), the cluster's the
    # same as secrets.yaml's test values.
    systemd.services.s3-rclone = {
      description = "The S3 target: rclone serving /srv/s3 as homelab-backup";
      wantedBy = [ "multi-user.target" ];
      after = [ "network.target" ];
      serviceConfig = {
        ExecStart = "${pkgs.rclone}/bin/rclone serve s3 --addr 127.0.0.1:9001 --auth-key minio-admin,minio-admin-secret --auth-key volsync-test,volsync-test-secret /srv/s3";
        ReadWritePaths = [ "/srv/s3" ];
      };
    };

    # In front of it: the one thing MinIO's own bucket policy gave the
    # cluster's key (volsync-test) that a plain S3 server doesn't - no
    # delete outside restic's lock files. $s3_key is the access key off
    # the request's own SigV4 Authorization header (Credential=<key>/...,
    # the same field MinIO's policies and `mc`'s aliases key off of);
    # refused before rclone ever sees it, so the repository stays whole
    # (tests/vm/app-backups.nix: "the cluster's key can't delete a
    # backup").
    services.nginx = {
      enable = true;
      # gixy (on by default now): services.nginx.checkConfig.skips's own
      # default (the first four) replaced wholesale by one definition, so
      # it's repeated here, plus three of our own, each deliberate: the
      # proxied Host is $http_host, not $host, because $host drops the
      # port and SigV4 signs the Host header with it; the /locks/ match
      # is meant to be unanchored (anywhere in the key, not just a whole
      # path segment); and the chained if/set below is the usual way
      # around nginx's own "if" limits (no boolean AND of its own).
      checkConfig.skips = [
        "default_server_flag"
        "try_files_is_evil_too"
        "proxy_buffering_off"
        "ssl_ecdh_curve"
        "host_spoofing"
        "unanchored_regex"
        "if_is_evil"
      ];
      appendHttpConfig = ''
        map $http_authorization $s3_key {
          "~Credential=(?<akey>[^/]+)/" $akey;
          default "";
        }
      '';
      virtualHosts."_" = {
        listen = [
          {
            addr = "0.0.0.0";
            port = 9000;
          }
        ];
        extraConfig = ''
          client_max_body_size 0;
          proxy_request_buffering off;
        '';
        locations."/" = {
          proxyPass = "http://127.0.0.1:9001";
          extraConfig = ''
            proxy_set_header Host $http_host;
            proxy_http_version 1.1;
            set $refuse "0";
            if ($request_method = DELETE) {
              set $refuse "''${refuse}1";
            }
            if ($s3_key = "volsync-test") {
              set $refuse "''${refuse}1";
            }
            if ($uri !~ "/locks/") {
              set $refuse "''${refuse}1";
            }
            if ($refuse = "0111") {
              return 403;
            }
          '';
        };
      };
    };

    # mc (the shim above) keeps its aliases under $HOME/.aws (awscli2) and
    # $HOME/.mc-shim-*; a plain systemd unit (no User=, so root) never
    # sets it on its own.
    systemd.services.s3-setup = {
      description = "The S3 target's own aliases (root, writer), once it answers";
      wantedBy = [ "multi-user.target" ];
      after = [
        "s3-rclone.service"
        "nginx.service"
      ];
      requires = [
        "s3-rclone.service"
        "nginx.service"
      ];
      environment.HOME = "/root";
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        for _ in $(seq 60); do
          ${mc}/bin/mc alias set root http://localhost:9000 minio-admin minio-admin-secret && break
          sleep 1
        done
        ${mc}/bin/mc alias set writer http://localhost:9000 volsync-test volsync-test-secret
      '';
    };

    networking.firewall.allowedTCPPorts = [ 9000 ];
  };

  # mkVmTest's startFirst: the s3 machine up, with its aliases set, before
  # the other machines boot.
  ready = [
    {
      on = "s3";
      waitForUnit = "s3-setup.service";
    }
  ];
}
