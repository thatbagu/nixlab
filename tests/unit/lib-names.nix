# lib/names.nix: rules for names, and names made from names.
{
  expect,
  is,
  lib,
}:

let
  names = import ../../lib/helpers/names.nix { inherit lib; };
in
{
  lib-names = expect "lib-names" [
    (is (
      lib.all names.isDnsLabel [
        "a"
        "my-app"
        "app2"
      ]
      && !lib.any names.isDnsLabel [
        "-app"
        "app-"
        "My-App"
        "my_app"
        ""
        null
      ]
    ) "isDnsLabel: lowercase letters, digits and inner dashes")
    (is (
      lib.all names.isLogin [
        "ally"
        "a.smith"
        "a_b-c"
        "9lives"
      ]
      && !lib.any names.isLogin [
        "Ally Smith"
        ".ally"
        "ally!"
        ""
      ]
    ) "isLogin: lowercase letters, digits, '.', '_' and '-', from a letter or digit")
    (is (
      lib.all names.isUnixName [
        "alice"
        "bob-2"
      ]
      && !lib.any names.isUnixName [
        "2bob"
        "Alice"
        "a.b"
      ]
    ) "isUnixName: from a letter, then lowercase letters, digits and '-'")
    (is (
      lib.all names.isTimeZone [
        "UTC"
        "GMT"
        "Europe/Berlin"
        "America/Argentina/Buenos_Aires"
        "Etc/GMT+5"
      ]
      && !lib.any names.isTimeZone [
        "Moscow"
        "europe/berlin"
        "Europe/"
        ""
      ]
    ) "isTimeZone: UTC, GMT, or Region/City")
    (is (
      names.slug "app.example.org" == "app-example-org" && names.slug "*.example.org" == "all-example-org"
    ) "slug: dots become dashes, a wildcard \"all\"")
    (is (
      let
        l = names.dnsLabel;
        long = lib.concatStrings (lib.replicate 70 "a");
      in
      l "shop-dbdata" == "shop-dbdata"
      && l (lib.concatStrings (lib.replicate 63 "a")) == lib.concatStrings (lib.replicate 63 "a")
      && lib.hasPrefix "shop-postgres-data-" (l "shop-postgres_data")
      && lib.hasPrefix "app-config-" (l "App/.config_")
      && l "shop-a_b" != l "shop-a.b"
      && lib.all names.isDnsLabel (
        map l [
          "shop-postgres_data"
          "App/.config_"
          "___"
          long
          "x-${long}-_"
        ]
      )
      && lib.all (s: builtins.stringLength (l s) <= 63) [
        long
        "x-${long}-_"
      ]
    ) "dnsLabel: a valid label stays as it is, any other becomes one (with a hash: still unique)")
    (is (names.snake "my-app-2" == "my_app_2") "snake: dashes become underscores")
    (is (names.envName "my-app" == "MY_APP") "envName: an environment variable's name")
    (is (names.uidOwner 1000 == "1000:1000") "uidOwner: a uid as its user and group")
  ];

}
