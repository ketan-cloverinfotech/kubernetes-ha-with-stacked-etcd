#!/usr/bin/env bash
set -Eeuo pipefail

EXPECTED_IP="192.168.244.135"
EXPECTED_HOST="master-1"
KUBECONFIG="/etc/kubernetes/admin.conf"
HAPROXY_HOST="192.168.244.52"
HAPROXY_STATS_URL="${HAPROXY_STATS_URL:-http://192.168.244.52:8404/stats;csv}"
HAPROXY_MASTER2_NAME="${HAPROXY_MASTER2_NAME:-master-2}"
SSH_USER="${SSH_USER:-}"
RUN_PERF="false"
INJECT_FAILURES="false"
STOPPED_M2="false"
STOPPED_M3="false"
DRAINED_NODE1="false"

# Print usage for the explicitly separated safe, load-generating, and failure-injection modes.
usage() {
  cat <<'USAGE'
Usage:
  sudo ./08-ha-validate.sh
      Read-only HA baseline: API, nodes, etcd health, cert expiry, HAProxy stats.

  CONFIRM_ETCD_PERF=I_UNDERSTAND sudo -E ./08-ha-validate.sh --perf
      Baseline plus a 60-second etcd small-load perf/fsync test.

  SSH_USER=<sudo-user> CONFIRM_HA_FAILURE_TESTS=I_UNDERSTAND sudo -E ./08-ha-validate.sh --inject-failures
      Baseline plus reversible control-plane and worker failure tests.

  SSH_USER=<sudo-user> CONFIRM_ETCD_PERF=I_UNDERSTAND CONFIRM_HA_FAILURE_TESTS=I_UNDERSTAND \
    sudo -E ./08-ha-validate.sh --all
      Run everything.

Override HAPROXY_STATS_URL if your HAProxy CSV stats URI differs from:
  http://192.168.244.52:8404/stats;csv
USAGE
}

# Parse the requested validation mode without silently enabling risky tests.
case "${1:-}" in
  "") ;;
  --perf) RUN_PERF="true" ;;
  --inject-failures) INJECT_FAILURES="true" ;;
  --all) RUN_PERF="true"; INJECT_FAILURES="true" ;;
  -h|--help) usage; exit 0 ;;
  *) echo "ERROR: unknown option: ${1}" >&2; usage; exit 2 ;;
esac

# Refuse to run without root privileges.
[[ ${EUID} -eq 0 ]] || { echo "ERROR: run as root on master-1." >&2; exit 1; }

# Detect the master-1 VMware interface from its configured IP instead of hardcoding a NIC.
NODE_IFACE="$(ip -o -4 addr show scope global | awk -v ip="${EXPECTED_IP}" '$4 ~ ("^" ip "/") {print $2; exit}')"

# Refuse to continue on the wrong host or address.
[[ -n "${NODE_IFACE}" && "$(hostname -s)" == "${EXPECTED_HOST}" ]] || { echo "ERROR: run this script on master-1 (${EXPECTED_IP})." >&2; exit 1; }

# Refuse an unexpected VMware interface name rather than testing the wrong network.
[[ "${NODE_IFACE}" == "ens33" || "${NODE_IFACE}" == "ens160" ]] || { echo "ERROR: detected interface ${NODE_IFACE}; expected ens33 or ens160." >&2; exit 1; }

# Verify the cluster-admin kubeconfig exists before any test starts.
[[ -s "${KUBECONFIG}" ]] || { echo "ERROR: ${KUBECONFIG} is missing." >&2; exit 1; }

# Always attempt to restore nodes if a failure-injection run exits unexpectedly.
cleanup() {
  rc=$?
  trap - EXIT
  set +e
  if [[ "${STOPPED_M2}" == "true" && -n "${SSH_USER}" ]]; then
    ssh -o BatchMode=yes -o ConnectTimeout=5 "${SSH_USER}@192.168.244.136" 'sudo -n systemctl start containerd kubelet' >/dev/null 2>&1 || true
  fi
  if [[ "${STOPPED_M3}" == "true" && -n "${SSH_USER}" ]]; then
    ssh -o BatchMode=yes -o ConnectTimeout=5 "${SSH_USER}@192.168.244.51" 'sudo -n systemctl start containerd kubelet' >/dev/null 2>&1 || true
  fi
  if [[ "${DRAINED_NODE1}" == "true" ]]; then
    kubectl --kubeconfig="${KUBECONFIG}" uncordon node-1 >/dev/null 2>&1 || true
  fi
  exit "${rc}"
}
trap cleanup EXIT
trap 'echo "ERROR: line $LINENO: command failed: $BASH_COMMAND" >&2' ERR

# Read one named HAProxy server state from the standard CSV stats output.
haproxy_server_status() {
  local server_name="$1"
  curl -fsS --max-time 4 "${HAPROXY_STATS_URL}" | python3 -c '
import csv, sys
name=sys.argv[1]
reader=csv.DictReader(sys.stdin)
for row in reader:
    if row.get("svname") == name:
        print(row.get("status", ""))
        raise SystemExit(0)
raise SystemExit(4)
' "${server_name}"
}

# Print the detected interface for traceability.
echo "master-1 interface: ${NODE_IFACE}"

# Show the baseline cluster state before any optional load or failure test.
kubectl --kubeconfig="${KUBECONFIG}" get nodes -o wide

# Verify the stable API endpoint answers through HAProxy.
kubectl --kubeconfig="${KUBECONFIG}" get --raw='/readyz'

# Verify all three stacked etcd endpoints are healthy before testing anything else.
kubectl --kubeconfig="${KUBECONFIG}" -n kube-system exec etcd-master-1 -- etcdctl \
  --endpoints=https://192.168.244.135:2379,https://192.168.244.136:2379,https://192.168.244.51:2379 \
  --cacert=/etc/kubernetes/pki/etcd/ca.crt \
  --cert=/etc/kubernetes/pki/etcd/healthcheck-client.crt \
  --key=/etc/kubernetes/pki/etcd/healthcheck-client.key \
  endpoint health --cluster -w table

# Show kubeadm-managed certificate expiry dates on master-1.
kubeadm certs check-expiration

# If an SSH user was supplied, also check certificate expiry on master-2 and master-3 without changing them.
if [[ -n "${SSH_USER}" ]]; then
  for host in 192.168.244.136 192.168.244.51; do
    echo "Certificate expiry on ${host}:"
    ssh -o BatchMode=yes -o ConnectTimeout=5 "${SSH_USER}@${host}" 'sudo -n kubeadm certs check-expiration' || echo "WARN: could not read certificate expiry on ${host}."
  done
else
  echo "INFO: set SSH_USER=<sudo-user> to include read-only certificate-expiry checks on master-2 and master-3."
fi

# Show HAProxy CSV stats when the configured stats endpoint is available.
if ! curl -fsS --max-time 4 "${HAPROXY_STATS_URL}" | sed -n '1,30p'; then
  echo "WARN: HAProxy CSV stats were not readable at ${HAPROXY_STATS_URL}. Override HAPROXY_STATS_URL if your stats URI or auth differs."
fi

# Stop here after the genuinely read-only baseline unless another mode was explicitly requested.
if [[ "${RUN_PERF}" != "true" && "${INJECT_FAILURES}" != "true" ]]; then
  echo "Read-only HA baseline complete. No load generation and no failure injection were performed."
  exit 0
fi

# Run the etcd load/fsync test only after a separate explicit acknowledgement.
if [[ "${RUN_PERF}" == "true" ]]; then
  [[ "${CONFIRM_ETCD_PERF:-}" == "I_UNDERSTAND" ]] || { echo "ERROR: set CONFIRM_ETCD_PERF=I_UNDERSTAND before --perf or --all." >&2; exit 1; }

  # Capture the pre-load WAL fsync histogram from kubeadm's localhost-only etcd metrics listener on port 2381.
  curl -fsS http://127.0.0.1:2381/metrics | grep '^etcd_disk_wal_fsync_duration_seconds_bucket' > /tmp/etcd-fsync-before.txt

  # Use a unique prefix so the benchmark cannot overwrite application keys.
  PERF_PREFIX="/ha-poc/perf-$(date +%s)/"

  # Generate the etcd built-in small workload for about 60 seconds and auto-compact its history.
  kubectl --kubeconfig="${KUBECONFIG}" -n kube-system exec etcd-master-1 -- etcdctl \
    --endpoints=https://127.0.0.1:2379 \
    --cacert=/etc/kubernetes/pki/etcd/ca.crt \
    --cert=/etc/kubernetes/pki/etcd/healthcheck-client.crt \
    --key=/etc/kubernetes/pki/etcd/healthcheck-client.key \
    check perf --load=s --prefix="${PERF_PREFIX}" --auto-compact=true

  # Capture the post-load WAL fsync histogram from the same localhost-only metrics listener.
  curl -fsS http://127.0.0.1:2381/metrics | grep '^etcd_disk_wal_fsync_duration_seconds_bucket' > /tmp/etcd-fsync-after.txt

  # Calculate the approximate p99 fsync bucket added by this benchmark only.
  python3 - <<'PY'
import re

def read(path):
    out = {}
    for line in open(path):
        m = re.search(r'le="([^"]+)"} ([0-9.eE+-]+)$', line.strip())
        if m:
            out[m.group(1)] = float(m.group(2))
    return out

before = read('/tmp/etcd-fsync-before.txt')
after = read('/tmp/etcd-fsync-after.txt')
keys = sorted((k for k in after if k != '+Inf'), key=float)
total = after.get('+Inf', 0) - before.get('+Inf', 0)
if total <= 0:
    print('WARN: no new WAL fsync histogram samples were observed')
    raise SystemExit(0)
target = total * 0.99
for k in keys:
    if after[k] - before.get(k, 0) >= target:
        ms = float(k) * 1000
        print(f'Approximate WAL fsync p99 bucket during load: <= {ms:.3f} ms')
        if ms > 10:
            print('WARN: p99 is above the traditional ~10 ms etcd rule-of-thumb; slow VMware storage can trigger election instability.')
        break
PY

  # Delete all benchmark keys after the test.
  kubectl --kubeconfig="${KUBECONFIG}" -n kube-system exec etcd-master-1 -- etcdctl \
    --endpoints=https://127.0.0.1:2379 \
    --cacert=/etc/kubernetes/pki/etcd/ca.crt \
    --cert=/etc/kubernetes/pki/etcd/healthcheck-client.crt \
    --key=/etc/kubernetes/pki/etcd/healthcheck-client.key \
    del --prefix "${PERF_PREFIX}"
fi

# Stop here if only the explicitly confirmed benchmark was requested.
if [[ "${INJECT_FAILURES}" != "true" ]]; then
  echo "Benchmark validation complete. Failure injection was NOT run."
  exit 0
fi

# Require a second explicit acknowledgement before stopping control-plane services or draining a worker.
[[ "${CONFIRM_HA_FAILURE_TESTS:-}" == "I_UNDERSTAND" ]] || { echo "ERROR: set CONFIRM_HA_FAILURE_TESTS=I_UNDERSTAND before --inject-failures or --all." >&2; exit 1; }

# Require the operator to explicitly supply the remote sudo-capable SSH account instead of assuming a username.
[[ -n "${SSH_USER}" ]] || { echo "ERROR: set SSH_USER=<passwordless-ssh-sudo-user> for failure injection." >&2; exit 1; }

# Verify passwordless SSH and non-interactive sudo before stopping any service.
for host in 192.168.244.136 192.168.244.51; do
  ssh -o BatchMode=yes -o ConnectTimeout=5 "${SSH_USER}@${host}" 'sudo -n true' || { echo "ERROR: passwordless SSH/sudo failed for ${host}." >&2; exit 1; }
done

# Verify the HAProxy CSV endpoint and master-2 server name before stopping anything.
HAPROXY_STATE="$(haproxy_server_status "${HAPROXY_MASTER2_NAME}")" || { echo "ERROR: could not find HAProxy server '${HAPROXY_MASTER2_NAME}' in ${HAPROXY_STATS_URL}; set HAPROXY_MASTER2_NAME/HAPROXY_STATS_URL correctly before failure injection." >&2; exit 1; }

# Refuse to start failure injection unless HAProxy sees master-2 as healthy first.
[[ "${HAPROXY_STATE}" == UP* ]] || { echo "ERROR: HAProxy server ${HAPROXY_MASTER2_NAME} is not UP before testing: ${HAPROXY_STATE}." >&2; exit 1; }

# Mark master-2 for automatic cleanup before making any remote change.
STOPPED_M2="true"

# Stop kubelet on master-2, then terminate its local API server and etcd so the control-plane failure is deterministic without powering off the VM.
ssh -o BatchMode=yes "${SSH_USER}@192.168.244.136" 'sudo -n systemctl stop kubelet; pids="$(pgrep -x etcd; pgrep -x kube-apiserver)"; [[ -n "$pids" ]] || exit 20; sudo -n kill -TERM $pids; sleep 3; left="$(pgrep -x etcd; pgrep -x kube-apiserver)"; [[ -z "$left" ]] || sudo -n kill -KILL $left'

# Refuse to continue unless master-2 API port is actually down after the simulated failure.
if timeout 3 bash -c 'exec 3<>/dev/tcp/192.168.244.136/6443' 2>/dev/null; then
  echo "ERROR: master-2:6443 is still accepting TCP; the failure simulation did not fully stop its API server." >&2
  exit 1
fi

# Allow HAProxy health checks to mark master-2 unavailable.
sleep 15

# Verify the HA API endpoint still serves requests with one control-plane/etcd member gone.
kubectl --request-timeout=15s --kubeconfig="${KUBECONFIG}" get --raw='/readyz'

# Show the node state after one control-plane host is stopped.
kubectl --request-timeout=15s --kubeconfig="${KUBECONFIG}" get nodes -o wide

# Read master-2 state from HAProxy and require it to be DOWN after the failed API server is detected.
HAPROXY_STATE="$(haproxy_server_status "${HAPROXY_MASTER2_NAME}")"
[[ "${HAPROXY_STATE}" == DOWN* ]] || { echo "ERROR: HAProxy did not mark ${HAPROXY_MASTER2_NAME} DOWN; state=${HAPROXY_STATE}. Check HAProxy health-check configuration." >&2; exit 1; }
echo "HAProxy confirmed ${HAPROXY_MASTER2_NAME}: ${HAPROXY_STATE}"

# Restart kubelet on master-2; its static API server and etcd pods will be recreated by kubelet.
ssh -o BatchMode=yes "${SSH_USER}@192.168.244.136" 'sudo -n systemctl start containerd kubelet'
STOPPED_M2="false"

# Wait for master-2's Kubernetes node condition to recover.
kubectl --kubeconfig="${KUBECONFIG}" wait --for=condition=Ready node/master-2 --timeout=7m

# Wait until all etcd endpoints are healthy again before the quorum-loss stage.
kubectl --kubeconfig="${KUBECONFIG}" -n kube-system exec etcd-master-1 -- etcdctl \
  --endpoints=https://192.168.244.135:2379,https://192.168.244.136:2379,https://192.168.244.51:2379 \
  --cacert=/etc/kubernetes/pki/etcd/ca.crt \
  --cert=/etc/kubernetes/pki/etcd/healthcheck-client.crt \
  --key=/etc/kubernetes/pki/etcd/healthcheck-client.key \
  endpoint health --cluster -w table

# Require HAProxy to mark master-2 UP again after its API server and etcd recover.
HAPROXY_STATE="$(haproxy_server_status "${HAPROXY_MASTER2_NAME}")"
[[ "${HAPROXY_STATE}" == UP* ]] || { echo "ERROR: HAProxy did not recover ${HAPROXY_MASTER2_NAME} to UP; state=${HAPROXY_STATE}." >&2; exit 1; }
echo "HAProxy confirmed recovery of ${HAPROXY_MASTER2_NAME}: ${HAPROXY_STATE}"

# Remove an old test namespace while quorum is healthy, if one exists from a previous run.
kubectl --kubeconfig="${KUBECONFIG}" delete namespace ha-quorum-test --ignore-not-found=true --wait=false

# Mark master-2 for automatic cleanup before the deliberate two-member outage.
STOPPED_M2="true"

# Stop master-2 kubelet and terminate its API server + etcd as the first half of the deliberate two-member outage.
ssh -o BatchMode=yes "${SSH_USER}@192.168.244.136" 'sudo -n systemctl stop kubelet; pids="$(pgrep -x etcd; pgrep -x kube-apiserver)"; [[ -n "$pids" ]] || exit 20; sudo -n kill -TERM $pids; sleep 3; left="$(pgrep -x etcd; pgrep -x kube-apiserver)"; [[ -z "$left" ]] || sudo -n kill -KILL $left'

# Mark master-3 for automatic cleanup before making any remote change.
STOPPED_M3="true"

# Stop master-3 kubelet and terminate its API server + etcd, intentionally removing etcd quorum.
ssh -o BatchMode=yes "${SSH_USER}@192.168.244.51" 'sudo -n systemctl stop kubelet; pids="$(pgrep -x etcd; pgrep -x kube-apiserver)"; [[ -n "$pids" ]] || exit 20; sudo -n kill -TERM $pids; sleep 3; left="$(pgrep -x etcd; pgrep -x kube-apiserver)"; [[ -z "$left" ]] || sudo -n kill -KILL $left'

# Refuse to continue unless both failed masters have stopped accepting Kubernetes API connections.
for host in 192.168.244.136 192.168.244.51; do
  if timeout 3 bash -c "exec 3<>/dev/tcp/${host}/6443" 2>/dev/null; then
    echo "ERROR: ${host}:6443 still accepts TCP; aborting the quorum-loss test." >&2
    exit 1
  fi
done

# Allow the surviving etcd member to detect quorum loss.
sleep 15

# Attempt a bounded API write; with only one of three etcd members alive this should fail or time out.
set +e
timeout 20s kubectl --request-timeout=15s --kubeconfig="${KUBECONFIG}" create namespace ha-quorum-test
WRITE_RC=$?
set -e

# Fail the validation if a write succeeded while two etcd members were confirmed stopped.
if [[ ${WRITE_RC} -eq 0 ]]; then
  echo "ERROR: API write unexpectedly succeeded; verify both remote etcd members were actually stopped." >&2
  exit 1
fi

echo "Expected result: API write failed with two of three stacked-etcd members down (no quorum)."

# Restart master-2 immediately after the quorum-loss proof.
ssh -o BatchMode=yes "${SSH_USER}@192.168.244.136" 'sudo -n systemctl start containerd kubelet'
STOPPED_M2="false"

# Restart master-3 immediately after the quorum-loss proof.
ssh -o BatchMode=yes "${SSH_USER}@192.168.244.51" 'sudo -n systemctl start containerd kubelet'
STOPPED_M3="false"

# Wait for both control-plane nodes to become Ready again.
kubectl --kubeconfig="${KUBECONFIG}" wait --for=condition=Ready node/master-2 node/master-3 --timeout=7m

# Verify etcd quorum and endpoint health after both masters recover.
kubectl --kubeconfig="${KUBECONFIG}" -n kube-system exec etcd-master-1 -- etcdctl \
  --endpoints=https://192.168.244.135:2379,https://192.168.244.136:2379,https://192.168.244.51:2379 \
  --cacert=/etc/kubernetes/pki/etcd/ca.crt \
  --cert=/etc/kubernetes/pki/etcd/healthcheck-client.crt \
  --key=/etc/kubernetes/pki/etcd/healthcheck-client.key \
  endpoint health --cluster -w table

# Clean up the quorum-test namespace if the timed-out request was committed during recovery.
kubectl --kubeconfig="${KUBECONFIG}" delete namespace ha-quorum-test --ignore-not-found=true --wait=false

# Drain node-1 while respecting PDBs; delete-emptydir-data is explicitly destructive to temporary pod data.
kubectl --kubeconfig="${KUBECONFIG}" drain node-1 --ignore-daemonsets --delete-emptydir-data --grace-period=30 --timeout=10m
DRAINED_NODE1="true"

# Show where workloads moved after the worker drain.
kubectl --kubeconfig="${KUBECONFIG}" get pods -A -o wide

# Uncordon node-1 so it can accept normal scheduling again.
kubectl --kubeconfig="${KUBECONFIG}" uncordon node-1
DRAINED_NODE1="false"

# Show the final HAProxy state so recovered masters can be confirmed UP.
curl -fsS --max-time 4 "${HAPROXY_STATS_URL}" | grep -E '(^#|master-1|master-2|master-3|192\.168\.244\.(135|136|51)|DOWN|UP)' || true

# Show the final cluster state after every reversible failure test.
kubectl --kubeconfig="${KUBECONFIG}" get nodes -o wide

echo "HA failure-injection validation complete."
