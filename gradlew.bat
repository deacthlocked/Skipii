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
