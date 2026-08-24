#!/usr/bin/env bash
set -Eeuo pipefail
trap 'echo "ERROR: line $LINENO: command failed: $BASH_COMMAND" >&2' ERR

BASE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
BACKUP_SCRIPT="${BASE_DIR}/06-etcd-backup.sh"
SERVICE_FILE="${BASE_DIR}/etcd-backup.service"
TIMER_FILE="${BASE_DIR}/etcd-backup.timer"
EXPECTED_IPS=("192.168.244.135" "192.168.244.136" "192.168.244.51")

# Refuse to run without root privileges.
[[ ${EUID} -eq 0 ]] || { echo "ERROR: run as root." >&2; exit 1; }

# Require an explicit opt-in because this creates and enables a persistent timer.
[[ "${CONFIRM_BACKUP_TIMER_INSTALL:-}" == "YES" ]] || { echo "ERROR: set CONFIRM_BACKUP_TIMER_INSTALL=YES after reviewing this script." >&2; exit 1; }

# Refuse to install the timer on anything other than a stacked-etcd control-plane node.
NODE_IP=""
for ipaddr in "${EXPECTED_IPS[@]}"; do
  if ip -o -4 addr show scope global | awk '{print $4}' | grep -Eq "^${ipaddr//./\.}/"; then
    NODE_IP="${ipaddr}"
    break
  fi
done

# Stop if no approved control-plane address was found.
[[ -n "${NODE_IP}" ]] || { echo "ERROR: this is not an approved control-plane node." >&2; exit 1; }

# Detect the VMware interface that owns this control-plane IP at runtime.
NODE_IFACE="$(ip -o -4 addr show scope global | awk -v ip="${NODE_IP}" '$4 ~ ("^" ip "/") {print $2; exit}')"

# Refuse an unexpected NIC name rather than silently operating on another network.
[[ "${NODE_IFACE}" == "ens33" || "${NODE_IFACE}" == "ens160" ]] || { echo "ERROR: detected interface ${NODE_IFACE}; expected ens33 or ens160." >&2; exit 1; }

# Verify all unit and script sources exist before changing systemd.
[[ -s "${BACKUP_SCRIPT}" && -s "${SERVICE_FILE}" && -s "${TIMER_FILE}" ]] || { echo "ERROR: backup script or systemd unit is missing." >&2; exit 1; }

# Install the backup script into the system path.
install -m 0750 "${BACKUP_SCRIPT}" /usr/local/sbin/etcd-backup.sh

# Install the systemd service unit.
install -m 0644 "${SERVICE_FILE}" /etc/systemd/system/etcd-backup.service

# Install the systemd timer unit.
install -m 0644 "${TIMER_FILE}" /etc/systemd/system/etcd-backup.timer

# Reload systemd so it sees the new units.
systemctl daemon-reload

# Enable and start the persistent backup timer.
systemctl enable --now etcd-backup.timer

# Show the next scheduled execution time.
systemctl list-timers etcd-backup.timer --all

# Print the detected interface for operator verification.
echo "Backup timer installed on ${NODE_IP} via ${NODE_IFACE}."
