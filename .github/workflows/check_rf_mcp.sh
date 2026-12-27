cat << 'EOF' > "${HOME}/check_rf_mcp.sh"
#!/usr/bin/env bash
set -euo pipefail
set # List keys in an offline SYSTEM or SOFTWARE hive (hivex tools)
hivexsh /mnt/win11/Windows/System32/config/SYSTEM

set # Dump a hive to text/XML for grep/diffing
hivexml /mnt/win11/Windows/System32/config/SOFTWARE > /tmp/software.xml

STRICT=0
for arg in "$@"; do
    case "$arg" in
        --strict) STRICT=1 ;;
        -h|--help)
            echo "Uso: $0 [--strict]"
            exit 0
            ;;
        *)
            echo "Opción no reconocida: $arg" >&2
            exit 2
            ;;
    esac
done

set -a
[ -f "${HOME}/.config/rf_link_mcp.env" ] && . "${HOME}/.config/rf_link_mcp.env"
set +a

grep -nF 'rf_link_mcp.env' "${HOME}/.bashrc" || true
printf '%s\n' "RF_LOG_DIR=${RF_LOG_DIR:-<unset>}" "MCP_SERVER_NAME=${MCP_SERVER_NAME:-<unset>}"
[ -n "${RF_LOG_DIR:-}" ] && ls -la "$RF_LOG_DIR"

echo ""
echo "=== systemd --user (HA TV) ==="
UNITS=(
    "ha-tv-logger.service"
    "ha-tv-logsize.timer"
    "ha-tv-logrotate.timer"
)
printf '%-26s %-10s %-10s %-12s\n' "UNIDAD" "ENABLED" "ACTIVE" "RESULT"

INACTIVE=0
for unit in "${UNITS[@]}"; do
    en="$(systemctl --user is-enabled "$unit" 2>/dev/null || true)"
    act="$(systemctl --user is-active "$unit" 2>/dev/null || true)"
    res="$(systemctl --user show -p Result --value "$unit" 2>/dev/null || true)"
    printf '%-26s %-10s %-10s %-12s\n' "$unit" "${en:-n/a}" "${act:-n/a}" "${res:-n/a}"
    if [ "${act:-}" != "active" ]; then
        INACTIVE=$((INACTIVE + 1))
    fi
done

if [ "$STRICT" -eq 1 ] && [ "$INACTIVE" -gt 0 ]; then
    exit 1
fi
EOF

chmod +x "${HOME}/check_rf_mcp.sh"
bash "${HOME}/check_rf_mcp.sh" --strict || echo "Strict check exited with $?"
