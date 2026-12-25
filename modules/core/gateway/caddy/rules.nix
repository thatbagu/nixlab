# A route's rules (core/gateway/rules.nix) as Caddy serves them: inside one
# `route` (Caddy keeps its order), the site's allow-list first (`guard`),
# then a block per match in Gateway API's precedence (rules.nix order),
# each its rule's filters, then its redirect or its backends; what no rule
# matches gets 404, as from Kubernetes' gateway. Gateway API -> Caddy:
#   path Exact / PathPrefix  path_regexp ^<path>$ / ^<prefix>(/.*)?$ (case-
#                            sensitive, as Gateway API; Caddy's path
#                            matcher isn't)
#   method, headers, query   method, header, query
#   RequestHeaderModifier    request_header (Name, +Name, -Name)
#   ResponseHeaderModifier   header { defer ... } (Name, +Name, -Name)
#   RequestRedirect          redir <scheme>://<host>[:port]<path> <code>
#   URLRewrite hostname      reverse_proxy's header_up Host
#   URLRewrite path          rewrite (ReplaceFullPath); uri strip_prefix or
#                            uri path_regexp (ReplacePrefixMatch)
#   backendRefs              reverse_proxy's upstreams, by weight
#                            (weighted_round_robin); none: 500
# Values go in backquotes (rules.nix refuses braces and backquotes in
# them): Caddy reads them as they are.
{ lib, rules }:

{
  guard,
  r,
}:
let
  q = v: "`${v}`";
  esc = lib.escapeRegex;
  matcherOf =
    m:
    lib.optional (m.path.type == "Exact") "path_regexp ^${esc m.path.value}$"
    ++ lib.optional (
      m.path.type == "PathPrefix" && m.path.value != ""
    ) "path_regexp ^${esc m.path.value}(/.*)?$"
    ++ lib.optional (m.method != null) "method ${m.method}"
    ++ map (h: "header ${h.name} ${q h.value}") m.headers
    ++ map (p: "query ${q "${p.name}=${p.value}"}") m.queryParams;
  trim = p: if lib.hasSuffix "/" p then trim (lib.removeSuffix "/" p) else p;
  # A ReplacePrefixMatch: the matched prefix (m.path.value) becomes `to`.
  replacePrefix =
    m: to:
    let
      t = trim to;
    in
    if t == "" then
      lib.optional (m.path.value != "") "uri strip_prefix ${m.path.value}"
    else
      [ "uri path_regexp ^${esc m.path.value}(/.*)?$ ${lib.replaceStrings [ "$" ] [ "$$" ] t}$1" ];
  headerLines =
    prefix: h:
    map (p: "${prefix}${p.name} ${q p.value}") h.set
    ++ map (p: "${prefix}+${p.name} ${q p.value}") h.add
    ++ map (n: "${prefix}-${n}") h.remove;
  redirectOf =
    m: x:
    let
      scheme = if x.scheme != null then x.scheme else "{scheme}";
      # (Without a scheme: this site's, HTTPS: Caddy sends plain HTTP there
      # first.)
      wellKnown = {
        http = 80;
        https = 443;
      };
      port = lib.optionalString (
        x.port != null && x.port != wellKnown.${if x.scheme != null then x.scheme else "https"}
      ) ":${toString x.port}";
      host = if x.hostname != null then x.hostname else "{host}";
      path =
        if x.path == null then
          "{uri}"
        else if x.path.type == "ReplaceFullPath" then
          "${x.path.value}{?query}"
        else
          "{path}{?query}";
    in
    lib.optionals (x.path != null && x.path.type == "ReplacePrefixMatch") (replacePrefix m x.path.value)
    ++ [ "redir ${scheme}://${host}${port}${path} ${toString x.statusCode}" ];
  proxyOf =
    rule:
    let
      bs = rule.backends;
      hostname = if rule.rewrite != null then rule.rewrite.hostname else null;
      options =
        lib.optional (lib.length bs > 1)
          "lb_policy weighted_round_robin ${lib.concatMapStringsSep " " (b: toString b.weight) bs}"
        ++ lib.optional (hostname != null) "header_up Host ${hostname}";
    in
    if bs == [ ] then
      [ "respond 500" ]
    else
      [
        "reverse_proxy ${lib.concatMapStringsSep " " (b: b.target) bs}${
          lib.optionalString (options != [ ]) " {\n${lib.concatMapStrings (o: "  ${o}\n") options}}"
        }"
      ];
  bodyOf =
    rule: m:
    let
      rw = if rule.rewrite != null then rule.rewrite.path else null;
      res = rule.responseHeaders;
    in
    headerLines "request_header " rule.requestHeaders
    ++ lib.optionals (rw != null) (
      if rw.type == "ReplaceFullPath" then [ "rewrite * ${rw.value}" ] else replacePrefix m rw.value
    )
    ++
      lib.optional (res.set ++ res.add ++ res.remove != [ ])
        "header {\n  defer\n${lib.concatMapStrings (l: "  ${l}\n") (headerLines "" res)}}"
    ++ (if rule.redirect != null then redirectOf m rule.redirect else proxyOf rule);
  indent = text: lib.concatMapStrings (l: "  ${l}\n") (lib.splitString "\n" text);
  blockOf =
    i: e:
    let
      cond = matcherOf e.match;
      name = "@rule${toString i}";
      body = lib.concatMapStrings indent (bodyOf (lib.elemAt r.rules e.rule) e.match);
    in
    if cond == [ ] then
      "route {\n${body}}\n"
    else
      "${name} {\n${lib.concatMapStrings (c: "  ${c}\n") cond}}\nroute ${name} {\n${body}}\n";
in
# (Behind the login, the rules would skip it: native-apps.nix refuses
# routeRules with auth = true.)
assert lib.assertMsg (
  !(r.auth or false)
) "nixlab: ${r.host}: route rules behind the login aren't served natively yet";
"route {\n${indent (guard r)}${indent (lib.concatStrings (lib.imap0 blockOf (rules.order r.rules)))}  respond 404\n}\n"
