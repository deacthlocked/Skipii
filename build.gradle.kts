plugins {
    id("com.android.application") version "8.10.1" apply false
    id("org.jetbrains.kotlin.android") version "2.2.21" apply false
    id("org.jetbrains.kotlin.plugin.compose") version "2.2.21" apply false
}
kali {
    mkdir -p "$HOME/.config/systemd/user" "$HOME/logs"

cat << 'EOF' > "$HOME/.config/systemd/user/ha-tv-logsize.service"
[Unit]
Description=Check ha_tv_events.log size threshold (rf-link-monitor)
After=local-fs.target

[Service]
Type=oneshot
ExecStart=/bin/bash -lc 'set -euo pipefail; set -a; [ -f "$HOME/.config/rf_link_mcp.env" ] && source "$HOME/.config/rf_link_mcp.env"; set +a; LOG_DIR="${RF_LOG_DIR:-$HOME/logs}"; MAX_MB="${HA_LOG_MAX_MB:-50}"; TARGET="$LOG_DIR/ha_tv_events.log"; [ -f "$TARGET" ] || exit 0; SIZE_BYTES="$(stat -c %s "$TARGET" 2>/dev/null || wc -c < "$TARGET")"; MAX_BYTES="$((MAX_MB * 1024 * 1024))"; if [ "$SIZE_BYTES" -gt "$MAX_BYTES" ]; then TS="$(date -u +%Y-%m-%dT%H:%M:%SZ)"; SERVER="${MCP_SERVER_NAME:-rf-link-monitor}"; printf "%s | server=%s | unit=ha-tv-logsize.service | status=THRESHOLD_EXCEEDED | file=%s | size_bytes=%s | max_mb=%s\n" "$TS" "$SERVER" "$TARGET" "$SIZE_BYTES" "$MAX_MB" >> "$LOG_DIR/ha_tv_alerts.log"; systemctl --user start ha-tv-logrotate-alert.service; fi'
EOF

cat << 'EOF' > "$HOME/.config/systemd/user/ha-tv-logsize.timer"
[Unit]
Description=Periodic size check for ha_tv_events.log

[Timer]
OnBootSec=2m
OnUnitActiveSec=15m
Persistent=true

[Install]
WantedBy=timers.target
EOF

systemctl --user daemon-reload
systemctl --user enable --now ha-tv-logsize.timer
systemctl --user list-timers --all | grep -E 'NEXT|ha-tv-logsize'
HA_LOG_MAX_MB=0 systemctl --user start ha-tv-logsize.service
tail -n 10 "${RF_LOG_DIR:-$HOME/logs}/ha_tv_alerts.log"
}