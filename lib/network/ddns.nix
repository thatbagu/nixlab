# Cloudflare DDNS, the same for Kubernetes (a CronJob) and natively (a
# systemd timer): each record (A) kept at your public IP, or at its own
# address (ip = ...), or at the lab's fixed public IP (cloudflare.publicIp).
# The records it writes carry a comment saying so (marker), and a marked
# record no longer in the set is deleted: an app made private, a host
# removed. A record without the marker is never deleted.
{ lib }:

rec {
  # The comment on the records a lab's DDNS writes: whose they are, so
  # another lab's (in the same zone) or the other writer's (the cluster's
  # CronJob, the native unit) are never taken for stale. (Cloudflare's free
  # plan takes comments of up to 100 characters.)
  marker = { domain, writer }: builtins.substring 0 100 "managed by nixlab: ${domain} (${writer})";

  # The script (POSIX sh, curl and jq): records are { name; zone; proxied;
  # ip ? null }; the token is read from tokenFile; domain and writer
  # ("cluster" or "native") make its marker.
  script =
    {
      records,
      publicIp ? null,
      tokenFile,
      domain,
      writer,
    }:
    let
      zones = lib.unique (map (r: r.zone) records);
      zoneVar = zone: "ZONE_ID_${toString (lib.lists.findFirstIndex (z: z == zone) 0 zones)}";
      namesIn = zone: map (r: r.name) (lib.filter (r: r.zone == zone) records);
      # Every call gives up: 10 s to connect, 30 s in all (one hung
      # connection would hold the run, and with it every later one). Those
      # that change nothing twice (reads, PATCH, DELETE) are tried 3 times;
      # a POST isn't (a lost answer would create the record twice).
      curl = "curl -sf --connect-timeout 10 --max-time 30";
      curlRetried = "${curl} --retry 2";
    in
    ''
      CF_TOKEN=$(cat ${tokenFile})
      COMMENT=${
        lib.escapeShellArg (marker {
          inherit domain writer;
        })
      }

      ${
        if publicIp != null then
          ''
            # A fixed public IP (cloudflare.publicIp): no lookup.
            CURRENT_IP=${publicIp}
          ''
        else
          ''
            CURRENT_IP=$(${curlRetried} https://api.ipify.org)
          ''
      }
      echo "Public IP: $CURRENT_IP"

      get_zone_id() {
        ZONE_ID=$(${curlRetried} \
          "https://api.cloudflare.com/client/v4/zones?name=$1" \
          -H "Authorization: Bearer $CF_TOKEN" | jq -r '.result[0].id')
        if [ -z "$ZONE_ID" ] || [ "$ZONE_ID" = "null" ]; then
          echo "ERROR: Could not find Cloudflare zone for $1 (token may lack Zone.Read permission)" >&2
          return 1
        fi
        echo "$ZONE_ID"
      }

      update_record() {
        ZONE_ID="$1"
        DOMAIN="$2"
        PROXIED="$3"
        # Optional 4th argument pins the record to a fixed IP.
        IP="''${4:-$CURRENT_IP}"

        # A failed lookup isn't "no record": creating one would duplicate it.
        RECORD=$(${curlRetried} \
          "https://api.cloudflare.com/client/v4/zones/$ZONE_ID/dns_records?type=A&name=$DOMAIN" \
          -H "Authorization: Bearer $CF_TOKEN") \
          && echo "$RECORD" | jq -e '.success' > /dev/null \
          || { echo "ERROR: Could not look up the A record for $DOMAIN" >&2; return 1; }

        CF_IP=$(echo "$RECORD" | jq -r '.result[0].content')
        CF_PROXIED=$(echo "$RECORD" | jq -r '.result[0].proxied')
        CF_COMMENT=$(echo "$RECORD" | jq -r '.result[0].comment // ""')
        RECORD_ID=$(echo "$RECORD" | jq -r '.result[0].id')

        # (A record of this name without the marker, e.g. from before it,
        # gets it: it's nixlab's to keep.)
        if [ "$IP" = "$CF_IP" ] && [ "$PROXIED" = "$CF_PROXIED" ] && [ "$COMMENT" = "$CF_COMMENT" ]; then
          echo "Unchanged: $DOMAIN at $IP (proxied: $PROXIED)"
          return 0
        fi

        if [ "$RECORD_ID" = "null" ] || [ -z "$RECORD_ID" ]; then
          ${curl} -X POST \
            "https://api.cloudflare.com/client/v4/zones/$ZONE_ID/dns_records" \
            -H "Authorization: Bearer $CF_TOKEN" \
            -H "Content-Type: application/json" \
            -d "{\"type\":\"A\",\"name\":\"$DOMAIN\",\"content\":\"$IP\",\"ttl\":60,\"proxied\":$PROXIED,\"comment\":\"$COMMENT\"}" \
            | jq -e '.success' > /dev/null || { echo "ERROR: Failed to create A record for $DOMAIN" >&2; return 1; }
        else
          ${curlRetried} -X PATCH \
            "https://api.cloudflare.com/client/v4/zones/$ZONE_ID/dns_records/$RECORD_ID" \
            -H "Authorization: Bearer $CF_TOKEN" \
            -H "Content-Type: application/json" \
            -d "{\"content\":\"$IP\",\"proxied\":$PROXIED,\"ttl\":60,\"comment\":\"$COMMENT\"}" \
            | jq -e '.success' > /dev/null || { echo "ERROR: Failed to update A record for $DOMAIN" >&2; return 1; }
        fi

        echo "Updated $DOMAIN to $IP"
      }

      # The zone's A records with this lab's marker that aren't in the set
      # (given as a JSON list of names) are deleted. Every page is read
      # first; a failed read deletes nothing.
      remove_stale() {
        ZONE_ID="$1"
        KEEP="$2"
        PAGE=1
        STALE=""
        while :; do
          LIST=$(${curlRetried} \
            "https://api.cloudflare.com/client/v4/zones/$ZONE_ID/dns_records?type=A&per_page=100&page=$PAGE" \
            -H "Authorization: Bearer $CF_TOKEN") \
            && echo "$LIST" | jq -e '.success' > /dev/null \
            || { echo "ERROR: Could not list the A records to remove stale ones (none removed)" >&2; return 1; }
          STALE="$STALE $(echo "$LIST" | jq -r --arg c "$COMMENT" --argjson keep "$KEEP" \
            '.result[] | select(.type == "A" and .comment == $c) | select(.name as $n | any($keep[]; . == $n) | not) | "\(.id)=\(.name)"')"
          [ "$PAGE" -lt "$(echo "$LIST" | jq -r '.result_info.total_pages // 1')" ] || break
          PAGE=$((PAGE + 1))
        done
        RC=0
        for S in $STALE; do
          ${curlRetried} -X DELETE \
            "https://api.cloudflare.com/client/v4/zones/$ZONE_ID/dns_records/''${S%%=*}" \
            -H "Authorization: Bearer $CF_TOKEN" \
            | jq -e '.success' > /dev/null \
            && echo "Removed ''${S#*=}: nixlab no longer keeps it" \
            || { echo "ERROR: Failed to remove the stale record ''${S#*=}" >&2; RC=1; }
        done
        return $RC
      }

      # Every record is tried; the run fails if any of them did.
      FAILED=0
      ${lib.concatStringsSep "\n" (
        map (zone: "${zoneVar zone}=$(get_zone_id \"${zone}\") || exit 1") zones
        ++ map (
          r:
          "update_record \"$"
          + zoneVar r.zone
          + "\" \"${r.name}\" ${lib.boolToString r.proxied}"
          + lib.optionalString ((r.ip or null) != null) " ${r.ip}"
          + " || FAILED=1"
        ) records
        ++ map (
          zone:
          "remove_stale \"$"
          + zoneVar zone
          + "\" ${lib.escapeShellArg (builtins.toJSON (namesIn zone))} || FAILED=1"
        ) zones
      )}
      exit $FAILED
    '';

  # How often it runs: a fixed IP only needs keeping (hourly), a changing
  # one following (every 5 minutes).
  minutes = publicIp: if publicIp != null then 60 else 5;
}
