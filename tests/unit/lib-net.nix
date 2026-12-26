# lib/net.nix: IPv4 addresses, subnets, MAC addresses and DNS names.
{
  expect,
  is,
  lib,
}:

let
  net = import ../../lib/network/net.nix { inherit lib; };
in
{
  lib-net = expect "lib-net" [
    (is (
      net.parseIPv4 "192.168.1.10" == [
        192
        168
        1
        10
      ]
    ) "parseIPv4: the four octets")
    (is
      (lib.all (s: !net.isIPv4 s) [
        "192.168.1.256"
        "192.168.1"
        "192.168.01.1"
        "192.168.1.1/24"
        "tmaster"
        ""
        null
        5
      ])
      "isIPv4: out-of-range octets, too few, leading zeros, a subnet, names and non-strings aren't addresses"
    )
    (is (lib.all net.isIPv4 [
      "0.0.0.0"
      "255.255.255.255"
      "10.0.100.1"
    ]) "isIPv4: the whole range")
    (is (
      net.ipv4ToInt "10.0.100.1" == 167797761 && net.intToIPv4 167797761 == "10.0.100.1"
    ) "ipv4ToInt and intToIPv4 are each other's inverse")
    (is (
      net.parseCidr "10.0.100.0/24" == {
        address = "10.0.100.0";
        prefixLength = 24;
      }
    ) "parseCidr: the address and the prefix length")
    (is (lib.all (s: !net.isCidr s) [
      "10.0.100.0"
      "10.0.100.0/33"
      "10.0.100.0/"
      "10.0.300.0/24"
    ]) "isCidr: no prefix, a prefix over 32, an address that isn't one")
    (is (
      net.network "10.0.100.7/24" == "10.0.100.0"
      && net.network "192.168.17.9/20" == "192.168.16.0"
      && net.network "10.1.2.3/0" == "0.0.0.0"
      && net.network "10.1.2.3/32" == "10.1.2.3"
    ) "network: the subnet's own address, at any prefix length")
    (is (
      net.isNetwork "10.0.100.0/24" && !net.isNetwork "10.0.100.1/24" && !net.isNetwork "nope"
    ) "isNetwork: written by its own address")
    (is (
      net.host "10.0.100.0/24" 1 == "10.0.100.1"
      && net.host "10.0.100.0/24" 254 == "10.0.100.254"
      && net.host "10.0.0.0/16" 257 == "10.0.1.1"
    ) "host: the nth address of a subnet")
    (is (
      net.contains "10.0.100.0/24" "10.0.100.9"
      && !net.contains "10.0.100.0/24" "10.0.101.9"
      && net.contains "192.168.16.0/20" "192.168.31.255"
      && !net.contains "192.168.16.0/20" "192.168.32.0"
      && !net.contains "10.0.100.0/24" "10.0.100.999"
    ) "contains: whether an address is in a subnet (and is an address)")
    (is (
      net.isMac "aa:bb:cc:dd:ee:ff"
      && net.isMac "AA:BB:CC:00:11:22"
      && !net.isMac "aa:bb:cc:dd:ee"
      && !net.isMac "aa-bb-cc-dd-ee-ff"
    ) "isMac: six hex pairs, in either case, colon-separated")
    (is (
      net.inDomain "example.org" "example.org"
      && net.inDomain "example.org" "a.b.example.org"
      && !net.inDomain "example.org" "badexample.org"
      && !net.inDomain "example.org" "org"
    ) "inDomain: the domain itself or a subdomain, not a name that only ends the same")
    (is (
      net.originOf "http://localhost/callback" == "http://localhost"
      && net.originOf "https://auth.example.org/callback" == "https://auth.example.org"
      && net.originOf "http://localhost:8080/callback" == "http://localhost:8080"
      && net.originOf "https://auth.example.org:8443/a/b" == "https://auth.example.org:8443"
      && net.originOf "http://localhost" == "http://localhost"
      && net.originOf "https://auth.example.org:8443" == "https://auth.example.org:8443"
    ) "originOf: scheme and host[:port], with or without a port or a path")
  ];
}
