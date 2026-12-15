# A test-only entry whose Kubernetes side is a Helm chart (a pin in charts/:
# here one of the platform's), without a NixOS form: its volume is nixlab's
# claim (chartdemo-data), given to the chart through its value (claims).
{
  meta = {
    category = "Testing";
    description = "A Helm chart as a catalog app (the tests').";
    homepage = "https://traefik.io";
    health = "/ping";
  };
  volumes.data = {
    size = "128Mi";
    kubernetes = "/data";
  };
  # (An entry of yours carries its handover overrides itself, or in
  # handover/<name>.nix next to it.)
  handover.claims.data = "persistence.existingClaim";
  kubernetes = _: {
    chart = "traefik/traefik";
    values = {
      deployment.replicas = 1;
      ingressRoute.dashboard.enabled = false;
      persistence = {
        enabled = true;
        path = "/data";
      };
    };
    service = "chartdemo";
    port = 80;
  };
}
