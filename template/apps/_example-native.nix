# Example app for one machine without Kubernetes (kubernetes.enable = false,
# docs/without-kubernetes.md), and for running an app natively next to a
# cluster. Copy it to apps/<name>.nix (no leading "_"), set node, commit and
# push.
#
# The same Uptime Kuma as _example.nix, as a container under Podman on your
# machine, at https://kuma.<your domain> through the gateway, its data kept
# across reboots and backed up with the rest.
{ nixlab, ... }:

nixlab.app {
  name = "uptime-kuma";
  image = "docker.io/louislam/uptime-kuma:2.5.13@sha256:d4cc60d8f4f2b103425ae4206ddbb2f2cc8f01b3280c7b9f9b4f1a5dc9eb279e";
  port = 3001;
  host = "kuma.${nixlab.vars.domain}";
  # Its data: /app/data in the container (its claim uptime-kuma-app-data on
  # Kubernetes, if it moves there).
  volumes.app-data = {
    size = "2Gi";
    native = "/app/data";
  };
  env.TZ = "UTC";

  runtime = "native";
  node = "mymaster"; # the machine it runs on: its hostname in vars.nix nodes
}
