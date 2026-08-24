#!/usr/bin/env bash
set -Eeuo pipefail
trap 'echo "ERROR: line $LINENO: command failed: $BASH_COMMAND" >&2' ERR

BACKUP_ROOT="/var/backups/etcd"
RETENTION_DAYS="14"
KUBECONFIG="/etc/kubernetes/admin.conf"
EXPECTED_IPS=("192.168.244.135" "192.168.244.136" "192.168.244.51")

# Refuse to run without root privileges.
[[ ${EUID} -eq 0 ]] || { echo "ERROR: run as root." >&2; exit 1; }

# Detect the local control-plane IP and refuse workers or unrelated hosts.
NODE_IP=""
for ipaddr in "${EXPECTED_IPS[@]}"; do
  if ip -o -4 addr show scope global | awk '{print $4}' | grep -Eq "^${ipaddr//./\.}/"; then
    NODE_IP="${ipaddr}"
    break
  fi
done

# Refuse to continue if this is not one of the three stacked-etcd masters.
[[ -n "${NODE_IP}" ]] || { echo "ERROR: etcd backup must run on a control-plane node." >&2; exit 1; }

# Detect the VMware interface at runtime from the selected control-plane IP.
NODE_IFACE="$(ip -o -4 addr show scope global | awk -v ip="${NODE_IP}" '$4 ~ ("^" ip "/") {print $2; exit}')"

# Refuse unexpected VMware interface names rather than hardcoding one.
[[ "${NODE_IFACE}" == "ens33" || "${NODE_IFACE}" == "ens160" ]] || { echo "ERROR: unexpected interface ${NODE_IFACE}." >&2; exit 1; }

# Verify local etcd certificates exist before attempting a snapshot.
[[ -s /etc/kubernetes/pki/etcd/ca.crt && -s /etc/kubernetes/pki/etcd/healthcheck-client.crt && -s /etc/kubernetes/pki/etcd/healthcheck-client.key ]] || { echo "ERROR: local etcd PKI is missing." >&2; exit 1; }

# Create a root-only backup directory outside /var/lib/etcd.
install -d -m 0700 "${BACKUP_ROOT}"

# Acquire a lock so overlapping systemd/manual backups cannot run together.
exec 9>/run/etcd-backup.lock

# Refuse to run if another backup already holds the lock.
flock -n 9 || { echo "ERROR: another etcd backup is already running." >&2; exit 1; }

# Build a unique snapshot name using UTC time and the local member hostname.
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"

# Build the temporary snapshot path inside /var/lib/etcd because that path is mounted in the static pod.
TMP_SNAPSHOT="/var/lib/etcd/.snapshot-${STAMP}-$(hostname -s).db"

# Build the final backup path outside the etcd data directory.
FINAL_SNAPSHOT="${BACKUP_ROOT}/snapshot-${STAMP}-$(hostname -s).db"

# Save a live snapshot from exactly one endpoint using etcdctl inside the local static pod.
kubectl --kubeconfig="${KUBECONFIG}" -n kube-system exec "etcd-$(hostname -s)" -- etcdctl \
  --endpoints=https://127.0.0.1:2379 \
  --cacert=/etc/kubernetes/pki/etcd/ca.crt \
  --cert=/etc/kubernetes/pki/etcd/healthcheck-client.crt \
  --key=/etc/kubernetes/pki/etcd/healthcheck-client.key \
  snapshot save "${TMP_SNAPSHOT}"

# Verify snapshot metadata with etcdutl because etcd 3.6 removed snapshot status from etcdctl.
kubectl --kubeconfig="${KUBECONFIG}" -n kube-system exec "etcd-$(hostname -s)" -- etcdutl snapshot status "${TMP_SNAPSHOT}" --write-out=table

# Copy the verified snapshot out of /var/lib/etcd with restrictive permissions.
install -m 0600 "${TMP_SNAPSHOT}" "${FINAL_SNAPSHOT}"

# Remove the temporary snapshot from the etcd data directory immediately.
rm -f "${TMP_SNAPSHOT}"

# Write a SHA-256 checksum beside the snapshot for later integrity checking.
sha256sum "${FINAL_SNAPSHOT}" > "${FINAL_SNAPSHOT}.sha256"

# Remove snapshots older than the configured local retention window.
find "${BACKUP_ROOT}" -type f \( -name 'snapshot-*.db' -o -name 'snapshot-*.db.sha256' \) -mtime +"${RETENTION_DAYS}" -delete

# Report the final snapshot path and detected interface.
echo "Snapshot complete: ${FINAL_SNAPSHOT} on ${NODE_IFACE}"
