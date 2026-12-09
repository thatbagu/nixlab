# What notes' data needs beyond the defaults (the file format of
# catalog/handover/<name>.nix): its chart takes nixlab's claim through
# persistence.existingClaim, keeps the data in the claim's app/ directory,
# and a conversion (here a stand-in: notes.txt carried compressed) runs on
# the way.
_: {
  claims.data = "persistence.existingClaim";
  volumes.data.subPath.kubernetes = "app";
  convert = {
    volumes = [ "data" ];
    # (The VM tests' preloaded alpine: busybox's gzip.)
    image = "docker.io/library/alpine:3.22";
    packages = pkgs: [ pkgs.gzip ];
    exclude = [ "notes.txt" ];
    dump = ''
      if [ -e notes.txt ]; then gzip -c notes.txt > .nixlab-convert/notes.txt.gz; fi
    '';
    load = ''
      if [ -e .nixlab-convert/notes.txt.gz ]; then gunzip -c .nixlab-convert/notes.txt.gz > notes.txt; fi
    '';
  };
}
