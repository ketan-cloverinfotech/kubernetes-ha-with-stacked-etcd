#!/usr/bin/env bash
set -Eeuo pipefail
trap 'echo "ERROR: line $LINENO: command failed: $BASH_COMMAND" >&2' ERR

EXPECTED_IP="192.168.244.135"
EXPECTED_HOST="master-1"
API_IP="192.168.244.52"
API_PORT="6443"
POD_CIDR="10.244.0.0/16"
CILIUM_VERSION="1.20.0"
GATEWAY_API_VERSION="v1.6.1"
KUBECONFIG="/etc/kubernetes/admin.conf"

# Refuse to run without root privileges.
[[ ${EUID} -eq 0 ]] || { echo "ERROR: run as root." >&2; exit 1; }

# Require an explicit opt-in because this installs the cluster CNI and datapath.
[[ "${CONFIRM_CILIUM_INSTALL:-}" == "YES" ]] || { echo "ERROR: set CONFIRM_CILIUM_INSTALL=YES after reviewing this script." >&2; exit 1; }

# Detect the interface that owns master-1's expected IPv4 address.
NODE_IFACE="$(ip -o -4 addr show scope global | awk -v ip="${EXPECTED_IP}" '$4 ~ ("^" ip "/") {print $2; exit}')"

# Refuse to continue on the wrong node.
[[ -n "${NODE_IFACE}" && "$(hostname -s)" == "${EXPECTED_HOST}" ]] || { echo "ERROR: this script must run on master-1 (${EXPECTED_IP})." >&2; exit 1; }

# Refuse unexpected VMware interface names rather than hardcoding one.
[[ "${NODE_IFACE}" == "ens33" || "${NODE_IFACE}" == "ens160" ]] || { echo "ERROR: detected interface ${NODE_IFACE}; expected ens33 or ens160." >&2; exit 1; }

# Verify kubectl is available and the admin kubeconfig exists.
command -v kubectl >/dev/null && [[ -s "${KUBECONFIG}" ]] || { echo "ERROR: kubectl/admin.conf is missing." >&2; exit 1; }

# Verify Helm is already installed instead of silently fetching an unpinned binary.
command -v helm >/dev/null || { echo "ERROR: Helm is not installed. Install a supported Helm 3 release first." >&2; exit 1; }

# Refuse to install Cilium kube-proxy replacement if kube-proxy already exists.
if kubectl --kubeconfig="${KUBECONFIG}" -n kube-system get daemonset kube-proxy >/dev/null 2>&1; then
  echo "ERROR: kube-proxy DaemonSet exists; remove the conflict before continuing." >&2
  exit 1
fi

# Verify the Kubernetes API is healthy before installing CRDs or Cilium.
kubectl --kubeconfig="${KUBECONFIG}" get --raw='/readyz'

# Verify curl exists before pre-downloading every required Gateway API CRD.
command -v curl >/dev/null || { echo "ERROR: curl is required to preflight Gateway API downloads." >&2; exit 1; }

# Create a temporary directory so all required CRDs are downloaded before the first cluster mutation.
CRD_DIR="$(mktemp -d)"

# Remove the temporary CRD directory when this script exits.
trap 'rm -rf "${CRD_DIR}"' EXIT

# Build the exact list of Gateway API v1.6.1 standard CRDs required by Cilium 1.20.
GATEWAY_CRDS=(
  gatewayclasses
  gateways
  httproutes
  referencegrants
  grpcroutes
  backendtlspolicies
  tlsroutes
)

# Download every required CRD first so a network failure cannot leave a half-installed CRD set.
for crd in "${GATEWAY_CRDS[@]}"; do
  curl -fsSL --retry 3 --retry-all-errors \
    -o "${CRD_DIR}/gateway.networking.k8s.io_${crd}.yaml" \
    "https://raw.githubusercontent.com/kubernetes-sigs/gateway-api/${GATEWAY_API_VERSION}/config/crd/standard/gateway.networking.k8s.io_${crd}.yaml"
done

# Add the official Cilium Helm repository.
helm repo add cilium https://helm.cilium.io/ --force-update

# Refresh Helm repository metadata before validating the pinned chart version.
helm repo update cilium

# Verify the exact Cilium chart is downloadable before mutating the cluster.
helm show chart cilium/cilium --version "${CILIUM_VERSION}" >/dev/null

# Apply the complete pre-downloaded Gateway API CRD set using server-side apply.
for crd in "${GATEWAY_CRDS[@]}"; do
  kubectl --kubeconfig="${KUBECONFIG}" apply --server-side -f "${CRD_DIR}/gateway.networking.k8s.io_${crd}.yaml"
done

# Install Cilium with one operator replica during bootstrap because only master-1 is schedulable right now; the add-ons script raises it to two after all nodes join.
helm upgrade --install cilium cilium/cilium \
  --version "${CILIUM_VERSION}" \
  --namespace kube-system \
  --kubeconfig "${KUBECONFIG}" \
  --set ipam.mode=kubernetes \
  --set k8s.requireIPv4PodCIDR=true \
  --set routingMode=native \
  --set ipv4NativeRoutingCIDR="${POD_CIDR}" \
  --set autoDirectNodeRoutes=true \
  --set bpf.masquerade=true \
  --set ipv6.enabled=false \
  --set kubeProxyReplacement=true \
  --set k8sServiceHost="${API_IP}" \
  --set k8sServicePort="${API_PORT}" \
  --set l2announcements.enabled=true \
  --set k8sClientRateLimit.qps=20 \
  --set k8sClientRateLimit.burst=40 \
  --set gatewayAPI.enabled=true \
  --set l7Proxy=true \
  --set envoy.enabled=true \
  --set operator.replicas=1 \
  --atomic \
  --timeout 10m

# Wait for the Cilium agent on master-1 to become available.
kubectl --kubeconfig="${KUBECONFIG}" -n kube-system rollout status daemonset/cilium --timeout=5m

# Wait for the standalone Cilium Envoy DaemonSet used by Gateway API.
kubectl --kubeconfig="${KUBECONFIG}" -n kube-system rollout status daemonset/cilium-envoy --timeout=5m

# Wait until master-1 becomes Ready now that networking exists.
kubectl --kubeconfig="${KUBECONFIG}" wait --for=condition=Ready node/master-1 --timeout=5m

# Show Cilium's kube-proxy replacement state from the running agent.
kubectl --kubeconfig="${KUBECONFIG}" -n kube-system exec daemonset/cilium -- cilium-dbg status --verbose

# Show the node and pod placement after the CNI is active.
kubectl --kubeconfig="${KUBECONFIG}" get nodes -o wide

# Print the auto-detected interface for operator verification; Cilium itself is left on per-node auto-detection.
echo "master-1 interface detected as ${NODE_IFACE}; Cilium devices were not hardcoded."
