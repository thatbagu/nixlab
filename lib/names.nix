# Rules for names, and names made from other names: DNS labels, login and
# Unix user names, time zones; a host as a Kubernetes-safe name, a name as an
# environment variable's. Pure and generic: no nixlab settings here.
{ lib }:

let
  matches = re: s: builtins.isString s && builtins.match re s != null;
in
{
  # A DNS label (RFC 1123, as Kubernetes names its objects): lowercase
  # letters, digits and dashes, starting and ending with a letter or digit.
  isDnsLabel = matches "[a-z0-9]([-a-z0-9]*[a-z0-9])?";

  # A login name: lowercase letters, digits, '.', '_' and '-', starting with
  # a letter or digit.
  isLogin = matches "[a-z0-9][a-z0-9._-]*";

  # A Unix user name: lowercase letters, digits and '-', starting with a
  # letter.
  isUnixName = matches "[a-z][a-z0-9-]*";

  # A time zone: "UTC", "GMT", or Region/City like "Europe/Berlin" (the
  # shape of the tz database's names; the list itself isn't checked).
  isTimeZone =
    tz:
    builtins.elem tz [
      "UTC"
      "GMT"
    ]
    || matches "[A-Z][A-Za-z_+-]*(/[A-Za-z0-9_+-]+)+" tz;

  # Any string as a DNS label (a Kubernetes object, volume or container
  # name): one that is already a label of at most 63 characters is kept as
  # it is (so the names of existing volumes don't change); any other is
  # lowercased, each run of characters outside [a-z0-9-] becomes one "-"
  # (none at its ends), and it's cut to fit, with a hash of the original
  # after it so that two strings don't get the same name
  # ("shop-postgres_data" -> "shop-postgres-data-7be89fcf").
  dnsLabel =
    s:
    let
      valid = matches "[a-z0-9]([-a-z0-9]*[a-z0-9])?" s && builtins.stringLength s <= 63;
      cleaned = lib.concatMapStrings (c: if builtins.match "[a-z0-9-]" c != null then c else "-") (
        lib.stringToCharacters (lib.toLower s)
      );
      # Without dashes at its ends or two in a row.
      trim = t: lib.concatStringsSep "-" (lib.filter (x: x != "") (lib.splitString "-" t));
      hash = builtins.substring 0 8 (builtins.hashString "sha256" s);
      stem = trim (builtins.substring 0 54 (trim cleaned));
    in
    if valid then
      s
    else if stem == "" then
      hash
    else
      "${stem}-${hash}";

  # A host as a name: "app.example.org" -> "app-example-org", a wildcard's
  # "*" -> "all" ("*.example.org" -> "all-example-org").
  slug = host: builtins.replaceStrings [ "." "*" ] [ "-" "all" ] host;

  # A path as a name: "/app/data" -> "app-data" (webApp's volume claims are
  # "<app>-<this>", and so are both runtimes' backup repositories of it).
  pathName =
    path: lib.concatStringsSep "-" (lib.filter (s: s != "") (lib.splitString "/" (lib.toLower path)));

  # "my-app" -> "my_app".
  snake = builtins.replaceStrings [ "-" ] [ "_" ];

  # A uid as a user and group of that number, as chown and podman --user
  # take them: 1000 -> "1000:1000".
  uidOwner = uid: "${toString uid}:${toString uid}";

  # A name as an environment variable's: "my-app" -> "MY_APP".
  envName = s: lib.toUpper (builtins.replaceStrings [ "-" ] [ "_" ] s);
}
