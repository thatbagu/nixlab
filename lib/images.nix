# The images nixlab runs (pins/images.nix), and their parts for Helm values.
{ lib }:

{
  images = import ../pins/images.nix;

  # registry, repository, version (the tag) and tag (with its digest, as
  # Helm charts' image.tag takes it) of "registry/repository:tag[@sha256:...]".
  imageParts =
    ref:
    let
      m = builtins.match "([^/]+)/([^:@]+):([^@]+)(@sha256:[0-9a-f]{64})?" ref;
      at = lib.elemAt m;
    in
    if m == null then
      throw "not a pinned image (registry/repository:tag[@sha256:...]): ${ref}"
    else
      {
        registry = at 0;
        repository = at 1;
        version = at 2;
        tag = at 2 + (if at 3 == null then "" else at 3);
      };
}
