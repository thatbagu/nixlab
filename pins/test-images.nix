# The VM tests' own images, which aren't part of any render (an app to route
# to, an echo server, a shell): each test preloads them, as tests/vm/images.json
# pins them (by digest and hash; `nix run .#update -- vm-images` regenerates
# it).
{
  whoami = "docker.io/traefik/whoami:v1.11.0";
  http-https-echo = "docker.io/mendhak/http-https-echo:43";
  alpine = "docker.io/library/alpine:3.22";
}
