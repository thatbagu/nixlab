# The VM tests' shared pieces, as they write the test driver's script:
# mkVmTest's startFirst boots its machines and runs its steps before the
# others start, and the VM tests with the S3 target (tests/vm/s3.nix) have
# it up and set up before tmaster boots (a native app's takeover at boot
# writes its handover marker there: half set up, the target answers Access
# Denied).
{
  callTest,
  expect,
  is,
  lib,
  testLib,
}:

let
  vm = callTest ../vm { };
  # testScript is coerced to a function now (nixpkgs' testing/testScript.nix);
  # the rendered string is testScriptString.
  scriptOf = test: test.config.testScriptString;
  s3First = ''
    s3.start()
    s3.wait_for_unit("s3-setup.service", timeout=300)
    start_all()
  '';
  sample = testLib.mkVmTest {
    name = "sample";
    node = { };
    extraNodes.server = { };
    startFirst = [
      {
        on = "server";
        waitForUnit = "ready.service";
      }
      {
        on = "server";
        succeed = "true";
      }
    ];
    subtests = [
      {
        name = "one";
        steps = [ { succeed = "true"; } ];
      }
    ];
  };
  plain = testLib.mkVmTest {
    name = "plain";
    node = { };
  };
in
{
  vm-tests = expect "vm-tests" [
    (is (lib.hasPrefix ''
      server.start()
      server.wait_for_unit("ready.service", timeout=300)
      server.succeed("true")
      start_all()
      try:
    '' (scriptOf sample)) "startFirst: its machine boots once, its steps run, then the others start")
    (is (lib.hasPrefix "start_all()\n" (scriptOf plain)) "without startFirst, every machine starts at once")
    (is (lib.all (t: lib.hasPrefix s3First (scriptOf vm.${t})) [
      "vm-catalog-vaultwarden"
      "vm-runtime-switch"
      "vm-handover-chart"
      "vm-app-backups"
      "vm-grow"
    ]) "the tests with the S3 target: s3 up and set up before tmaster boots")
  ];
}
