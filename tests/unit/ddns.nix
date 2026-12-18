# Public DNS (Cloudflare DDNS): the script both runtimes run (lib/ddns.nix).
# (Moved from edge.nix, and extended with the removal of stale records.)
{
  is,
  expect,
  labs,
  lib,
  object,
  pkgs,
}:

{
  # The DDNS script run against a fake Cloudflare (a curl that answers from
  # the URL, and logs every change): a failed lookup creates nothing, a
  # changed proxied setting is updated, an unchanged record left alone, a
  # missing one created, one without the marker given it, and the run
  # fails although the last record worked. Then the zone's stale records:
  # those with this lab's marker that aren't in the set are deleted (on
  # every page of the listing); never one without it, another lab's or
  # writer's, or another type. A failed listing deletes nothing.
  ddns-script =
    let
      script = (import ../../lib/network/ddns.nix { inherit lib; }).script {
        tokenFile = "$TMPDIR/token";
        publicIp = "203.0.113.7";
        domain = "example.org";
        writer = "cluster";
        records = map (r: r // { zone = "example.org"; }) [
          {
            name = "lookup-fails.example.org";
            proxied = false;
          }
          {
            name = "now-proxied.example.org";
            proxied = true;
          }
          {
            name = "unchanged.example.org";
            proxied = false;
          }
          {
            name = "unmarked.example.org";
            proxied = false;
          }
          {
            name = "missing.example.org";
            proxied = false;
          }
        ];
      };
      mine = ''"comment":"managed by nixlab: example.org (cluster)"'';
      fakeCurl = pkgs.writeShellScriptBin "curl" ''
        method=GET url= data=
        while [ $# -gt 0 ]; do
          case "$1" in
            -X) method=$2; shift ;;
            -d) data=$2; shift ;;
            -H) shift ;;
            https://*) url=$1 ;;
          esac
          shift
        done
        [ "$method" = GET ] || echo "$method $url $data" >> "$TMPDIR/changes"
        case "$method $url" in
          "GET "*"zones?name=example.org") echo '{"success":true,"result":[{"id":"z"}]}' ;;
          *"name=lookup-fails."*) exit 22 ;;
          *"name=now-proxied."*) echo '{"success":true,"result":[{"id":"r1","content":"203.0.113.7","proxied":false,${mine}}]}' ;;
          *"name=unchanged."*) echo '{"success":true,"result":[{"id":"r2","content":"203.0.113.7","proxied":false,${mine}}]}' ;;
          *"name=unmarked."*) echo '{"success":true,"result":[{"id":"r3","content":"203.0.113.7","proxied":false}]}' ;;
          *"name=missing."*) echo '{"success":true,"result":[]}' ;;
          "GET "*"type=A&per_page=100&page=1")
            [ -z "''${LIST_FAILS:-}" ] || exit 22
            cat <<'J'
        {"success":true,"result_info":{"page":1,"total_pages":2},"result":[
          {"id":"r2","type":"A","name":"unchanged.example.org","content":"203.0.113.7",${mine}},
          {"id":"s1","type":"A","name":"nextcloud.example.org","content":"10.0.100.1",${mine}},
          {"id":"u1","type":"A","name":"users-own.example.org","content":"10.0.100.1"},
          {"id":"u2","type":"A","name":"auth.example.org","content":"10.0.100.1","comment":"my own"},
          {"id":"o1","type":"A","name":"other.example.org","content":"198.51.100.1","comment":"managed by nixlab: other.example.org (cluster)"},
          {"id":"n1","type":"A","name":"native.example.org","content":"198.51.100.1","comment":"managed by nixlab: example.org (native)"},
          {"id":"c1","type":"CNAME","name":"alias.example.org","content":"example.org",${mine}}
        ]}
        J
            ;;
          "GET "*"type=A&per_page=100&page=2") echo '{"success":true,"result_info":{"page":2,"total_pages":2},"result":[{"id":"s2","type":"A","name":"gone.example.org","content":"203.0.113.7",${mine}}]}' ;;
          "POST "* | "PATCH "* | "DELETE "*) echo '{"success":true}' ;;
          *) exit 22 ;;
        esac
      '';
    in
    pkgs.runCommand "ddns-script"
      {
        nativeBuildInputs = [
          fakeCurl
          pkgs.jq
          pkgs.dash
        ];
        inherit script;
        passAsFile = [ "script" ];
      }
      ''
        echo token > $TMPDIR/token; touch $TMPDIR/changes
        if dash "$scriptPath"; then echo "a failed record must fail the run"; exit 1; fi
        cat $TMPDIR/changes
        grep -q 'PATCH .*/dns_records/r1 .*"proxied":true.*"comment":"managed by nixlab: example.org (cluster)"' $TMPDIR/changes || { echo "the proxied change wasn't applied, with the marker"; exit 1; }
        grep -q 'POST .*"name":"missing.example.org".*"comment":"managed by nixlab: example.org (cluster)"' $TMPDIR/changes || { echo "the missing record wasn't created, with the marker"; exit 1; }
        grep -q 'PATCH .*/dns_records/r3 .*"comment":"managed by nixlab: example.org (cluster)"' $TMPDIR/changes || { echo "the record without the marker wasn't given it"; exit 1; }
        grep -q 'DELETE .*/dns_records/s1 ' $TMPDIR/changes || { echo "the stale marked record wasn't removed"; exit 1; }
        grep -q 'DELETE .*/dns_records/s2 ' $TMPDIR/changes || { echo "the stale marked record on page 2 wasn't removed"; exit 1; }
        ! grep -q 'lookup-fails\|/r2' $TMPDIR/changes || { echo "a failed lookup or an unchanged record was written"; exit 1; }
        ! grep -q '/u1\|/u2\|/o1\|/n1\|/c1' $TMPDIR/changes || { echo "a record without this lab's marker, or not an A record, was touched"; exit 1; }
        [ "$(wc -l < $TMPDIR/changes)" = 5 ] || { echo "expected exactly five changes"; exit 1; }

        : > $TMPDIR/changes
        if LIST_FAILS=1 dash "$scriptPath"; then echo "a failed listing must fail the run"; exit 1; fi
        ! grep -q DELETE $TMPDIR/changes || { echo "a failed listing deleted records"; exit 1; }
        touch $out
      '';

  # Both writers mark their records as theirs, by the lab's domain.
  ddns-marker =
    let
      script =
        lib.concatStrings
          (lib.head
            (object labs.default "cloudflare-ddns" "CronJob" "cloudflare-ddns")
            .spec.jobTemplate.spec.template.spec.containers
          ).args;
    in
    expect "ddns-marker" [
      (is (lib.hasInfix "COMMENT='managed by nixlab: yourdomain.example.com (cluster)'" script) "the cluster's CronJob: its records' comment names the lab and the writer")
    ];
}
