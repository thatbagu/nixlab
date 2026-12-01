{ pkgs, ... }:

{
  environment.systemPackages = with pkgs; [
    vim
    git
    k9s
    curl
    wget
    jq
    htop
    tree
    unzip
    dnsutils
    gnutls
    sops
    age
    colmena
    wireguard-tools
  ];
}
