Kubeadm HA POC bundle
=====================

Topology
- master-1 192.168.244.135
- master-2 192.168.244.136
- master-3 192.168.244.51
- node-1   192.168.244.140
- node-2   192.168.244.139
- HAProxy + dnsmasq 192.168.244.52
- API endpoint k8s-api.lab.local:6443

Run order
1) On master-1:
   CONFIRM_KUBEADM_INIT=YES sudo -E ./01-bootstrap-master1.sh
2) On master-1:
   CONFIRM_CILIUM_INSTALL=YES sudo -E ./02-install-cilium.sh
3) Securely copy /root/kubeadm-join.env plus audit-policy.yaml and 03-join-control-plane.sh to master-2 and master-3.
4) Join master-2, wait until healthy, then join master-3:
   CONFIRM_CONTROL_PLANE_JOIN=YES sudo -E ./03-join-control-plane.sh /root/kubeadm-join.env
5) Securely copy /root/kubeadm-join.env plus 04-join-worker.sh to node-1 and node-2.
6) Join both workers:
   CONFIRM_WORKER_JOIN=YES sudo -E ./04-join-worker.sh /root/kubeadm-join.env
7) On master-1, install add-ons and raise Cilium operator from bootstrap 1 replica to HA 2 replicas:
   CONFIRM_ADDONS_INSTALL=YES sudo -E ./05-addons.sh
8) On each control-plane node, install the backup timer:
   CONFIRM_BACKUP_TIMER_INSTALL=YES sudo -E ./07-install-etcd-backup-timer.sh
9) Read-only HA baseline on master-1:
   sudo ./08-ha-validate.sh
10) Optional etcd load/fsync test only after review:
   CONFIRM_ETCD_PERF=I_UNDERSTAND sudo -E ./08-ha-validate.sh --perf
11) Reversible failure injection only after review; supply your passwordless sudo SSH user:
   SSH_USER=<user> CONFIRM_HA_FAILURE_TESTS=I_UNDERSTAND sudo -E ./08-ha-validate.sh --inject-failures
12) To run benchmark + failure injection together:
   SSH_USER=<user> CONFIRM_ETCD_PERF=I_UNDERSTAND CONFIRM_HA_FAILURE_TESTS=I_UNDERSTAND sudo -E ./08-ha-validate.sh --all

Important
- The control-plane certificate decryption key uploaded by kubeadm expires after roughly two hours.
  If it expires, on an existing control plane run:
  sudo kubeadm init phase upload-certs --upload-certs
  Then replace CERT_KEY in /root/kubeadm-join.env with the newly printed key.
- Join master-2 first and confirm etcd health before joining master-3. Do not add both control planes simultaneously.
- Worker joins need TOKEN + CA_HASH, not CERT_KEY.
- The bootstrap token in this bundle is intentionally created with a 24-hour TTL.
- Cilium 1.20.0 is pinned. It starts with operator.replicas=1 because only master-1 exists at CNI bootstrap; 05-addons.sh raises it to 2 once all nodes are Ready. Cilium's default operator anti-affinity prevents two replicas from scheduling on one node.
- Gateway API v1.6.1 CRDs are installed before Cilium because Cilium 1.20 requires them for Gateway API.
- Metrics Server v0.9.0 and Local Path Provisioner v0.0.36 are pinned.
- Kubelet serving CSRs are intentionally validated and approved, not blindly auto-approved. Future serving-certificate rotations can create new Pending CSRs and need the same secure approval logic.
- local-path-provisioner is not HA storage. A rescheduled pod cannot carry a node-local volume to another node.
- The single HAProxy host at 192.168.244.52 remains a control-plane access SPOF. No VIP is introduced in this design.
- The HA test's worker drain uses --delete-emptydir-data. That destroys temporary emptyDir data, which is why failure tests require explicit confirmation.
- The default HA validation mode is read-only. The etcd perf test and failure injection require separate opt-ins.
- etcd snapshots are stored locally on each master. Copy at least one verified snapshot off-node if you want real disaster-recovery protection.
- Failure injection reads HAProxy CSV at http://192.168.244.52:8404/stats;csv and expects the master-2 server entry to be named master-2. If your HAProxy stats URI or server name differs, set HAPROXY_STATS_URL and HAPROXY_MASTER2_NAME before running the failure test. The script checks these before stopping anything.
