# Cloudflare DDNS, the same for Kubernetes (a CronJob) and natively (a
# systemd timer): each record (A) kept at your public IP, or at its own
# address (ip = ...), or at the lab's fixed public IP (cloudflare.publicIp).
{ lib }:

{
  # The script (POSIX sh, curl and jq): records are { name; zone; proxied;
  # ip ? null }; the token is read from tokenFile.
  script =
    {
      records,
      publicIp ? null,
      tokenFile,
    }:
    let
      zones = lib.unique (map (r: r.zone) records);
      zoneVar = zone: "ZONE_ID_${toString (lib.lists.findFirstIndex (z: z == zone) 0 zones)}";
    in
    ''
      CF_TOKEN=$(cat ${tokenFile})

      ${
        if publicIp != null then
          ''
            # A fixed public IP (cloudflare.publicIp): no lookup.
            CURRENT_IP=${publicIp}
          ''
        else
          ''
            CURRENT_IP=$(curl -sf https://api.ipify.org)
          ''
      }
      echo "Public IP: $CURRENT_IP"

      get_zone_id() {
        ZONE_ID=$(curl -sf \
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
        RECORD=$(curl -sf \
          "https://api.cloudflare.com/client/v4/zones/$ZONE_ID/dns_records?type=A&name=$DOMAIN" \
          -H "Authorization: Bearer $CF_TOKEN") \
          && echo "$RECORD" | jq -e '.success' > /dev/null \
          || { echo "ERROR: Could not look up the A record for $DOMAIN" >&2; return 1; }

        CF_IP=$(echo "$RECORD" | jq -r '.result[0].content')
        CF_PROXIED=$(echo "$RECORD" | jq -r '.result[0].proxied')
        RECORD_ID=$(echo "$RECORD" | jq -r '.result[0].id')

        if [ "$IP" = "$CF_IP" ] && [ "$PROXIED" = "$CF_PROXIED" ]; then
          echo "Unchanged: $DOMAIN at $IP (proxied: $PROXIED)"
          return 0
        fi

        if [ "$RECORD_ID" = "null" ] || [ -z "$RECORD_ID" ]; then
          curl -sf -X POST \
            "https://api.cloudflare.com/client/v4/zones/$ZONE_ID/dns_records" \
            -H "Authorization: Bearer $CF_TOKEN" \
            -H "Content-Type: application/json" \
            -d "{\"type\":\"A\",\"name\":\"$DOMAIN\",\"content\":\"$IP\",\"ttl\":60,\"proxied\":$PROXIED}" \
            | jq -e '.success' > /dev/null || { echo "ERROR: Failed to create A record for $DOMAIN" >&2; return 1; }
        else
          curl -sf -X PATCH \
            "https://api.cloudflare.com/client/v4/zones/$ZONE_ID/dns_records/$RECORD_ID" \
            -H "Authorization: Bearer $CF_TOKEN" \
            -H "Content-Type: application/json" \
            -d "{\"content\":\"$IP\",\"proxied\":$PROXIED,\"ttl\":60}" \
            | jq -e '.success' > /dev/null || { echo "ERROR: Failed to update A record for $DOMAIN" >&2; return 1; }
        fi

        echo "Updated $DOMAIN to $IP"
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
      )}
      exit $FAILED
    '';

  # How often it runs: a fixed IP only needs keeping (hourly), a changing
  # one following (every 5 minutes).
  minutes = publicIp: if publicIp != null then 60 else 5;
}
