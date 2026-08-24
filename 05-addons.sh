#!/usr/bin/env bash
set -Eeuo pipefail
trap 'echo "ERROR: line $LINENO: command failed: $BASH_COMMAND" >&2' ERR

EXPECTED_IP="192.168.244.135"
KUBECONFIG="/etc/kubernetes/admin.conf"
METRICS_VERSION="v0.9.0"
LOCAL_PATH_VERSION="v0.0.36"
CILIUM_VERSION="1.20.0"
EXPECTED_NODES=(master-1 master-2 master-3 node-1 node-2)

# Refuse to run without root privileges.
[[ ${EUID} -eq 0 ]] || { echo "ERROR: run as root." >&2; exit 1; }

# Require an explicit opt-in because this creates cluster-wide add-ons and security policy.
[[ "${CONFIRM_ADDONS_INSTALL:-}" == "YES" ]] || { echo "ERROR: set CONFIRM_ADDONS_INSTALL=YES after reviewing this script." >&2; exit 1; }

# Detect the master-1 interface at runtime and refuse to run on any other node.
NODE_IFACE="$(ip -o -4 addr show scope global | awk -v ip="${EXPECTED_IP}" '$4 ~ ("^" ip "/") {print $2; exit}')"

# Refuse to continue unless master-1 owns the expected IP and hostname.
[[ -n "${NODE_IFACE}" && "$(hostname -s)" == "master-1" ]] || { echo "ERROR: run this script on master-1." >&2; exit 1; }

# Verify curl exists because pinned add-on manifests are downloaded and validated before any add-on mutation.
command -v curl >/dev/null || { echo "ERROR: curl is required to preflight add-on downloads." >&2; exit 1; }

# Download Metrics Server first so a GitHub/network failure happens before we change Cilium or add-on state.
METRICS_MANIFEST="$(mktemp)"
curl -fsSL --retry 3 --retry-all-errors -o "${METRICS_MANIFEST}" "https://github.com/kubernetes-sigs/metrics-server/releases/download/${METRICS_VERSION}/components.yaml"

# Download Local Path Provisioner first for the same fail-before-mutation behavior.
LOCAL_PATH_MANIFEST="$(mktemp)"
curl -fsSL --retry 3 --retry-all-errors -o "${LOCAL_PATH_MANIFEST}" "https://raw.githubusercontent.com/rancher/local-path-provisioner/${LOCAL_PATH_VERSION}/deploy/local-path-storage.yaml"

# Remove downloaded manifests when the script exits.
trap 'rm -f "${METRICS_MANIFEST}" "${LOCAL_PATH_MANIFEST}"' EXIT

# Verify all five expected nodes have joined before applying HA-oriented add-ons.
for node in "${EXPECTED_NODES[@]}"; do
  kubectl --kubeconfig="${KUBECONFIG}" get node "${node}" >/dev/null || { echo "ERROR: node ${node} has not joined." >&2; exit 1; }
done

# Wait for all five nodes to report Ready before proceeding.
kubectl --kubeconfig="${KUBECONFIG}" wait --for=condition=Ready node --all --timeout=7m

# Verify Helm exists before making the planned Cilium HA operator change.
command -v helm >/dev/null || { echo "ERROR: Helm is required to raise Cilium operator replicas." >&2; exit 1; }

# Raise Cilium operator from the one-replica bootstrap state to two replicas now that multiple nodes can satisfy its required anti-affinity.
helm upgrade cilium cilium/cilium \
  --version "${CILIUM_VERSION}" \
  --namespace kube-system \
  --kubeconfig "${KUBECONFIG}" \
  --reuse-values \
  --set operator.replicas=2 \
  --atomic \
  --timeout 5m

# Wait for both HA Cilium operator replicas to become available.
kubectl --kubeconfig="${KUBECONFIG}" -n kube-system rollout status deployment/cilium-operator --timeout=5m

# Show pending kubelet serving CSRs so the operator can see what will be validated.
kubectl --kubeconfig="${KUBECONFIG}" get csr

# Validate and approve only kubelet-serving CSRs whose requester and SANs match an existing node.
python3 - "${KUBECONFIG}" <<'PY'
import base64, json, subprocess, sys, tempfile, os, ipaddress
kubeconfig = sys.argv[1]

def kubectl_json(*args):
    out = subprocess.check_output(["kubectl", "--kubeconfig", kubeconfig, *args, "-o", "json"], text=True)
    return json.loads(out)

nodes = kubectl_json("get", "nodes")["items"]
node_info = {}
for n in nodes:
    name = n["metadata"]["name"]
    ips = {a["address"] for a in n.get("status", {}).get("addresses", []) if a.get("type") in {"InternalIP", "ExternalIP"}}
    dns = {a["address"] for a in n.get("status", {}).get("addresses", []) if a.get("type") in {"Hostname", "InternalDNS", "ExternalDNS"}}
    dns.add(name)
    node_info[name] = (ips, dns)

csrs = kubectl_json("get", "csr")["items"]
approved = []
for csr in csrs:
    spec = csr.get("spec", {})
    name = csr["metadata"]["name"]
    if spec.get("signerName") != "kubernetes.io/kubelet-serving":
        continue
    conditions = {c.get("type") for c in csr.get("status", {}).get("conditions", [])}
    if "Approved" in conditions or "Denied" in conditions:
        continue
    username = spec.get("username", "")
    if not username.startswith("system:node:"):
        raise SystemExit(f"REFUSE {name}: unexpected requester {username}")
    node = username.split("system:node:", 1)[1]
    if node not in node_info:
        raise SystemExit(f"REFUSE {name}: requester node {node} does not exist")
    groups = set(spec.get("groups", []))
    if "system:nodes" not in groups:
        raise SystemExit(f"REFUSE {name}: requester is not in system:nodes")
    usages = set(spec.get("usages", []))
    if "server auth" not in usages or not usages.issubset({"server auth", "digital signature", "key encipherment"}):
        raise SystemExit(f"REFUSE {name}: unexpected usages {sorted(usages)}")
    req = base64.b64decode(spec["request"])
    with tempfile.NamedTemporaryFile(delete=False) as f:
        f.write(req)
        path = f.name
    try:
        text = subprocess.check_output(["openssl", "req", "-in", path, "-noout", "-text"], text=True)
    finally:
        os.unlink(path)
    requested_ips, requested_dns = set(), set()
    for line in text.splitlines():
        line = line.strip()
        if not line.startswith("DNS:") and "IP Address:" not in line:
            continue
        for part in [p.strip() for p in line.split(",")]:
            if part.startswith("DNS:"):
                requested_dns.add(part[4:])
            elif "IP Address:" in part:
                requested_ips.add(part.split("IP Address:", 1)[1])
    allowed_ips, allowed_dns = node_info[node]
    if not requested_ips.issubset(allowed_ips) or not requested_dns.issubset(allowed_dns):
        raise SystemExit(f"REFUSE {name}: SAN mismatch; requested IPs={requested_ips}, DNS={requested_dns}, allowed IPs={allowed_ips}, DNS={allowed_dns}")
    subprocess.check_call(["kubectl", "--kubeconfig", kubeconfig, "certificate", "approve", name])
    approved.append(name)
print(f"Approved {len(approved)} kubelet-serving CSR(s): {', '.join(approved) if approved else 'none'}")
PY

# Install the pinned Metrics Server release from its official manifest.
kubectl --kubeconfig="${KUBECONFIG}" apply -f "${METRICS_MANIFEST}"

# Build a version-tolerant JSON patch that replaces the existing preferred-address flag instead of duplicating it.
METRICS_PATCH="$(kubectl --kubeconfig="${KUBECONFIG}" -n kube-system get deployment metrics-server -o json | python3 -c '
import json, sys
d=json.load(sys.stdin)
args=d["spec"]["template"]["spec"]["containers"][0].get("args", [])
ops=[]
prefix="--kubelet-preferred-address-types="
preferred="--kubelet-preferred-address-types=InternalIP,Hostname"
ca="--kubelet-certificate-authority=/var/run/secrets/kubernetes.io/serviceaccount/ca.crt"
idx=next((i for i,a in enumerate(args) if a.startswith(prefix)), None)
if idx is None:
    ops.append({"op":"add","path":"/spec/template/spec/containers/0/args/-","value":preferred})
else:
    ops.append({"op":"replace","path":f"/spec/template/spec/containers/0/args/{idx}","value":preferred})
if ca not in args:
    ops.append({"op":"add","path":"/spec/template/spec/containers/0/args/-","value":ca})
print(json.dumps(ops))
')"

# Configure Metrics Server to verify kubelet serving certificates and prefer InternalIP/Hostname.
kubectl --kubeconfig="${KUBECONFIG}" -n kube-system patch deployment metrics-server --type='json' -p="${METRICS_PATCH}"

# Scale Metrics Server to two replicas for API availability.
kubectl --kubeconfig="${KUBECONFIG}" -n kube-system scale deployment metrics-server --replicas=2

# Spread Metrics Server replicas across nodes when capacity allows.
kubectl --kubeconfig="${KUBECONFIG}" -n kube-system patch deployment metrics-server --type='merge' -p='{"spec":{"template":{"spec":{"topologySpreadConstraints":[{"maxSkew":1,"topologyKey":"kubernetes.io/hostname","whenUnsatisfiable":"ScheduleAnyway","labelSelector":{"matchLabels":{"k8s-app":"metrics-server"}}}]}}}}'

# Wait for the Metrics Server deployment to become available.
kubectl --kubeconfig="${KUBECONFIG}" -n kube-system rollout status deployment/metrics-server --timeout=5m

# Install the pinned Local Path Provisioner release.
kubectl --kubeconfig="${KUBECONFIG}" apply -f "${LOCAL_PATH_MANIFEST}"

# Wait for Local Path Provisioner to become available.
kubectl --kubeconfig="${KUBECONFIG}" -n local-path-storage rollout status deployment/local-path-provisioner --timeout=5m

# Make local-path the default StorageClass for this POC.
kubectl --kubeconfig="${KUBECONFIG}" annotate storageclass local-path storageclass.kubernetes.io/is-default-class=true --overwrite

# Create Cilium LB IPAM, L2 advertisement, security baseline, quota, limits, and a Gateway.
kubectl --kubeconfig="${KUBECONFIG}" apply -f - <<'YAML'
apiVersion: cilium.io/v2
kind: CiliumLoadBalancerIPPool
metadata:
  name: vmware-lb-pool
spec:
  blocks:
    - start: "192.168.244.110"
      stop: "192.168.244.120"
---
apiVersion: cilium.io/v2alpha1
kind: CiliumL2AnnouncementPolicy
metadata:
  name: vmware-l2-policy
spec:
  loadBalancerIPs: true
  externalIPs: false
---
apiVersion: v1
kind: Namespace
metadata:
  name: apps
  labels:
    pod-security.kubernetes.io/enforce: restricted
    pod-security.kubernetes.io/enforce-version: v1.35
    pod-security.kubernetes.io/audit: restricted
    pod-security.kubernetes.io/audit-version: v1.35
    pod-security.kubernetes.io/warn: restricted
    pod-security.kubernetes.io/warn-version: v1.35
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: default-deny
  namespace: apps
spec:
  podSelector: {}
  policyTypes: [Ingress, Egress]
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-dns-egress
  namespace: apps
spec:
  podSelector: {}
  policyTypes: [Egress]
  egress:
    - to:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: kube-system
          podSelector:
            matchLabels:
              k8s-app: kube-dns
      ports:
        - protocol: UDP
          port: 53
        - protocol: TCP
          port: 53
---
apiVersion: v1
kind: LimitRange
metadata:
  name: defaults
  namespace: apps
spec:
  limits:
    - type: Container
      defaultRequest:
        cpu: 100m
        memory: 128Mi
      default:
        cpu: 500m
        memory: 512Mi
---
apiVersion: v1
kind: ResourceQuota
metadata:
  name: namespace-quota
  namespace: apps
spec:
  hard:
    requests.cpu: "1500m"
    requests.memory: 2Gi
    limits.cpu: "3"
    limits.memory: 3Gi
    pods: "20"
    persistentvolumeclaims: "10"
---
apiVersion: v1
kind: Namespace
metadata:
  name: edge
---
apiVersion: gateway.networking.k8s.io/v1
kind: Gateway
metadata:
  name: public-gateway
  namespace: edge
spec:
  gatewayClassName: cilium
  listeners:
    - name: http
      protocol: HTTP
      port: 80
      allowedRoutes:
        namespaces:
          from: All
YAML

# Spread the two CoreDNS replicas across hostnames while allowing rescheduling during a node outage.
kubectl --kubeconfig="${KUBECONFIG}" -n kube-system patch deployment coredns --type='merge' -p='{"spec":{"replicas":2,"template":{"spec":{"topologySpreadConstraints":[{"maxSkew":1,"topologyKey":"kubernetes.io/hostname","whenUnsatisfiable":"ScheduleAnyway","labelSelector":{"matchLabels":{"k8s-app":"kube-dns"}}}]}}}}'

# Wait for CoreDNS to finish rolling out after the spread change.
kubectl --kubeconfig="${KUBECONFIG}" -n kube-system rollout status deployment/coredns --timeout=5m

# Verify the Cilium LB pool is healthy and not conflicting.
kubectl --kubeconfig="${KUBECONFIG}" get ciliumloadbalancerippools -o wide

# Verify the L2 announcement policy exists.
kubectl --kubeconfig="${KUBECONFIG}" get ciliuml2announcementpolicies

# Verify the Cilium Gateway has been programmed and received a LoadBalancer IP.
kubectl --kubeconfig="${KUBECONFIG}" -n edge get gateway,service -o wide

# Verify resource metrics after kubelet serving certificates and Metrics Server are ready.
kubectl --kubeconfig="${KUBECONFIG}" top nodes

# Print the detected interface for operator verification.
echo "Add-ons complete; master-1 interface detected as ${NODE_IFACE}."
