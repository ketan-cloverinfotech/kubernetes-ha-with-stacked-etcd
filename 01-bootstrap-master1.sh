#!/usr/bin/env bash
set -Eeuo pipefail
trap 'echo "ERROR: line $LINENO: command failed: $BASH_COMMAND" >&2' ERR

EXPECTED_IP="192.168.244.135"
EXPECTED_HOST="master-1"
API_DNS="k8s-api.lab.local"
API_IP="192.168.244.52"
API_PORT="6443"
K8S_VERSION="v1.35.6"
CRI_SOCKET="unix:///run/containerd/containerd.sock"
BASE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_SRC="${BASE_DIR}/kubeadm-init.yaml"
AUDIT_SRC="${BASE_DIR}/audit-policy.yaml"
CONFIG_DST="/root/kubeadm-init.yaml"
AUDIT_DST="/etc/kubernetes/audit-policy.yaml"

# Refuse to run without root privileges.
[[ ${EUID} -eq 0 ]] || { echo "ERROR: run as root." >&2; exit 1; }

# Require an explicit opt-in because kubeadm init mutates this node.
[[ "${CONFIRM_KUBEADM_INIT:-}" == "YES" ]] || { echo "ERROR: set CONFIRM_KUBEADM_INIT=YES after reviewing this script." >&2; exit 1; }

# Refuse to initialize a node that already has kubeadm state.
[[ ! -e /etc/kubernetes/admin.conf ]] || { echo "ERROR: /etc/kubernetes/admin.conf exists; this node looks already initialized." >&2; exit 1; }

# Detect the interface that actually owns master-1's expected IPv4 address.
NODE_IFACE="$(ip -o -4 addr show scope global | awk -v ip="${EXPECTED_IP}" '$4 ~ ("^" ip "/") {print $2; exit}')"

# Refuse to continue if the expected master-1 IP is not present.
[[ -n "${NODE_IFACE}" ]] || { echo "ERROR: ${EXPECTED_IP} is not configured on this node." >&2; exit 1; }

# Verify the hostname also matches the intended control-plane node.
[[ "$(hostname -s)" == "${EXPECTED_HOST}" ]] || { echo "ERROR: expected hostname ${EXPECTED_HOST}, found $(hostname -s)." >&2; exit 1; }

# Refuse unexpected VMware interface names instead of silently using the wrong NIC.
[[ "${NODE_IFACE}" == "ens33" || "${NODE_IFACE}" == "ens160" ]] || { echo "ERROR: detected interface ${NODE_IFACE}; expected ens33 or ens160." >&2; exit 1; }

# Verify both required configuration files are beside this script.
[[ -s "${CONFIG_SRC}" && -s "${AUDIT_SRC}" ]] || { echo "ERROR: kubeadm-init.yaml or audit-policy.yaml is missing." >&2; exit 1; }

# Verify kubeadm is exactly the requested Kubernetes version.
[[ "$(kubeadm version -o short)" == "${K8S_VERSION}" ]] || { echo "ERROR: kubeadm version is $(kubeadm version -o short), expected ${K8S_VERSION}." >&2; exit 1; }

# Verify kubelet is exactly the requested Kubernetes version.
[[ "$(kubelet --version | awk '{print $2}')" == "${K8S_VERSION}" ]] || { echo "ERROR: kubelet version mismatch." >&2; exit 1; }

# Verify containerd is running before kubeadm touches the node.
systemctl is-active --quiet containerd || { echo "ERROR: containerd is not running." >&2; exit 1; }

# Verify the stable API DNS name resolves to the HAProxy box.
getent ahostsv4 "${API_DNS}" | awk '{print $1}' | grep -Fxq "${API_IP}" || { echo "ERROR: ${API_DNS} does not resolve to ${API_IP}." >&2; exit 1; }

# Show the detected interface so the operator can verify the path being used.
echo "Detected node interface: ${NODE_IFACE}"

# Create /etc/kubernetes before installing the audit policy referenced by the static pod.
install -d -m 0755 /etc/kubernetes

# Create the audit-log directory before the static kube-apiserver pod starts.
install -d -m 0750 /var/log/kubernetes/audit

# Install the audit policy at the host path referenced by kubeadm.
install -m 0640 "${AUDIT_SRC}" "${AUDIT_DST}"

# Keep a root-owned copy of the exact kubeadm configuration used for bootstrap.
install -m 0600 "${CONFIG_SRC}" "${CONFIG_DST}"

# Validate the kubeadm v1beta4 document before changing cluster state.
kubeadm config validate --config "${CONFIG_DST}"

# Initialize master-1, skip kube-proxy via config, and upload shared control-plane certificates.
kubeadm init --config "${CONFIG_DST}" --upload-certs | tee /root/kubeadm-init.log

# Create root's kubectl configuration directory.
install -d -m 0700 /root/.kube

# Install admin.conf for root kubectl access.
install -m 0600 /etc/kubernetes/admin.conf /root/.kube/config

# If invoked through sudo, also configure kubectl for the original non-root user.
if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
  USER_HOME="$(getent passwd "${SUDO_USER}" | cut -d: -f6)"
  USER_GROUP="$(id -gn "${SUDO_USER}")"
  # Create the invoking user's kubeconfig directory.
  install -d -m 0700 -o "${SUDO_USER}" -g "${USER_GROUP}" "${USER_HOME}/.kube"
  # Install admin.conf for the invoking user.
  install -m 0600 -o "${SUDO_USER}" -g "${USER_GROUP}" /etc/kubernetes/admin.conf "${USER_HOME}/.kube/config"
fi

# Verify the API server is answering through the configured kubeconfig.
kubectl --kubeconfig=/etc/kubernetes/admin.conf get --raw='/readyz?verbose'

# Show the bootstrap control-plane pods; CoreDNS may still be Pending until Cilium is installed.
kubectl --kubeconfig=/etc/kubernetes/admin.conf -n kube-system get pods -o wide

# Show the node state; NotReady is expected before the CNI is installed.
kubectl --kubeconfig=/etc/kubernetes/admin.conf get nodes -o wide

# Create a 24-hour bootstrap token and render the standard join command.
JOIN_CMD="$(kubeadm token create --ttl 24h --print-join-command)"

# Re-upload shared control-plane certificates and capture a fresh two-hour decryption key.
CERT_KEY="$(kubeadm init phase upload-certs --upload-certs 2>/dev/null | tail -n1)"

# Extract the token from kubeadm's generated join command.
TOKEN="$(awk '{for(i=1;i<=NF;i++) if($i=="--token") print $(i+1)}' <<<"${JOIN_CMD}")"

# Extract the CA pin from kubeadm's generated join command.
CA_HASH="$(awk '{for(i=1;i<=NF;i++) if($i=="--discovery-token-ca-cert-hash") print $(i+1)}' <<<"${JOIN_CMD}")"

# Refuse to write an incomplete join secret file.
[[ -n "${TOKEN}" && -n "${CA_HASH}" && "${CERT_KEY}" =~ ^[0-9a-f]{64}$ ]] || { echo "ERROR: failed to parse join credentials." >&2; exit 1; }

# Write control-plane and worker join credentials with root-only permissions.
umask 077
cat > /root/kubeadm-join.env <<JOINENV
APISERVER_ENDPOINT='${API_DNS}:${API_PORT}'
TOKEN='${TOKEN}'
CA_HASH='${CA_HASH}'
CERT_KEY='${CERT_KEY}'
JOINENV

# Lock down the join credential file.
chmod 0600 /root/kubeadm-join.env

# Print the next required action without exposing the secret values.
echo "Bootstrap complete. Copy /root/kubeadm-join.env securely to joining nodes; CERT_KEY is usable for about 2 hours."
