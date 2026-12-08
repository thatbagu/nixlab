# The connections apps' isolation refused (networkPolicies), in the node's
# journal: journalctl -t ulogd (nixlab status counts the last hour's).
# With flannel, k3s' network policy controller (kube-router) already logs
# every packet a pod's policies drop to NFLOG group 100, at most 10 a minute
# per pod; nothing reads it unless something listens: ulogd does, one line
# per packet (SRC=, DST=, DPT=). It logs on the node of the pod that refused
# it. (Lines starting "DROP by policy" are kube-router's per-policy notes,
# also written for packets another policy then lets in: not refusals.)
# Cilium: no NFLOG; its agent shows drops (docs: Adding Apps, Isolation).
{
  config,
  lib,
  derived,
  ...
}:

{
  config =
    lib.mkIf (config.modules.k3s.enable && derived.networkPolicies && derived.networkStack == "flannel")
      {
        services.ulogd = {
          enable = true;
          settings = {
            global = {
              logfile = "syslog";
              stack = [ "log1:NFLOG,base1:BASE,ifi1:IFINDEX,ip2str1:IP2STR,print1:PRINTPKT,sys1:SYSLOG" ];
            };
            log1.group = 100;
            sys1 = {
              facility = "LOG_LOCAL2";
              level = "LOG_NOTICE";
            };
          };
        };
      };
}
