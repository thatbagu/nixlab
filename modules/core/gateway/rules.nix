# Route rules (an app's routeRules: Gateway API HTTPRoute rules), as both
# gateways read them: Kubernetes' HTTPRoute holds them as they are,
# Caddy natively serves each as a block of its site
# (modules/nixos/native/gateway/rules.nix). What nixlab serves natively:
#   matches   path Exact or PathPrefix, method, headers and query
#             parameters Exact (as Gateway API: a rule without matches
#             matches every path)
#   filters   RequestHeaderModifier, ResponseHeaderModifier (set, add,
#             remove), RequestRedirect (scheme, hostname, port, path,
#             statusCode), URLRewrite (hostname, path); the login's
#             ExtensionRef is the route's `auth`
#   backends  one or several, by weight (natively each a native app, by its
#             name, at its Service's port 80)
# Anything else Caddy can't do exactly as Gateway API says (regular
# expressions, mirroring, CORS, other ExtensionRefs, timeouts, retries,
# session persistence, a backend's own filters) is an error natively
# (`errors`), never served approximately.
#
#   normalize  { namespace; rules; } -> { rules; errors; }: the rules,
#              defaults filled in: [{ matches = [{ path = { type; value; };
#              method; headers; queryParams; }]; requestHeaders;
#              responseHeaders (each { set; add; remove; }, set and add
#              [{ name; value; }], remove names); redirect (null or {
#              scheme; hostname; port; path; statusCode; }); rewrite (null
#              or { hostname; path; }), path: null or { type; value; };
#              backends = [{ app; namespace; port; weight; }], weight > 0 }]
#              (a PathPrefix without its trailing slash, "/" as ""), and
#              what natively can't be served, by rule
#   plain      normalized rules -> whether they're one rule to one backend
#              with no more than response headers set (the route's
#              responseHeaders): no rules to serve
#   order      normalized rules -> each rule's matches, in Gateway API's
#              precedence (an Exact path, the longest prefix, a method,
#              the most headers, the most query parameters, then as
#              written): [{ rule; match; }] (rule: its index)
#   withBackend  backend -> routeRules -> the HTTPRoute's rules, each to
#              the app (backend: { name; port; }) unless it names its own,
#              as nixlab.webApp's
#   nativeErrors  { name; namespace; routeRules; apps; } -> the errors of
#              a native app's routeRules without Kubernetes: the rules'
#              own, and backends that aren't native apps (apps: nixlab.
#              nativeApps) at port 80
{ lib }:

let
  # Gateway API's path characters (and nothing Caddy reads otherwise: no
  # spaces, quotes, braces).
  validPath =
    p:
    lib.hasPrefix "/" p && builtins.match "([-A-Za-z0-9/._~!$&'()*+,;=:@]|%[0-9a-fA-F]{2})+" p != null;
  validName = n: builtins.match "[A-Za-z0-9][A-Za-z0-9_.-]*" n != null;
  # A value Caddy takes as it is (in backquotes: no placeholders).
  validValue = v: builtins.match "[^{}`\n\r]*" v != null;
  validHost = h: builtins.match "[A-Za-z0-9*]([A-Za-z0-9.-]*[A-Za-z0-9])?" h != null;
  trim = p: if lib.hasSuffix "/" p then trim (lib.removeSuffix "/" p) else p;
  authRefs = [
    "nixlab-auth"
    "nixlab-admin-login"
  ];
  rootMatch = {
    path = {
      type = "PathPrefix";
      value = "";
    };
    method = null;
    headers = [ ];
    queryParams = [ ];
  };
  noHeaders = {
    set = [ ];
    add = [ ];
    remove = [ ];
  };
  unknownKeys =
    what: known: x:
    map (k: "${what}.${k} has no exact equivalent in Caddy") (
      lib.subtractLists known (lib.attrNames x)
    );

  matchOf =
    m:
    let
      path = {
        type = m.path.type or "PathPrefix";
        value = m.path.value or "/";
      };
      pairs =
        key:
        map (p: {
          name = p.name or "";
          value = p.value or "";
        }) (m.${key} or [ ]);
      pairErrors =
        key: what:
        lib.concatMap (
          p:
          lib.optional ((p.type or "Exact") != "Exact")
            "${key} ${p.name or "?"}: type ${p.type} (only Exact: Caddy's matchers aren't Gateway API's regular expressions)"
          ++ lib.optional (
            !(validName (p.name or ""))
          ) "${key}: name \"${p.name or ""}\": only letters, digits, '-', '_' and '.'"
          ++ lib.optional (
            !(validValue (p.value or "")) || what (p.value or "")
          ) "${key} ${p.name or "?"}: value \"${p.value or ""}\" can't be matched exactly by Caddy"
        ) (m.${key} or [ ]);
    in
    {
      match = {
        path = path // lib.optionalAttrs (path.type == "PathPrefix") { value = trim path.value; };
        method = m.method or null;
        headers = pairs "headers";
        queryParams = pairs "queryParams";
      };
      errors =
        unknownKeys "matches" [ "path" "method" "headers" "queryParams" ] m
        ++
          lib.optional
            (
              !(lib.elem path.type [
                "Exact"
                "PathPrefix"
              ])
            )
            "path type ${path.type}: only Exact and PathPrefix (Caddy's matchers aren't Gateway API's regular expressions)"
        ++ lib.optional (!(validPath path.value)) "path \"${path.value}\" isn't a path Gateway API takes"
        # (Caddy's header matcher reads a leading or trailing * as a
        # wildcard, and an empty value as "absent".)
        ++ pairErrors "headers" (v: v == "" || lib.hasPrefix "*" v || lib.hasSuffix "*" v)
        ++ pairErrors "queryParams" (v: v == "*");
    };

  headersOf =
    what: f:
    let
      x = f.${what} or { };
      pairs =
        key:
        map (p: {
          name = p.name or "";
          value = p.value or "";
        }) (x.${key} or [ ]);
    in
    {
      headers = {
        set = pairs "set";
        add = pairs "add";
        remove = x.remove or [ ];
      };
      errors =
        unknownKeys what [ "set" "add" "remove" ] x
        ++ lib.concatMap (
          p:
          lib.optional (
            !(validName p.name)
          ) "${what}: name \"${p.name}\": only letters, digits, '-', '_' and '.'"
          ++
            lib.optional (!(validValue p.value))
              "${what} ${p.name}: value \"${p.value}\" has a brace, backquote or line break (Caddy would read them)"
        ) (pairs "set" ++ pairs "add")
        ++ map (n: "${what}: name \"${n}\": only letters, digits, '-', '_' and '.'") (
          lib.filter (n: !(validName n)) (x.remove or [ ])
        );
    };

  pathModOf =
    what: p:
    if p == null then
      {
        path = null;
        errors = [ ];
      }
    else
      let
        type = p.type or "";
        value =
          if type == "ReplaceFullPath" then
            p.replaceFullPath or ""
          else if type == "ReplacePrefixMatch" then
            p.replacePrefixMatch or ""
          else
            "";
      in
      {
        path = { inherit type value; };
        errors =
          lib.optional (
            !(lib.elem type [
              "ReplaceFullPath"
              "ReplacePrefixMatch"
            ])
          ) "${what}.path type \"${type}\": only ReplaceFullPath and ReplacePrefixMatch"
          ++ lib.optional (!(validPath value)) "${what}.path \"${value}\" isn't a path Gateway API takes";
      };

  ruleOf =
    namespace: r:
    let
      ms = map matchOf (if (r.matches or [ ]) == [ ] then [ { } ] else r.matches);
      filters = r.filters or [ ];
      ofType = t: lib.filter (f: (f.type or null) == t) filters;
      one =
        t:
        let
          fs = ofType t;
        in
        if fs == [ ] then null else lib.head fs;
      reqH = headersOf "requestHeaderModifier" (
        lib.optionalAttrs (one "RequestHeaderModifier" != null) (one "RequestHeaderModifier")
      );
      resH = headersOf "responseHeaderModifier" (
        lib.optionalAttrs (one "ResponseHeaderModifier" != null) (one "ResponseHeaderModifier")
      );
      redirectF = one "RequestRedirect";
      rewriteF = one "URLRewrite";
      redirectPath = pathModOf "requestRedirect" (
        if redirectF == null then null else redirectF.requestRedirect.path or null
      );
      rewritePath = pathModOf "urlRewrite" (
        if rewriteF == null then null else rewriteF.urlRewrite.path or null
      );
      redirect =
        if redirectF == null then
          null
        else
          let
            x = redirectF.requestRedirect or { };
          in
          {
            scheme = x.scheme or null;
            hostname = x.hostname or null;
            port = x.port or null;
            inherit (redirectPath) path;
            statusCode = x.statusCode or 302;
          };
      rewrite =
        if rewriteF == null then
          null
        else
          {
            hostname = rewriteF.urlRewrite.hostname or null;
            inherit (rewritePath) path;
          };
      prefixMod = lib.any (p: p != null && p.type == "ReplacePrefixMatch") [
        (if redirect == null then null else redirect.path)
        (if rewrite == null then null else rewrite.path)
      ];
      refs = r.backendRefs or [ ];
      filterErrors = lib.concatMap (
        f:
        let
          t = f.type or "?";
        in
        if
          lib.elem t [
            "RequestHeaderModifier"
            "ResponseHeaderModifier"
            "RequestRedirect"
            "URLRewrite"
          ]
        then
          lib.optional (lib.length (ofType t) > 1) "more than one ${t} filter"
        else if t == "ExtensionRef" then
          lib.optional (
            !(lib.elem (f.extensionRef.name or "") authRefs)
          ) "filter ExtensionRef ${f.extensionRef.name or "?"}: a Traefik middleware, Kubernetes only"
        else
          [ "filter ${t}: Caddy can't do it as Gateway API says" ]
      ) filters;
    in
    {
      rule = {
        matches = map (m: m.match) ms;
        requestHeaders = reqH.headers;
        responseHeaders = resH.headers;
        inherit redirect rewrite;
        backends = lib.filter (b: b.weight > 0) (
          map (b: {
            app = b.name;
            namespace = b.namespace or namespace;
            port = b.port or null;
            weight = b.weight or 1;
          }) refs
        );
      };
      errors =
        unknownKeys "rule" [ "name" "matches" "filters" "backendRefs" ] r
        ++ lib.concatMap (m: m.errors) ms
        ++ filterErrors
        ++ reqH.errors
        ++ resH.errors
        ++ redirectPath.errors
        ++ rewritePath.errors
        ++ lib.optional (
          redirectF != null && rewriteF != null
        ) "RequestRedirect and URLRewrite together (Gateway API takes one)"
        ++ lib.optionals (redirect != null) (
          lib.optional (
            !(lib.elem redirect.statusCode [
              301
              302
              303
              307
              308
            ])
          ) "requestRedirect.statusCode ${toString redirect.statusCode}: one of 301, 302, 303, 307, 308"
          ++ lib.optional (
            !(lib.elem redirect.scheme [
              null
              "http"
              "https"
            ])
          ) "requestRedirect.scheme ${redirect.scheme}: http or https"
          ++ lib.optional (
            redirect.hostname != null && !(validHost redirect.hostname)
          ) "requestRedirect.hostname \"${redirect.hostname}\" isn't a host name"
        )
        ++ lib.optional (
          rewrite != null && rewrite.hostname != null && !(validHost rewrite.hostname)
        ) "urlRewrite.hostname \"${rewrite.hostname}\" isn't a host name"
        ++ lib.optional (
          prefixMod && lib.any (m: m.match.path.type != "PathPrefix") ms
        ) "ReplacePrefixMatch needs every match to be a PathPrefix"
        ++ lib.concatMap (
          b:
          unknownKeys "backendRefs" [ "name" "namespace" "port" "weight" "group" "kind" ] b
          ++ lib.optional (
            (b.kind or "Service") != "Service" || (b.group or "") != ""
          ) "backendRefs ${b.name or "?"}: only Services"
        ) refs;
    };

  emptyHeaders = h: h == noHeaders;
in
rec {
  normalize =
    { namespace, rules }:
    let
      each = lib.imap0 (i: r: {
        inherit i;
        inherit (ruleOf namespace r) rule errors;
      }) rules;
    in
    {
      rules = map (e: e.rule) each;
      errors = lib.concatMap (e: map (m: "routeRules[${toString e.i}]: ${m}") e.errors) each;
    };

  plain =
    rules:
    lib.length rules == 1
    && (
      let
        r = lib.head rules;
      in
      r.matches == [ rootMatch ]
      && emptyHeaders r.requestHeaders
      && r.responseHeaders.add == [ ]
      && r.responseHeaders.remove == [ ]
      && r.redirect == null
      && r.rewrite == null
      && lib.length r.backends == 1
    );

  order =
    rules:
    let
      keyOf = m: [
        (if m.path.type == "Exact" then 0 else 1)
        (-(lib.stringLength m.path.value))
        (if m.method != null then 0 else 1)
        (-(lib.length m.headers))
        (-(lib.length m.queryParams))
      ];
    in
    # (builtins.sort is stable: ties stay as written.)
    lib.sort (a: b: lib.compareLists lib.compare (keyOf a.match) (keyOf b.match) < 0) (
      lib.concatLists (lib.imap0 (rule: r: map (match: { inherit rule match; }) r.matches) rules)
    );

  withBackend = backend: map (r: { backendRefs = [ backend ]; } // r);

  nativeErrors =
    {
      name,
      namespace,
      routeRules,
      apps,
    }:
    let
      n = normalize {
        inherit namespace;
        rules = withBackend {
          inherit name;
          port = 80;
        } routeRules;
      };
      backendErrors = lib.concatLists (
        lib.imap0 (
          i: r:
          map (m: "routeRules[${toString i}]: ${m}") (
            lib.concatMap (
              b:
              if !(apps ? ${b.app}) then
                [
                  "backendRefs ${b.app}: natively a backend is a native app (by its name), and ${b.app} isn't one"
                ]
              else
                lib.optional (
                  b.namespace != apps.${b.app}.namespace
                ) "backendRefs ${b.app}: in namespace ${b.namespace}, but that app is in ${apps.${b.app}.namespace}"
                ++ lib.optional (
                  b.port != 80
                ) "backendRefs ${b.app}: port ${toString b.port} (a native app's Service port is 80)"
            ) r.backends
          )
        ) n.rules
      );
    in
    map (
      e:
      "nixlab.app ${name}: ${e} (served natively by Caddy: kubernetes.enable = false). Change the rule, or run the app on Kubernetes"
    ) (n.errors ++ backendErrors);
}
