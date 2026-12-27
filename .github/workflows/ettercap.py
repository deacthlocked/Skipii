#!/usr/bin/env bash
set -euo pipefail

IFACE="${1:-eth0}"
LOG_DIR="${2:-./bettercap-logs}"
mkdir -p "$LOG_DIR"

CAPLET="$(mktemp /tmp/audit.XXXXXX.cap)"
cleanup() {
  rm -f "$CAPLET"
}
trap cleanup EXIT

cat <<EOF > "$CAPLET"
set net.sniff.output ${LOG_DIR}/capture.pcap
set net.sniff.verbose false
net.recon on
net.sniff on
EOF

sudo bettercap -iface "$IFACE" -caplet "$CAPLET" -no-interactive \
  | tee "${LOG_DIR}/session.log"
