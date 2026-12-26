# Pairing, for nixlab's ready-made installer (the USB image `nixlab start`
# writes): it has no SSH key inside, so one image works for everyone. At
# boot it picks a random 6-digit code, shows it on its screen and makes it
# root's password; the wizard finds the machine on the network (mDNS,
# _nixlab-installer._tcp) and installs your key with it (ssh-copy-id: you
# type the code from the machine's screen). Once a key is in, the password
# is locked: keys only from then on.
#
# A neighbour on the LAN can't guess the code: sshd allows few tries per
# connection, delays every failure, and penalizes a source that keeps
# failing (PerSourcePenalties), so a million codes are out of reach. And
# each machine shows its own code, so the code also says which machine is
# which.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  runDir = "/run/nixlab";
  # The code, readable by root only (the screen shows it through /etc/issue).
  codeFile = "${runDir}/pairing-code";
in
{
  networking.hostName = lib.mkDefault "nixlab-installer";

  services.openssh = {
    enable = true;
    settings = {
      PermitRootLogin = lib.mkForce "yes";
      PasswordAuthentication = lib.mkForce true;
      KbdInteractiveAuthentication = lib.mkForce false;
      MaxAuthTries = 3;
      LoginGraceTime = 30;
      # Each failed login keeps that source out for longer, up to an hour.
      PerSourcePenalties = "authfail:30s max:3600s";
    };
  };

  # Found by the wizard, with what it is.
  services.avahi = {
    enable = true;
    nssmdns4 = true;
    settings.publish = {
      "disable-publishing" = false;
      "disable-user-service-publishing" = false;
      "publish-addresses" = true;
    };
    extraServiceFiles.nixlab-installer = ''
      <?xml version="1.0" standalone='no'?>
      <!DOCTYPE service-group SYSTEM "avahi-service.dtd">
      <service-group>
        <name replace-wildcards="yes">nixlab installer on %h</name>
        <service>
          <type>_nixlab-installer._tcp</type>
          <port>22</port>
          <txt-record>v=1</txt-record>
          <txt-record>arch=${pkgs.stdenv.hostPlatform.system}</txt-record>
        </service>
      </service-group>
    '';
  };

  # The screen shows the code (and the address) above the login prompt.
  environment.etc.issue.source = "${runDir}/issue";

  systemd.services.nixlab-pairing-code = {
    description = "Pick this boot's pairing code";
    wantedBy = [ "multi-user.target" ];
    before = [
      "sshd.service"
      "getty.target"
    ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    path = [
      pkgs.coreutils
      pkgs.shadow
    ];
    script = ''
      install -d -m 0755 ${runDir}
      # 6 digits, uniformly (od reads 4 random bytes as a number).
      code=$(( $(od -An -N4 -tu4 /dev/urandom) % 1000000 ))
      code=$(printf '%06d' "$code")
      umask 077
      printf '%s\n' "$code" > ${codeFile}
      echo "root:$code" | chpasswd
      umask 022
      cat > ${runDir}/issue <<EOF

        nixlab installer

        Pairing code:  ''${code:0:3} ''${code:3:3}

        On your computer, \`nixlab start\` finds this machine and asks for it.
        Address: \4

      EOF
    '';
  };

  # A key is in: no more passwords.
  systemd.paths.nixlab-paired = {
    wantedBy = [ "multi-user.target" ];
    pathConfig.PathChanged = "/root/.ssh/authorized_keys";
  };
  systemd.services.nixlab-paired = {
    description = "Keys only, now that one is installed";
    path = [
      pkgs.coreutils
      pkgs.shadow
    ];
    serviceConfig.Type = "oneshot";
    script = ''
      [ -s /root/.ssh/authorized_keys ] || exit 0
      passwd -l root
      rm -f ${codeFile}
      sed -i 's/^  *Pairing code:.*/        Paired: keys only./' ${runDir}/issue
    '';
  };
}
