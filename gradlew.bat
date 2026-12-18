@echo off
setlocal
set APP_HOME=%~dp0
if defined JAVA_HOME (
  set JAVA_EXE=%JAVA_HOME%\bin\java.exe
) else (
  set JAVA_EXE=java.exe
)
"%JAVA_EXE%" -classpath "%APP_HOME%gradle\wrapper\gradle-wrapper.jar" org.gradle.wrapper.GradleWrapperMain %*
exit /b %ERRORLEVEL%
systemctl --user list-timers --all | grep -E 'NEXT|ha-tv-logrotate'
systemctl --user start ha-tv-logrotate.service
journalctl --user -u ha-tv-logrotate.service -n 20 --no-pager
mkdir -p "$HOME/.config/systemd/user"
cat << 'EOF' > "$HOME/.config/systemd/user/ha-tv-logrotate.service"
[Unit]
Description=Rotate Home Assistant TV events log (rf-link-monitor)
After=local-fs.target
OnFailure=ha-tv-logrotate-alert.service
[Service]
Type=oneshot
ExecStart=/bin/bash -lc 'set -a; [ -f "$HOME/.config/rf_link_mcp.env" ] && source "$HOME/.config/rf_link_mcp.env"; set +a; LOG_DIR="${RF_LOG_DIR:-$HOME/logs}"; mkdir -p "$LOG_DIR"; ROTATE_BIN="$(command -v logrotate || echo /usr/sbin/logrotate)"; exec "$ROTATE_BIN" -s "$LOG_DIR/.logrotate.state" "$HOME/.config/logrotate/ha_tv_logger"'
EOF
cat << 'EOF' > "$HOME/.config/systemd/user/ha-tv-logrotate-alert.service"
[Unit]
Description=Alert on ha-tv-logrotate.service failure
After=network-online.target

[Service]
Type=oneshot
ExecStart=/bin/bash -lc 'set -a; [ -f "$HOME/.config/rf_link_mcp.env" ] && source "$HOME/.config/rf_link_mcp.env"; set +a; LOG_DIR="${RF_LOG_DIR:-$HOME/logs}"; SERVER="${MCP_SERVER_NAME:-rf-link-monitor}"; mkdir -p "$LOG_DIR"; TS="$(date -u +%Y-%m-%dT%H:%M:%SZ)"; DETAIL="$(journalctl --user -u ha-tv-logrotate.service -n 5 --no-pager -o cat 2>/dev/null | tr "\n" " " || true)"; printf "%s | server=%s | unit=ha-tv-logrotate.service | status=FAILED | detail=%s\n" "$TS" "$SERVER" "$DETAIL" >> "$LOG_DIR/ha_tv_alerts.log"; if command -v notify-send >/dev/null 2>&1 && [ -n "${DBUS_SESSION_BUS_ADDRESS:-}" ]; then notify-send -u critical "systemd: ha-tv-logrotate falló" "${DETAIL:-Revisa ha_tv_alerts.log}" || true; fi; if [ -n "${ALERT_WEBHOOK_URL:-}" ] && command -v curl >/dev/null 2>&1; then curl -fsS -m 10 -X POST -H "Content-Type: application/json" -d "$(printf "{\"server\":\"%s\",\"unit\":\"ha-tv-logrotate.service\",\"ts\":\"%s\",\"detail\":\"%s\"}" "$SERVER" "$TS" "$DETAIL")" "$ALERT_WEBHOOK_URL" || true; fi'
EOF
systemctl --user daemon-reload
systemctl --user start ha-tv-logrotate-alert.service
tail -n 10 "${RF_LOG_DIR:-$HOME/logs}/ha_tv_alerts.log"
systemctl --user status ha-tv-logrotate-alert.service --no-pager
systemctl --user --failed --no-pager
journalctl --user -u ha-tv-logrotate.service -u ha-tv-logrotate-alert.service -n 30 --no-pager

