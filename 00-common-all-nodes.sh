#!/usr/bin/env bash
set -Eeuo pipefail

trap 'echo "ERROR: line $LINENO: $BASH_COMMAND" >&2' ERR

# -----------------------------
# Versions
# -----------------------------

K8S_VERSION="1.35.6"
K8S_MINOR="v1.35"
CRI_TOOLS_PKG_VERSION="1.35.0-1.1"

CONTAINERD_VERSION="2.1.9"
RUNC_VERSION="1.5.1"
CNI_VERSION="1.9.1"

CRI_SOCKET="unix:///run/containerd/containerd.sock"

API_DNS="k8s-api.lab.local"
API_IP="192.168.244.52"

# Published SHA256 for runc 1.5.1 amd64.
RUNC_AMD64_SHA256="177df879d50c913eb205e898d5c1c05a18f574053c0ce5524c471208eaf06f6f"


# -----------------------------
# Allowed Kubernetes nodes
# -----------------------------

declare -A NODE_BY_IP=(
    ["192.168.244.135"]="master-1"
    ["192.168.244.136"]="master-2"
    ["192.168.244.51"]="master-3"
    ["192.168.244.140"]="node-1"
    ["192.168.244.139"]="node-2"
)


# -----------------------------
# Basic safety checks
# -----------------------------

# Refuse to run unless we are root.
[[ "$EUID" -eq 0 ]] || {
    echo "ERROR: Run this script as root."
    exit 1
}

# Require explicit approval because this changes host-level configuration.
[[ "${CONFIRM_COMMON_SETUP:-}" == "YES" ]] || {
    echo "ERROR: Run with:"
    echo "CONFIRM_COMMON_SETUP=YES ./00-common-all-nodes.sh"
    exit 1
}

# Refuse a node which already appears joined to Kubernetes.
[[ ! -f /etc/kubernetes/kubelet.conf ]] || {
    echo "ERROR: /etc/kubernetes/kubelet.conf already exists."
    echo "This node appears to be joined already."
    exit 1
}

# Read Ubuntu release information.
source /etc/os-release

# Require Ubuntu.
[[ "$ID" == "ubuntu" ]] || {
    echo "ERROR: Expected Ubuntu."
    echo "Found: ${PRETTY_NAME:-unknown}"
    exit 1
}

# Accept the Ubuntu LTS releases used by this lab.
case "$VERSION_ID" in
    "24.04"|"26.04")
        echo "Ubuntu version supported by this lab script: ${VERSION_ID}"
        ;;
    *)
        echo "ERROR: Unsupported Ubuntu version: ${VERSION_ID}"
        echo "Supported by this script: 24.04, 26.04"
        exit 1
        ;;
esac

# Refuse a non-amd64 VM because this lab uses amd64 binaries.
[[ "$(dpkg --print-architecture)" == "amd64" ]] || {
    echo "ERROR: Expected amd64 architecture."
    exit 1
}


# -----------------------------
# Detect this node from its IP
# -----------------------------

NODE_IP=""
EXPECTED_HOST=""

# Find which approved Kubernetes IP belongs to this server.
for ipaddr in "${!NODE_BY_IP[@]}"; do
    if ip -o -4 addr show scope global \
        | awk '{print $4}' \
        | grep -Eq "^${ipaddr//./\\.}/"; then

        NODE_IP="$ipaddr"
        EXPECTED_HOST="${NODE_BY_IP[$ipaddr]}"
        break
    fi
done

# Refuse hosts outside the approved five-node inventory.
[[ -n "$NODE_IP" ]] || {
    echo "ERROR: This machine does not have one of the approved Kubernetes IPs."
    exit 1
}

# Detect the interface owning this node's Kubernetes IP.
NODE_IFACE="$(
    ip -o -4 addr show scope global \
    | awk -v ip="$NODE_IP" '$4 ~ ("^" ip "/") {print $2; exit}'
)"

# Refuse unexpected VMware interface names.
[[ "$NODE_IFACE" == "ens33" || "$NODE_IFACE" == "ens160" ]] || {
    echo "ERROR: Detected interface: $NODE_IFACE"
    echo "Expected ens33 or ens160."
    exit 1
}

# Verify a default route exists.
ip route show default | grep -q '^default ' || {
    echo "ERROR: No default route found."
    exit 1
}

# Verify this lab is still using the VMware NAT gateway.
ip route show default | grep -q 'via 192\.168\.244\.2' || {
    echo "ERROR: Default gateway is not 192.168.244.2."
    ip route
    exit 1
}

# Check that outbound TCP/443 is reachable before downloading anything.
timeout 8 bash -c 'exec 3<>/dev/tcp/pkgs.k8s.io/443' || {
    echo "ERROR: Cannot reach pkgs.k8s.io:443."
    echo "Fix VMware VMnet8/NAT/internet first."
    exit 1
}

# Print detected identity.
echo
echo "=========================================="
echo " Node       : $EXPECTED_HOST"
echo " IP         : $NODE_IP"
echo " Interface  : $NODE_IFACE"
echo " Gateway    : 192.168.244.2"
echo "=========================================="
echo


# -----------------------------
# Backup timestamp
# -----------------------------

# Create one timestamp for all backups made by this run.
BACKUP_TS="$(date +%Y%m%d-%H%M%S)"


# -----------------------------
# Hostname
# -----------------------------

# Set the hostname according to the node IP.
hostnamectl set-hostname "$EXPECTED_HOST"

# Verify the hostname was applied.
[[ "$(hostname -s)" == "$EXPECTED_HOST" ]] || {
    echo "ERROR: Hostname setup failed."
    exit 1
}


# -----------------------------
# /etc/hosts
# -----------------------------

# Back up the current hosts file.
cp -a /etc/hosts "/etc/hosts.pre-k8s-${BACKUP_TS}"

# Remove an older managed Kubernetes lab section if present.
sed -i \
    '/^# BEGIN K8S-HA-LAB$/,/^# END K8S-HA-LAB$/d' \
    /etc/hosts

# Add the complete Kubernetes lab mapping.
cat >> /etc/hosts <<'EOF'
# BEGIN K8S-HA-LAB
192.168.244.135 master-1
192.168.244.136 master-2
192.168.244.51  master-3
192.168.244.140 node-1
192.168.244.139 node-2
192.168.244.52  k8s-api.lab.local
# END K8S-HA-LAB
EOF

# Verify the API name resolves to HAProxy.
getent hosts k8s-api.lab.local


# -----------------------------
# Base packages
# -----------------------------

# Refresh Ubuntu package metadata.
apt-get update

# Install packages needed by Kubernetes and the runtime.
DEBIAN_FRONTEND=noninteractive apt-get install -y \
    ca-certificates \
    curl \
    gpg \
    apt-transport-https \
    chrony \
    conntrack \
    socat \
    ethtool \
    ipset \
    iptables \
    jq \
    openssl \
    python3 \
    tar \
    gzip


# -----------------------------
# Time synchronization
# -----------------------------

# Enable Chrony.
systemctl enable --now chrony

# Disable VMware guest time synchronization when VMware Tools provides the command.
if command -v vmware-toolbox-cmd >/dev/null 2>&1; then
    vmware-toolbox-cmd timesync disable || \
        echo "WARN: Verify VMware Tools timesync manually."
fi

# Show Chrony tracking status.
chronyc tracking || true


# -----------------------------
# Swap
# -----------------------------

# Back up fstab before changing persistent swap configuration.
cp -a /etc/fstab "/etc/fstab.pre-k8s-${BACKUP_TS}"

# Disable active swap immediately.
swapoff -a

# Comment normal fstab swap entries.
awk '
BEGIN {
    OFS="\t"
}

/^[[:space:]]*#/ {
    print
    next
}

NF >= 3 && $3 == "swap" {
    print "# k8s-disabled-swap " $0
    next
}

{
    print
}
' /etc/fstab > /etc/fstab.k8s.tmp

# Replace fstab with the swap-disabled version.
install -m 0644 /etc/fstab.k8s.tmp /etc/fstab

# Remove the temporary file.
rm -f /etc/fstab.k8s.tmp

# Verify swap is now zero.
swapon --show


# -----------------------------
# Kernel modules
# -----------------------------

# Persist required kernel modules.
cat > /etc/modules-load.d/k8s.conf <<'EOF'
overlay
br_netfilter
EOF

# Load overlay immediately.
modprobe overlay

# Load bridge netfilter immediately.
modprobe br_netfilter

# Verify both modules are loaded.
lsmod | grep -E 'overlay|br_netfilter'


# -----------------------------
# Kernel/sysctl configuration
# -----------------------------

# Persist Kubernetes/Cilium networking and inotify settings.
cat > /etc/sysctl.d/99-kubernetes.conf <<'EOF'
net.bridge.bridge-nf-call-iptables = 1
net.bridge.bridge-nf-call-ip6tables = 1

net.ipv4.ip_forward = 1

net.ipv4.conf.all.rp_filter = 0
net.ipv4.conf.default.rp_filter = 0

fs.inotify.max_user_instances = 8192
fs.inotify.max_user_watches = 1048576
EOF

# Apply all persisted sysctl settings.
sysctl --system

# Verify forwarding.
sysctl net.ipv4.ip_forward

# Verify reverse-path filtering.
sysctl net.ipv4.conf.all.rp_filter


# -----------------------------
# Firewall
# -----------------------------

# Disable UFW because this lab design explicitly uses UFW disabled.
if command -v ufw >/dev/null 2>&1; then
    ufw --force disable
fi


# -----------------------------
# Temporary download directory
# -----------------------------

# Create a temporary directory for verified binaries.
WORKDIR="$(mktemp -d /tmp/k8s-common.XXXXXX)"

# Remove the temporary directory when the script exits.
cleanup() {
    rm -rf "$WORKDIR"
}

# Register the cleanup function.
trap cleanup EXIT


# ============================================================
# containerd 2.1.9
# ============================================================

# Download containerd 2.1.9.
curl -fL \
    --retry 3 \
    --retry-all-errors \
    -o "${WORKDIR}/containerd-${CONTAINERD_VERSION}-linux-amd64.tar.gz" \
    "https://github.com/containerd/containerd/releases/download/v${CONTAINERD_VERSION}/containerd-${CONTAINERD_VERSION}-linux-amd64.tar.gz"

# Download the official containerd SHA256 file.
curl -fL \
    --retry 3 \
    --retry-all-errors \
    -o "${WORKDIR}/containerd-${CONTAINERD_VERSION}-linux-amd64.tar.gz.sha256sum" \
    "https://github.com/containerd/containerd/releases/download/v${CONTAINERD_VERSION}/containerd-${CONTAINERD_VERSION}-linux-amd64.tar.gz.sha256sum"

# Verify the containerd archive.
(
    cd "$WORKDIR"
    sha256sum -c \
        "containerd-${CONTAINERD_VERSION}-linux-amd64.tar.gz.sha256sum"
)

# Stop an existing containerd service before replacing binaries.
systemctl stop containerd 2>/dev/null || true

# Extract containerd under /usr/local.
tar \
    -C /usr/local \
    -xzf "${WORKDIR}/containerd-${CONTAINERD_VERSION}-linux-amd64.tar.gz"


# ============================================================
# runc 1.5.1
# ============================================================

# Download runc 1.5.1.
curl -fL \
    --retry 3 \
    --retry-all-errors \
    -o "${WORKDIR}/runc.amd64" \
    "https://github.com/opencontainers/runc/releases/download/v${RUNC_VERSION}/runc.amd64"

# Verify the published runc SHA256.
echo "${RUNC_AMD64_SHA256}  ${WORKDIR}/runc.amd64" \
    | sha256sum -c -

# Install runc.
install \
    -m 0755 \
    "${WORKDIR}/runc.amd64" \
    /usr/local/sbin/runc


# ============================================================
# containerd systemd service
# ============================================================

# Create the containerd service.
cat > /etc/systemd/system/containerd.service <<'EOF'
[Unit]
Description=containerd container runtime
Documentation=https://containerd.io
After=network.target dbus.service

[Service]
ExecStartPre=-/sbin/modprobe overlay
ExecStart=/usr/local/bin/containerd

Type=notify
Delegate=yes
KillMode=process

Restart=always
RestartSec=5

LimitNPROC=infinity
LimitCORE=infinity
LimitNOFILE=infinity
TasksMax=infinity
OOMScoreAdjust=-999

[Install]
WantedBy=multi-user.target
EOF


# -----------------------------
# containerd config v3
# -----------------------------

# Create containerd configuration directory.
install -d -m 0755 /etc/containerd

# Back up an existing config if one is present.
if [[ -f /etc/containerd/config.toml ]]; then
    cp -a \
        /etc/containerd/config.toml \
        "/etc/containerd/config.toml.pre-k8s-${BACKUP_TS}"
fi

# Generate containerd 2.x native configuration.
containerd config default > /etc/containerd/config.toml

# Modify the v3 CRI runc configuration safely.
python3 - /etc/containerd/config.toml <<'PY'
from pathlib import Path
import re
import sys

path = Path(sys.argv[1])
text = path.read_text()

if not re.search(r'^version\s*=\s*3\s*$', text, re.MULTILINE):
    raise SystemExit("ERROR: containerd config is not version 3")

section = (
    "[plugins.'io.containerd.cri.v1.runtime'."
    "containerd.runtimes.runc.options]"
)

start = text.find(section)

if start < 0:
    raise SystemExit(
        "ERROR: io.containerd.cri.v1.runtime runc section not found"
    )

end = text.find("\n[", start + len(section))

if end < 0:
    end = len(text)

body = text[start:end]

if re.search(r'^\s*SystemdCgroup\s*=', body, re.MULTILINE):
    body = re.sub(
        r'^(\s*SystemdCgroup\s*=\s*).+$',
        r'\1true',
        body,
        flags=re.MULTILINE,
    )
else:
    body += "\n  SystemdCgroup = true\n"

if re.search(r'^\s*BinaryName\s*=', body, re.MULTILINE):
    body = re.sub(
        r'^(\s*BinaryName\s*=\s*).+$',
        r"\1'/usr/local/sbin/runc'",
        body,
        flags=re.MULTILINE,
    )
else:
    body += "  BinaryName = '/usr/local/sbin/runc'\n"

text = text[:start] + body + text[end:]

path.write_text(text)
PY

# Reload systemd units.
systemctl daemon-reload

# Enable and start containerd.
systemctl enable --now containerd

# Verify containerd service.
systemctl is-active --quiet containerd || {
    echo "ERROR: containerd is not running."
    journalctl -u containerd -n 100 --no-pager
    exit 1
}

# Verify containerd version.
containerd --version

# Verify runc version.
runc --version

# Verify native containerd config version 3.
grep '^version' /etc/containerd/config.toml

# Verify the new CRI runtime plugin.
containerd config dump \
    | grep 'io.containerd.cri.v1.runtime' \
    >/dev/null || {
        echo "ERROR: io.containerd.cri.v1.runtime is missing."
        exit 1
    }

# Verify SystemdCgroup.
grep -A40 \
    "io.containerd.cri.v1.runtime'.containerd.runtimes.runc.options" \
    /etc/containerd/config.toml \
    | grep 'SystemdCgroup = true' \
    >/dev/null || {
        echo "ERROR: SystemdCgroup=true is missing."
        exit 1
    }


# ============================================================
# Kubernetes 1.35.6 packages
# ============================================================

# Create apt keyring directory.
install -d -m 0755 /etc/apt/keyrings

# Download Kubernetes v1.35 repository signing key.
curl -fsSL \
    "https://pkgs.k8s.io/core:/stable:/${K8S_MINOR}/deb/Release.key" \
    -o "${WORKDIR}/kubernetes-release.key"

# Convert the Kubernetes key to apt keyring format.
gpg \
    --dearmor \
    --yes \
    -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg \
    "${WORKDIR}/kubernetes-release.key"

# Allow apt to read the keyring.
chmod 0644 /etc/apt/keyrings/kubernetes-apt-keyring.gpg

# Configure the Kubernetes 1.35 repository.
cat > /etc/apt/sources.list.d/kubernetes.list <<EOF
deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/${K8S_MINOR}/deb/ /
EOF

# Set normal permissions on the repository file.
chmod 0644 /etc/apt/sources.list.d/kubernetes.list

# Refresh apt after adding Kubernetes repository.
apt-get update

# Find the exact Debian package revision for Kubernetes 1.35.6.
K8S_PKG_VERSION="1.35.6-1.1"

# Save available kubeadm versions to a file so pipefail cannot interfere with validation.
apt-cache madison kubeadm > /tmp/kubeadm-available-versions.txt

# Refuse to continue unless the exact kubeadm package revision is available.
grep -Fq "| ${K8S_PKG_VERSION} |" /tmp/kubeadm-available-versions.txt || {
    echo "ERROR: kubeadm ${K8S_PKG_VERSION} is not available."
    cat /tmp/kubeadm-available-versions.txt
    exit 1
}

# Save available kubelet versions for exact-version validation.
apt-cache madison kubelet > /tmp/kubelet-available-versions.txt

# Refuse to continue unless the exact kubelet package revision is available.
grep -Fq "| ${K8S_PKG_VERSION} |" /tmp/kubelet-available-versions.txt || {
    echo "ERROR: kubelet ${K8S_PKG_VERSION} is not available."
    cat /tmp/kubelet-available-versions.txt
    exit 1
}

# Save available kubectl versions for exact-version validation.
apt-cache madison kubectl > /tmp/kubectl-available-versions.txt

# Refuse to continue unless the exact kubectl package revision is available.
grep -Fq "| ${K8S_PKG_VERSION} |" /tmp/kubectl-available-versions.txt || {
    echo "ERROR: kubectl ${K8S_PKG_VERSION} is not available."
    cat /tmp/kubectl-available-versions.txt
    exit 1
}

# Show exactly which Kubernetes Debian package revision will be installed.
echo "Kubernetes apt package version: ${K8S_PKG_VERSION}"

# Remove old package holds if this VM was partially prepared earlier.
apt-mark unhold \
    kubelet \
    kubeadm \
    kubectl \
    >/dev/null 2>&1 || true

# Install exact Kubernetes 1.35.6 components.
DEBIAN_FRONTEND=noninteractive apt-get install -y \
    kubelet="${K8S_PKG_VERSION}" \
    kubeadm="${K8S_PKG_VERSION}" \
    kubectl="${K8S_PKG_VERSION}" \
    cri-tools="${CRI_TOOLS_PKG_VERSION}"

# Hold Kubernetes components at the chosen patch release.
apt-mark hold \
    kubelet \
    kubeadm \
    kubectl \
    cri-tools \
    kubernetes-cni

# Enable kubelet at boot.
systemctl enable kubelet

# ============================================================
# CNI plugins 1.9.1
# ============================================================

# Kubernetes' kubelet package installs kubernetes-cni as a dependency.
# That package currently places CNI 1.8.0 binaries in /opt/cni/bin.
# Therefore install our explicitly selected CNI 1.9.1 AFTER apt.

# Download the exact CNI plugin archive.
curl -fL \
    --retry 3 \
    --retry-all-errors \
    -o "${WORKDIR}/cni-plugins-linux-amd64-v${CNI_VERSION}.tgz" \
    "https://github.com/containernetworking/plugins/releases/download/v${CNI_VERSION}/cni-plugins-linux-amd64-v${CNI_VERSION}.tgz"

# Download the official checksum for the exact CNI archive.
curl -fL \
    --retry 3 \
    --retry-all-errors \
    -o "${WORKDIR}/cni-plugins-linux-amd64-v${CNI_VERSION}.tgz.sha256" \
    "https://github.com/containernetworking/plugins/releases/download/v${CNI_VERSION}/cni-plugins-linux-amd64-v${CNI_VERSION}.tgz.sha256"

# Verify the CNI download before installing any binary.
(
    cd "$WORKDIR"

    sha256sum -c \
        "cni-plugins-linux-amd64-v${CNI_VERSION}.tgz.sha256"
)

# Ensure the standard CNI binary directory exists.
install -d -m 0755 /opt/cni/bin

# Install CNI 1.9.1 last so kubernetes-cni cannot overwrite it during this run.
tar \
    -C /opt/cni/bin \
    -xzf "${WORKDIR}/cni-plugins-linux-amd64-v${CNI_VERSION}.tgz"

# Verify the bridge plugin is exactly the selected CNI version.
CNI_ACTUAL_VERSION="$(
    /opt/cni/bin/bridge --version 2>&1 \
    | sed -n 's/^CNI bridge plugin v//p' \
    | head -n1
)"

# Refuse to continue if the selected CNI version was not installed.
[[ "${CNI_ACTUAL_VERSION}" == "${CNI_VERSION}" ]] || {
    echo "ERROR: Expected CNI ${CNI_VERSION}; found ${CNI_ACTUAL_VERSION:-unknown}."
    exit 1
}

# Show the final CNI version.
echo "CNI plugins: ${CNI_ACTUAL_VERSION}"



# -----------------------------
# crictl
# -----------------------------

# Configure crictl to use containerd.
cat > /etc/crictl.yaml <<EOF
runtime-endpoint: ${CRI_SOCKET}
image-endpoint: ${CRI_SOCKET}
timeout: 10
debug: false
EOF

# Verify the containerd CRI endpoint.
crictl info >/dev/null || {
    echo "ERROR: containerd CRI endpoint is not responding."
    exit 1
}


# -----------------------------
# DNS/resolver check
# -----------------------------

# Ensure the real Ubuntu resolver file exists.
[[ -s /run/systemd/resolve/resolv.conf ]] || {
    echo "ERROR: /run/systemd/resolve/resolv.conf is missing."
    exit 1
}

# Verify the HA API DNS entry.
getent ahostsv4 "$API_DNS" \
    | awk '{print $1}' \
    | grep -Fxq "$API_IP" || {
        echo "ERROR: $API_DNS does not resolve to $API_IP."
        exit 1
    }


# -----------------------------
# Kubernetes version checks
# -----------------------------

# Verify kubeadm version.
[[ "$(kubeadm version -o short)" == "v${K8S_VERSION}" ]] || {
    echo "ERROR: Wrong kubeadm version."
    kubeadm version -o short
    exit 1
}

# Verify kubelet version.
[[ "$(kubelet --version | awk '{print $2}')" == "v${K8S_VERSION}" ]] || {
    echo "ERROR: Wrong kubelet version."
    kubelet --version
    exit 1
}

# Verify kubectl version.
[[ "$(
    kubectl version --client -o json \
    | jq -r '.clientVersion.gitVersion'
)" == "v${K8S_VERSION}" ]] || {
    echo "ERROR: Wrong kubectl version."
    kubectl version --client
    exit 1
}


# -----------------------------
# Pre-pull images on masters
# -----------------------------

# Pre-pull Kubernetes control-plane images only on master nodes.
if [[ "$EXPECTED_HOST" == master-* ]]; then

    # Download the exact v1.35.6 control-plane images through containerd.
    kubeadm config images pull \
        --kubernetes-version "v${K8S_VERSION}" \
        --cri-socket "$CRI_SOCKET"
fi


# -----------------------------
# Final verification
# -----------------------------

# Print containerd version.
containerd --version

# Print runc version.
runc --version

# Print kubeadm version.
kubeadm version -o short

# Print kubelet version.
kubelet --version

# Print kubectl version.
kubectl version --client

# Print held Kubernetes packages.
apt-mark showhold \
    | grep -E 'kubeadm|kubelet|kubectl|cri-tools|kubernetes-cni'

# Print the detected node information.
echo
echo "=========================================="
echo " COMMON SETUP COMPLETE"
echo
echo " Node       : ${EXPECTED_HOST}"
echo " IP         : ${NODE_IP}"
echo " Interface  : ${NODE_IFACE}"
echo
echo " containerd : ${CONTAINERD_VERSION}"
echo " runc       : ${RUNC_VERSION}"
echo " CNI        : ${CNI_VERSION}"
echo " Kubernetes : ${K8S_VERSION}"
echo "=========================================="
