# A test-only entry whose Kubernetes side is a Helm chart (a pin in charts/:
# here one of the platform's), without a NixOS form.
{
  meta = {
    category = "Testing";
    description = "A Helm chart as a catalog app (the tests').";
    homepage = "https://traefik.io";
    health = "/ping";
  };
  kubernetes = _: {
    chart = "traefik/traefik";
    values = {
      deployment.replicas = 1;
      ingressRoute.dashboard.enabled = false;
    };
    service = "chartdemo";
    port = 80;
    backupClaims = [ "chartdemo-data" ];
  };
}
