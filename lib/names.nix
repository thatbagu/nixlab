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

  # A host as a name: "app.example.org" -> "app-example-org", a wildcard's
  # "*" -> "all" ("*.example.org" -> "all-example-org").
  slug = host: builtins.replaceStrings [ "." "*" ] [ "-" "all" ] host;

  # "my-app" -> "my_app".
  snake = builtins.replaceStrings [ "-" ] [ "_" ];

  # A name as an environment variable's: "my-app" -> "MY_APP".
  envName = s: lib.toUpper (builtins.replaceStrings [ "-" ] [ "_" ] s);
}
