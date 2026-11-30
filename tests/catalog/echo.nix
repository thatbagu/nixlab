# A test-only entry with only a Kubernetes side (an image): no NixOS form
# and no state, so it runs only there; with single sign-on.
{
  meta = {
    category = "Testing";
    description = "Answers with what it got, on Kubernetes only (the tests').";
    homepage = "https://github.com/traefik/whoami";
    health = "/health";
    sso.redirectPaths = [ "/callback" ];
  };
  kubernetes = app: {
    image = "docker.io/traefik/whoami:v1.11.0";
    runAsUser = 65534;
    env.WHOAMI_NAME = app.host;
  };
}
