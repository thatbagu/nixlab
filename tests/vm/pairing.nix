# NixOS VM test of the ready-made installer's pairing (tools/installer-pairing.nix),
# what `nixlab start` relies on: on the test LAN, a machine booted into the
# installer and a laptop. The laptop finds the installer by mDNS, a wrong
# code is refused (and makes that source wait), the code from the
# installer's screen installs the laptop's key, and from then on the
# installer takes keys only. Machines are numbered by name: installer .1,
# laptop .2.
{ pkgs }:

pkgs.testers.runNixOSTest {
  name = "nixlab-pairing";
  globalTimeout = 15 * 60;
  nodes = {
    installer = {
      imports = [ ../../tools/installer-pairing.nix ];
      # The VM test driver's own machines have their own hostnames.
      networking.hostName = "installer";
    };
    laptop = {
      services.avahi = {
        enable = true;
        nssmdns4 = true;
      };
      environment.systemPackages = [
        pkgs.avahi
        pkgs.openssh
        pkgs.sshpass
        pkgs.dig
      ];
    };
  };

  testScript = ''
    import time

    ssh = "ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=10"

    start_all()
    installer.wait_for_unit("nixlab-pairing-code.service")
    installer.wait_for_unit("sshd.service")
    installer.wait_for_unit("avahi-daemon.service")
    laptop.wait_for_unit("avahi-daemon.service")

    code = installer.succeed("cat /run/nixlab/pairing-code").strip()
    assert len(code) == 6 and code.isdigit(), code
    wrong = "%06d" % ((int(code) + 1) % 1000000)

    with subtest("the screen shows the code"):
        installer.succeed(f"grep -F 'Pairing code:  {code[:3]} {code[3:]}' /etc/issue")

    with subtest("the laptop finds the installer by mDNS"):
        laptop.wait_until_succeeds(
            "avahi-browse -rpt _nixlab-installer._tcp | grep '^=' | grep -c '192.168.1.1;22;' >/dev/null",
            timeout=120,
        )
        laptop.succeed("avahi-browse -rpt _nixlab-installer._tcp | grep '^=' | grep -c 'v=1' >/dev/null")

    with subtest("without avahi, a one-shot mDNS query finds it too (nixlab discover's fallback; the laptop's firewall is on)"):
        laptop.succeed("systemctl stop avahi-daemon.socket avahi-daemon.service")
        laptop.wait_until_succeeds(
            "dig +short +time=2 +tries=1 -p 5353 @224.0.0.251 _nixlab-installer._tcp.local PTR | grep -c nixlab >/dev/null",
            timeout=60,
        )
        laptop.succeed("dig +short +time=2 +tries=1 -p 5353 @224.0.0.251 installer.local A | grep -c '^192.168.1.1$' >/dev/null")
        laptop.succeed("systemctl start avahi-daemon.service")

    with subtest("a wrong code is refused, and that source then waits"):
        laptop.fail(f"sshpass -p {wrong} {ssh} root@192.168.1.1 true")
        # Even the right code is refused while the penalty lasts.
        laptop.fail(f"sshpass -p {code} {ssh} root@192.168.1.1 true")
        time.sleep(35)

    with subtest("the code installs the laptop's key"):
        laptop.succeed("install -d -m 0700 /root/.ssh")
        laptop.succeed("ssh-keygen -q -t ed25519 -N ''' -f /root/key")
        # One connection, password only, the key sent through it: as the
        # wizard pairs. (ssh-copy-id first tries the new key in a separate
        # connection, which counts as a failed login and trips the penalty.)
        laptop.succeed(
            f"sshpass -p {code} {ssh} -o PubkeyAuthentication=no -o PreferredAuthentications=password "
            "root@192.168.1.1 'umask 077; mkdir -p ~/.ssh; cat >> ~/.ssh/authorized_keys' < /root/key.pub"
        )
        laptop.succeed(f"{ssh} -i /root/key root@192.168.1.1 true")

    with subtest("then keys only: the code no longer works"):
        installer.wait_until_succeeds("passwd -S root | grep -c ' L ' >/dev/null", timeout=60)
        installer.succeed("test ! -e /run/nixlab/pairing-code")
        installer.succeed("grep -c 'Paired: keys only.' /etc/issue >/dev/null")
        laptop.succeed(f"{ssh} -i /root/key root@192.168.1.1 true")
        # Last: a failed login makes the laptop wait (the penalty).
        laptop.fail(f"sshpass -p {code} {ssh} -o PubkeyAuthentication=no root@192.168.1.1 true")
  '';
}
