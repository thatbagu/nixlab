# IPv4 addresses, subnets (CIDR), MAC addresses and DNS names: parsing,
# checking and the arithmetic nixlab's settings need (the nth address of a
# subnet, whether an address is in one, whether a host is under a domain).
# Pure and generic: no nixlab settings here.
{ lib }:

let
  # One octet, written the canonical way (no leading zeros): 0 to 255.
  octet = "(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])";
  ipv4Regex = "${octet}\\.${octet}\\.${octet}\\.${octet}";

  pow2 = n: if n == 0 then 1 else 2 * pow2 (n - 1);
in
rec {
  # "192.168.1.10" -> [ 192 168 1 10 ]; null if it isn't an IPv4 address.
  parseIPv4 =
    s:
    if builtins.isString s && builtins.match ipv4Regex s != null then
      map lib.toInt (lib.splitString "." s)
    else
      null;
  isIPv4 = s: parseIPv4 s != null;

  # An address as a number, and back.
  ipv4ToInt = s: lib.foldl' (acc: o: acc * 256 + o) 0 (parseIPv4 s);
  intToIPv4 =
    i:
    lib.concatMapStringsSep "." toString [
      (i / 16777216)
      (lib.mod (i / 65536) 256)
      (lib.mod (i / 256) 256)
      (lib.mod i 256)
    ];

  # "10.0.100.0/24" -> { address = "10.0.100.0"; prefixLength = 24; }; null
  # if it isn't an IPv4 subnet.
  parseCidr =
    s:
    let
      m = if builtins.isString s then builtins.match "(${ipv4Regex})/(3[0-2]|[12]?[0-9])" s else null;
    in
    if m == null then
      null
    else
      {
        address = builtins.head m;
        prefixLength = lib.toInt (lib.last m);
      };
  isCidr = s: parseCidr s != null;

  # How many addresses a /n holds.
  size = prefixLength: pow2 (32 - prefixLength);

  # The subnet's own (first) address: "10.0.100.7/24" -> "10.0.100.0".
  network =
    cidr:
    let
      c = parseCidr cidr;
      n = size c.prefixLength;
    in
    intToIPv4 (ipv4ToInt c.address / n * n);

  # A subnet written by its own address ("10.0.100.0/24", not "10.0.100.7/24").
  isNetwork = cidr: isCidr cidr && network cidr == (parseCidr cidr).address;

  # The nth address of a subnet: host "10.0.100.0/24" 1 -> "10.0.100.1".
  host = cidr: n: intToIPv4 (ipv4ToInt (network cidr) + n);

  # Whether an address is in a subnet.
  contains =
    cidr: ip:
    let
      n = size (parseCidr cidr).prefixLength;
    in
    isIPv4 ip && ipv4ToInt ip / n == ipv4ToInt (network cidr) / n;

  # "aa:bb:cc:dd:ee:ff" (either case).
  isMac = s: builtins.isString s && builtins.match "([0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}" s != null;

  # A host is the domain itself or one of its subdomains:
  # inDomain "example.org" "app.example.org" -> true.
  inDomain = domain: host: host == domain || lib.hasSuffix ".${domain}" host;

  # The cluster's own internal domain, every Service's DNS name under it:
  # the one place nixlab names it (tests/unit/repo.nix's no-hand-built-
  # service-urls checks every other .nix file leaves it to this one).
  clusterDomain = "cluster.local";

  # An in-cluster Service's own DNS name, Kubernetes' own
  # ("<name>.<namespace>.svc.cluster.local"), without a scheme: for
  # addresses that aren't a URL (a CoreDNS rewrite target, HAProxy's
  # backend server line, ...).
  serviceHost = { name, namespace }: "${name}.${namespace}.svc.${clusterDomain}";

  # An in-cluster Service's URL ("http://<name>.<namespace>.svc.cluster.local"):
  # `port` only when the Service's isn't the URL's default (80, http);
  # `path` appended as given (its own leading "/"); `scheme` only for a
  # Service that refuses plain HTTP (Kanidm's own listener: core/sso/
  # providers/kanidm/). Every call site builds its URL with this instead
  # of hand-assembling one.
  serviceUrl =
    {
      name,
      namespace,
      port ? null,
      path ? "",
      scheme ? "http",
    }:
    "${scheme}://${serviceHost { inherit name namespace; }}${
      lib.optionalString (port != null) ":${toString port}"
    }${path}";

  # A URL's own origin (RFC 6454: scheme://host[:port], never its path):
  # "http://localhost/callback" -> "http://localhost";
  # "https://a.example.org:8443" -> itself, unchanged (no path to drop).
  # `lib.splitString "/"` on either one starts with the same three parts
  # (scheme, the empty string between the two slashes, then the
  # authority) - a fourth part only when there's a path to drop, so
  # taking the first three and rejoining them works either way.
  originOf = url: lib.concatStringsSep "/" (lib.take 3 (lib.splitString "/" url));
}
