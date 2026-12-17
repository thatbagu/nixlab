{
  config,
  username,
  userVars,
  ...
}:

let
  vars = userVars;
in
{
  users.users.${username} = {
    isNormalUser = true;
    extraGroups = [
      "input"
      "wheel"
      "video"
    ];
    hashedPasswordFile = config.sops.secrets.user_password.path;
    openssh.authorizedKeys.keys = [ vars.clusterSshKey ];
  };

  services.openssh = {
    enable = true;
    # Keys only: the admin user has passwordless sudo, so a guessed or phished
    # password would mean root. Set here, not in k3s, so nodes without
    # Kubernetes get it too.
    settings = {
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      PermitRootLogin = "no";
    };
    hostKeys = [
      {
        path = "/persist/etc/ssh/ssh_host_ed25519_key";
        type = "ed25519";
      }
      {
        path = "/persist/etc/ssh/ssh_host_rsa_key";
        type = "rsa";
        bits = 4096;
      }
    ];
  };

  programs.ssh.extraConfig = ''
    Host *
      User ${username}
      IdentityFile /home/${username}/.ssh/ssh_host_ed25519_key
      IdentitiesOnly yes
      # Trust on first use, then refuse changed host keys.
      StrictHostKeyChecking accept-new
  '';

  users.users.root.hashedPasswordFile = config.sops.secrets.user_password.path;

  security = {
    sudo = {
      enable = true;
      extraRules = [
        {
          users = [ "${username}" ];
          commands = [
            {
              command = "ALL";
              options = [
                "SETENV"
                "NOPASSWD"
              ];
            }
          ];
        }
      ];
    };
    protectKernelImage = true;
  };
}
