# Kubernetes Common Node Setup Script — Detailed Line-by-Line Explanation

> Source: `00-common-all-nodes.sh`-style Bash script supplied by the user.

## What this script does

This script prepares **all Kubernetes nodes** (3 control-plane nodes + 2 workers) before `kubeadm init` or `kubeadm join`.

In simple words, it:

1. Makes sure it is running on the correct VM and with root permission.
2. Detects the node from its IP and sets the correct hostname.
3. Creates backups before changing important host files.
4. Configures `/etc/hosts`, time sync, swap, kernel modules and sysctl networking.
5. Installs and verifies containerd + runc.
6. Installs and pins Kubernetes tools: kubeadm, kubelet, kubectl and crictl.
7. Installs the selected CNI plugin binaries.
8. Checks DNS resolution for the HAProxy Kubernetes API endpoint.
9. Pre-pulls Kubernetes control-plane images on master nodes.
10. Prints a final verification summary.

## Lab values used by the script

| Item | Value | Meaning |
|---|---|---|
| Kubernetes | `1.35.6` | Exact Kubernetes version |
| containerd | `2.1.9` | Container runtime |
| runc | `1.5.1` | Low-level OCI runtime |
| CNI plugins | `1.9.1` | CNI helper binaries |
| API DNS | `k8s-api.lab.local` | Stable Kubernetes API name |
| API IP | `192.168.244.52` | External HAProxy endpoint |
| Runtime socket | `/run/containerd/containerd.sock` | kubelet/kubeadm → containerd connection |

## Important mental model

```text
kubeadm / kubelet / crictl
          |
          | CRI socket
          v
      containerd
          |
          v
        runc
          |
          v
   Linux containers

Pod networking:
Kubernetes/Cilium -> CNI binaries -> Linux network interfaces/routes
```

## How the failure handling works

The script intentionally uses strict Bash behavior. If an important command fails, it normally stops instead of continuing with a half-configured node. The `ERR` trap also prints the failing line and command.

## Line-by-line walkthrough

# Shell and strict error handling

Makes Bash fail fast and print the exact command/line that failed. This is important because the script changes host-level Kubernetes settings.

### Line 1

```bash
#!/usr/bin/env bash
```

Uses `/usr/bin/env` to locate `bash` from the current environment and run this file with Bash.

### Line 2

```bash
set -Eeuo pipefail
```

Enables strict Bash mode: `-E` keeps ERR traps in functions/subshells, `-e` exits on failures, `-u` treats unset variables as errors, and `pipefail` makes a pipeline fail when any command in it fails.

### Line 4

```bash
trap 'echo "ERROR: line $LINENO: $BASH_COMMAND" >&2' ERR
```

Registers an `ERR` trap so a failure prints the failing script line number and Bash command to stderr.

# Version variables

Pins the exact Kubernetes, containerd, runc, CNI and CRI versions, plus the HAProxy API endpoint used by the lab.

### Line 6

```bash
# -----------------------------
```

Visual separator used only to make the script easier to read.

### Line 7

```bash
# Versions
```

Comment describing the next action: **Versions**

### Line 8

```bash
# -----------------------------
```

Visual separator used only to make the script easier to read.

### Line 10

```bash
K8S_VERSION="1.35.6"
```

Pins the Kubernetes upstream version used by validation and image pulls.

### Line 11

```bash
K8S_MINOR="v1.35"
```

Stores the Kubernetes minor repository channel used in the pkgs.k8s.io apt URL.

### Line 12

```bash
CRI_TOOLS_PKG_VERSION="1.35.0-1.1"
```

Pins the Debian package revision for `cri-tools`, which provides `crictl`.

### Line 14

```bash
CONTAINERD_VERSION="2.1.9"
```

Pins the exact containerd release to download.

### Line 15

```bash
RUNC_VERSION="1.5.1"
```

Pins the exact runc release to download.

### Line 16

```bash
CNI_VERSION="1.9.1"
```

Pins the exact upstream CNI plugins release to install.

### Line 18

```bash
CRI_SOCKET="unix:///run/containerd/containerd.sock"
```

Stores containerd's CRI Unix socket. Kubeadm and crictl use this to talk to the runtime.

### Line 20

```bash
API_DNS="k8s-api.lab.local"
```

Stores the stable DNS name that represents the highly available Kubernetes API endpoint.

### Line 21

```bash
API_IP="192.168.244.52"
```

Stores the HAProxy virtual/API IP that the DNS name must resolve to.

### Line 23

```bash
# Published SHA256 for runc 1.5.1 amd64.
```

Comment describing the next action: **Published SHA256 for runc 1.5.1 amd64.**

### Line 24

```bash
RUNC_AMD64_SHA256="177df879d50c913eb205e898d5c1c05a18f574053c0ce5524c471208eaf06f6f"
```

Stores the expected SHA256 hash for the downloaded amd64 runc binary.

# Allowed Kubernetes nodes

Creates a fixed IP-to-hostname inventory. The script refuses to run on any machine outside these five approved nodes.

### Line 27

```bash
# -----------------------------
```

Visual separator used only to make the script easier to read.

### Line 28

```bash
# Allowed Kubernetes nodes
```

Comment describing the next action: **Allowed Kubernetes nodes**

### Line 29

```bash
# -----------------------------
```

Visual separator used only to make the script easier to read.

### Line 31

```bash
declare -A NODE_BY_IP=(
```

Creates a Bash associative array named `NODE_BY_IP`, where each key is an IP and each value is the expected hostname.

### Line 32

```bash
    ["192.168.244.135"]="master-1"
```

Adds inventory mapping `192.168.244.135 -> master-1` to the Bash associative array.

### Line 33

```bash
    ["192.168.244.136"]="master-2"
```

Adds inventory mapping `192.168.244.136 -> master-2` to the Bash associative array.

### Line 34

```bash
    ["192.168.244.51"]="master-3"
```

Adds inventory mapping `192.168.244.51 -> master-3` to the Bash associative array.

### Line 35

```bash
    ["192.168.244.140"]="node-1"
```

Adds inventory mapping `192.168.244.140 -> node-1` to the Bash associative array.

### Line 36

```bash
    ["192.168.244.139"]="node-2"
```

Adds inventory mapping `192.168.244.139 -> node-2` to the Bash associative array.

### Line 37

```bash
)
```

Closes the current Bash associative array, command group, or subshell block.

# Basic safety checks

Checks root access, explicit operator confirmation, OS/CPU compatibility, whether the node is already joined, network gateway and internet reachability.

### Line 40

```bash
# -----------------------------
```

Visual separator used only to make the script easier to read.

### Line 41

```bash
# Basic safety checks
```

Comment describing the next action: **Basic safety checks**

### Line 42

```bash
# -----------------------------
```

Visual separator used only to make the script easier to read.

### Line 44

```bash
# Refuse to run unless we are root.
```

Comment describing the next action: **Refuse to run unless we are root.**

### Line 45

```bash
[[ "$EUID" -eq 0 ]] || {
```

Checks that the script is running as root. The right side runs only when the check fails.

### Line 46

```bash
    echo "ERROR: Run this script as root."
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 47

```bash
    exit 1
```

This line is part of the surrounding multi-line command/block and supplies an argument, path, delimiter, or control-flow element used by that operation.

### Line 48

```bash
}
```

Closes the current Bash brace block, such as an error handler or function.

### Line 50

```bash
# Require explicit approval because this changes host-level configuration.
```

Comment describing the next action: **Require explicit approval because this changes host-level configuration.**

### Line 51

```bash
[[ "${CONFIRM_COMMON_SETUP:-}" == "YES" ]] || {
```

Requires an explicit environment variable confirmation. `${...:-}` safely expands to empty if the variable is unset.

### Line 52

```bash
    echo "ERROR: Run with:"
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 53

```bash
    echo "CONFIRM_COMMON_SETUP=YES ./00-common-all-nodes.sh"
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 54

```bash
    exit 1
```

This line is part of the surrounding multi-line command/block and supplies an argument, path, delimiter, or control-flow element used by that operation.

### Line 55

```bash
}
```

Closes the current Bash brace block, such as an error handler or function.

### Line 57

```bash
# Refuse a node which already appears joined to Kubernetes.
```

Comment describing the next action: **Refuse a node which already appears joined to Kubernetes.**

### Line 58

```bash
[[ ! -f /etc/kubernetes/kubelet.conf ]] || {
```

Checks that `/etc/kubernetes/kubelet.conf` does not exist; if it exists, the node likely already joined a cluster.

### Line 59

```bash
    echo "ERROR: /etc/kubernetes/kubelet.conf already exists."
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 60

```bash
    echo "This node appears to be joined already."
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 61

```bash
    exit 1
```

This line is part of the surrounding multi-line command/block and supplies an argument, path, delimiter, or control-flow element used by that operation.

### Line 62

```bash
}
```

Closes the current Bash brace block, such as an error handler or function.

### Line 64

```bash
# Read Ubuntu release information.
```

Comment describing the next action: **Read Ubuntu release information.**

### Line 65

```bash
source /etc/os-release
```

Loads Ubuntu OS metadata such as `ID`, `VERSION_ID` and `PRETTY_NAME` into the current shell.

### Line 67

```bash
# Require Ubuntu.
```

Comment describing the next action: **Require Ubuntu.**

### Line 68

```bash
[[ "$ID" == "ubuntu" ]] || {
```

Verifies that the operating system identifies itself as Ubuntu.

### Line 69

```bash
    echo "ERROR: Expected Ubuntu."
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 70

```bash
    echo "Found: ${PRETTY_NAME:-unknown}"
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 71

```bash
    exit 1
```

This line is part of the surrounding multi-line command/block and supplies an argument, path, delimiter, or control-flow element used by that operation.

### Line 72

```bash
}
```

Closes the current Bash brace block, such as an error handler or function.

### Line 74

```bash
# Accept the Ubuntu LTS releases used by this lab.
```

Comment describing the next action: **Accept the Ubuntu LTS releases used by this lab.**

### Line 75

```bash
case "$VERSION_ID" in
```

Starts a case statement based on the detected Ubuntu version.

### Line 76

```bash
    "24.04"|"26.04")
```

Accepts either Ubuntu 24.04 or 26.04 for this lab script.

### Line 77

```bash
        echo "Ubuntu version supported by this lab script: ${VERSION_ID}"
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 78

```bash
        ;;
```

Ends this `case` branch.

### Line 79

```bash
    *)
```

Matches any Ubuntu version not accepted by the earlier case branch.

### Line 80

```bash
        echo "ERROR: Unsupported Ubuntu version: ${VERSION_ID}"
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 81

```bash
        echo "Supported by this script: 24.04, 26.04"
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 82

```bash
        exit 1
```

This line is part of the surrounding multi-line command/block and supplies an argument, path, delimiter, or control-flow element used by that operation.

### Line 83

```bash
        ;;
```

Ends this `case` branch.

### Line 84

```bash
esac
```

Ends the current Bash `case` statement.

### Line 86

```bash
# Refuse a non-amd64 VM because this lab uses amd64 binaries.
```

Comment describing the next action: **Refuse a non-amd64 VM because this lab uses amd64 binaries.**

### Line 87

```bash
[[ "$(dpkg --print-architecture)" == "amd64" ]] || {
```

Verifies Debian/Ubuntu reports the machine architecture as `amd64`, matching the binaries this script downloads.

### Line 88

```bash
    echo "ERROR: Expected amd64 architecture."
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 89

```bash
    exit 1
```

This line is part of the surrounding multi-line command/block and supplies an argument, path, delimiter, or control-flow element used by that operation.

### Line 90

```bash
}
```

Closes the current Bash brace block, such as an error handler or function.

# Detect this node from its IP

Discovers which approved VM is currently running the script and determines the VMware NIC that owns the Kubernetes IP.

### Line 93

```bash
# -----------------------------
```

Visual separator used only to make the script easier to read.

### Line 94

```bash
# Detect this node from its IP
```

Comment describing the next action: **Detect this node from its IP**

### Line 95

```bash
# -----------------------------
```

Visual separator used only to make the script easier to read.

### Line 97

```bash
NODE_IP=""
```

Initializes the detected Kubernetes node IP as empty.

### Line 98

```bash
EXPECTED_HOST=""
```

Initializes the expected hostname as empty until the script maps the node IP.

### Line 100

```bash
# Find which approved Kubernetes IP belongs to this server.
```

Comment describing the next action: **Find which approved Kubernetes IP belongs to this server.**

### Line 101

```bash
for ipaddr in "${!NODE_BY_IP[@]}"; do
# ! means only show keys 
# without!  means values
# @ all components 
```

Loops over every IP key in the `NODE_BY_IP` associative array.

### Line 102

```bash
    if ip -o -4 addr show scope global \
```

Starts a test that searches this machine's global IPv4 addresses for the current approved inventory IP.

### Line 103

```bash
        | awk '{print $4}' \
```

Extracts the IPv4 address/prefix column (for example `192.168.244.135/24`) from `ip` output.

### Line 104

```bash
        | grep -Eq "^${ipaddr//./\\.}/"; then
```

Checks whether the extracted address begins with the current inventory IP; dots are escaped so grep treats them literally.

### Line 106

```bash
        NODE_IP="$ipaddr"
```

Initializes the detected Kubernetes node IP as empty.

### Line 107

```bash
        EXPECTED_HOST="${NODE_BY_IP[$ipaddr]}"
```

Initializes the expected hostname as empty until the script maps the node IP.

### Line 108

```bash
        break
```

Stops the inventory loop immediately after finding the correct node.

### Line 109

```bash
    fi
```

Ends the current Bash `if` statement.

### Line 110

```bash
done
```

Ends the current Bash loop.

### Line 112

```bash
# Refuse hosts outside the approved five-node inventory.
```

Comment describing the next action: **Refuse hosts outside the approved five-node inventory.**

### Line 113

```bash
[[ -n "$NODE_IP" ]] || {
```

Ensures node detection succeeded; `-n` means the variable must contain a non-empty string.

### Line 114

```bash
    echo "ERROR: This machine does not have one of the approved Kubernetes IPs."
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 115

```bash
    exit 1
```

This line is part of the surrounding multi-line command/block and supplies an argument, path, delimiter, or control-flow element used by that operation.

### Line 116

```bash
}
```

Closes the current Bash brace block, such as an error handler or function.

### Line 118

```bash
# Detect the interface owning this node's Kubernetes IP.
```

Comment describing the next action: **Detect the interface owning this node's Kubernetes IP.**

### Line 119

```bash
NODE_IFACE="$(
```

Starts command substitution to calculate which network interface owns the detected Kubernetes IP.

### Line 120

```bash
    ip -o -4 addr show scope global \
```

Continues the same shell command onto the next physical line.

### Line 121

```bash
    | awk -v ip="$NODE_IP" '$4 ~ ("^" ip "/") {print $2; exit}'
```

Passes `NODE_IP` into awk, finds the matching address and prints the interface name, then exits after the first match.

### Line 122

```bash
)"
```

Ends the command substitution and assigns its output to the variable.

### Line 124

```bash
# Refuse unexpected VMware interface names.
```

Comment describing the next action: **Refuse unexpected VMware interface names.**

### Line 125

```bash
[[ "$NODE_IFACE" == "ens33" || "$NODE_IFACE" == "ens160" ]] || {
```

Allows only the expected VMware NIC names `ens33` or `ens160`.

### Line 126

```bash
    echo "ERROR: Detected interface: $NODE_IFACE"
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 127

```bash
    echo "Expected ens33 or ens160."
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 128

```bash
    exit 1
```

This line is part of the surrounding multi-line command/block and supplies an argument, path, delimiter, or control-flow element used by that operation.

### Line 129

```bash
}
```

Closes the current Bash brace block, such as an error handler or function.

### Line 131

```bash
# Verify a default route exists.
```

Comment describing the next action: **Verify a default route exists.**

### Line 132

```bash
ip route show default | grep -q '^default ' || {
```

Checks that at least one default route exists.

### Line 133

```bash
    echo "ERROR: No default route found."
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 134

```bash
    exit 1
```

This line is part of the surrounding multi-line command/block and supplies an argument, path, delimiter, or control-flow element used by that operation.

### Line 135

```bash
}
```

Closes the current Bash brace block, such as an error handler or function.

### Line 137

```bash
# Verify this lab is still using the VMware NAT gateway.
```

Comment describing the next action: **Verify this lab is still using the VMware NAT gateway.**

### Line 138

```bash
ip route show default | grep -q 'via 192\.168\.244\.2' || {
```

Checks that the default route points through the expected VMware NAT gateway `192.168.244.2`.

### Line 139

```bash
    echo "ERROR: Default gateway is not 192.168.244.2."
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 140

```bash
    ip route
```

Prints the routing table to help troubleshoot a gateway mismatch.

### Line 141

```bash
    exit 1
```

This line is part of the surrounding multi-line command/block and supplies an argument, path, delimiter, or control-flow element used by that operation.

### Line 142

```bash
}
```

Closes the current Bash brace block, such as an error handler or function.

### Line 144

```bash
# Check that outbound TCP/443 is reachable before downloading anything.
```

Comment describing the next action: **Check that outbound TCP/443 is reachable before downloading anything.**

### Line 145

```bash
timeout 8 bash -c 'exec 3<>/dev/tcp/pkgs.k8s.io/443' || {
```

Attempts a raw TCP connection to `pkgs.k8s.io:443` and gives up after 8 seconds, proving outbound HTTPS connectivity before downloads.

### Line 146

```bash
    echo "ERROR: Cannot reach pkgs.k8s.io:443."
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 147

```bash
    echo "Fix VMware VMnet8/NAT/internet first."
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 148

```bash
    exit 1
```

This line is part of the surrounding multi-line command/block and supplies an argument, path, delimiter, or control-flow element used by that operation.

### Line 149

```bash
}
```

Closes the current Bash brace block, such as an error handler or function.

### Line 151

```bash
# Print detected identity.
```

Comment describing the next action: **Print detected identity.**

### Line 152

```bash
echo
```

Prints a blank line for readable terminal output.

### Line 153

```bash
echo "=========================================="
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 154

```bash
echo " Node       : $EXPECTED_HOST"
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 155

```bash
echo " IP         : $NODE_IP"
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 156

```bash
echo " Interface  : $NODE_IFACE"
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 157

```bash
echo " Gateway    : 192.168.244.2"
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 158

```bash
echo "=========================================="
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 159

```bash
echo
```

Prints a blank line for readable terminal output.

# Backup timestamp

Creates one timestamp reused by all backup filenames in this run.

### Line 162

```bash
# -----------------------------
```

Visual separator used only to make the script easier to read.

### Line 163

```bash
# Backup timestamp
```

Comment describing the next action: **Backup timestamp**

### Line 164

```bash
# -----------------------------
```

Visual separator used only to make the script easier to read.

### Line 166

```bash
# Create one timestamp for all backups made by this run.
```

Comment describing the next action: **Create one timestamp for all backups made by this run.**

### Line 167

```bash
BACKUP_TS="$(date +%Y%m%d-%H%M%S)"
```

Creates a timestamp like `20260824-180500` for uniquely named backups made during this run.

# Hostname

Forces the correct hostname based on the node IP and verifies it immediately.

### Line 170

```bash
# -----------------------------
```

Visual separator used only to make the script easier to read.

### Line 171

```bash
# Hostname
```

Comment describing the next action: **Hostname**

### Line 172

```bash
# -----------------------------
```

Visual separator used only to make the script easier to read.

### Line 174

```bash
# Set the hostname according to the node IP.
```

Comment describing the next action: **Set the hostname according to the node IP.**

### Line 175

```bash
hostnamectl set-hostname "$EXPECTED_HOST"
```

Changes the system hostname to the name expected for this node's IP.

### Line 177

```bash
# Verify the hostname was applied.
```

Comment describing the next action: **Verify the hostname was applied.**

### Line 178

```bash
[[ "$(hostname -s)" == "$EXPECTED_HOST" ]] || {
```

Reads the short hostname back and verifies that the hostname change succeeded.

### Line 179

```bash
    echo "ERROR: Hostname setup failed."
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 180

```bash
    exit 1
```

This line is part of the surrounding multi-line command/block and supplies an argument, path, delimiter, or control-flow element used by that operation.

### Line 181

```bash
}
```

Closes the current Bash brace block, such as an error handler or function.

# /etc/hosts

Backs up `/etc/hosts`, removes an older managed lab block, then writes all control-plane, worker and HAProxy name mappings.

### Line 184

```bash
# -----------------------------
```

Visual separator used only to make the script easier to read.

### Line 185

```bash
# /etc/hosts
```

Comment describing the next action: **/etc/hosts**

### Line 186

```bash
# -----------------------------
```

Visual separator used only to make the script easier to read.

### Line 188

```bash
# Back up the current hosts file.
```

Comment describing the next action: **Back up the current hosts file.**

### Line 189

```bash
cp -a /etc/hosts "/etc/hosts.pre-k8s-${BACKUP_TS}"
```

Makes a metadata-preserving backup of `/etc/hosts` before editing it.

### Line 191

```bash
# Remove an older managed Kubernetes lab section if present.
```

Comment describing the next action: **Remove an older managed Kubernetes lab section if present.**

### Line 192

```bash
sed -i \
```

Runs `sed` in-place; the following line supplies the range to delete and the next line supplies the target file.

### Line 193

```bash
    '/^# BEGIN K8S-HA-LAB$/,/^# END K8S-HA-LAB$/d' \
```

Defines a `sed` range from the managed BEGIN marker through the END marker and deletes that whole old block.

### Line 194

```bash
    /etc/hosts
```

Specifies `/etc/hosts` as the file the preceding `sed -i` command edits.

### Line 196

```bash
# Add the complete Kubernetes lab mapping.
```

Comment describing the next action: **Add the complete Kubernetes lab mapping.**

### Line 197

```bash
cat >> /etc/hosts <<'EOF'
```

Starts a single-quoted heredoc that appends the following literal lines to `/etc/hosts` without variable expansion.

### Line 198

```bash
# BEGIN K8S-HA-LAB
```

Comment describing the next action: **BEGIN K8S-HA-LAB**

### Line 199

```bash
192.168.244.135 master-1
```

Adds static hostname resolution `master-1 -> 192.168.244.135` to `/etc/hosts`.

### Line 200

```bash
192.168.244.136 master-2
```

Adds static hostname resolution `master-2 -> 192.168.244.136` to `/etc/hosts`.

### Line 201

```bash
192.168.244.51  master-3
```

Adds static hostname resolution `master-3 -> 192.168.244.51` to `/etc/hosts`.

### Line 202

```bash
192.168.244.140 node-1
```

Adds static hostname resolution `node-1 -> 192.168.244.140` to `/etc/hosts`.

### Line 203

```bash
192.168.244.139 node-2
```

Adds static hostname resolution `node-2 -> 192.168.244.139` to `/etc/hosts`.

### Line 204

```bash
192.168.244.52  k8s-api.lab.local
```

Adds static hostname resolution `k8s-api.lab.local -> 192.168.244.52` to `/etc/hosts`.

### Line 205

```bash
# END K8S-HA-LAB
```

Comment describing the next action: **END K8S-HA-LAB**

### Line 206

```bash
EOF
```

Ends the current Bash heredoc.

### Line 208

```bash
# Verify the API name resolves to HAProxy.
```

Comment describing the next action: **Verify the API name resolves to HAProxy.**

### Line 209

```bash
getent hosts k8s-api.lab.local
```

Asks the system resolver to resolve the HA API hostname and prints the result.

# Base packages

Installs common tools needed for downloads, certificates, networking, time sync, JSON parsing, archives and Kubernetes runtime support.

### Line 212

```bash
# -----------------------------
```

Visual separator used only to make the script easier to read.

### Line 213

```bash
# Base packages
```

Comment describing the next action: **Base packages**

### Line 214

```bash
# -----------------------------
```

Visual separator used only to make the script easier to read.

### Line 216

```bash
# Refresh Ubuntu package metadata.
```

Comment describing the next action: **Refresh Ubuntu package metadata.**

### Line 217

```bash
apt-get update
```

Refreshes apt package metadata from all configured repositories.

### Line 219

```bash
# Install packages needed by Kubernetes and the runtime.
```

Comment describing the next action: **Install packages needed by Kubernetes and the runtime.**

### Line 220

```bash
DEBIAN_FRONTEND=noninteractive apt-get install -y \
```

Starts a non-interactive apt install so no package prompts can pause the automation.

### Line 221

```bash
    ca-certificates \
```

Installs trusted CA certificates so HTTPS downloads can be verified.

### Line 222

```bash
    curl \
```

Installs `curl` for downloading keys and release archives over HTTPS.

### Line 223

```bash
    gpg \
```

Installs GnuPG, used to convert/handle the Kubernetes repository signing key.

### Line 224

```bash
    apt-transport-https \
```

Installs HTTPS transport support for apt (mostly historical on newer Ubuntu, but harmless).

### Line 225

```bash
    chrony \
```

Installs Chrony for NTP-based clock synchronization.

### Line 226

```bash
    conntrack \
```

Installs conntrack utilities used by Kubernetes networking components.

### Line 227

```bash
    socat \
```

Installs `socat`, a networking utility used by Kubernetes troubleshooting and port-forward related workflows.

### Line 228

```bash
    ethtool \
```

Installs NIC inspection/configuration utilities.

### Line 229

```bash
    ipset \
```

Installs IP set support used by some networking/firewall implementations.

### Line 230

```bash
    iptables \
```

Installs iptables userspace tools for packet filtering/NAT rules.

### Line 231

```bash
    jq \
```

Installs `jq` for parsing JSON output, later used to validate kubectl's version.

### Line 232

```bash
    openssl \
```

Installs TLS/certificate tooling.

### Line 233

```bash
    python3 \
```

Installs Python 3, used later to safely patch containerd TOML text.

### Line 234

```bash
    tar \
```

Installs tar archive handling.

### Line 235

```bash
    gzip
```

Installs gzip compression support.

# Time synchronization

Starts Chrony and tries to prevent VMware guest time synchronization from fighting with Chrony.

### Line 238

```bash
# -----------------------------
```

Visual separator used only to make the script easier to read.

### Line 239

```bash
# Time synchronization
```

Comment describing the next action: **Time synchronization**

### Line 240

```bash
# -----------------------------
```

Visual separator used only to make the script easier to read.

### Line 242

```bash
# Enable Chrony.
```

Comment describing the next action: **Enable Chrony.**

### Line 243

```bash
systemctl enable --now chrony
```

Starts Chrony immediately and enables it to start automatically at boot.

### Line 245

```bash
# Disable VMware guest time synchronization when VMware Tools provides the command.
```

Comment describing the next action: **Disable VMware guest time synchronization when VMware Tools provides the command.**

### Line 246

```bash
if command -v vmware-toolbox-cmd >/dev/null 2>&1; then
```

Checks whether VMware Tools provides `vmware-toolbox-cmd` before trying to change VMware time sync.

### Line 247

```bash
    vmware-toolbox-cmd timesync disable || \
```

Disables VMware guest time synchronization so Chrony is the primary clock source; on failure, the warning line runs.

### Line 248

```bash
        echo "WARN: Verify VMware Tools timesync manually."
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 249

```bash
fi
```

Ends the current Bash `if` statement.

### Line 251

```bash
# Show Chrony tracking status.
```

Comment describing the next action: **Show Chrony tracking status.**

### Line 252

```bash
chronyc tracking || true
```

Shows Chrony's synchronization status, but `|| true` prevents this informational check from aborting the script.

# Swap

Disables swap now and comments persistent swap entries in `/etc/fstab`, because kubelet normally expects swap to be disabled unless explicitly configured otherwise.

### Line 255

```bash
# -----------------------------
```

Visual separator used only to make the script easier to read.

### Line 256

```bash
# Swap
```

Comment describing the next action: **Swap**

### Line 257

```bash
# -----------------------------
```

Visual separator used only to make the script easier to read.

### Line 259

```bash
# Back up fstab before changing persistent swap configuration.
```

Comment describing the next action: **Back up fstab before changing persistent swap configuration.**

### Line 260

```bash
cp -a /etc/fstab "/etc/fstab.pre-k8s-${BACKUP_TS}"
```

Backs up `/etc/fstab` before modifying persistent swap entries.

### Line 262

```bash
# Disable active swap immediately.
```

Comment describing the next action: **Disable active swap immediately.**

### Line 263

```bash
swapoff -a
```

Disables all currently active swap devices/files immediately.

### Line 265

```bash
# Comment normal fstab swap entries.
```

Comment describing the next action: **Comment normal fstab swap entries.**

### Line 266

```bash
awk '
```

Starts a multi-line awk program that rewrites `/etc/fstab`.

### Line 267

```bash
BEGIN {
```

Starts awk's initialization block, which runs before reading input lines.

### Line 268

```bash
    OFS="\t"
```

Sets awk's output field separator to a tab.

### Line 269

```bash
}
```

Closes the current Bash brace block, such as an error handler or function.

### Line 271

```bash
/^[[:space:]]*#/ {
```

Matches already-commented `/etc/fstab` lines.

### Line 272

```bash
    print
```

Prints the current input line unchanged.

### Line 273

```bash
    next
```

Stops processing the current input line and moves to the next one.

### Line 274

```bash
}
```

Closes the current Bash brace block, such as an error handler or function.

### Line 276

```bash
NF >= 3 && $3 == "swap" {
```

Matches normal fstab records with at least three fields whose filesystem type is `swap`.

### Line 277

```bash
    print "# k8s-disabled-swap " $0
```

Comments the swap entry and prefixes it with `k8s-disabled-swap` so the original line remains visible for recovery.

### Line 278

```bash
    next
```

Stops processing the current input line and moves to the next one.

### Line 279

```bash
}
```

Closes the current Bash brace block, such as an error handler or function.

### Line 281

```bash
{
```

Starts a command block.

### Line 282

```bash
    print
```

Prints the current input line unchanged.

### Line 283

```bash
}
```

Closes the current Bash brace block, such as an error handler or function.

### Line 284

```bash
' /etc/fstab > /etc/fstab.k8s.tmp
```

Feeds `/etc/fstab` into awk and writes the rewritten result to a temporary file.

### Line 286

```bash
# Replace fstab with the swap-disabled version.
```

Comment describing the next action: **Replace fstab with the swap-disabled version.**

### Line 287

```bash
install -m 0644 /etc/fstab.k8s.tmp /etc/fstab
```

Replaces `/etc/fstab` with the rewritten file and sets standard `0644` permissions.

### Line 289

```bash
# Remove the temporary file.
```

Comment describing the next action: **Remove the temporary file.**

### Line 290

```bash
rm -f /etc/fstab.k8s.tmp
```

Deletes the temporary fstab file after the replacement succeeds.

### Line 292

```bash
# Verify swap is now zero.
```

Comment describing the next action: **Verify swap is now zero.**

### Line 293

```bash
swapon --show
```

Displays any remaining active swap. Ideally this prints nothing; note that this line does not itself fail if swap still exists.

# Kernel modules

Loads and persists `overlay` and `br_netfilter`, which are commonly required for container filesystems and Kubernetes bridge packet handling.

### Line 296

```bash
# -----------------------------
```

Visual separator used only to make the script easier to read.

### Line 297

```bash
# Kernel modules
```

Comment describing the next action: **Kernel modules**

### Line 298

```bash
# -----------------------------
```

Visual separator used only to make the script easier to read.

### Line 300

```bash
# Persist required kernel modules.
```

Comment describing the next action: **Persist required kernel modules.**

### Line 301

```bash
cat > /etc/modules-load.d/k8s.conf <<'EOF'
```

Creates a persistent module-load file so required kernel modules are loaded automatically at boot.

### Line 302

```bash
overlay
```

Requests the `overlay` kernel module, used by container overlay filesystems.

### Line 303

```bash
br_netfilter
```

Requests `br_netfilter`, allowing bridged traffic to pass through netfilter/iptables hooks.

### Line 304

```bash
EOF
```

Ends the current Bash heredoc.

### Line 306

```bash
# Load overlay immediately.
```

Comment describing the next action: **Load overlay immediately.**

### Line 307

```bash
modprobe overlay
```

Loads the `overlay` kernel module immediately for the current boot.

### Line 309

```bash
# Load bridge netfilter immediately.
```

Comment describing the next action: **Load bridge netfilter immediately.**

### Line 310

```bash
modprobe br_netfilter
```

Loads the `br_netfilter` kernel module immediately.

### Line 312

```bash
# Verify both modules are loaded.
```

Comment describing the next action: **Verify both modules are loaded.**

### Line 313

```bash
lsmod | grep -E 'overlay|br_netfilter'
```

Lists loaded kernel modules and verifies that `overlay` and/or `br_netfilter` appear.

# Kernel / sysctl configuration

Enables IPv4 forwarding, bridge netfilter processing, disables reverse-path filtering for this networking design, and raises inotify limits.

### Line 316

```bash
# -----------------------------
```

Visual separator used only to make the script easier to read.

### Line 317

```bash
# Kernel/sysctl configuration
```

Comment describing the next action: **Kernel/sysctl configuration**

### Line 318

```bash
# -----------------------------
```

Visual separator used only to make the script easier to read.

### Line 320

```bash
# Persist Kubernetes/Cilium networking and inotify settings.
```

Comment describing the next action: **Persist Kubernetes/Cilium networking and inotify settings.**

### Line 321

```bash
cat > /etc/sysctl.d/99-kubernetes.conf <<'EOF'
```

Creates persistent kernel tuning settings for Kubernetes networking and inotify.

### Line 322

```bash
net.bridge.bridge-nf-call-iptables = 1
```

Makes bridged IPv4 packets pass through iptables/netfilter hooks.

### Line 323

```bash
net.bridge.bridge-nf-call-ip6tables = 1
```

Makes bridged IPv6 packets pass through ip6tables/netfilter hooks.

### Line 325

```bash
net.ipv4.ip_forward = 1
```

Enables IPv4 packet forwarding, required for traffic to move between pod/network interfaces.

### Line 327

```bash
net.ipv4.conf.all.rp_filter = 0
```

Disables strict reverse-path filtering globally, avoiding dropped traffic in some multi-path/CNI designs.

### Line 328

```bash
net.ipv4.conf.default.rp_filter = 0
```

Makes newly created interfaces default to reverse-path filtering disabled.

### Line 330

```bash
fs.inotify.max_user_instances = 8192
```

Raises how many inotify instances a user can create.

### Line 331

```bash
fs.inotify.max_user_watches = 1048576
```

Raises how many filesystem paths can be watched with inotify.

### Line 332

```bash
EOF
```

Ends the current Bash heredoc.

### Line 334

```bash
# Apply all persisted sysctl settings.
```

Comment describing the next action: **Apply all persisted sysctl settings.**

### Line 335

```bash
sysctl --system
```

Reloads sysctl settings from all system configuration files so the new values take effect now.

### Line 337

```bash
# Verify forwarding.
```

Comment describing the next action: **Verify forwarding.**

### Line 338

```bash
sysctl net.ipv4.ip_forward
```

Prints the live IPv4 forwarding value for verification.

### Line 340

```bash
# Verify reverse-path filtering.
```

Comment describing the next action: **Verify reverse-path filtering.**

### Line 341

```bash
sysctl net.ipv4.conf.all.rp_filter
```

Prints the live reverse-path filtering value for verification.

# Firewall

Disables UFW because this lab intentionally relies on host firewall being disabled rather than managing Kubernetes ports through UFW rules.

### Line 344

```bash
# -----------------------------
```

Visual separator used only to make the script easier to read.

### Line 345

```bash
# Firewall
```

Comment describing the next action: **Firewall**

### Line 346

```bash
# -----------------------------
```

Visual separator used only to make the script easier to read.

### Line 348

```bash
# Disable UFW because this lab design explicitly uses UFW disabled.
```

Comment describing the next action: **Disable UFW because this lab design explicitly uses UFW disabled.**

### Line 349

```bash
if command -v ufw >/dev/null 2>&1; then
```

Checks whether the `ufw` command exists before trying to disable the firewall.

### Line 350

```bash
    ufw --force disable
```

Disables UFW without prompting, matching this lab's networking design.

### Line 351

```bash
fi
```

Ends the current Bash `if` statement.

# Temporary download directory

Creates an isolated temporary directory for downloads and registers automatic cleanup when the script exits.

### Line 354

```bash
# -----------------------------
```

Visual separator used only to make the script easier to read.

### Line 355

```bash
# Temporary download directory
```

Comment describing the next action: **Temporary download directory**

### Line 356

```bash
# -----------------------------
```

Visual separator used only to make the script easier to read.

### Line 358

```bash
# Create a temporary directory for verified binaries.
```

Comment describing the next action: **Create a temporary directory for verified binaries.**

### Line 359

```bash
WORKDIR="$(mktemp -d /tmp/k8s-common.XXXXXX)"
```

Creates a unique temporary directory such as `/tmp/k8s-common.ABC123` and stores its path.

### Line 361

```bash
# Remove the temporary directory when the script exits.
```

Comment describing the next action: **Remove the temporary directory when the script exits.**

### Line 362

```bash
cleanup() {
```

Defines a Bash function named `cleanup`.

### Line 363

```bash
    rm -rf "$WORKDIR"
```

Deletes the temporary download directory and everything inside it.

### Line 364

```bash
}
```

Closes the current Bash brace block, such as an error handler or function.

### Line 366

```bash
# Register the cleanup function.
```

Comment describing the next action: **Register the cleanup function.**

### Line 367

```bash
trap cleanup EXIT
```

Registers the cleanup function to run whenever the script exits, whether success or failure.

# containerd 2.1.9

Downloads the exact containerd release, verifies its SHA256 checksum, stops an older service if present, and installs the binaries under `/usr/local`.

### Line 370

```bash
# ============================================================
```

Visual separator used only to make the script easier to read.

### Line 371

```bash
# containerd 2.1.9
```

Comment describing the next action: **containerd 2.1.9**

### Line 372

```bash
# ============================================================
```

Visual separator used only to make the script easier to read.

### Line 374

```bash
# Download containerd 2.1.9.
```

Comment describing the next action: **Download containerd 2.1.9.**

### Line 375

```bash
curl -fL \
```

Starts a curl download. `-f` fails on HTTP errors, `-L` follows redirects; `-sS` (when present) keeps output quiet but still shows errors.

### Line 376

```bash
    --retry 3 \
```

Retries the download up to three times after transient failures.

### Line 377

```bash
    --retry-all-errors \
```

Allows curl to retry a wider set of failures, not only its default transient error list.

### Line 378

```bash
    -o "${WORKDIR}/containerd-${CONTAINERD_VERSION}-linux-amd64.tar.gz" \
```

Writes the downloaded content to the specified file instead of stdout.

### Line 379

```bash
    "https://github.com/containerd/containerd/releases/download/v${CONTAINERD_VERSION}/containerd-${CONTAINERD_VERSION}-linux-amd64.tar.gz"
```

Uses the official containerd GitHub release URL for the pinned version.

### Line 381

```bash
# Download the official containerd SHA256 file.
```

Comment describing the next action: **Download the official containerd SHA256 file.**

### Line 382

```bash
curl -fL \
```

Starts a curl download. `-f` fails on HTTP errors, `-L` follows redirects; `-sS` (when present) keeps output quiet but still shows errors.

### Line 383

```bash
    --retry 3 \
```

Retries the download up to three times after transient failures.

### Line 384

```bash
    --retry-all-errors \
```

Allows curl to retry a wider set of failures, not only its default transient error list.

### Line 385

```bash
    -o "${WORKDIR}/containerd-${CONTAINERD_VERSION}-linux-amd64.tar.gz.sha256sum" \
```

Writes the downloaded content to the specified file instead of stdout.

### Line 386

```bash
    "https://github.com/containerd/containerd/releases/download/v${CONTAINERD_VERSION}/containerd-${CONTAINERD_VERSION}-linux-amd64.tar.gz.sha256sum"
```

Uses the official containerd GitHub release URL for the pinned version.

### Line 388

```bash
# Verify the containerd archive.
```

Comment describing the next action: **Verify the containerd archive.**

### Line 389

```bash
(
```

Starts a Bash subshell so directory changes inside this block do not affect the parent shell.

### Line 390

```bash
    cd "$WORKDIR"
```

Changes into the temporary download directory inside the subshell.

### Line 391

```bash
    sha256sum -c \
```

Starts SHA256 verification using a checksum file; the following line names the checksum manifest.

### Line 392

```bash
        "containerd-${CONTAINERD_VERSION}-linux-amd64.tar.gz.sha256sum"
```

Specifies the official containerd SHA256 checksum file to validate the downloaded archive.

### Line 393

```bash
)
```

Closes the current Bash associative array, command group, or subshell block.

### Line 395

```bash
# Stop an existing containerd service before replacing binaries.
```

Comment describing the next action: **Stop an existing containerd service before replacing binaries.**

### Line 396

```bash
systemctl stop containerd 2>/dev/null || true
```

Stops an already-running containerd service if present; errors are ignored so first-time installs continue.

### Line 398

```bash
# Extract containerd under /usr/local.
```

Comment describing the next action: **Extract containerd under /usr/local.**

### Line 399

```bash
tar \
```

Installs tar archive handling.

### Line 400

```bash
    -C /usr/local \
```

Extracts the following archive under `/usr/local`, placing containerd binaries in `/usr/local/bin`.

### Line 401

```bash
    -xzf "${WORKDIR}/containerd-${CONTAINERD_VERSION}-linux-amd64.tar.gz"
```

Extracts a gzip-compressed tar archive from the specified file.

# runc 1.5.1

Downloads and verifies the low-level OCI runtime `runc`, then installs it at a fixed path.

### Line 404

```bash
# ============================================================
```

Visual separator used only to make the script easier to read.

### Line 405

```bash
# runc 1.5.1
```

Comment describing the next action: **runc 1.5.1**

### Line 406

```bash
# ============================================================
```

Visual separator used only to make the script easier to read.

### Line 408

```bash
# Download runc 1.5.1.
```

Comment describing the next action: **Download runc 1.5.1.**

### Line 409

```bash
curl -fL \
```

Starts a curl download. `-f` fails on HTTP errors, `-L` follows redirects; `-sS` (when present) keeps output quiet but still shows errors.

### Line 410

```bash
    --retry 3 \
```

Retries the download up to three times after transient failures.

### Line 411

```bash
    --retry-all-errors \
```

Allows curl to retry a wider set of failures, not only its default transient error list.

### Line 412

```bash
    -o "${WORKDIR}/runc.amd64" \
```

Writes the downloaded content to the specified file instead of stdout.

### Line 413

```bash
    "https://github.com/opencontainers/runc/releases/download/v${RUNC_VERSION}/runc.amd64"
```

Uses the official runc GitHub release URL for the pinned version.

### Line 415

```bash
# Verify the published runc SHA256.
```

Comment describing the next action: **Verify the published runc SHA256.**

### Line 416

```bash
echo "${RUNC_AMD64_SHA256}  ${WORKDIR}/runc.amd64" \
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 417

```bash
    | sha256sum -c -
```

Feeds that generated checksum line to `sha256sum -c`, with `-` meaning read the checksum from stdin.

### Line 419

```bash
# Install runc.
```

Comment describing the next action: **Install runc.**

### Line 420

```bash
install \
```

Starts an `install` command, which copies a file while setting permissions.

### Line 421

```bash
    -m 0755 \
```

Sets executable permissions `0755`: owner can write; everyone can read/execute.

### Line 422

```bash
    "${WORKDIR}/runc.amd64" \
```

Specifies the verified downloaded runc binary as the source file.

### Line 423

```bash
    /usr/local/sbin/runc
```

Specifies the final runc installation path.

# containerd systemd service

Creates the systemd unit that starts containerd, restarts it on failure, gives it cgroup delegation and protects it strongly from the OOM killer.

### Line 426

```bash
# ============================================================
```

Visual separator used only to make the script easier to read.

### Line 427

```bash
# containerd systemd service
```

Comment describing the next action: **containerd systemd service**

### Line 428

```bash
# ============================================================
```

Visual separator used only to make the script easier to read.

### Line 430

```bash
# Create the containerd service.
```

Comment describing the next action: **Create the containerd service.**

### Line 431

```bash
cat > /etc/systemd/system/containerd.service <<'EOF'
```

Starts a heredoc that writes a custom systemd service unit for containerd.

### Line 432

```bash
[Unit]
```

Starts the systemd unit metadata/dependency section.

### Line 433

```bash
Description=containerd container runtime
```

Human-readable service description shown by systemctl.

### Line 434

```bash
Documentation=https://containerd.io
```

Adds a documentation URL to the systemd unit metadata.

### Line 435

```bash
After=network.target dbus.service
```

Orders containerd after basic networking and D-Bus startup.

### Line 437

```bash
[Service]
```

Starts the systemd service-behavior section.

### Line 438

```bash
ExecStartPre=-/sbin/modprobe overlay
```

Tries to load `overlay` before containerd; the leading `-` tells systemd not to fail the service if modprobe fails.

### Line 439

```bash
ExecStart=/usr/local/bin/containerd
```

Starts the manually installed containerd binary.

### Line 441

```bash
Type=notify
```

Tells systemd that containerd will notify systemd when startup is complete.

### Line 442

```bash
Delegate=yes
```

Allows containerd to manage cgroup subtrees needed for containers.

### Line 443

```bash
KillMode=process
```

When stopping the service, systemd targets the main process rather than killing the entire cgroup tree directly.

### Line 445

```bash
Restart=always
```

Restarts containerd whenever it exits.

### Line 446

```bash
RestartSec=5
```

Waits five seconds before restarting containerd.

### Line 448

```bash
LimitNPROC=infinity
```

Removes the process-count limit for the service.

### Line 449

```bash
LimitCORE=infinity
```

Allows unlimited core-dump size.

### Line 450

```bash
LimitNOFILE=infinity
```

Removes the open-file limit at the unit level.

### Line 451

```bash
TasksMax=infinity
```

Removes systemd's task/thread limit for containerd.

### Line 452

```bash
OOMScoreAdjust=-999
```

Makes containerd extremely unlikely to be selected by the Linux OOM killer.

### Line 454

```bash
[Install]
```

Starts the systemd installation/enablement section.

### Line 455

```bash
WantedBy=multi-user.target
```

Makes `systemctl enable` start containerd during normal multi-user boot.

### Line 456

```bash
EOF
```

Ends the current Bash heredoc.

# containerd config v3

Generates containerd 2.x configuration, patches the CRI runc runtime to use systemd cgroups and the manually installed runc binary, starts containerd, then verifies the critical settings.

### Line 459

```bash
# -----------------------------
```

Visual separator used only to make the script easier to read.

### Line 460

```bash
# containerd config v3
```

Comment describing the next action: **containerd config v3**

### Line 461

```bash
# -----------------------------
```

Visual separator used only to make the script easier to read.

### Line 463

```bash
# Create containerd configuration directory.
```

Comment describing the next action: **Create containerd configuration directory.**

### Line 464

```bash
install -d -m 0755 /etc/containerd
```

Creates `/etc/containerd` if needed with directory permissions `0755`.

### Line 466

```bash
# Back up an existing config if one is present.
```

Comment describing the next action: **Back up an existing config if one is present.**

### Line 467

```bash
if [[ -f /etc/containerd/config.toml ]]; then
```

Checks whether an older containerd config exists before backing it up.

### Line 468

```bash
    cp -a \
```

Starts a metadata-preserving copy command; the next lines provide source and destination.

### Line 469

```bash
        /etc/containerd/config.toml \
```

Uses the current containerd config as the backup source.

### Line 470

```bash
        "/etc/containerd/config.toml.pre-k8s-${BACKUP_TS}"
```

Writes the backup with this run's timestamp so previous configuration can be restored.

### Line 471

```bash
fi
```

Ends the current Bash `if` statement.

### Line 473

```bash
# Generate containerd 2.x native configuration.
```

Comment describing the next action: **Generate containerd 2.x native configuration.**

### Line 474

```bash
containerd config default > /etc/containerd/config.toml
```

Generates containerd's native default configuration and saves it as `/etc/containerd/config.toml`.

### Line 476

```bash
# Modify the v3 CRI runc configuration safely.
```

Comment describing the next action: **Modify the v3 CRI runc configuration safely.**

### Line 477

```bash
python3 - /etc/containerd/config.toml <<'PY'
```

Runs an embedded Python program from stdin (`-`) and passes the containerd config path as argument 1.

### Line 478

```bash
from pathlib import Path
```

Imports Python's `Path` helper for file reading/writing.

### Line 479

```bash
import re
```

Imports Python regular expressions, used to find and replace config settings.

### Line 480

```bash
import sys
```

Imports access to command-line arguments.

### Line 482

```bash
path = Path(sys.argv[1])
```

Builds a `Path` object from the first argument: `/etc/containerd/config.toml`.

### Line 483

```bash
text = path.read_text()
```

Reads the entire containerd TOML file into a Python string.

### Line 485

```bash
if not re.search(r'^version\s*=\s*3\s*$', text, re.MULTILINE):
```

Checks that the generated containerd config explicitly says `version = 3`; otherwise the script stops.

### Line 486

```bash
    raise SystemExit("ERROR: containerd config is not version 3")
```

Aborts the embedded Python program with a clear error when the config format is not v3.

### Line 488

```bash
section = (
```

Starts construction of the exact TOML section name for runc runtime options.

### Line 489

```bash
    "[plugins.'io.containerd.cri.v1.runtime'."
```

Contains part of the containerd CRI v1 runtime section path.

### Line 490

```bash
    "containerd.runtimes.runc.options]"
```

Specifies the exact runc runtime-options section to locate.

### Line 491

```bash
)
```

Closes the current Bash associative array, command group, or subshell block.

### Line 493

```bash
start = text.find(section)
```

Finds the starting byte/character position of the target runc options section.

### Line 495

```bash
if start < 0:
```

Checks whether the expected runc runtime section was missing.

### Line 496

```bash
    raise SystemExit(
```

Stops the Python patcher with an explanatory error.

### Line 497

```bash
        "ERROR: io.containerd.cri.v1.runtime runc section not found"
```

This line is part of the surrounding multi-line command/block and supplies an argument, path, delimiter, or control-flow element used by that operation.

### Line 498

```bash
    )
```

Closes the current Bash associative array, command group, or subshell block.

### Line 500

```bash
end = text.find("\n[", start + len(section))
```

Finds the beginning of the next TOML section so only the runc options block is edited.

### Line 502

```bash
if end < 0:
```

Handles the case where the target section is the final section in the file.

### Line 503

```bash
    end = len(text)
```

Uses the end of the whole file as the section boundary.

### Line 505

```bash
body = text[start:end]
```

Extracts only the target runc options section into `body`.

### Line 507

```bash
if re.search(r'^\s*SystemdCgroup\s*=', body, re.MULTILINE):
```

Checks whether `SystemdCgroup` already exists in the target section.

### Line 508

```bash
    body = re.sub(
```

Starts a regex replacement in the target section.

### Line 509

```bash
        r'^(\s*SystemdCgroup\s*=\s*).+$',
```

Regex-matches the existing `SystemdCgroup = ...` assignment.

### Line 510

```bash
        r'\1true',
```

Keeps the original setting name/spacing (`\1`) and replaces only its value with `true`.

### Line 511

```bash
        body,
```

Applies the regex replacement to the extracted target section.

### Line 512

```bash
        flags=re.MULTILINE,
```

Makes `^` and `$` work per line while matching the multi-line TOML section.

### Line 513

```bash
    )
```

Closes the current Bash associative array, command group, or subshell block.

### Line 514

```bash
else:
```

Runs the following Python branch when the preceding condition is false.

### Line 515

```bash
    body += "\n  SystemdCgroup = true\n"
```

Adds `SystemdCgroup = true` if the setting was not already present.

### Line 517

```bash
if re.search(r'^\s*BinaryName\s*=', body, re.MULTILINE):
```

Checks whether the runc `BinaryName` setting already exists.

### Line 518

```bash
    body = re.sub(
```

Starts a regex replacement in the target section.

### Line 519

```bash
        r'^(\s*BinaryName\s*=\s*).+$',
```

Regex-matches the existing runc `BinaryName = ...` assignment.

### Line 520

```bash
        r"\1'/usr/local/sbin/runc'",
```

Rewrites `BinaryName` so containerd launches the manually installed `/usr/local/sbin/runc`.

### Line 521

```bash
        body,
```

Applies the regex replacement to the extracted target section.

### Line 522

```bash
        flags=re.MULTILINE,
```

Makes `^` and `$` work per line while matching the multi-line TOML section.

### Line 523

```bash
    )
```

Closes the current Bash associative array, command group, or subshell block.

### Line 524

```bash
else:
```

Runs the following Python branch when the preceding condition is false.

### Line 525

```bash
    body += "  BinaryName = '/usr/local/sbin/runc'\n"
```

Adds the `BinaryName` setting if it does not already exist.

### Line 527

```bash
text = text[:start] + body + text[end:]
```

Rebuilds the complete config using the patched target section.

### Line 529

```bash
path.write_text(text)
```

Writes the patched configuration back to `/etc/containerd/config.toml`.

### Line 530

```bash
PY
```

Ends the embedded Python heredoc.

### Line 532

```bash
# Reload systemd units.
```

Comment describing the next action: **Reload systemd units.**

### Line 533

```bash
systemctl daemon-reload
```

Reloads systemd unit definitions so the newly written containerd service is recognized.

### Line 535

```bash
# Enable and start containerd.
```

Comment describing the next action: **Enable and start containerd.**

### Line 536

```bash
systemctl enable --now containerd
```

Starts containerd immediately and enables it at boot.

### Line 538

```bash
# Verify containerd service.
```

Comment describing the next action: **Verify containerd service.**

### Line 539

```bash
systemctl is-active --quiet containerd || {
```

Checks containerd's systemd state without normal output; the error block runs if it is not active.

### Line 540

```bash
    echo "ERROR: containerd is not running."
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 541

```bash
    journalctl -u containerd -n 100 --no-pager
```

Prints the latest 100 containerd service log lines to help diagnose startup failure.

### Line 542

```bash
    exit 1
```

This line is part of the surrounding multi-line command/block and supplies an argument, path, delimiter, or control-flow element used by that operation.

### Line 543

```bash
}
```

Closes the current Bash brace block, such as an error handler or function.

### Line 545

```bash
# Verify containerd version.
```

Comment describing the next action: **Verify containerd version.**

### Line 546

```bash
containerd --version
```

Prints the installed containerd version.

### Line 548

```bash
# Verify runc version.
```

Comment describing the next action: **Verify runc version.**

### Line 549

```bash
runc --version
```

Prints the installed runc version.

### Line 551

```bash
# Verify native containerd config version 3.
```

Comment describing the next action: **Verify native containerd config version 3.**

### Line 552

```bash
grep '^version' /etc/containerd/config.toml
```

Prints the containerd config version line so you can confirm it is v3.

### Line 554

```bash
# Verify the new CRI runtime plugin.
```

Comment describing the next action: **Verify the new CRI runtime plugin.**

### Line 555

```bash
containerd config dump \
```

Starts a check against containerd's fully resolved live configuration.

### Line 556

```bash
    | grep 'io.containerd.cri.v1.runtime' \
```

Contains part of the containerd CRI v1 runtime section path.

### Line 557

```bash
    >/dev/null || {
```

Suppresses successful grep output and starts an error block if the check fails.

### Line 558

```bash
        echo "ERROR: io.containerd.cri.v1.runtime is missing."
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 559

```bash
        exit 1
```

This line is part of the surrounding multi-line command/block and supplies an argument, path, delimiter, or control-flow element used by that operation.

### Line 560

```bash
    }
```

Closes the current Bash brace block, such as an error handler or function.

### Line 562

```bash
# Verify SystemdCgroup.
```

Comment describing the next action: **Verify SystemdCgroup.**

### Line 563

```bash
grep -A40 \
```

Starts a check that prints the target section plus 40 following lines for inspection by the next grep.

### Line 564

```bash
    "io.containerd.cri.v1.runtime'.containerd.runtimes.runc.options" \
```

Contains part of the containerd CRI v1 runtime section path.

### Line 565

```bash
    /etc/containerd/config.toml \
```

Uses the current containerd config as the backup source.

### Line 566

```bash
    | grep 'SystemdCgroup = true' \
```

Confirms the target runtime section actually contains `SystemdCgroup = true`.

### Line 567

```bash
    >/dev/null || {
```

Suppresses successful grep output and starts an error block if the check fails.

### Line 568

```bash
        echo "ERROR: SystemdCgroup=true is missing."
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 569

```bash
        exit 1
```

This line is part of the surrounding multi-line command/block and supplies an argument, path, delimiter, or control-flow element used by that operation.

### Line 570

```bash
    }
```

Closes the current Bash brace block, such as an error handler or function.

# Kubernetes 1.35.6 packages

Adds the Kubernetes v1.35 apt repository, verifies the exact package revision exists, installs kubelet/kubeadm/kubectl/cri-tools, holds them, and enables kubelet.

### Line 573

```bash
# ============================================================
```

Visual separator used only to make the script easier to read.

### Line 574

```bash
# Kubernetes 1.35.6 packages
```

Comment describing the next action: **Kubernetes 1.35.6 packages**

### Line 575

```bash
# ============================================================
```

Visual separator used only to make the script easier to read.

### Line 577

```bash
# Create apt keyring directory.
```

Comment describing the next action: **Create apt keyring directory.**

### Line 578

```bash
install -d -m 0755 /etc/apt/keyrings
```

Creates apt's keyring directory with normal executable/readable directory permissions.

### Line 580

```bash
# Download Kubernetes v1.35 repository signing key.
```

Comment describing the next action: **Download Kubernetes v1.35 repository signing key.**

### Line 581

```bash
curl -fsSL \
```

Starts a curl download. `-f` fails on HTTP errors, `-L` follows redirects; `-sS` (when present) keeps output quiet but still shows errors.

### Line 582

```bash
    "https://pkgs.k8s.io/core:/stable:/${K8S_MINOR}/deb/Release.key" \
```

Downloads the official signing key for the pinned Kubernetes minor repository.

### Line 583

```bash
    -o "${WORKDIR}/kubernetes-release.key"
```

Writes the downloaded content to the specified file instead of stdout.

### Line 585

```bash
# Convert the Kubernetes key to apt keyring format.
```

Comment describing the next action: **Convert the Kubernetes key to apt keyring format.**

### Line 586

```bash
gpg \
```

Installs GnuPG, used to convert/handle the Kubernetes repository signing key.

### Line 587

```bash
    --dearmor \
```

Converts the ASCII-armored signing key into apt's binary keyring format.

### Line 588

```bash
    --yes \
```

Allows GPG to overwrite the destination keyring without asking.

### Line 589

```bash
    -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg \
```

Writes the downloaded content to the specified file instead of stdout.

### Line 590

```bash
    "${WORKDIR}/kubernetes-release.key"
```

Specifies the downloaded Kubernetes Release.key as GPG input.

### Line 592

```bash
# Allow apt to read the keyring.
```

Comment describing the next action: **Allow apt to read the keyring.**

### Line 593

```bash
chmod 0644 /etc/apt/keyrings/kubernetes-apt-keyring.gpg
```

Sets the keyring readable by apt and writable only by root.

### Line 595

```bash
# Configure the Kubernetes 1.35 repository.
```

Comment describing the next action: **Configure the Kubernetes 1.35 repository.**

### Line 596

```bash
cat > /etc/apt/sources.list.d/kubernetes.list <<EOF
```

Starts a heredoc that writes the Kubernetes apt repository definition.

### Line 597

```bash
deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/${K8S_MINOR}/deb/ /
```

Adds the Kubernetes stable repository and restricts trust to the specific Kubernetes keyring.

### Line 598

```bash
EOF
```

Ends the current Bash heredoc.

### Line 600

```bash
# Set normal permissions on the repository file.
```

Comment describing the next action: **Set normal permissions on the repository file.**

### Line 601

```bash
chmod 0644 /etc/apt/sources.list.d/kubernetes.list
```

Sets normal read permissions on the apt source file.

### Line 603

```bash
# Refresh apt after adding Kubernetes repository.
```

Comment describing the next action: **Refresh apt after adding Kubernetes repository.**

### Line 604

```bash
apt-get update
```

Refreshes apt package metadata from all configured repositories.

### Line 606

```bash
# Find the exact Debian package revision for Kubernetes 1.35.6.
```

Comment describing the next action: **Find the exact Debian package revision for Kubernetes 1.35.6.**

### Line 607

```bash
K8S_PKG_VERSION="1.35.6-1.1"
```

Pins the exact Debian package revision for kubeadm, kubelet and kubectl.

### Line 609

```bash
# Save available kubeadm versions to a file so pipefail cannot interfere with validation.
```

Comment describing the next action: **Save available kubeadm versions to a file so pipefail cannot interfere with validation.**

### Line 610

```bash
apt-cache madison kubeadm > /tmp/kubeadm-available-versions.txt
```

Writes every apt-visible kubeadm version to a temporary file for exact-version validation.

### Line 612

```bash
# Refuse to continue unless the exact kubeadm package revision is available.
```

Comment describing the next action: **Refuse to continue unless the exact kubeadm package revision is available.**

### Line 613

```bash
grep -Fq "| ${K8S_PKG_VERSION} |" /tmp/kubeadm-available-versions.txt || {
```

Checks literally (`-F`) and quietly (`-q`) that the exact kubeadm package revision exists.

### Line 614

```bash
    echo "ERROR: kubeadm ${K8S_PKG_VERSION} is not available."
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 615

```bash
    cat /tmp/kubeadm-available-versions.txt
```

Prints available kubeadm versions when the exact pinned package is missing.

### Line 616

```bash
    exit 1
```

This line is part of the surrounding multi-line command/block and supplies an argument, path, delimiter, or control-flow element used by that operation.

### Line 617

```bash
}
```

Closes the current Bash brace block, such as an error handler or function.

### Line 619

```bash
# Save available kubelet versions for exact-version validation.
```

Comment describing the next action: **Save available kubelet versions for exact-version validation.**

### Line 620

```bash
apt-cache madison kubelet > /tmp/kubelet-available-versions.txt
```

Writes every apt-visible kubelet version to a temporary file.

### Line 622

```bash
# Refuse to continue unless the exact kubelet package revision is available.
```

Comment describing the next action: **Refuse to continue unless the exact kubelet package revision is available.**

### Line 623

```bash
grep -Fq "| ${K8S_PKG_VERSION} |" /tmp/kubelet-available-versions.txt || {
```

Checks that the exact kubelet package revision exists.

### Line 624

```bash
    echo "ERROR: kubelet ${K8S_PKG_VERSION} is not available."
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 625

```bash
    cat /tmp/kubelet-available-versions.txt
```

Prints available kubelet versions when validation fails.

### Line 626

```bash
    exit 1
```

This line is part of the surrounding multi-line command/block and supplies an argument, path, delimiter, or control-flow element used by that operation.

### Line 627

```bash
}
```

Closes the current Bash brace block, such as an error handler or function.

### Line 629

```bash
# Save available kubectl versions for exact-version validation.
```

Comment describing the next action: **Save available kubectl versions for exact-version validation.**

### Line 630

```bash
apt-cache madison kubectl > /tmp/kubectl-available-versions.txt
```

Writes every apt-visible kubectl version to a temporary file.

### Line 632

```bash
# Refuse to continue unless the exact kubectl package revision is available.
```

Comment describing the next action: **Refuse to continue unless the exact kubectl package revision is available.**

### Line 633

```bash
grep -Fq "| ${K8S_PKG_VERSION} |" /tmp/kubectl-available-versions.txt || {
```

Checks that the exact kubectl package revision exists.

### Line 634

```bash
    echo "ERROR: kubectl ${K8S_PKG_VERSION} is not available."
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 635

```bash
    cat /tmp/kubectl-available-versions.txt
```

Prints available kubectl versions when validation fails.

### Line 636

```bash
    exit 1
```

This line is part of the surrounding multi-line command/block and supplies an argument, path, delimiter, or control-flow element used by that operation.

### Line 637

```bash
}
```

Closes the current Bash brace block, such as an error handler or function.

### Line 639

```bash
# Show exactly which Kubernetes Debian package revision will be installed.
```

Comment describing the next action: **Show exactly which Kubernetes Debian package revision will be installed.**

### Line 640

```bash
echo "Kubernetes apt package version: ${K8S_PKG_VERSION}"
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 642

```bash
# Remove old package holds if this VM was partially prepared earlier.
```

Comment describing the next action: **Remove old package holds if this VM was partially prepared earlier.**

### Line 643

```bash
apt-mark unhold \
```

Starts removing apt holds from Kubernetes packages so an earlier partial setup cannot block the pinned install.

### Line 644

```bash
    kubelet \
```

Names `kubelet` as one of the packages affected by the surrounding apt hold/unhold command.

### Line 645

```bash
    kubeadm \
```

Names `kubeadm` as one of the packages affected by the surrounding apt hold/unhold command.

### Line 646

```bash
    kubectl \
```

Names `kubectl` as one of the packages affected by the surrounding apt hold/unhold command.

### Line 647

```bash
    >/dev/null 2>&1 || true
```

Suppresses output/errors and deliberately ignores failure, useful if the packages were not held before.

### Line 649

```bash
# Install exact Kubernetes 1.35.6 components.
```

Comment describing the next action: **Install exact Kubernetes 1.35.6 components.**

### Line 650

```bash
DEBIAN_FRONTEND=noninteractive apt-get install -y \
```

Starts a non-interactive apt install so no package prompts can pause the automation.

### Line 651

```bash
    kubelet="${K8S_PKG_VERSION}" \
```

Requests the exact pinned kubelet Debian revision.

### Line 652

```bash
    kubeadm="${K8S_PKG_VERSION}" \
```

Requests the exact pinned kubeadm Debian revision.

### Line 653

```bash
    kubectl="${K8S_PKG_VERSION}" \
```

Requests the exact pinned kubectl Debian revision.

### Line 654

```bash
    cri-tools="${CRI_TOOLS_PKG_VERSION}"
```

Requests the exact pinned `cri-tools` Debian revision.

### Line 656

```bash
# Hold Kubernetes components at the chosen patch release.
```

Comment describing the next action: **Hold Kubernetes components at the chosen patch release.**

### Line 657

```bash
apt-mark hold \
```

Starts placing apt holds on Kubernetes-related packages to prevent unintended automatic upgrades.

### Line 658

```bash
    kubelet \
```

Names `kubelet` as one of the packages affected by the surrounding apt hold/unhold command.

### Line 659

```bash
    kubeadm \
```

Names `kubeadm` as one of the packages affected by the surrounding apt hold/unhold command.

### Line 660

```bash
    kubectl \
```

Names `kubectl` as one of the packages affected by the surrounding apt hold/unhold command.

### Line 661

```bash
    cri-tools \
```

Names `cri-tools` as one of the packages affected by the surrounding apt hold/unhold command.

### Line 662

```bash
    kubernetes-cni
```

Names `kubernetes-cni` as one of the packages affected by the surrounding apt hold/unhold command.

### Line 664

```bash
# Enable kubelet at boot.
```

Comment describing the next action: **Enable kubelet at boot.**

### Line 665

```bash
systemctl enable kubelet
```

Enables kubelet at boot. It may keep restarting until kubeadm later writes its final configuration; that is expected on a prepared node.

# CNI plugins 1.9.1

Installs CNI plugin binaries manually after apt so the chosen version is the final version in `/opt/cni/bin`, then verifies the bridge plugin version.

### Line 667

```bash
# ============================================================
```

Visual separator used only to make the script easier to read.

### Line 668

```bash
# CNI plugins 1.9.1
```

Comment describing the next action: **CNI plugins 1.9.1**

### Line 669

```bash
# ============================================================
```

Visual separator used only to make the script easier to read.

### Line 671

```bash
# Kubernetes' kubelet package installs kubernetes-cni as a dependency.
```

Comment describing the next action: **Kubernetes' kubelet package installs kubernetes-cni as a dependency.**

### Line 672

```bash
# That package currently places CNI 1.8.0 binaries in /opt/cni/bin.
```

Comment describing the next action: **That package currently places CNI 1.8.0 binaries in /opt/cni/bin.**

### Line 673

```bash
# Therefore install our explicitly selected CNI 1.9.1 AFTER apt.
```

Comment describing the next action: **Therefore install our explicitly selected CNI 1.9.1 AFTER apt.**

### Line 675

```bash
# Download the exact CNI plugin archive.
```

Comment describing the next action: **Download the exact CNI plugin archive.**

### Line 676

```bash
curl -fL \
```

Starts a curl download. `-f` fails on HTTP errors, `-L` follows redirects; `-sS` (when present) keeps output quiet but still shows errors.

### Line 677

```bash
    --retry 3 \
```

Retries the download up to three times after transient failures.

### Line 678

```bash
    --retry-all-errors \
```

Allows curl to retry a wider set of failures, not only its default transient error list.

### Line 679

```bash
    -o "${WORKDIR}/cni-plugins-linux-amd64-v${CNI_VERSION}.tgz" \
```

Writes the downloaded content to the specified file instead of stdout.

### Line 680

```bash
    "https://github.com/containernetworking/plugins/releases/download/v${CNI_VERSION}/cni-plugins-linux-amd64-v${CNI_VERSION}.tgz"
```

Uses the official CNI plugins GitHub release URL for the pinned version.

### Line 682

```bash
# Download the official checksum for the exact CNI archive.
```

Comment describing the next action: **Download the official checksum for the exact CNI archive.**

### Line 683

```bash
curl -fL \
```

Starts a curl download. `-f` fails on HTTP errors, `-L` follows redirects; `-sS` (when present) keeps output quiet but still shows errors.

### Line 684

```bash
    --retry 3 \
```

Retries the download up to three times after transient failures.

### Line 685

```bash
    --retry-all-errors \
```

Allows curl to retry a wider set of failures, not only its default transient error list.

### Line 686

```bash
    -o "${WORKDIR}/cni-plugins-linux-amd64-v${CNI_VERSION}.tgz.sha256" \
```

Writes the downloaded content to the specified file instead of stdout.

### Line 687

```bash
    "https://github.com/containernetworking/plugins/releases/download/v${CNI_VERSION}/cni-plugins-linux-amd64-v${CNI_VERSION}.tgz.sha256"
```

Uses the official CNI plugins GitHub release URL for the pinned version.

### Line 689

```bash
# Verify the CNI download before installing any binary.
```

Comment describing the next action: **Verify the CNI download before installing any binary.**

### Line 690

```bash
(
```

Starts a Bash subshell so directory changes inside this block do not affect the parent shell.

### Line 691

```bash
    cd "$WORKDIR"
```

Changes into the temporary download directory inside the subshell.

### Line 693

```bash
    sha256sum -c \
```

Starts SHA256 verification using a checksum file; the following line names the checksum manifest.

### Line 694

```bash
        "cni-plugins-linux-amd64-v${CNI_VERSION}.tgz.sha256"
```

Specifies the official CNI checksum file to validate the downloaded archive.

### Line 695

```bash
)
```

Closes the current Bash associative array, command group, or subshell block.

### Line 697

```bash
# Ensure the standard CNI binary directory exists.
```

Comment describing the next action: **Ensure the standard CNI binary directory exists.**

### Line 698

```bash
install -d -m 0755 /opt/cni/bin
```

Ensures the standard CNI binary directory exists.

### Line 700

```bash
# Install CNI 1.9.1 last so kubernetes-cni cannot overwrite it during this run.
```

Comment describing the next action: **Install CNI 1.9.1 last so kubernetes-cni cannot overwrite it during this run.**

### Line 701

```bash
tar \
```

Installs tar archive handling.

### Line 702

```bash
    -C /opt/cni/bin \
```

Extracts the CNI plugin archive directly into `/opt/cni/bin`.

### Line 703

```bash
    -xzf "${WORKDIR}/cni-plugins-linux-amd64-v${CNI_VERSION}.tgz"
```

Extracts a gzip-compressed tar archive from the specified file.

### Line 705

```bash
# Verify the bridge plugin is exactly the selected CNI version.
```

Comment describing the next action: **Verify the bridge plugin is exactly the selected CNI version.**

### Line 706

```bash
CNI_ACTUAL_VERSION="$(
```

Starts command substitution that reads the installed CNI bridge plugin version.

### Line 707

```bash
    /opt/cni/bin/bridge --version 2>&1 \
```

Runs the installed `bridge` CNI plugin and captures its version output.

### Line 708

```bash
    | sed -n 's/^CNI bridge plugin v//p' \
```

Removes the fixed text prefix and prints only the version number.

### Line 709

```bash
    | head -n1
```

Keeps only the first matching version line.

### Line 710

```bash
)"
```

Ends the command substitution and assigns its output to the variable.

### Line 712

```bash
# Refuse to continue if the selected CNI version was not installed.
```

Comment describing the next action: **Refuse to continue if the selected CNI version was not installed.**

### Line 713

```bash
[[ "${CNI_ACTUAL_VERSION}" == "${CNI_VERSION}" ]] || {
```

Compares the installed CNI version with the pinned version and aborts if they differ.

### Line 714

```bash
    echo "ERROR: Expected CNI ${CNI_VERSION}; found ${CNI_ACTUAL_VERSION:-unknown}."
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 715

```bash
    exit 1
```

This line is part of the surrounding multi-line command/block and supplies an argument, path, delimiter, or control-flow element used by that operation.

### Line 716

```bash
}
```

Closes the current Bash brace block, such as an error handler or function.

### Line 718

```bash
# Show the final CNI version.
```

Comment describing the next action: **Show the final CNI version.**

### Line 719

```bash
echo "CNI plugins: ${CNI_ACTUAL_VERSION}"
```

Prints the quoted status, error, version, or detected-node information to the terminal.

# crictl

Points `crictl` at containerd's CRI socket and checks that the CRI endpoint is responding.

### Line 723

```bash
# -----------------------------
```

Visual separator used only to make the script easier to read.

### Line 724

```bash
# crictl
```

Comment describing the next action: **crictl**

### Line 725

```bash
# -----------------------------
```

Visual separator used only to make the script easier to read.

### Line 727

```bash
# Configure crictl to use containerd.
```

Comment describing the next action: **Configure crictl to use containerd.**

### Line 728

```bash
cat > /etc/crictl.yaml <<EOF
```

Starts a heredoc that writes crictl's runtime configuration.

### Line 729

```bash
runtime-endpoint: ${CRI_SOCKET}
```

Sets the CRI runtime endpoint to containerd's Unix socket.

### Line 730

```bash
image-endpoint: ${CRI_SOCKET}
```

Uses the same containerd socket for image operations.

### Line 731

```bash
timeout: 10
```

Sets crictl's request timeout to 10 seconds.

### Line 732

```bash
debug: false
```

Keeps verbose crictl debugging disabled by default.

### Line 733

```bash
EOF
```

Ends the current Bash heredoc.

### Line 735

```bash
# Verify the containerd CRI endpoint.
```

Comment describing the next action: **Verify the containerd CRI endpoint.**

### Line 736

```bash
crictl info >/dev/null || {
```

Calls the CRI API through containerd; success proves kubelet tooling can reach the runtime.

### Line 737

```bash
    echo "ERROR: containerd CRI endpoint is not responding."
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 738

```bash
    exit 1
```

This line is part of the surrounding multi-line command/block and supplies an argument, path, delimiter, or control-flow element used by that operation.

### Line 739

```bash
}
```

Closes the current Bash brace block, such as an error handler or function.

# DNS / resolver check

Checks Ubuntu's real systemd-resolved resolver file and verifies that the Kubernetes API DNS name resolves to the external HAProxy IP.

### Line 742

```bash
# -----------------------------
```

Visual separator used only to make the script easier to read.

### Line 743

```bash
# DNS/resolver check
```

Comment describing the next action: **DNS/resolver check**

### Line 744

```bash
# -----------------------------
```

Visual separator used only to make the script easier to read.

### Line 746

```bash
# Ensure the real Ubuntu resolver file exists.
```

Comment describing the next action: **Ensure the real Ubuntu resolver file exists.**

### Line 747

```bash
[[ -s /run/systemd/resolve/resolv.conf ]] || {
```

Checks that systemd-resolved's real resolver file exists and is non-empty (`-s`).

### Line 748

```bash
    echo "ERROR: /run/systemd/resolve/resolv.conf is missing."
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 749

```bash
    exit 1
```

This line is part of the surrounding multi-line command/block and supplies an argument, path, delimiter, or control-flow element used by that operation.

### Line 750

```bash
}
```

Closes the current Bash brace block, such as an error handler or function.

### Line 752

```bash
# Verify the HA API DNS entry.
```

Comment describing the next action: **Verify the HA API DNS entry.**

### Line 753

```bash
getent ahostsv4 "$API_DNS" \
```

Resolves only IPv4 addresses for the configured Kubernetes API DNS name.

### Line 754

```bash
    | awk '{print $1}' \
```

Extracts only the IP-address column from `getent` output.

### Line 755

```bash
    | grep -Fxq "$API_IP" || {
```

Requires an exact whole-line match (`-F -x`) for the expected HAProxy API IP, without printing normal output.

### Line 756

```bash
        echo "ERROR: $API_DNS does not resolve to $API_IP."
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 757

```bash
        exit 1
```

This line is part of the surrounding multi-line command/block and supplies an argument, path, delimiter, or control-flow element used by that operation.

### Line 758

```bash
    }
```

Closes the current Bash brace block, such as an error handler or function.

# Kubernetes version checks

Refuses to continue unless kubeadm, kubelet and kubectl are exactly the pinned Kubernetes version.

### Line 761

```bash
# -----------------------------
```

Visual separator used only to make the script easier to read.

### Line 762

```bash
# Kubernetes version checks
```

Comment describing the next action: **Kubernetes version checks**

### Line 763

```bash
# -----------------------------
```

Visual separator used only to make the script easier to read.

### Line 765

```bash
# Verify kubeadm version.
```

Comment describing the next action: **Verify kubeadm version.**

### Line 766

```bash
[[ "$(kubeadm version -o short)" == "v${K8S_VERSION}" ]] || {
```

Checks that kubeadm reports exactly the pinned Kubernetes version.

### Line 767

```bash
    echo "ERROR: Wrong kubeadm version."
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 768

```bash
    kubeadm version -o short
```

Prints a short kubeadm version string for final verification.

### Line 769

```bash
    exit 1
```

This line is part of the surrounding multi-line command/block and supplies an argument, path, delimiter, or control-flow element used by that operation.

### Line 770

```bash
}
```

Closes the current Bash brace block, such as an error handler or function.

### Line 772

```bash
# Verify kubelet version.
```

Comment describing the next action: **Verify kubelet version.**

### Line 773

```bash
[[ "$(kubelet --version | awk '{print $2}')" == "v${K8S_VERSION}" ]] || {
```

Extracts kubelet's version field and requires it to match the pinned version.

### Line 774

```bash
    echo "ERROR: Wrong kubelet version."
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 775

```bash
    kubelet --version
```

Prints the installed kubelet version.

### Line 776

```bash
    exit 1
```

This line is part of the surrounding multi-line command/block and supplies an argument, path, delimiter, or control-flow element used by that operation.

### Line 777

```bash
}
```

Closes the current Bash brace block, such as an error handler or function.

### Line 779

```bash
# Verify kubectl version.
```

Comment describing the next action: **Verify kubectl version.**

### Line 780

```bash
[[ "$(
```

Starts a multi-line Bash command substitution inside a conditional comparison.

### Line 781

```bash
    kubectl version --client -o json \
```

Asks kubectl for client-only version information in JSON format.

### Line 782

```bash
    | jq -r '.clientVersion.gitVersion'
```

Extracts only kubectl's Git version string, such as `v1.35.6`.

### Line 783

```bash
)" == "v${K8S_VERSION}" ]] || {
```

Compares the extracted kubectl version with the exact pinned version.

### Line 784

```bash
    echo "ERROR: Wrong kubectl version."
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 785

```bash
    kubectl version --client
```

Prints kubectl client version information without contacting a cluster.

### Line 786

```bash
    exit 1
```

This line is part of the surrounding multi-line command/block and supplies an argument, path, delimiter, or control-flow element used by that operation.

### Line 787

```bash
}
```

Closes the current Bash brace block, such as an error handler or function.

# Pre-pull images on masters

Downloads control-plane images only on master nodes, reducing work and network dependency during the later `kubeadm init/join` step.

### Line 790

```bash
# -----------------------------
```

Visual separator used only to make the script easier to read.

### Line 791

```bash
# Pre-pull images on masters
```

Comment describing the next action: **Pre-pull images on masters**

### Line 792

```bash
# -----------------------------
```

Visual separator used only to make the script easier to read.

### Line 794

```bash
# Pre-pull Kubernetes control-plane images only on master nodes.
```

Comment describing the next action: **Pre-pull Kubernetes control-plane images only on master nodes.**

### Line 795

```bash
if [[ "$EXPECTED_HOST" == master-* ]]; then
```

Runs the image pre-pull only when the detected hostname begins with `master-`.

### Line 797

```bash
    # Download the exact v1.35.6 control-plane images through containerd.
```

Comment describing the next action: **Download the exact v1.35.6 control-plane images through containerd.**

### Line 798

```bash
    kubeadm config images pull \
```

Starts downloading Kubernetes control-plane images required by kubeadm.

### Line 799

```bash
        --kubernetes-version "v${K8S_VERSION}" \
```

Forces kubeadm to pull images for the exact pinned Kubernetes version.

### Line 800

```bash
        --cri-socket "$CRI_SOCKET"
```

Tells kubeadm to pull through containerd's CRI socket.

### Line 801

```bash
fi
```

Ends the current Bash `if` statement.

# Final verification

Prints the installed versions, held packages, detected node identity, and a clear completion banner.

### Line 804

```bash
# -----------------------------
```

Visual separator used only to make the script easier to read.

### Line 805

```bash
# Final verification
```

Comment describing the next action: **Final verification**

### Line 806

```bash
# -----------------------------
```

Visual separator used only to make the script easier to read.

### Line 808

```bash
# Print containerd version.
```

Comment describing the next action: **Print containerd version.**

### Line 809

```bash
containerd --version
```

Prints the installed containerd version.

### Line 811

```bash
# Print runc version.
```

Comment describing the next action: **Print runc version.**

### Line 812

```bash
runc --version
```

Prints the installed runc version.

### Line 814

```bash
# Print kubeadm version.
```

Comment describing the next action: **Print kubeadm version.**

### Line 815

```bash
kubeadm version -o short
```

Prints a short kubeadm version string for final verification.

### Line 817

```bash
# Print kubelet version.
```

Comment describing the next action: **Print kubelet version.**

### Line 818

```bash
kubelet --version
```

Prints the installed kubelet version.

### Line 820

```bash
# Print kubectl version.
```

Comment describing the next action: **Print kubectl version.**

### Line 821

```bash
kubectl version --client
```

Prints kubectl client version information without contacting a cluster.

### Line 823

```bash
# Print held Kubernetes packages.
```

Comment describing the next action: **Print held Kubernetes packages.**

### Line 824

```bash
apt-mark showhold \
```

Lists currently held apt packages.

### Line 825

```bash
    | grep -E 'kubeadm|kubelet|kubectl|cri-tools|kubernetes-cni'
```

Filters the hold list to the Kubernetes-related packages that this script expects to be pinned.

### Line 827

```bash
# Print the detected node information.
```

Comment describing the next action: **Print the detected node information.**

### Line 828

```bash
echo
```

Prints a blank line for readable terminal output.

### Line 829

```bash
echo "=========================================="
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 830

```bash
echo " COMMON SETUP COMPLETE"
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 831

```bash
echo
```

Prints a blank line for readable terminal output.

### Line 832

```bash
echo " Node       : ${EXPECTED_HOST}"
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 833

```bash
echo " IP         : ${NODE_IP}"
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 834

```bash
echo " Interface  : ${NODE_IFACE}"
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 835

```bash
echo
```

Prints a blank line for readable terminal output.

### Line 836

```bash
echo " containerd : ${CONTAINERD_VERSION}"
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 837

```bash
echo " runc       : ${RUNC_VERSION}"
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 838

```bash
echo " CNI        : ${CNI_VERSION}"
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 839

```bash
echo " Kubernetes : ${K8S_VERSION}"
```

Prints the quoted status, error, version, or detected-node information to the terminal.

### Line 840

```bash
echo "=========================================="
```

Prints the quoted status, error, version, or detected-node information to the terminal.

# Why the main settings matter

## `SystemdCgroup = true`

Kubelet on modern systemd-based Linux normally uses systemd to manage cgroups. containerd should use the same cgroup manager. Mixing cgroup managers can create resource-management and node-stability problems.

## Why swap is disabled

Kubernetes wants predictable memory accounting and eviction behavior. This script therefore disables swap both immediately (`swapoff -a`) and persistently in `/etc/fstab`.

## Why `br_netfilter` and IP forwarding are enabled

Pods need traffic to move across Linux interfaces, bridges and routes. `br_netfilter` lets bridged packets participate in netfilter rules, while `net.ipv4.ip_forward=1` lets the host forward packets instead of treating them only as local traffic.

## Why the script checks the HA API DNS

Every control-plane and worker node must be able to reach the same stable API endpoint. Here that endpoint is `k8s-api.lab.local -> 192.168.244.52`, where HAProxy forwards traffic to the control-plane nodes.

# Common mistakes / production footguns

1. **Running it on the wrong VM** — the IP inventory check prevents this.
2. **Running it on an already joined node** — the `/etc/kubernetes/kubelet.conf` guard prevents accidental re-preparation.
3. **Wrong VMware gateway** — the script is hard-coded for `192.168.244.2`; it will stop if the lab network changes.
4. **DNS mismatch** — `k8s-api.lab.local` must resolve exactly to `192.168.244.52`.
5. **Automatic package upgrades** — apt holds protect the selected Kubernetes package versions.
6. **containerd/runc mismatch** — the script explicitly points containerd to `/usr/local/sbin/runc` and checks the config.
7. **CNI package overwrite** — the upstream CNI archive is installed *after* apt so the selected `1.9.1` binaries remain final.
8. **`swapon --show` is informational** — it prints active swap but does not fail the script if something still appears. For a stricter production guard, explicitly test that the output is empty.
9. **UFW is disabled entirely** — okay for this isolated lab design, but a production cluster should use an intentional firewall/security-group policy instead of blindly disabling host firewalling.
10. **Manual binaries under `/usr/local` are outside apt ownership** — upgrades/removals must be managed carefully because apt will not track these files.

# What should happen after this script

After this common setup succeeds on all five nodes:

```text
master-1  -> kubeadm init
master-2  -> kubeadm join --control-plane
master-3  -> kubeadm join --control-plane
node-1    -> kubeadm join
node-2    -> kubeadm join
then       -> install Cilium / chosen cluster CNI
finally    -> verify nodes, etcd, API HA and workloads
```

# Short summary

This script is the **host preparation layer**. It does not create the Kubernetes cluster by itself. Its job is to make every VM consistent and ready so the later kubeadm bootstrap/join steps behave predictably.
