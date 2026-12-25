#define _334020_534_39852545
#define _POSIX_C_SOURCE 200809L
#include <arpa/inet.h>
#include <netinet/in.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>
python3 "${HOME}/atoms_struct_control.py" slab.cif slab_vac.extxyz --indices 0,3-5 --vacancies --freeze-symbol Cu --strict
#define SAM_DEFAULT_IP   "127.0.0.1"
#define SAM_DEFAULT_PORT 7656
#define _POSIX_C_SOURCE 200809L
#include <arpa/inet.h>
#include <netinet/in.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

#define SAM_DEFAULT_IP   "127.0.0.1"
#define SAM_DEFAULT_PORT 7656

typedef struct {
    char *ip;
    uint16_t port;
    char *session_id;
    char *local_dest_pub; /* Clave pública Base64 del Destination */
    int ctrl_fd;
} SamStreamSession;

typedef struct {
    int stream_fd;
    char *remote_dest;
} AcceptedStream;

static int sam_tcp_connect(const char *ip, uint16_t port) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) {
        return -1;
    }

    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons(port);
    if (inet_pton(AF_INET, ip, &addr.sin_addr) != 1) {
        close(fd);
        return -1;
    }

    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        close(fd);
        return -1;
    }
    return fd;
}

static bool send_line(int fd, const char *line) {
    size_t len = strlen(line);
    bool needs_nl = (len == 0 || line[len - 1] != '\n');
    size_t sent = 0;

    while (sent < len) {
        ssize_t n = send(fd, line + sent, len - sent, 0);
        if (n <= 0) {
            return false;
        }
        sent += (size_t)n;
    }

    if (needs_nl) {
        char nl = '\n';
        if (send(fd, &nl, 1, 0) != 1) {
            return false;
        }
    }
    return true;
}

static ssize_t read_line(int fd, char *buf, size_t cap) {
    if (cap < 2) {
        return -1;
    }
    size_t idx = 0;
    while (idx + 1 < cap) {
        char ch;
        ssize_t n = recv(fd, &ch, 1, 0);
        if (n <= 0) {
            return -1;
        }
        if (ch == '\n') {
            break;
        }
        if (ch != '\r') {
            buf[idx++] = ch;
        }
    }
    buf[idx] = '\0';
    return (ssize_t)idx;
}

static bool sam_parse_kv(const char *line, const char *key, char *out, size_t out_cap) {
    size_t klen = strlen(key);
    const char *p = line;
    while (*p != '\0') {
        while (*p == ' ') {
            p++;
        }
        if (strncmp(p, key, klen) == 0 && p[klen] == '=') {
            const char *val_start = p + klen + 1;
            const char *val_end = strchr(val_start, ' ');
            size_t vlen = val_end ? (size_t)(val_end - val_start) : strlen(val_start);
            if (vlen + 1 > out_cap) {
                return false;
            }
            memcpy(out, val_start, vlen);
            out[vlen] = '\0';
            return true;
        }
        const char *sp = strchr(p, ' ');
        if (!sp) {
            break;
        }
        p = sp + 1;
    }
    return false;
}

static bool sam_handshake(int fd) {
    char resp[512];
    char result[64];

    if (!send_line(fd, "HELLO VERSION MIN=3.1 MAX=3.1")) {
        return false;
    }
    if (read_line(fd, resp, sizeof(resp)) < 0) {
        return false;
    }
    if (strncmp(resp, "HELLO REPLY", 11) != 0) {
        return false;
    }
    return sam_parse_kv(resp, "RESULT", result, sizeof(result)) &&
           strcmp(result, "OK") == 0;
}

bool sam_session_create(SamStreamSession *sess,
                        const char *ip,
                        uint16_t port,
                        const char *session_id,
                        const char *destination_arg) {
    memset(sess, 0, sizeof(*sess));
    sess->ctrl_fd = -1;

    int fd = sam_tcp_connect(ip, port);
    if (fd < 0) {
        return false;
    }
    if (!sam_handshake(fd)) {
        close(fd);
        return false;
    }

    char cmd[4096];
    int written = snprintf(cmd, sizeof(cmd),
                           "SESSION CREATE STYLE=STREAM ID=%s DESTINATION=%s",
                           session_id, destination_arg);
    if (written < 0 || (size_t)written >= sizeof(cmd) || !send_line(fd, cmd)) {
        close(fd);
        return false;
    }

    char resp[8192];
    if (read_line(fd, resp, sizeof(resp)) < 0) {
        close(fd);
        return false;
    }

    char result[64];
    if (strncmp(resp, "SESSION STATUS", 14) != 0 ||
        !sam_parse_kv(resp, "RESULT", result, sizeof(result)) ||
        strcmp(result, "OK") != 0) {
        fprintf(stderr, "SAM SESSION CREATE error: %s\n", resp);
        close(fd);
        return false;
    }

    char dest_buf[4096];
    if (sam_parse_kv(resp, "DESTINATION", dest_buf, sizeof(dest_buf))) {
        sess->local_dest_pub = strdup(dest_buf);
    }

    sess->ip = strdup(ip);
    sess->port = port;
    sess->session_id = strdup(session_id);
    sess->ctrl_fd = fd;
    return (sess->ip && sess->session_id);
}

bool sam_stream_accept(SamStreamSession *sess, bool silent, AcceptedStream *out_stream) {
    memset(out_stream, 0, sizeof(*out_stream));
    out_stream->stream_fd = -1;

    int fd = sam_tcp_connect(sess->ip, sess->port);
    if (fd < 0) {
        return false;
    }
    if (!sam_handshake(fd)) {
        close(fd);
        return false;
    }

    char cmd[512];
    snprintf(cmd, sizeof(cmd), "STREAM ACCEPT ID=%s SILENT=%s",
             sess->session_id, silent ? "true" : "false");
    if (!send_line(fd, cmd)) {
        close(fd);
        return false;
    }

    if (!silent) {
        char remote_buf[4096];
        ssize_t n = read_line(fd, remote_buf, sizeof(remote_buf));
        if (n <= 0) {
            close(fd);
            return false;
        }
        out_stream->remote_dest = strdup(remote_buf);
    }

    out_stream->stream_fd = fd;
    return true;
}

void sam_session_close(SamStreamSession *sess) {
    if (!sess) {
        return;
    }
    if (sess->ctrl_fd >= 0) {
        close(sess->ctrl_fd);
        sess->ctrl_fd = -1;
    }
    free(sess->ip);
    free(sess->session_id);
    free(sess->local_dest_pub);
    sess->ip = NULL;
    sess->session_id = NULL;
    sess->local_dest_pub = NULL;
}

static void *client_worker(void *arg) {
    AcceptedStream *cl = (AcceptedStream *)arg;
    char buf[1024];

    ssize_t n = recv(cl->stream_fd, buf, sizeof(buf) - 1, 0);
    if (n > 0) {
        buf[n] = '\0';
        printf("[stream entrante] %zu bytes recibidos\n", (size_t)n);
        const char *ack = "AZORET_I2P_OK\n";
        send(cl->stream_fd, ack, strlen(ack), 0);
    }

    close(cl->stream_fd);
    free(cl->remote_dest);
    free(cl);
    return NULL;
}

int main(void) {
    SamStreamSession sess;
    if (!sam_session_create(&sess, SAM_DEFAULT_IP, SAM_DEFAULT_PORT,
                            "azoret_c11_srv", "TRANSIENT")) {
        fprintf(stderr, "No se pudo crear la sesión SAM\n");
        return 1;
    }

    if (sess.local_dest_pub) {
        printf("Local Destination (Base64): %s\n", sess.local_dest_pub);
    }
    printf("Esperando streams entrantes via STREAM ACCEPT...\n");

    for (int i = 0; i < 3; i++) {
        AcceptedStream *cl = malloc(sizeof(AcceptedStream));
        if (!cl) {
            break;
        }
        if (!sam_stream_accept(&sess, false, cl)) {
            free(cl);
            fprintf(stderr, "Error o cierre en STREAM ACCEPT\n");
            break;
        }

        pthread_t th;
        pthread_attr_t attr;
        pthread_attr_init(&attr);
        pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
        if (pthread_create(&th, &attr, client_worker, cl) != 0) {
            close(cl->stream_fd);
            free(cl->remote_dest);
            free(cl);
        }
        pthread_attr_destroy(&attr);
    }

    sam_session_close(&sess);
    return 0;
}

cat << 'EOF' > ~/em_sonify_mcp.sh
#!/usr/bin/env bash
set -euo pipefail

BSSID="${BSSID:-00:00:00:00:00:00}"
ESSID="${ESSID:-UNKNOWN_ESSID}"
RSSI_DBM="${RSSI_DBM:--65}"
OUT_WAV="${OUT_WAV:-/tmp/em_spectrum_scan.wav}"
PLAY_AUDIO=0
EMIT_MCP=0

usage() {
  cat <<USAGE
Usage: $(basename "$0") [options]

Options:
  --bssid <MAC>     Target AP BSSID to sonify (default: $BSSID)
  --essid <NAME>    Target network ESSID label (default: $ESSID)
  --rssi <dBm>      Signal strength in dBm, e.g. -30 to -95 (default: $RSSI_DBM)
  --out <path.wav>  Output WAV path (default: $OUT_WAV)
  --play            Play generated audio via terminal audio player if available
  --mcp-json        Emit MCP tool audio content JSON (base64 + mimeType)
  -h, --help        Show this help message
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --bssid) BSSID="${2:-}"; shift 2 ;;
    --essid) ESSID="${2:-}"; shift 2 ;;
    --rssi) RSSI_DBM="${2:-}"; shift 2 ;;
    --out) OUT_WAV="${2:-}"; shift 2 ;;
    --play) PLAY_AUDIO=1; shift ;;
    --mcp-json) EMIT_MCP=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "[!] Unknown option: $1" >&2; usage; exit 1 ;;
  esac
done

have_cmd() {
  command -v "$1" >/dev/null 2>&1
}

hex_seed="$(printf '%s' "$BSSID" | tr -d ':' | cut -c1-6)"
seed_dec=$(( 16#${hex_seed:-1A2B3C} ))
clamped_rssi="$RSSI_DBM"
(( clamped_rssi > -20 )) && clamped_rssi=-20
(( clamped_rssi < -100 )) && clamped_rssi=-100
strength_norm=$(( clamped_rssi + 100 ))
base_freq=$(( 220 + (seed_dec % 600) + (strength_norm * 5) ))

generate_wav() {
  if ! have_cmd python3; then
    echo "[!] python3 required to synthesize WAV without external audio generators." >&2
    exit 1
  fi

  python3 - "$OUT_WAV" "$base_freq" "$strength_norm" <<'PY'
import math, struct, sys, wave

out_path = sys.argv[1]
freq = float(sys.argv[2])
norm = max(0.05, min(1.0, float(sys.argv[3]) / 80.0))
sample_rate = 16000
duration_sec = 1.2
n_samples = int(sample_rate * duration_sec)

with wave.open(out_path, "w") as wf:
    wf.setnchannels(1)
    wf.setsampwidth(2)
    wf.setframerate(sample_rate)
    frames = bytearray()
    for i in range(n_samples):
        t = i / sample_rate
        mod = 6.0 + norm * 24.0
        inst_freq = freq + (40.0 * norm) * math.sin(2.0 * math.pi * mod * t)
        env = min(1.0, i / 400.0) * min(1.0, (n_samples - i) / 400.0)
        sample = env * (0.25 * norm) * math.sin(2.0 * math.pi * inst_freq * t)
        frames.extend(struct.pack("<h", int(max(-32767, min(32767, sample * 32767)))))
    wf.writeframes(frames)
PY
  echo "[+] Generated WAV sonification: $OUT_WAV (freq=${base_freq}Hz, rssi=${RSSI_DBM}dBm, bssid=$BSSID, essid=$ESSID)" >&2
}

play_wav() {
  if have_cmd ffplay; then
    ffplay -nodisp -autoexit -loglevel quiet "$OUT_WAV"
  elif have_cmd aplay; then
    aplay -q "$OUT_WAV"
  elif have_cmd play; then
    play -q "$OUT_WAV"
  elif have_cmd termux-media-player; then
    termux-media-player play "$OUT_WAV"
  else
    echo "[!] No terminal audio player found (ffplay/aplay/play/termux-media-player). File saved at: $OUT_WAV" >&2
  fi
}

emit_mcp_audio() {
  local b64=""
  if have_cmd base64; then
    b64="$(base64 -w 0 "$OUT_WAV" 2>/dev/null || base64 "$OUT_WAV" | tr -d '\n')"
  elif have_cmd python3; then
    b64="$(python3 -c 'import base64, sys; print(base64.b64encode(open(sys.argv[1], "rb").read()).decode(), end="")' "$OUT_WAV")"
  else
    echo "[!] Neither base64 nor python3 is available to encode MCP audio." >&2
    return 1
  fi

  cat <<JSON
{
  "content": [
    {
      "type": "text",
      "text": "RF Sonification | ESSID=${ESSID} | BSSID=${BSSID} | RSSI=${RSSI_DBM}dBm | Carrier=${base_freq}Hz"
    },
    {
      "type": "audio",
      "data": "${b64}",
      "mimeType": "audio/wav"
    }
  ]
}
JSON
}

generate_wav
[[ "$PLAY_AUDIO" -eq 1 ]] && play_wav
[[ "$EMIT_MCP" -eq 1 ]] && emit_mcp_audio
EOF
chmod +x ~/em_sonify_mcp.sh

typedef struct {
    char *ip;
    uint16_t port;
    char *session_id;
    char *local_dest_pub; /* Clave pública Base64 del Destination */
    int ctrl_fd;
} SamStreamSession;

jq -e . /tmp/wifi-snapshots.jsonl >/dev/null && wc -l /tmp/wifi-snapshots.jsonl
jq -c 'select(.wifi.rssi_dbm? < -70) | {timestamp, ssid, rssi: .wifi.rssi_dbm}' /tmp/wifi-snapshots.jsonl
git add --renormalize .gitattributes gradle/wrapper/gradle-wrapper.jar
git commit -m "Regenerate official gradle-wrapper.jar"
git push

typedef struct {
    int stream_fd;
    char *remote_dest;
} AcceptedStream;
shell_command:
  log_tv_on: "ssh kali@host_linux '/home/kali/mcp_rf/ha_tv_logger.sh record on --entity media_player.lg_webos_tv'"
  log_tv_off: "ssh kali@host_linux '/home/kali/mcp_rf/ha_tv_logger.sh record off --entity media_player.lg_webos_tv'"
/* Conecta por TCP IPv4 al puerto SAM del router local */
static int sam_tcp_connect(const char *ip, uint16_t port) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) {
        return -1;
    }

append_wifi_jsonl_py() {
  local src="${1:-wifi-info.json}"
  local out="${2:-/tmp/wifi-snapshots.jsonl}"

  [ -f "$src" ] && [ -r "$src" ] || {
    echo "Cannot read $src" >&2
    return 1
  }

  mkdir -p "$(dirname "$out")"
loginctl enable-linger "$USER"

  python3 - "$src" "$out" <<'EOF'
import datetime as dt
import fcntl
import json
import sys

src_path, out_path = sys.argv[1], sys.argv[2]

def reject_non_standard_constants(val):
    raise ValueError(f"Non-standard JSON constant not allowed: {val}")

with open(src_path, "r", encoding="utf-8") as f:
    payload = json.load(f, parse_constant=reject_non_standard_constants)

if not isinstance(payload, dict):
    raise ValueError("wifi-info.json root must be a JSON object")

record = {
    "timestamp": dt.datetime.now(dt.timezone.utc).astimezone().isoformat(),
    "source": src_path,
    "ssid": payload.get("ssid") or payload.get("SSID"),
    "bssid": payload.get("bssid") or payload.get("BSSID"),
    "wifi": payload,
}

line = json.dumps(record, ensure_ascii=False, separators=(",", ":")) + "\n"

lock_path = f"{out_path}.lock"
with open(lock_path, "a+", encoding="utf-8") as lock_file:
    fcntl.flock(lock_file.fileno(), fcntl.LOCK_EX)
    try:
        with open(out_path, "a", encoding="utf-8") as out_file:
            out_file.write(line)
            out_file.flush()
    finally:
        fcntl.flock(lock_file.fileno(), fcntl.LOCK_UN)
EOF
}

append_wifi_jsonl_py "wifi-info.json" "/tmp/wifi-snapshots.jsonl"

    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons(port);
    if (inet_pton(AF_INET, ip, &addr.sin_addr) != 1) {
        close(fd);
        return -1;
    }

systemctl --user status ha-tv-logger.service --no-pager
journalctl --user -u ha-tv-logger.service -n 20 --no-pager

    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        close(fd);
        return -1;
    }
    return fd;
}

mkdir -p "$HOME/.config/systemd/user" "$HOME/logs"

cat << 'EOF' > "$HOME/.config/systemd/user/ha-tv-logrotate.service"
[Unit]
Description=Rotate Home Assistant TV events log (rf-link-monitor)
After=local-fs.target

[Service]
Type=oneshot
ExecStart=/bin/bash -lc 'set -a; [ -f "$HOME/.config/rf_link_mcp.env" ] && source "$HOME/.config/rf_link_mcp.env"; set +a; LOG_DIR="${RF_LOG_DIR:-$HOME/logs}"; mkdir -p "$LOG_DIR"; exec /usr/sbin/logrotate -s "$LOG_DIR/.logrotate.state" "$HOME/.config/logrotate/ha_tv_logger"'
EOF

cat << 'EOF' > "$HOME/.config/systemd/user/ha-tv-logrotate.timer"
[Unit]
Description=Daily timer for Home Assistant TV log rotation

[Timer]
OnCalendar=daily
RandomizedDelaySec=15m
Persistent=true

[Install]
WantedBy=timers.target
EOF

systemctl --user daemon-reload
systemctl --user enable --now ha-tv-logrotate.timer

/* Envía una línea terminada en '\n' */
static bool send_line(int fd, const char *line) {
    size_t len = strlen(line);
    bool needs_nl = (len == 0 || line[len - 1] != '\n');
    size_t sent = 0;

    while (sent < len) {
        ssize_t n = send(fd, line + sent, len - sent, 0);
        if (n <= 0) {
            return false;
        }
        sent += (size_t)n;
    }

    if (needs_nl) {
        char nl = '\n';
        if (send(fd, &nl, 1, 0) != 1) {
            return false;
        }
    }
    return true;
}

/* Lee hasta '\n' (devuelve longitud sin '\n', o -1 en error/EOF) */
static ssize_t read_line(int fd, char *buf, size_t cap) {
    if (cap < 2) {
        return -1;
    }
    size_t idx = 0;
    while (idx + 1 < cap) {
        char ch;
        ssize_t n = recv(fd, &ch, 1, 0);
        if (n <= 0) {
            return -1;
        }
        if (ch == '\n') {
            break;
        }
        if (ch != '\r') {
            buf[idx++] = ch;
        }
    }
    buf[idx] = '\0';
    return (ssize_t)idx;
}

/* Extrae el valor de KEY=VALUE en una respuesta de SAM */
static bool sam_parse_kv(const char *line, const char *key, char *out, size_t out_cap) {
    size_t klen = strlen(key);
    const char *p = line;
    while (*p != '\0') {
        while (*p == ' ') {
            p++;
        }
        if (strncmp(p, key, klen) == 0 && p[klen] == '=') {
            const char *val_start = p + klen + 1;
            const char *val_end = strchr(val_start, ' ');
            size_t vlen = val_end ? (size_t)(val_end - val_start) : strlen(val_start);
            if (vlen + 1 > out_cap) {
                return false;
            }
            memcpy(out, val_start, vlen);
            out[vlen] = '\0';
            return true;
        }
        const char *sp = strchr(p, ' ');
        if (!sp) {
            break;
        }
        p = sp + 1;
    }
    return false;
}


cat << 'EOF' > "$HOME/mcp_rf/ha_tv_logger_bg.sh"
#!/usr/bin/env bash
set -euo pipefail

ENV_FILE="${RF_LINK_ENV_FILE:-$HOME/.config/rf_link_mcp.env}"
if [ -f "$ENV_FILE" ]; then
    set -a
    # shellcheck disable=SC1090
    source "$ENV_FILE"
    set +a
fi

LOG_DIR="${RF_LOG_DIR:-$HOME/logs}"
RUN_DIR="$HOME/.run"
PID_FILE="$RUN_DIR/ha_tv_logger.pid"
STDOUT_LOG="$LOG_DIR/ha_tv_logger_stdout.log"
LOGGER_BIN="$HOME/mcp_rf/ha_tv_logger.sh"

mkdir -p "$LOG_DIR" "$RUN_DIR"

cmd="${1:-status}"
shift || true

case "$cmd" in
    start)
        if [ -f "$PID_FILE" ] && kill -0 "$(cat "$PID_FILE")" 2>/dev/null; then
            echo "Ya está corriendo (PID $(cat "$PID_FILE"))"
            exit 0
        fi
        nohup "$LOGGER_BIN" poll "$@" >> "$STDOUT_LOG" 2>&1 &
        echo $! > "$PID_FILE"
        echo "Iniciado (PID $(cat "$PID_FILE"))"
        ;;
    stop)
        if [ -f "$PID_FILE" ] && kill -0 "$(cat "$PID_FILE")" 2>/dev/null; then
            kill "$(cat "$PID_FILE")"
            rm -f "$PID_FILE"
            echo "Detenido"
        else
            rm -f "$PID_FILE"
            echo "No estaba en ejecución"
        fi
        ;;
    status)
        if [ -f "$PID_FILE" ] && kill -0 "$(cat "$PID_FILE")" 2>/dev/null; then
            echo "Activo (PID $(cat "$PID_FILE"))"
        else
            echo "Inactivo"
        fi
        ;;
    rotate)
        if command -v logrotate >/dev/null 2>&1 && [ -f "$HOME/.config/logrotate/ha_tv_logger" ]; then
            logrotate -s "$LOG_DIR/.logrotate.state" "$HOME/.config/logrotate/ha_tv_logger"
            echo "Rotación ejecutada con logrotate"
        else
            ts="$(date -u +%Y%m%dT%H%M%SZ)"
            if [ -f "$LOG_DIR/ha_tv_events.log" ]; then
                cp "$LOG_DIR/ha_tv_events.log" "$LOG_DIR/ha_tv_events.log.$ts"
                : > "$LOG_DIR/ha_tv_events.log"
                echo "Rotado a ha_tv_events.log.$ts"
            fi
        fi
        ;;
    *)
        echo "Uso: $0 {start|stop|status|rotate} [args para poll]" >&2
        exit 1
        ;;
esac
EOF
chmod +x "$HOME/mcp_rf/ha_tv_logger_bg.sh"
static bool sam_handshake(int fd) {
    char resp[512];
    char result[64];

    if (!send_line(fd, "HELLO VERSION MIN=3.1 MAX=3.1")) {
        return false;
    }
    if (read_line(fd, resp, sizeof(resp)) < 0) {
        return false;
    }
    if (strncmp(resp, "HELLO REPLY", 11) != 0) {
        return false;
    }
    if (!sam_parse_kv(resp, "RESULT", result, sizeof(result)) || strcmp(result, "OK") != 0) {
        return false;
    }
    return true;
}
mkdir -p "$HOME/.config/logrotate" "$HOME/logs"

cat << EOF > "$HOME/.config/logrotate/ha_tv_logger"
$HOME/logs/ha_tv_events.log {
    daily
    rotate 14
    compress
    delaycompress
    missingok
    notifempty
    copytruncate
    create 0644 $USER $USER
}
EOF


/* Crea la sesión STREAM de control; destination_arg puede ser "TRANSIENT" o una clave Base64 */
bool sam_session_create(SamStreamSession *sess,
                        const char *ip,
                        uint16_t port,
                        const char *session_id,
                        const char *destination_arg) {
    memset(sess, 0, sizeof(*sess));
    sess->ctrl_fd = -1;

    int fd = sam_tcp_connect(ip, port);
    if (fd < 0) {
        return false;
    }
    if (!sam_handshake(fd)) {
        close(fd);
        return false;
    }

    char cmd[4096];
    int written = snprintf(cmd, sizeof(cmd),
                           "SESSION CREATE STYLE=STREAM ID=%s DESTINATION=%s",
                           session_id, destination_arg);
    if (written < 0 || (size_t)written >= sizeof(cmd)) {
        close(fd);
        return false;
    }

    if (!send_line(fd, cmd)) {
        close(fd);
        return false;
    }

    /* La respuesta SESSION STATUS puede traer un Destination largo en Base64 */
    char resp[8192];
    if (read_line(fd, resp, sizeof(resp)) < 0) {
        close(fd);
        return false;
    }

    char result[64];
    if (strncmp(resp, "SESSION STATUS", 14) != 0 ||
        !sam_parse_kv(resp, "RESULT", result, sizeof(result)) ||
        strcmp(result, "OK") != 0) {
        fprintf(stderr, "SAM SESSION CREATE error: %s\n", resp);
        close(fd);
        return false;
    }

    char dest_buf[4096];
    if (sam_parse_kv(resp, "DESTINATION", dest_buf, sizeof(dest_buf))) {
        sess->local_dest_pub = strdup(dest_buf);
    }

    sess->ip = strdup(ip);
    sess->port = port;
    sess->session_id = strdup(session_id);
    sess->ctrl_fd = fd;
    return (sess->ip && sess->session_id);
}

/* Abre un socket en espera de stream entrante con STREAM ACCEPT */
bool sam_stream_accept(SamStreamSession *sess, bool silent, AcceptedStream *out_stream) {
    memset(out_stream, 0, sizeof(*out_stream));
    out_stream->stream_fd = -1;

    int fd = sam_tcp_connect(sess->ip, sess->port);
    if (fd < 0) {
        return false;
    }
    if (!sam_handshake(fd)) {
        close(fd);
        return false;
    }

    char cmd[512];
    snprintf(cmd, sizeof(cmd), "STREAM ACCEPT ID=%s SILENT=%s",
             sess->session_id, silent ? "true" : "false");
    if (!send_line(fd, cmd)) {
        close(fd);
        return false;
    }

    if (!silent) {
        /* Bloquea hasta que llegue un stream entrante y SAM envíe el Destination remoto */
        char remote_buf[4096];
        ssize_t n = read_line(fd, remote_buf, sizeof(remote_buf));
        if (n <= 0) {
            close(fd);
            return false;
        }
        out_stream->remote_dest = strdup(remote_buf);
    }

    out_stream->stream_fd = fd;
    return true;
}

void sam_session_close(SamStreamSession *sess) {
    if (!sess) {
        return;
    }
    if (sess->ctrl_fd >= 0) {
        close(sess->ctrl_fd);
        sess->ctrl_fd = -1;
    }
    free(sess->ip);
    free(sess->session_id);
    free(sess->local_dest_pub);
    sess->ip = NULL;
    sess->session_id = NULL;
    sess->local_dest_pub = NULL;
}

/* Ejemplo de hilo que atiende un stream ya aceptado */
static void *client_worker(void *arg) {
    AcceptedStream *cl = (AcceptedStream *)arg;
    char buf[1024];

    ssize_t n = recv(cl->stream_fd, buf, sizeof(buf) - 1, 0);
    if (n > 0) {
        buf[n] = '\0';
        printf("[stream entrante] %zu bytes recibidos\n", (size_t)n);
        const char *ack = "AZORET_I2P_OK\n";
        send(cl->stream_fd, ack, strlen(ack), 0);
    }

    close(cl->stream_fd);
    free(cl->remote_dest);
    free(cl);
    return NULL;
}

int main(void) {
    SamStreamSession sess;
    if (!sam_session_create(&sess, SAM_DEFAULT_IP, SAM_DEFAULT_PORT,
                            "azoret_c11_srv", "TRANSIENT")) {
        fprintf(stderr, "No se pudo crear la sesión SAM\n");
        return 1;
    }

    if (sess.local_dest_pub) {
        printf("Local Destination (Base64): %s\n", sess.local_dest_pub);
    }
    printf("Esperando streams entrantes via STREAM ACCEPT...\n");

    for (int i = 0; i < 3; i++) {
        AcceptedStream *cl = malloc(sizeof(AcceptedStream));
        if (!cl) {
            break;
        }
        if (!sam_stream_accept(&sess, false, cl)) {
            free(cl);
            fprintf(stderr, "Error o cierre en STREAM ACCEPT\n");
            break;
        }

        pthread_t th;
        pthread_attr_t attr;
        pthread_attr_init(&attr);
        pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
        if (pthread_create(&th, &attr, client_worker, cl) != 0) {
            close(cl->stream_fd);
            free(cl->remote_dest);
            free(cl);
        }
        pthread_attr_destroy(&attr);
    }

    sam_session_close(&sess);
    return 0;
}
g++ -std=c++20 -O2 -Wall -Wextra sim_6dof_ekf_gyro_bias_csv.cpp -o sim_ekf12
./sim_ekf12 --joseph   vuelo_joseph.csv
./sim_ekf12 --standard vuelo_std.csv

python3 - <<'EOF'
import csv, math, numpy as np

def chi2_95(dof):
    z_l, z_h = -1.96, 1.96
    lo = dof * (max(0.0, 1 - 2/(9*dof) + z_l*math.sqrt(2/(9*dof))) ** 3)
    hi = dof * (max(0.0, 1 - 2/(9*dof) + z_h*math.sqrt(2/(9*dof))) ** 3)
    return lo, hi

def stats(path):
    with open(path, newline="", encoding="utf-8") as f:
        rows = list(csv.DictReader(f))
    valid = np.array([float(r["gnss_valid"]) for r in rows]) > 0.5
    nis = np.array([float(r["nis_gnss"]) for r in rows])[valid]
    nees = np.array([float(r["nees_pos"]) for r in rows])
    n_lo, n_hi = chi2_95(6)
    e_lo, e_hi = chi2_95(3)
    return {
        "nis_mean": float(nis.mean()),
        "nis_cov_%": float(100 * np.mean((nis >= n_lo) & (nis <= n_hi))),
        "nees_mean": float(nees.mean()),
        "nees_cov_%": float(100 * np.mean((nees >= e_lo) & (nees <= e_hi))),
    }

for name, path in [("Joseph", "vuelo_joseph.csv"), ("Estándar", "vuelo_std.csv")]:
    s = stats(path)
    print(f"{name:8s} -> NIS={s['nis_mean']:.2f} (cov {s['nis_cov_%']:.1f}%) | "
          f"NEES_pos={s['nees_mean']:.2f} (cov {s['nees_cov_%']:.1f}%)")
EOF

sudo modprobe vcan
sudo ip link add dev vcan0 type vcan
g++ -O2 -Wall -Wextra -lm -o motion_gate motion_gate.cpp
sudo ip link set up vcan0
./can_auth
#!/usr/bin/env bash
g++ -std=c++17 -O2 -Wall -Wextra -pthread call_handover.cpp -o call_handover
g++ -std=c++17 -O2 -Wall -Wextra -pthread battery_ctrl.cpp -o battery_ctrl
sudo apt install libnfc-dev libnfc-tools
# with an ACR122U reader:
nfc-list                # detect tags
ls /dev/cu.usb* /dev/tty.usb*
ls /dev/ttyACM* /dev/ttyUSB*
mfoc -O card_dump.mfd   # MIFARE Classic key recovery + dump
nfc-mfclassic w A card_dump.mfd card_dump.mfd   # write to a blank UID-changeable card
cp ~/em_sonify_mcp.sh ~/em_sonify_mcp.sh.bak
cat << 'EOF' > ~/em_sonify_mcp.sh
#!/usr/bin/env bash
set -euo pipefail

OUT_WAV="/tmp/em_sonify_smoke.wav"
echo "Generando WAV de prueba en ${OUT_WAV}..." >&2

python3 - <<'PY' "$OUT_WAV"
import math
import struct
import sys
import wave

out_path = sys.argv[1]
sample_rate = 16000
duration_sec = 0.25
freq_hz = 440.0
amplitude = 12000

with wave.open(out_path, "wb") as wav_file:
    wav_file.setnchannels(1)
    wav_file.setsampwidth(2)
    wav_file.setframerate(sample_rate)
    frames = bytearray()
    total_samples = int(sample_rate * duration_sec)
    for i in range(total_samples):
        val = int(amplitude * math.sin(2.0 * math.pi * freq_hz * (i / sample_rate)))
        frames.extend(struct.pack("<h", val))
    wav_file.writeframes(bytes(frames))
PY

printf '%s\n' "$OUT_WAV"
EOF
chmod +x ~/em_sonify_mcp.sh

python3 ~/test_em_sonify_mcp.py

# Restaurar tu script original y limpiar el WAV temporal
mv ~/em_sonify_mcp.sh.bak ~/em_sonify_mcp.sh
rm -f /tmp/em_sonify_smoke.wav
python3 ~/em_sonify_mcp_server.py < /dev/null 2> /tmp/mcp_stderr.log | cat -A
printf '%s\n' \
  '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","clientInfo":{"name":"mcp-smoke-client","version":"1.0.0"}}}' \
  '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' \
  '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"scan_and_sonify_rf","arguments":{"max_items":4,"play":false}}}' \
  | python3 ~/em_sonify_mcp_server.py \
  | python3 -c '
import base64, json, sys

for raw in sys.stdin:
    line = raw.strip()
    if not line:
        continue
    msg = json.loads(line)
    mid = msg.get("id")
    res = msg.get("result") or {}
    if mid == 1:
        srv = res.get("serverInfo")
        proto = res.get("protocolVersion")
        print(f"[id=1 initialize] server={srv} proto={proto}")
    elif mid == 2:
        names = [t.get("name") for t in res.get("tools", [])]
        print(f"[id=2 tools/list] tools={names}")
    elif mid == 3:
        is_err = res.get("isError")
        print(f"[id=3 scan_and_sonify_rf] isError={is_err}")
        for block in res.get("content", []):
            btype = block.get("type")
            if btype == "text":
                print("  TEXT:", block.get("text"))
            elif btype == "audio":
                raw_wav = base64.b64decode(block.get("data", ""))
                mime = block.get("mimeType")
                print(f"  AUDIO: mime={mime} bytes={len(raw_wav)}")
'
clang --target=aarch64-linux-gnu -O2 -Wall -o main_arm64 main.c
file main_arm64
file main_arm64
clang --target=aarch64-linux-gnu -O2 -Wall -o main_arm64 main.c
# Cross-compiling from an x86_64 host:
aarch64-linux-gnu-gcc -O2 -Wall -o main_arm64 main.c
# Compiling directly on an ARM64 system (e.g. Raspberry Pi / Termux / Ubuntu ARM64):
gcc -O2 -Wall -o main_arm64 main.c
cat << 'EOF' > ~/em_sonify_mcp.sh
#!/usr/bin/env bash
set -euo pipefail

BSSID="${BSSID:-00:00:00:00:00:00}"
ESSID="${ESSID:-UNKNOWN_ESSID}"
RSSI_DBM="${RSSI_DBM:--65}"
OUT_WAV="${OUT_WAV:-/tmp/em_spectrum_scan.wav}"
PLAY_AUDIO=0
EMIT_MCP=0

usage() {
  cat <<USAGE
Usage: $(basename "$0") [options]

Options:
  --bssid <MAC>     Target AP BSSID to sonify (default: $BSSID)
  --essid <NAME>    Target network ESSID label (default: $ESSID)
  --rssi <dBm>      Signal strength in dBm, e.g. -30 to -95 (default: $RSSI_DBM)
  --out <path.wav>  Output WAV path (default: $OUT_WAV)
  --play            Play generated audio via terminal audio player if available
  --mcp-json        Emit MCP tool audio content JSON (base64 + mimeType)
  -h, --help        Show this help message
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --bssid) BSSID="${2:-}"; shift 2 ;;
    --essid) ESSID="${2:-}"; shift 2 ;;
    --rssi) RSSI_DBM="${2:-}"; shift 2 ;;
    --out) OUT_WAV="${2:-}"; shift 2 ;;
    --play) PLAY_AUDIO=1; shift ;;
    --mcp-json) EMIT_MCP=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "[!] Unknown option: $1" >&2; usage; exit 1 ;;
  esac
done

have_cmd() {
  command -v "$1" >/dev/null 2>&1
}
logrotate -d -s "$HOME/logs/.logrotate.state" "$HOME/.config/logrotate/ha_tv_logger"
logrotate -s "$HOME/logs/.logrotate.state" "$HOME/.config/logrotate/ha_tv_logger"

# Derive deterministic frequency (220 Hz - 1320 Hz) from BSSID bytes + RSSI
hex_seed="$(printf '\%s' "$BSSID" | tr -d ':' | cut -c1-6)"
seed_dec=$(( 16#${hex_seed:-1A2B3C} ))
clamped_rssi="$RSSI_DBM"
(( clamped_rssi > -20 )) && clamped_rssi=-20
(( clamped_rssi < -100 )) && clamped_rssi=-100
strength_norm=$(( clamped_rssi + 100 )) # 0..80
base_freq=$(( 220 + (seed_dec % 600) + (strength_norm * 5) ))

generate_wav() {
  if have_cmd python3; then
    python3 - "$OUT_WAV" "$base_freq" "$strength_norm" <<'PY'
import math, struct, sys, wave

out_path = sys.argv[1]
freq = float(sys.argv[2])
norm = max(0.05, min(1.0, float(sys.argv[3]) / 80.0))
sample_rate = 16000
duration_sec = 1.2
n_samples = int(sample_rate * duration_sec)

with wave.open(out_path, "w") as wf:
    wf.setnchannels(1)
    wf.setsampwidth(2)
    wf.setframerate(sample_rate)
    frames = bytearray()
    for i in range(n_samples):
        t = i / sample_rate
        # FM/AM sonification envelope scaled by normalized RSSI
        mod = 6.0 + norm * 24.0
        inst_freq = freq + (40.0 * norm) * math.sin(2.0 * math.pi * mod * t)
        env = min(1.0, i / 400.0) * min(1.0, (n_samples - i) / 400.0)
        sample = env * (0.25 * norm) * math.sin(2.0 * math.pi * inst_freq * t)
        frames.extend(struct.pack("<h", int(max(-32767, min(32767, sample * 32767)))))
    wf.writeframes(frames)
PY
    echo "[+] Generated WAV sonification: $OUT_WAV (freq=${base_freq}Hz, rssi=${RSSI_DBM}dBm, bssid=$BSSID, essid=$ESSID)"
  else
    echo "[!] python3 required to synthesize WAV without external audio generators." >&2
    exit 1
  fi
}
fi
fi
cat << 'EOF' > ~/em_sonify_mcp.sh
#!/usr/bin/env bash
set -euo pipefail
cat << 'EOF' > "${HOME}/check_rf_mcp.sh"
#!/usr/bin/env bash
set -euo pipefail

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
for unit in "${UNITS[@]}"; do
    en="$(systemctl --user is-enabled "$unit" 2>/dev/null || true)"
    act="$(systemctl --user is-active "$unit" 2>/dev/null || true)"
    res="$(systemctl --user show -p Result --value "$unit" 2>/dev/null || true)"
    printf '%-26s %-10s %-10s %-12s\n' "$unit" "${en:-n/a}" "${act:-n/a}" "${res:-n/a}"
done
EOF

chmod +x "${HOME}/check_rf_mcp.sh"
bash "${HOME}/check_rf_mcp.sh"
BSSID="${BSSID:-00:00:00:00:00:00}"
ESSID="${ESSID:-UNKNOWN_ESSID}"
RSSI_DBM="${RSSI_DBM:--65}"
OUT_WAV="${OUT_WAV:-/tmp/em_spectrum_scan.wav}"
PLAY_AUDIO=0
EMIT_MCP=0

usage() {
  cat <<USAGE
Usage: $(basename "$0") [options]

Options:
  --bssid <MAC>     Target AP BSSID to sonify (default: $BSSID)
  --essid <NAME>    Target network ESSID label (default: $ESSID)
  --rssi <dBm>      Signal strength in dBm, e.g. -30 to -95 (default: $RSSI_DBM)
  --out <path.wav>  Output WAV path (default: $OUT_WAV)
  --play            Play generated audio via terminal audio player if available
  --mcp-json        Emit MCP tool audio content JSON (base64 + mimeType)
  -h, --help        Show this help message
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --bssid) BSSID="${2:-}"; shift 2 ;;
    --essid) ESSID="${2:-}"; shift 2 ;;
    --rssi) RSSI_DBM="${2:-}"; shift 2 ;;
    --out) OUT_WAV="${2:-}"; shift 2 ;;
    --play) PLAY_AUDIO=1; shift ;;
    --mcp-json) EMIT_MCP=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "[!] Unknown option: $1" >&2; usage; exit 1 ;;
  esac
done

have_cmd() {
  command -v "$1" >/dev/null 2>&1
}

# Derive deterministic frequency (220 Hz - 1320 Hz) from BSSID bytes + RSSI
hex_seed="$(printf '%s' "$BSSID" | tr -d ':' | cut -c1-6)"
seed_dec=$(( 16#${hex_seed:-1A2B3C} ))
clamped_rssi="$RSSI_DBM"
(( clamped_rssi > -20 )) && clamped_rssi=-20
(( clamped_rssi < -100 )) && clamped_rssi=-100
strength_norm=$(( clamped_rssi + 100 )) # 0..80
base_freq=$(( 220 + (seed_dec % 600) + (strength_norm * 5) ))

generate_wav() {
  if have_cmd python3; then
    python3 - "$OUT_WAV" "$base_freq" "$strength_norm" <<'PY'
import math, struct, sys, wave

out_path = sys.argv[1]
freq = float(sys.argv[2])
norm = max(0.05, min(1.0, float(sys.argv[3]) / 80.0))
sample_rate = 16000
duration_sec = 1.2
n_samples = int(sample_rate * duration_sec)

append_wifi_jsonl_jq() {
  local src="${1:-wifi-info.json}"
  local out="${2:-/tmp/wifi-snapshots.jsonl}"
  local ts

  [ -f "$src" ] && [ -r "$src" ] || {
    echo "Cannot read $src" >&2
    return 1
  }

  ts="$(date -Iseconds)"
  mkdir -p "$(dirname "$out")"

  {
    flock -w 5 200 || {
      echo "Timed out waiting for lock on $out" >&2
      return 1
    }

    jq -c --arg ts "$ts" --arg src "$src" '
      if type != "object" then error("root must be a JSON object") end
      | {
          timestamp: $ts,
          source: $src,
          wifi: .
        }
    ' "$src" >>"$out"
  } 200>"${out}.lock"
}

append_wifi_jsonl_jq "wifi-info.json" "/tmp/wifi-snapshots.jsonl"

with wave.open(out_path, "w") as wf:
    wf.setnchannels(1)
    wf.setsampwidth(2)
    wf.setframerate(sample_rate)
    frames = bytearray()
    for i in range(n_samples):
        t = i / sample_rate
        # FM/AM sonification envelope scaled by normalized RSSI
        mod = 6.0 + norm * 24.0
        inst_freq = freq + (40.0 * norm) * math.sin(2.0 * math.pi * mod * t)
        env = min(1.0, i / 400.0) * min(1.0, (n_samples - i) / 400.0)
        sample = env * (0.25 * norm) * math.sin(2.0 * math.pi * inst_freq * t)
        frames.extend(struct.pack("<h", int(max(-32767, min(32767, sample * 32767)))))
    wf.writeframes(frames)
PY
    echo "[+] Generated WAV sonification: $OUT_WAV (freq=${base_freq}Hz, rssi=${RSSI_DBM}dBm, bssid=$BSSID, essid=$ESSID)"
  else
    echo "[!] python3 required to synthesize WAV without external audio generators." >&2
    exit 1
  fi
}

play_wav() {
  if have_cmd ffplay; then
    ffplay -nodisp -autoexit -loglevel quiet "$OUT_WAV"
  elif have_cmd aplay; then
    aplay -q "$OUT_WAV"
  elif have_cmd play; then
    play -q "$OUT_WAV"
  elif have_cmd termux-media-player; then
    termux-media-player play "$OUT_WAV"
  else
    echo "[!] No terminal audio player found (ffplay/aplay/play/termux-media-player). File saved at: $OUT_WAV" >&2
  fi
}

emit_mcp_audio() {
  local b64=""
  if have_cmd base64; then
    b64="$(base64 -w 0 "$OUT_WAV" 2>/dev/null || base64 "$OUT_WAV" | tr -d '\n')"
  elif have_cmd python3; then
    b64="$(python3 -c 'import base64, sys; print(base64.b64encode(open(sys.argv[1], "rb").read()).decode(), end="")' "$OUT_WAV")"
  else
    echo "[!] Neither base64 nor python3 is available to encode MCP audio." >&2
    return 1
  fi

  cat <<JSON
{
  "content": [
    {
      "type": "text",
      "text": "RF Sonification | ESSID=${ESSID} | BSSID=${BSSID} | RSSI=${RSSI_DBM}dBm | Carrier=${base_freq}Hz"
    },
    {
      "type": "audio",
      "data": "${b64}",
      "mimeType": "audio/wav"
    }
  ]
}
JSON
}

generate_wav
[[ "$PLAY_AUDIO" -eq 1 ]] && play_wav
[[ "$EMIT_MCP" -eq 1 ]] && emit_mcp_audio
EOF
chmod +x ~/em_sonify_mcp.sh
play_wav() {
  if have_cmd ffplay; then
    ffplay -nodisp -autoexit -loglevel quiet "$OUT_WAV"
  elif have_cmd aplay; then
    aplay -q "$OUT_WAV"
  elif have_cmd play; then
    play -q "$OUT_WAV"
  elif have_cmd termux-media-player; then
    termux-media-player play "$OUT_WAV"
  else
    echo "[!] No terminal audio player found (ffplay/aplay/play/termux-media-player). File saved at: $OUT_WAV" >&2
  fi
}

emit_mcp_audio() {
  if have_cmd base64; then
    local b64
    b64="$(base64 -w 0 "$OUT_WAV" 2>/dev/null \vert{}\vert{} base64 "$OUT_WAV" | tr -d '\n')"
    cat <<JSON
{
  "content": [
    {
      "type": "text",
      "text": "RF Sonification | ESSID=${Totalplay-94B4-5G} | BSSID}

cat << 'EOF' > ~/roaming_escalate.sh
#!/usr/bin/env bash
set -euo pipefail

ACTION="status"
TARGET_ROAMING="Alexa"

usage() {
  cat <<USAGE
Usage: $(basename "$0") [options]

Options: null
  --status               Inspect current privilege & roaming state (default)
  --escalate             Verify/request root privilege elevation (su / sudo)
  --set-roaming <on|off> Toggle Android data_roaming setting (requires root/ADB shell)
  -h, --help             Show this help message
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --status)
      ACTION="status"
      shift
      ;;
    --escalate)
      ACTION="escalate"
      shift
      ;;
    --set-roaming)
      ACTION="set-roaming"
      TARGET_ROAMING="${2:-}"
      if [[ "$TARGET_ROAMING" != "on" && "$TARGET_ROAMING" != "off" ]]; then
        echo "[!] --set-roaming requires 'on' or 'off'" >&2
        exit 1
      fi
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "[!] Unknown argument: $1" >&2
      usage
      exit 1
      ;;
  esac
done

have_cmd() {
  command -v "$1" >/dev/null 2>&1
}

elevate_shell() {
  if [[ "$(id -u)" -eq 0 ]]; then
    echo "[+] Already running as root (UID 0)."
    return 0
  fi

  if have_cmd sudo && sudo -n true 2>/dev/null; then
    echo "[*] Escalating via passwordless sudo..."
    exec sudo -E "$0" --status
  elif have_cmd sudo; then
    echo "[*] Escalating via sudo..."
    exec sudo -E "$0" --status
  elif have_cmd su; then
    echo "[*] Escalating via su -c..."
    exec su -c "sh '$0' --status"
  else
    echo "[!] No privilege escalation binary (sudo/su) found." >&2
    return 1
  fi
}
python3 - <<'EOF'
import csv, math, numpy as np

def chi2_95(dof: int) -> tuple[float, float]:
    z_l, z_h = -1.96, 1.96
    lo = dof * (max(0.0, 1.0 - 2.0 / (9.0 * dof) + z_l * math.sqrt(2.0 / (9.0 * dof))) ** 3)
    hi = dof * (max(0.0, 1.0 - 2.0 / (9.0 * dof) + z_h * math.sqrt(2.0 / (9.0 * dof))) ** 3)
    return lo, hi

def summarize(path: str) -> dict[str, float]:
    with open(path, newline="", encoding="utf-8") as f:
        rows = list(csv.DictReader(f))
    valid = np.array([float(r["gnss_valid"]) for r in rows]) > 0.5
    nis = np.array([float(r["nis_gnss"]) for r in rows])[valid]
    nees_p = np.array([float(r["nees_pos"]) for r in rows])
    nees_a = np.array([float(r["nees_att"]) for r in rows])

    n_lo, n_hi = chi2_95(6)
    p_lo, p_hi = chi2_95(3)
    a_lo, a_hi = chi2_95(3)

    return {
        "nis_mean": float(nis.mean()),
        "nis_cov": float(100.0 * np.mean((nis >= n_lo) & (nis <= n_hi))),
        "nees_p_mean": float(nees_p.mean()),
        "nees_p_cov": float(100.0 * np.mean((nees_p >= p_lo) & (nees_p <= p_hi))),
        "nees_a_mean": float(nees_a.mean()),
        "nees_a_cov": float(100.0 * np.mean((nees_a >= a_lo) & (nees_a <= a_hi))),
    }

for label, file in [("Joseph", "vuelo_joseph.csv"), ("Estándar", "vuelo_std.csv")]:
    s = summarize(file)
    print(
        f"{label:8s} | NIS={s['nis_mean']:.2f} ({s['nis_cov']:.1f}%) "
        f"| NEES_pos={s['nees_p_mean']:.2f} ({s['nees_p_cov']:.1f}%) "
        f"| NEES_att={s['nees_a_mean']:.2f} ({s['nees_a_cov']:.1f}%)"
    )
EOF
print_roaming_status() {
  echo "=== User & Privilege Context ==="
  echo "User: $(id -un 2>/dev/null || echo unknown) | UID: $(id -u) | EUID: $(id -euid 2>/dev/null || id -u)"

  echo ""
  echo "=== Network Interfaces & Default Routes ==="
  if have_cmd ip; then
    ip -o addr show up 2>/dev/null | awk '{print "  iface=" $2 " addr=" $4}' || true
    ip route show default 2>/dev/null | sed 's/^/  route: /' || true
  else
    echo "  'ip' command not found."
  fi

  echo ""
  echo "=== Android / Telephony Roaming State ==="
  if have_cmd settings; then
    local global_roam secure_roam
    global_roam="$(settings get global data_roaming 2>/dev/null || echo "n/a")"
    secure_roam="$(settings get secure data_roaming 2>/dev/null || echo "n/a")"
    echo "  settings global data_roaming : $global_roam"
    echo "  settings secure data_roaming : $secure_roam"
  elif [[ "$(id -u)" -eq 0 ]] && have_cmd su && have_cmd settings; then
    echo "  (via root) global data_roaming: $(su -c 'settings get global data_roaming' 2>/dev/null || echo "n/a")"
  else
    echo "  Android 'settings' binary not available in current shell."
  fi

  if have_cmd getprop; then
    echo "  gsm.operator.isroaming       : $(getprop gsm.operator.isroaming 2>/dev/null || echo "n/a")"
    echo "  gsm.sim.operator.alpha       : $(getprop gsm.sim.operator.alpha 2>/dev/null || echo "n/a")"
    echo "  gsm.operator.alpha           : $(getprop gsm.operator.alpha 2>/dev/null || echo "n/a")"
  fi

  echo ""
  echo "=== Linux ModemManager / NetworkManager (if present) ==="
  if have_cmd mmcli; then
    mmcli -L 2>/dev/null | sed 's/^/  /' || true
  else
    echo "  mmcli not installed."
  fi
  if have_cmd nmcli; then
    nmcli -t -f DEVICE,TYPE,STATE device 2>/dev/null | sed 's/^/  /' || true
  else
    echo "  nmcli not installed."
  fi
}

apply_roaming_setting() {
  local val="0"
  [[ "$TARGET_ROAMING" == "on" ]] && val="1"

  if ! have_cmd settings; then
    echo "[!] 'settings' command not found; cannot set Android roaming state here." >&2
    exit 1
  fi
python3 sweep_5g_nfc_em.py --seeds 1 2 3 4 5 6 7 8 --freq-mhz 9000000 --out-csv telcel_nfc_em.csv
  echo "[*] Setting data_roaming=${val} (${TARGET_ROAMING})..."
  if settings put global data_roaming "$val" 2>/dev/null; then
    echo "[+] Updated global data_roaming to $val"
  elif [[ "$(id -u)" -ne 0 ]] && have_cmd su; then
    su -c "settings put global data_roaming $val"
    echo "[+] Updated global data_roaming to $val via su"
  else
    echo "[!] Permission denied modifying global data_roaming. Run from root/ADB shell." >&2
    exit 1
  fi
}

case "$ACTION" in
  status)
    print_roaming_status
    ;;
  escalate)
    elevate_shell
    ;;
  set-roaming)
    apply_roaming_setting
    print_roaming_status
    ;;
esac
EOF
chmod +x ~/roaming_escalate.sh
cat << 'EOF' > ~/scpi_psu_summary.sh
#!/usr/bin/env bash
set -euo pipefail

CSV_FILE="${1:-$HOME/psu_telemetry.csv}"
MAX_GAP_SEC="${2:-60}"

if [ ! -f "$CSV_FILE" ]; then
  echo "Error: CSV file $CSV_FILE not found." >&2
  exit 1
fi

if ! awk -v g="$MAX_GAP_SEC" 'BEGIN { exit !((g + 0) == g && g > 0) }'; then
  echo "Error: MAX_GAP_SEC ($MAX_GAP_SEC) must be a positive number." >&2
  exit 1
fi

awk -F',' -v max_gap="$MAX_GAP_SEC" '
function trim(s) {
  gsub(/^[[:space:]]+|[[:space:]]+$/, "", s)
  return s
}

function is_num(s) {
  return (s ~ /^[+-]?([0-9]+\.?[0-9]*|\.[0-9]+)([eE][+-]?[0-9]+)?$/)
}

# Parse ISO-8601 / "YYYY-MM-DD HH:MM:SS" with optional fractional seconds and tz offset
function parse_epoch(ts,    s, date_part, time_part, core, frac, tz, tz_sign, tz_h, tz_m, tz_off, y, m, d, hh, mm, ss, base_utc) {
  s = trim(ts)
  if (s == "") return -1

  # Split date and time on T or whitespace
  if (match(s, /^([0-9]{4})-([0-9]{2})-([0-9]{2})[T ]([0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]+)?)([+-][0-9]{2}:?[0-9]{2}|Z)?$/)) {
    y = substr(s, 1, 4) + 0
    m = substr(s, 6, 2) + 0
    d = substr(s, 9, 2) + 0
    hh = substr(s, 12, 2) + 0
    mm = substr(s, 15, 2) + 0
    ss = substr(s, 18, 2) + 0

    rest = substr(s, 20)
    frac = 0
    if (match(rest, /^\.[0-9]+/)) {
      frac = substr(rest, RSTART, RLENGTH) + 0
      rest = substr(rest, RSTART + RLENGTH)
    }

    tz_off = 0
    if (rest == "Z") {
      tz_off = 0
    } else if (match(rest, /^[+-][0-9]{2}:?[0-9]{2}$/)) {
      tz_sign = (substr(rest, 1, 1) == "-") ? -1 : 1
      gsub(/:/, "", rest)
      tz_h = substr(rest, 2, 2) + 0
      tz_m = substr(rest, 4, 2) + 0
      tz_off = tz_sign * (tz_h * 3600 + tz_m * 60)
    }

    # mktime uses local timezone unless "UTC" flag is passed (gawk)
    base_utc = mktime(sprintf("%04d %02d %02d %02d %02d %02d", y, m, d, hh, mm, ss), 1)
    if (base_utc < 0) return -1
    return (base_utc - tz_off) + frac
  }

  return -1
}

NR == 1 { next }

{
  ts_raw = trim($1)
  v_raw  = trim($2)
  a_raw  = trim($3)

  v_ok = is_num(v_raw)
  a_ok = is_num(a_raw)

  if (v_ok) {
    v = v_raw + 0
    v_sum += v
    if (!v_init || v < v_min) v_min = v
    if (!v_init || v > v_max) v_max = v
    v_init = 1
    v_n++
  }

  if (a_ok) {
    a = a_raw + 0
    a_sum += a
    if (!a_init || a < a_min) a_min = a
    if (!a_init || a > a_max) a_max = a
    a_init = 1
    a_n++
  }

  if (v_ok && a_ok) {
    p = v * a
    p_sum += p
    if (!p_init || p < p_min) p_min = p
    if (!p_init || p > p_max) {
      p_max = p
      p_max_ts = (ts_raw != "" ? ts_raw : "N/A")
    }
    p_init = 1
    p_n++

    ep = parse_epoch(ts_raw)
    if (ep >= 0) {
      if (has_prev_p) {
        dt = ep - prev_p_ep
        if (dt > 0) {
          eff_dt = (dt > max_gap) ? max_gap : dt
          if (dt > max_gap) gap_clamped++
          # Trapezoidal integration across consecutive valid power samples
          energy_ws += 0.5 * (prev_p + p) * eff_dt
          int_time_s += eff_dt
          int_steps++
        }
      }
      prev_p = p
      prev_p_ep = ep
      has_prev_p = 1
    }
  }
}

END {
  printf "File: %s\n", FILENAME

  if (v_n > 0) {
    printf "Voltage (V) [n=%d]: min=%.4f avg=%.4f max=%.4f\n", v_n, v_min, v_sum / v_n, v_max
  } else {
    printf "Voltage (V) [n=0]: no valid numeric samples\n"
  }

  if (a_n > 0) {
    printf "Current (A) [n=%d]: min=%.4f avg=%.4f max=%.4f\n", a_n, a_min, a_sum / a_n, a_max
  } else {
    printf "Current (A) [n=0]: no valid numeric samples\n"
  }

  if (p_n > 0) {
    printf "Power   (W) [n=%d]: min=%.4f avg=%.4f max=%.4f (at %s)\n", p_n, p_min, p_sum / p_n, p_max, p_max_ts
  } else {
    printf "Power   (W) [n=%d]: no paired numeric voltage/current samples\n", p_n
  }
if
if if command -v adb >/dev/null 2>&1 && command -v python3 >/dev/null 2>&1; then
  { adb shell cat /proc/net/udp; adb shell cat /proc/net/udp6; } | python3 -c '
import ipaddress, socket, sys

STATES = {"01": "ESTABLISHED", "07": "UNCONN(CLOSE)"}

def dec_v4(h):
    return socket.inet_ntoa(bytes.fromhex(h)[::-1])

def dec_v6(h):
    raw = b"".join(bytes.fromhex(h[i:i+8])[::-1] for i in range(0, 32, 8))
    addr = ipaddress.IPv6Address(raw)
    return f"::ffff:{addr.ipv4_mapped}" if addr.ipv4_mapped else str(addr)

for line in sys.stdin:
    parts = line.split()
    if len(parts) < 8 or parts[0] == "sl":
        continue
    lh, lp = parts[1].split(":")
    rh, rp = parts[2].split(":")
    if len(lh) == 8:
        lstr = f"{dec_v4(lh)}:{int(lp, 16)}"
        rstr = f"{dec_v4(rh)}:{int(rp, 16)}"
        fam = "UDP4"
    elif len(lh) == 32:
        lstr = f"[{dec_v6(lh)}]:{int(lp, 16)}"
        rstr = f"[{dec_v6(rh)}]:{int(rp, 16)}"
        fam = "UDP6"
    else:
        continue
    st = STATES.get(parts[3], parts[3])
    print(f"{fam:<4} {lstr:<43} -> {rstr:<43} st={st:<14} uid={parts[7]}")
'
else
  echo "Missing adb or python3" >&2
fi
  if (int_steps > 0) {
    energy_wh = energy_ws / 3600.0
    printf "Energy (Wh) [steps=%d, span=%.1fs]: %.6f Wh (%.3f mWh)", int_steps, int_time_s, energy_wh, energy_wh * 1000.0
    if (gap_clamped > 0) {
      printf " [clamped %d gap(s) > %.0fs]", gap_clamped, max_gap
    }
    printf "\n"
  } else {
    printf "Energy (Wh): insufficient timestamped paired samples\n"
  }
}
' "$CSV_FILE"
EOF
chmod +x ~/scpi_psu_summary.sh
cat << 'EOF' > ~/scpi_psu_summary.sh
#!/usr/bin/env bash
set -euo pipefail

CSV_FILE="${1:-$HOME/psu_telemetry.csv}"

if [ ! -f "$CSV_FILE" ]; then
  echo "Error: CSV file $CSV_FILE not found." >&2
  exit 1
fi

awk -F',' '
function trim(s) {
  gsub(/^[[:space:]]+|[[:space:]]+$/, "", s)
  return s
}

function is_num(s) {
  return (s ~ /^[+-]?([0-9]+\.?[0-9]*|\.[0-9]+)([eE][+-]?[0-9]+)?$/)
}

NR == 1 { next }

{
  v_raw = trim($2)
  a_raw = trim($3)

  v_ok = is_num(v_raw)
  a_ok = is_num(a_raw)

  if (v_ok) {
    v = v_raw + 0
    v_sum += v
    if (!v_init || v < v_min) v_min = v
    if (!v_init || v > v_max) v_max = v
    v_init = 1
    v_n++
  }

  if (a_ok) {
    a = a_raw + 0
    a_sum += a
    if (!a_init || a < a_min) a_min = a
    if (!a_init || a > a_max) a_max = a
    a_init = 1
    a_n++
  }

  if (v_ok && a_ok) {
    p = v * a
    p_sum += p
    if (!p_init || p < p_min) p_min = p
    if (!p_init || p > p_max) p_max = p
    p_init = 1
    p_n++
  }
}

END {
  printf "File: %s\n", FILENAME

  if (v_n > 0) {
    printf "Voltage (V) [n=%d]: min=%.4f avg=%.4f max=%.4f\n", v_n, v_min, v_sum / v_n, v_max
  } else {
    printf "Voltage (V) [n=0]: no valid numeric samples\n"
  }

  if (a_n > 0) {
    printf "Current (A) [n=%d]: min=%.4f avg=%.4f max=%.4f\n", a_n, a_min, a_sum / a_n, a_max
  } else {
    printf "Current (A) [n=0]: no valid numeric samples\n"
  }

  if (p_n > 0) {
    printf "Power   (W) [n=%d]: min=%.4f avg=%.4f max=%.4f\n", p_n, p_min, p_sum / p_n, p_max
  } else {
    printf "Power   (W) [n=0]: no paired numeric voltage/current samples\n"
  }
}
' "$CSV_FILE"
EOF
chmod +x ~/scpi_psu_summary.sh
cat << 'EOF' > ~/scpi_psu_summary.sh
#!/usr/bin/env bash
set -euo pipefail

CSV_FILE="${1:-$HOME/psu_telemetry.csv}"

if [ ! -f "$CSV_FILE" ]; then
  echo "Error: CSV file $CSV_FILE not found." >&2
  exit 1
fi

awk -F',' '
NR == 1 { next }
{
  gsub(/^[[:space:]]+|[[:space:]]+$/, "", $2)
  gsub(/^[[:space:]]+|[[:space:]]+$/, "", $3)

  v_ok = ($2 ~ /^[+-]?([0-9]+\.?[0-9]*|\.[0-9]+)([eE][+-]?[0-9]+)?$/)
  a_ok = ($3 ~ /^[+-]?([0-9]+\.?[0-9]*|\.[0-9]+)([eE][+-]?[0-9]+)?$/)

  if (v_ok) {
    v = $2 + 0
    v_sum += v
    if (!v_init || v < v_min) v_min = v
    if (!v_init || v > v_max) v_max = v
    v_init = 1
    v_n++
  }

  if (a_ok) {
    a = $3 + 0
    a_sum += a
    if (!a_init || a < a_min) a_min = a
    if (!a_init || a > a_max) a_max = a
    a_init = 1
    a_n++
  }

  if (v_ok && a_ok) {
    p = v * a
    p_sum += p
    if (!p_init || p < p_min) p_min = p
    if (!p_init || p > p_max) p_max = p
    p_init = 1
    p_n++
  }
}
END {
  printf "File: %s\n", FILENAME
  if (v_n > 0) {
    printf "Voltage (V) [n=%d]: min=%.4f avg=%.4f max=%.4f\n", v_n, v_min, v_sum / v_n, v_max
  } else {
    printf "Voltage (V) [n=0]: no valid numeric samples\n"
  }
  if (a_n > 0) {
    printf "Current (A) [n=%d]: min=%.4f avg=%.4f max=%.4f\n", a_n, a_min, a_sum / a_n, a_max
  } else {
    printf "Current (A) [n=0]: no valid numeric samples\n"
  }
  if (p_n > 0) {
    printf "Power   (W) [n=%d]: min=%.4f avg=%.4f max=%.4f\n", p_n, p_min, p_sum / p_n, p_max
  } else {
    printf "Power   (W) [n=0]: no paired numeric samples\n"
  }
}
' "$CSV_FILE"
EOF
chmod +x ~/scpi_psu_summary.sh
cat << 'EOF' > ~/socket_arch_audit.sh
#!/usr/bin/env bash
set -euo pipefail

printf '=== Architecture ===\n'
uname -m
uname -srm

printf '\n=== Listening Sockets ===\n'
if command -v ss >/dev/null 2>&1; then
  ss -tulnp 2>/dev/null || ss -tuln 2>/dev/null || true
elif command -v netstat >/dev/null 2>&1; then
  netstat -tulnp 2>/dev/null || netstat -tuln 2>/dev/null || true
else
  echo "Neither ss nor netstat found; reading /proc/net/tcp and /proc/net/udp"
fi

printf '\n=== /proc/net Socket Counts ===\n'
for proto in tcp tcp6 udp udp6; do
  if [ -r "/proc/net/$proto" ]; then
    entries=$(( $(wc -l < "/proc/net/$proto") - 1 ))
    [ "$entries" -lt 0 ] && entries=0
    printf '%-6s entries: %d\n' "$proto" "$entries"
  fi
done
EOF
chmod +x ~/socket_arch_audit.sh
cat << 'EOF' > ~/watch_kali_bg.sh
#!/data/data/com.termux/files/usr/bin/env bash
set -u

LOG_FILE="$HOME/kali-bg.log"
TAG="Totalplay-94B4"
INTERVAL=30

while true; do
  MATCHES="$(ps aux | grep -E "[p]root|[k]ali" || true)"

  if [ -n "$MATCHES" ]; then
    {
      echo "=== $(date '+%Y-%m-%d %H:%M:%S') | $TAG | status=active ==="
      printf '%s\n' "$MATCHES"
    } >> "$LOG_FILE"
  else
    echo "=== $(date '+%Y-%m-%d %H:%M:%S') | $TAG | status=idle ===" >> "$LOG_FILE"
  fi

  sleep "$INTERVAL"
done
EOF
chmod +x ~/watch_kali_bg.sh

if pgrep -f "[w]atch_kali_bg.sh" >/dev/null 2>&1; then
  echo "Stopping existing watch_kali_bg.sh..."
  pkill -f "[w]atch_kali_bg.sh"
fi

termux-wake-unlock

if pgrep -f "[w]atch_kali_bg.sh" >/dev/null 2>&1; then
  echo "Still running"
else
  echo "Stopped"
fi

uname -a
termux-wake-lock
nohup ~/watch_kali_bg.sh >/dev/null 2>&1 &
set -euo pipefail
cat << 'EOF' > ~/udp_bench.c
#define _POSIX_C_SOURCE 200809L
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <inttypes.h>
#include <string.h>
#include <unistd.h>
#include <errno.h>
#include <time.h>
#include <math.h>
#include <signal.h>
#include <arpa/inet.h>
#include <sys/socket.h>

#define MIN_PAYLOAD 24
#define MAX_PAYLOAD 65507

typedef struct __attribute__((packed)) {
    uint64_t seq;
    uint64_t send_ns;
    uint32_t payload_len;
    uint32_t magic;
} udp_probe_hdr_t;

#define PROBE_MAGIC 0x55445042U /* "UDPB" */

static volatile sig_atomic_t g_stop = 0;

static void handle_sigint(int sig) {
    (void)sig;
    g_stop = 1;
}

static uint64_t now_ns(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000000000ULL + (uint64_t)ts.tv_nsec;
}

static void sleep_until_ns(uint64_t target_ns) {
    for (;;) {
        uint64_t cur = now_ns();
        if (cur >= target_ns || g_stop) break;
        uint64_t diff = target_ns - cur;
        struct timespec req;
        req.tv_sec = (time_t)(diff / 1000000000ULL);
        req.tv_nsec = (long)(diff % 1000000000ULL);
        nanosleep(&req, NULL);
    }
}

static int run_server(uint16_t port) {
    int fd = socket(AF_INET, SOCK_DGRAM, 0);
    if (fd < 0) {
        perror("socket");
        return 1;
    }

    int rcvbuf = 4 * 1024 * 1024;
    int sndbuf = 4 * 1024 * 1024;
    setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &rcvbuf, sizeof(rcvbuf));
    setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &sndbuf, sizeof(sndbuf));

    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = INADDR_ANY;
    addr.sin_port = htons(port);

    if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        perror("bind");
        close(fd);
        return 1;
    }

    printf("UDP echo server listening on port %u (Ctrl+C to stop)\n", port);

    uint8_t *buf = malloc(MAX_PAYLOAD);
    if (!buf) {
        perror("malloc");
        close(fd);
        return 1;
    }

    uint64_t echoed = 0;
    while (!g_stop) {
        struct sockaddr_in peer;
        socklen_t plen = sizeof(peer);
        ssize_t n = recvfrom(fd, buf, MAX_PAYLOAD, 0, (struct sockaddr *)&peer, &plen);
        if (n < 0) {
            if (errno == EINTR) continue;
            perror("recvfrom");
            break;
        }
        if ((size_t)n >= sizeof(udp_probe_hdr_t)) {
            udp_probe_hdr_t hdr;
            memcpy(&hdr, buf, sizeof(hdr));
            if (hdr.magic == PROBE_MAGIC) {
                ssize_t sent = sendto(fd, buf, (size_t)n, 0,
                                      (struct sockaddr *)&peer, plen);
                if (sent > 0) echoed++;
            }
        }
    }

    printf("\nServer stopped. Total probes echoed: %" PRIu64 "\n", echoed);
    free(buf);
    close(fd);
    return 0;
}

static int run_client(const char *ip, uint16_t port, size_t pkt_size,
                      double rate_mbps, double duration_sec) {
    if (pkt_size < MIN_PAYLOAD) pkt_size = MIN_PAYLOAD;
    if (pkt_size > MAX_PAYLOAD) pkt_size = MAX_PAYLOAD;
    if (rate_mbps <= 0.0) rate_mbps = 10.0;
    if (duration_sec <= 0.0) duration_sec = 5.0;

    int fd = socket(AF_INET, SOCK_DGRAM, 0);
    if (fd < 0) {
        perror("socket");
        return 1;
    }

    int buf_bytes = 4 * 1024 * 1024;
    setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &buf_bytes, sizeof(buf_bytes));
    setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &buf_bytes, sizeof(buf_bytes));

    struct timeval tv;
    tv.tv_sec = 0;
    tv.tv_usec = 2000; /* 2 ms non-blocking-like poll timeout for echo drain */
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMO, &tv, sizeof(tv));

    struct sockaddr_in srv;
    memset(&srv, 0, sizeof(srv));
    srv.sin_family = AF_INET;
    srv.sin_port = htons(port);
    if (inet_pton(AF_INET, ip, &srv.sin_addr) != 1) {
        fprintf(stderr, "Invalid IPv4 address: %s\n", ip);
        close(fd);
        return 1;
    }

    uint8_t *tx_buf = malloc(pkt_size);
    uint8_t *rx_buf = malloc(MAX_PAYLOAD);
    if (!tx_buf || !rx_buf) {
        perror("malloc");
        free(tx_buf);
        free(rx_buf);
        close(fd);
        return 1;
    }
    memset(tx_buf, 0x5A, pkt_size);

    /* Bits per second target -> bytes/sec -> interval in ns per packet */
    double bytes_per_sec = (rate_mbps * 1e6) / 8.0;
    double interval_ns_d = ((double)pkt_size / bytes_per_sec) * 1e9;
    uint64_t interval_ns = (interval_ns_d < 1.0) ? 1ULL : (uint64_t)interval_ns_d;

    uint64_t start_ns = now_ns();
    uint64_t end_ns = start_ns + (uint64_t)(duration_sec * 1e9);
    uint64_t next_send_ns = start_ns;

    uint64_t sent_pkts = 0;
    uint64_t echoed_pkts = 0;
    uint64_t highest_seq_seen = 0;
    uint64_t out_of_order = 0;
    uint64_t acked_bytes = 0;

    double rtt_min_ms = 1e9, rtt_max_ms = 0.0, rtt_sum_ms = 0.0;
    double prev_rtt_ms = -1.0;
    double jitter_rfc_ms = 0.0;
    double jitter_m2 = 0.0;
    double jitter_mean_diff = 0.0;
    uint64_t jitter_samples = 0;

    printf("Target: %s:%u | Payload: %zu B | Rate: %.2f Mbps | Duration: %.2f s\n",
           ip, port, pkt_size, rate_mbps, duration_sec);

    while (!g_stop && now_ns() < end_ns) {
        uint64_t cur_ns = now_ns();
        if (cur_ns < next_send_ns) {
            sleep_until_ns(next_send_ns);
        }
        if (g_stop || now_ns() >= end_ns) break;

        uint64_t tx_ts = now_ns();
        udp_probe_hdr_t hdr;
        hdr.seq = sent_pkts + 1;
        hdr.send_ns = tx_ts;
        hdr.payload_len = (uint32_t)pkt_size;
        hdr.magic = PROBE_MAGIC;
        memcpy(tx_buf, &hdr, sizeof(hdr));

        ssize_t s = sendto(fd, tx_buf, pkt_size, 0,
                           (struct sockaddr *)&srv, sizeof(srv));
        if (s > 0) {
            sent_pkts++;
        }
        next_send_ns += interval_ns;

        /* Drain available echoes without blocking pacing */
        for (;;) {
            ssize_t r = recvfrom(fd, rx_buf, MAX_PAYLOAD, 0, NULL, NULL);
            if (r < 0) {
                if (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR) break;
                perror("recvfrom");
                break;
            }
            if ((size_t)r < sizeof(udp_probe_hdr_t)) continue;

            uint64_t rx_ts = now_ns();
            udp_probe_hdr_t rhdr;
            memcpy(&rhdr, rx_buf, sizeof(rhdr));
            if (rhdr.magic != PROBE_MAGIC || rhdr.seq == 0 || rhdr.seq > sent_pkts) {
                continue;
            }

            echoed_pkts++;
            acked_bytes += (uint64_t)r;

            if (rhdr.seq > highest_seq_seen) {
                highest_seq_seen = rhdr.seq;
            } else {
                out_of_order++;
            }

            double rtt_ms = (double)(rx_ts - rhdr.send_ns) / 1e6;
            if (rtt_ms < rtt_min_ms) rtt_min_ms = rtt_ms;
            if (rtt_ms > rtt_max_ms) rtt_max_ms = rtt_ms;
            rtt_sum_ms += rtt_ms;

            if (prev_rtt_ms >= 0.0) {
                double d = fabs(rtt_ms - prev_rtt_ms);
                /* RFC 3550 exponential smoothing: J = J + (|D| - J)/16 */
                jitter_rfc_ms += (d - jitter_rfc_ms) / 16.0;

                /* Running mean & stddev of |RTT_i - RTT_{i-1}| */
                jitter_samples++;
                double delta = d - jitter_mean_diff;
                jitter_mean_diff += delta / (double)jitter_samples;
                double delta2 = d - jitter_mean_diff;
                jitter_m2 += delta * delta2;
            }
            prev_rtt_ms = rtt_ms;
        }
    }

    /* Brief grace window to collect late echoes */
    uint64_t drain_deadline = now_ns() + 200000000ULL; /* 200 ms */
    while (now_ns() < drain_deadline) {
        ssize_t r = recvfrom(fd, rx_buf, MAX_PAYLOAD, 0, NULL, NULL);
        if (r < 0) {
            if (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR) continue;
            break;
        }
        if ((size_t)r < sizeof(udp_probe_hdr_t)) continue;
        uint64_t rx_ts = now_ns();
        udp_probe_hdr_t rhdr;
        memcpy(&rhdr, rx_buf, sizeof(rhdr));
        if (rhdr.magic == PROBE_MAGIC && rhdr.seq > 0 && rhdr.seq <= sent_pkts) {
            echoed_pkts++;
            acked_bytes += (uint64_t)r;
            double rtt_ms = (double)(rx_ts - rhdr.send_ns) / 1e6;
            if (rtt_ms < rtt_min_ms) rtt_min_ms = rtt_ms;
            if (rtt_ms > rtt_max_ms) rtt_max_ms = rtt_ms;
            rtt_sum_ms += rtt_ms;
            if (prev_rtt_ms >= 0.0) {
                double d = fabs(rtt_ms - prev_rtt_ms);
                jitter_rfc_ms += (d - jitter_rfc_ms) / 16.0;
            }
            prev_rtt_ms = rtt_ms;
        }
    }

    uint64_t elapsed_ns = now_ns() - start_ns;
    double elapsed_s = (elapsed_ns > 0) ? ((double)elapsed_ns / 1e9) : 1e-9;

    uint64_t total_tx_bytes = sent_pkts * (uint64_t)pkt_size;
    double tx_mbps = ((double)total_tx_bytes * 8.0) / elapsed_s / 1e6;
    double echo_mbps = ((double)acked_bytes * 8.0) / elapsed_s / 1e6;

    uint64_t lost_pkts = (sent_pkts >= echoed_pkts) ? (sent_pkts - echoed_pkts) : 0;
    double loss_pct = (sent_pkts > 0)
                          ? ((double)lost_pkts / (double)sent_pkts) * 100.0
                          : 0.0;

    double rtt_avg_ms = (echoed_pkts > 0) ? (rtt_sum_ms / (double)echoed_pkts) : 0.0;
    double jitter_std_ms = (jitter_samples > 1)
                               ? sqrt(jitter_m2 / (double)(jitter_samples - 1))
                               : 0.0;

    printf("\n=== UDP Benchmark Results ===\n");
    printf("Elapsed time       : %.3f s\n", elapsed_s);
    printf("Packets sent       : %" PRIu64 "\n", sent_pkts);
    printf("Packets echoed     : %" PRIu64 "\n", echoed_pkts);
    printf("Packets lost/unack : %" PRIu64 " (%.3f%%)\n", lost_pkts, loss_pct);
    printf("Out-of-order       : %" PRIu64 "\n", out_of_order);
    printf("Sustained TX rate  : %.2f Mbps (%.2f MB/s)\n",
           tx_mbps, ((double)total_tx_bytes / elapsed_s) / 1e6);
    printf("Sustained Echo rate: %.2f Mbps (%.2f MB/s)\n",
           echo_mbps, ((double)acked_bytes / elapsed_s) / 1e6);
    if (echoed_pkts > 0) {
        printf("RTT min/avg/max    : %.3f / %.3f / %.3f ms\n",
               rtt_min_ms, rtt_avg_ms, rtt_max_ms);
        printf("RTT jitter (RFC3550): %.3f ms\n", jitter_rfc_ms);
        printf("RTT |d| mean/stddev: %.3f / %.3f ms\n",
               jitter_mean_diff, jitter_std_ms);
    } else {
        printf("RTT / jitter       : no echo responses received\n");
    }

    free(tx_buf);
    free(rx_buf);
    close(fd);
    return 0;
}

static void usage(const char *prog) {
    fprintf(stderr,
            "Usage:\n"
            "  %s server -p <port>\n"
            "  %s client -h <server_ip> -p <port> [-s <payload_bytes>] [-r <rate_mbps>] [-d <seconds>]\n",
            prog, prog);
}

int main(int argc, char **argv) {
    if (argc < 2) {
        usage(argv[0]);
        return 1;
    }

    signal(SIGINT, handle_sigint);
    signal(SIGTERM, handle_sigint);

    int is_server = 0, is_client = 0;
    if (strcmp(argv[1], "server") == 0) {
        is_server = 1;
    } else if (strcmp(argv[1], "client") == 0) {
        is_client = 1;
    } else {
        usage(argv[0]);
        return 1;
    }

    const char *ip = "127.0.0.1";
    uint16_t port = 9500;
    size_t pkt_size = 1200;
    double rate_mbps = 50.0;
    double duration_sec = 5.0;

    for (int i = 2; i < argc; i++) {
        if (strcmp(argv[i], "-h") == 0 && i + 1 < argc) {
            ip = argv[++i];
        } else if (strcmp(argv[i], "-p") == 0 && i + 1 < argc) {
            port = (uint16_t)atoi(argv[++i]);
        } else if (strcmp(argv[i], "-s") == 0 && i + 1 < argc) {
            pkt_size = (size_t)strtoull(argv[++i], NULL, 10);
        } else if (strcmp(argv[i], "-r") == 0 && i + 1 < argc) {
            rate_mbps = strtod(argv[++i], NULL);
        } else if (strcmp(argv[i], "-d") == 0 && i + 1 < argc) {
            duration_sec = strtod(argv[++i], NULL);
        } else {
            usage(argv[0]);
            return 1;
        }
    }

    if (is_server) {
        return run_server(port);
    }
    return run_client(ip, port, pkt_size, rate_mbps, duration_sec);
}
EOF
gcc -std=c11 -O2 ~/udp_bench.c -o ~/udp_bench -lm
WORKDIR="${HOME}/.lab_infra_6ghz_fiber_sat"
FIBER_DB="${WORKDIR}/fiber_restoration.json"
SAT_CACHE="${WORKDIR}/celestrak_active.tle"
wget -i youtube.com
mkdir -p "${WORKDIR}"

init_fiber_db() {
  if [[ ! -f "${FIBER_DB}" ]]; then
    cat <<'EOF' > "${FIBER_DB}"
[
  {
    "building": "Edificio Norte - Torre A",
    "segment": "Riser PB -> Piso 8",
    "fiber_count": 24,
    "status": "EN_EMPALME",
    "loss_db_target": 0.35,
    "notes": "Fusionando bandeja 2 y validando con OTDR"
  },
  {
    "building": "Edificio Sur - Acceso Principal",
    "segment": "Pozo Externo -> ODF Principal",
    "fiber_count": 48,
    "status": "RESTAURADO",
    "loss_db_target": 0.25,
    "notes": "Continuidad verificada y etiqueta actualizada"
  }
]
EOF
ps -fp 20072
  fi
}

check_6ghz_operator() {
  local operator_label="${1:-OPERADOR-6GHZ-LAB}"
  echo "=== [1] OPERADOR Y ESPECTRO 6 GHz (${operator_label}) ==="
  date -Iseconds

  if command -v ip >/dev/null 2>&1; then
    echo "--- Interfaces de red ---"
    ip -br link || true
  fi

  if command -v iw >/dev/null 2>&1; then
    echo "--- Capacidades / Frecuencias (iw phy) ---"
    iw phy 2>/dev/null | grep -E "Wiphy|Frequencies|59[0-9]{2}\.0 MHz|6[0-9]{3}\.0 MHz" | head -n 30 || true
    echo "--- Interfaces activas (iw dev) ---"
    iw dev 2>/dev/null || true
  else
    echo "Nota: 'iw' no está instalado en este entorno."
  fi
}

fiber_status() {
  init_fiber_db
  echo "=== [2] PROYECTO DE RESTAURACIÓN DE FIBRA ÓPTICA EN EDIFICIOS ==="
  cat "${FIBER_DB}"
}

fiber_update() {
  local building="${1:?Uso: $0 fiber-update \"<Edificio>\" \"<Segmento>\" <ESTADO> <PERDIDA_DB> \"<Notas>\"}"
  local segment="${2:?Falta segmento}"
  local status="${3:?Falta estado (PENDIENTE|EN_EMPALME|PRUEBAS|RESTAURADO)}"
  local loss_db="${4:?Falta pérdida estimada/medida en dB}"
  local notes="${5:-Sin observaciones}"

  init_fiber_db

  if command -v python3 >/dev/null 2>&1; then
    python3 - "${FIBER_DB}" "${building}" "${segment}" "${status}" "${loss_db}" "${notes}" <<'PY'
import json, sys

db_path, building, segment, status, loss_db, notes = sys.argv[1:]
with open(db_path, "r", encoding="utf-8") as f:
    data = json.load(f)

updated = False
for item in data:
    if item.get("building") == building and item.get("segment") == segment:
        item["status"] = status
        item["loss_db_target"] = float(loss_db)
        item["notes"] = notes
        updated = True
        break

if not updated:
    data.append({
        "building": building,
        "segment": segment,
        "fiber_count": 24,
        "status": status,
        "loss_db_target": float(loss_db),
        "notes": notes
    })

with open(db_path, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2, ensure_ascii=False)
    f.write("\n")

print(f"Registro actualizado: {building} | {segment} -> {status}")
PY
  else
    echo "Se requiere python3 para actualizar ${FIBER_DB} de forma segura." >&2
    exit 1
  fi
}

check_satellites() {
  local filter_term="${1:-STARLINK}"
  echo "=== [3] SATÉLITES / TLE (Filtro: ${filter_term}) ==="

  if command -v curl >/dev/null 2>&1; then
    if curl -fsSL --max-time 8 "https://celestrak.org/NORAD/elements/gp.php?GROUP=active&FORMAT=tle" -o "${SAT_CACHE}.tmp" 2>/dev/null && [[ -s "${SAT_CACHE}.tmp" ]]; then
      mv "${SAT_CACHE}.tmp" "${SAT_CACHE}"
      echo "Caché TLE actualizada en: ${SAT_CACHE}"
    else
      rm -f "${SAT_CACHE}.tmp"
      echo "Sin acceso directo a CelesTrak o tiempo agotado; usando caché local si existe."
    fi
  fi

  if [[ -f "${SAT_CACHE}" ]]; then
    grep -i -A 2 -- "${filter_term}" "${SAT_CACHE}" | head -n 18 || echo "Sin coincidencias para '${filter_term}'."
  else
    echo "No hay archivo TLE local todavía."
  fi
}

usage() {
  cat <<EOF
Uso: $0 <comando> [argumentos]

Comandos:
  6ghz [NOMBRE_OPERADOR]                 Inspecciona red/frecuencias y muestra perfil 6 GHz
  fiber-list                             Lista el estado de restauración de fibra por edificio
  fiber-update "Edif" "Tram" EST DB "Nota" Agrega o actualiza un tramo de fibra óptica
  sat [FILTRO]                           Consulta/filtra TLE de satélites activos (ej. STARLINK, ONEWEB, IRIDIUM)
  all [NOMBRE_OPERADOR] [FILTRO_SAT]     Ejecuta los tres módulos en secuencia
EOF
}

cmd="${1:-all}"
case "${cmd}" in
  6ghz)
    check_6ghz_operator "${2:-OPERADOR-6GHZ-LAB}"
    ;;
  fiber-list)
    fiber_status
    ;;
  fiber-update)
    shift
    fiber_update "$@"
    ;;
  sat)
    check_satellites "${2:-STARLINK}"
    ;;
  all)
    op="${2:-OPERADOR-6GHZ-LAB}"
    sat_filter="${3:-STARLINK}"
    check_6ghz_operator "${op}"
    echo ""
    fiber_status
    echo ""
    check_satellites "${sat_filter}"
    ;;
  -h|--help|help)
    usage
    ;;
  *)
    usage
    exit 1
    ;;
esac
cat <<'EOF' > ~/lab_infra_tracker.sh
# (pega aquí el contenido del script)
EOF
chmod +x ~/lab_infra_tracker.sh

~/lab_infra_tracker.sh all "RED-6GHZ-TEST" "STARLINK"
~/lab_infra_tracker.sh fiber-update "Edificio Poniente" "Vertical Piso 1 -> Piso 6" "PRUEBAS" "0.28" "Atenuación dentro de margen"

cat << 'EOF' > ~/boot_x86_64.sh
#!/usr/bin/env bash
set -euo pipefail

IMG_PATH="${1:-$HOME/x86_64_disk.qcow2}"
RAM_MB="${2:-2048}"
CORES="${3:-4}"

if [ ! -f "$IMG_PATH" ]; then
  echo "Disk image not found: $IMG_PATH" >&2
  exit 1
fi

qemu-system-x86_64 \
  -machine q35 \
  -accel tcg,thread=multi \
  -cpu qemu64 \
  -smp "sockets=1,cores=${CORES},threads=1" \
  -m "$RAM_MB" \
  -drive if=pflash,format=raw,readonly=on,file="$PREFIX/share/qemu/edk2-x86_64-code.fd" \
  -drive "file=${IMG_PATH},if=virtio,format=qcow2" \
  -boot c \
  -netdev user,id=net0,hostfwd=tcp::2222-:22 \
  -device virtio-net-pci,netdev=net0 \
  -vga std \
  -vnc 127.0.0.1:1
EOF
chmod +x ~/boot_x86_64.sh
cat << 'EOF' > ~/wifi-6ghz-diag.sh
#!/usr/bin/env bash
set -euo pipefail

echo "PQQTaAzH42"
echo "=== 6 GHz Link & Low-Level Socket Diagnostics ==="
date -u +"%Y-%m-%dT%H:%M:%SZ"

echo "--- System & Kernel ---"
uname -a

echo "--- Network Interfaces & IP Addresses ---"
ip -br addr
ip -6 route show

echo "--- Socket & TCP State Summary ---"
ss -s 2>/dev/null || cat /proc/net/tcp

echo "--- Wi-Fi / Wireless Sysfs & Driver Info ---"
for iface in /sys/class/net/*; do
    name="$(basename "$iface")"
    [ "$name" = "lo" ] && continue
    echo "Interface: $name"
    [ -r "$iface/operstate" ] && echo "  operstate: $(cat "$iface/operstate")"
    [ -r "$iface/mtu" ] && echo "  mtu: $(cat "$iface/mtu")"
    [ -r "$iface/address" ] && echo "  mac: $(cat "$iface/address")"
    [ -d "$iface/wireless" ] && echo "  wireless: present"
done

if [ -r /proc/net/wireless ]; then
    echo "--- /proc/net/wireless ---"
    cat /proc/net/wireless
fi

echo "--- TCP Socket Buffer Limits (rmem / wmem) ---"
for p in /proc/sys/net/core/rmem_max /proc/sys/net/core/wmem_max /proc/sys/net/ipv4/tcp_rmem /proc/sys/net/ipv4/tcp_wmem; do
    [ -r "$p" ] && echo "  $p: $(cat "$p")"
done
EOF
chmod +x ~/wifi-6ghz-diag.sh
~/wifi-6ghz-diag.sh
cat << 'EOF' > ~/udp_link_probe.c
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <unistd.h>
#include <arpa/inet.h>
#include <sys/socket.h>
#include <openssl/hmac.h>
#include <openssl/crypto.h>

#define BUF_SIZE 1400

static void make_tag(const uint8_t *key, size_t key_len,
                     const uint8_t *payload, size_t payload_len,
                     uint8_t out[32]) {
    unsigned int len = 0;
    HMAC(EVP_sha256(), key, (int)key_len, payload, payload_len, out, &len);
}

int main(int argc, char **argv) {
    if (argc < 4) {
        fprintf(stderr, "Usage: %s <server|client> <ip> <port> [key]\n", argv[0]);
        return 1;
    }

    int is_server = (strcmp(argv[1], "server") == 0);
    const char *ip = argv[2];
    uint16_t port = (uint16_t)atoi(argv[3]);
    const char *key_str = (argc >= 5) ? argv[4] : "lab-link-key";

    int fd = socket(AF_INET, SOCK_DGRAM, 0);
    if (fd < 0) {
        perror("socket");
        return 1;
    }

    int buf_bytes = 2 * 1024 * 1024;
    setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &buf_bytes, sizeof(buf_bytes));
    setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &buf_bytes, sizeof(buf_bytes));

    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons(port);

    if (is_server) {
        addr.sin_addr.s_addr = INADDR_ANY;
        if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
            perror("bind");
            close(fd);
            return 1;
        }
        printf("UDP server listening on :%u\n", port);

        uint8_t pkt[32 + BUF_SIZE];
        for (;;) {
            struct sockaddr_in peer;
            socklen_t plen = sizeof(peer);
            ssize_t n = recvfrom(fd, pkt, sizeof(pkt), 0, (struct sockaddr *)&peer, &plen);
            if (n <= 32) continue;

            size_t payload_len = (size_t)n - 32;
            uint8_t calc_tag[32];
            make_tag((const uint8_t *)key_str, strlen(key_str),
                     pkt + 32, payload_len, calc_tag);

            if (CRYPTO_memcmp(pkt, calc_tag, 32) == 0) {
                printf("Valid frame (%zu bytes) from %s:%u\n",
                       payload_len, inet_ntoa(peer.sin_addr), ntohs(peer.sin_port));
            } else {
                fprintf(stderr, "Invalid HMAC tag dropped\n");
            }
        }
    } else {
        if (inet_pton(AF_INET, ip, &addr.sin_addr) != 1) {
            fprintf(stderr, "Invalid IPv4 address\n");
            close(fd);
            return 1;
        }
        const char *msg = "UDP_PROBE_FRAME_6GHZ_LAB";
        uint8_t pkt[32 + BUF_SIZE];
        size_t mlen = strlen(msg);
        make_tag((const uint8_t *)key_str, strlen(key_str),
                 (const uint8_t *)msg, mlen, pkt);
        memcpy(pkt + 32, msg, mlen);

        ssize_t sent = sendto(fd, pkt, 32 + mlen, 0,
                              (struct sockaddr *)&addr, sizeof(addr));
        printf("Sent %zd bytes UDP probe\n", sent);
    }

    close(fd);
    return 0;
}
EOF
gcc -std=c11 -O2 ~/udp_link_probe.c -o ~/udp_link_probe -lcrypto
cat << 'EOF' > ~/setup_lab_env.sh
#!/usr/bin/env bash
set -euo pipefail

# Calculos numericos solicitados
c=$((4 * 8))
B=$((90 * 90))
b_val="${1:-1}"
x=$((B * b_val * b_val))

echo "=== Calculos ==="
echo "c = $c"
echo "B = $B"
echo "x (con b=$b_val) = $x"

mkdir -p ~/lab_workspace
cd ~/lab_workspace

if command -v apt-get >/dev/null 2>&1; then
    echo "=== Instalando paquetes base (Debian / Kali) ==="
    sudo apt-get update
    sudo apt-get install -y --no-install-recommends \
        build-essential \
        default-jdk \
        iproute2 \
        curl \
        openssl
else
    echo "Gestor apt-get no detectado; instala build-essential, JDK y openssl segun tu sistema."
fi

echo "=== Entorno listo en ~/lab_workspace ==="
EOF
chmod +x ~/setup_lab_env.sh
~/setup_lab_env.sh
g++ -O2 -Wall -Wextra -o can_auth can_auth.cpp -lcrypto
adb shell cat /proc/net/udp
adb shell cat /proc/net/udp6
cat << 'EOF' > sim_sde_common_vs_indep.py
import numpy as np
import matplotlib.pyplot as plt

# Parámetros de la SDE: dX_t = -lam * X_t dt + sigma * X_t dW_t
lam = 0.2        # drift (> 0)
sigma = 1.0      # intensidad de ruido multiplicativo
T = 15.0         # tiempo total
dt = 0.002       # paso de tiempo
n_steps = int(T / dt)
n_paths = 500    # número de simulaciones Monte Carlo

X0 = 1.5
Y0 = 0.5
seed = 42

rng = np.random.default_rng(seed)
t = np.linspace(0.0, T, n_steps + 1)

# Arreglos para almacenar trayectorias: (n_paths, n_steps + 1)
# 1) Ruido común
Xc = np.empty((n_paths, n_steps + 1))
Yc = np.empty((n_paths, n_steps + 1))
Xc[:, 0], Yc[:, 0] = X0, Y0

# 2) Ruido independiente
Xi = np.empty((n_paths, n_steps + 1))
Yi = np.empty((n_paths, n_steps + 1))
Xi[:, 0], Yi[:, 0] = X0, Y0

sqrt_dt = np.sqrt(dt)

for k in range(n_steps):
    dW1 = rng.normal(0.0, sqrt_dt, size=n_paths)
    dW2 = rng.normal(0.0, sqrt_dt, size=n_paths)

    # Ruido común: ambas copias reciben dW1
    Xc[:, k + 1] = Xc[:, k] + (-lam * Xc[:, k]) * dt + sigma * Xc[:, k] * dW1
    Yc[:, k + 1] = Yc[:, k] + (-lam * Yc[:, k]) * dt + sigma * Yc[:, k] * dW1

    # Ruido independiente: dW1 para Xi, dW2 para Yi
    Xi[:, k + 1] = Xi[:, k] + (-lam * Xi[:, k]) * dt + sigma * Xi[:, k] * dW1
    Yi[:, k + 1] = Yi[:, k] + (-lam * Yi[:, k]) * dt + sigma * Yi[:, k] * dW2

diff_common = np.abs(Xc - Yc)
diff_indep = np.abs(Xi - Yi)

# Resumen numérico en t = T
lyap_theory = -lam - 0.5 * sigma**2
ms_rate_theory = -2.0 * lam + sigma**2

print(f"Exponente de Lyapunov teórico (ruido común): {lyap_theory:.3f}")
print(f"Tasa de media cuadrática teórica (-2*lam + sigma^2): {ms_rate_theory:.3f}")
print("-" * 55)
print(f"t = {T:.1f} | Ruido común         -> mediana |X-Y| = {np.median(diff_common[:, -1]):.3e}, E[|X-Y|^2] = {np.mean(diff_common[:, -1]**2):.3e}")
print(f"t = {T:.1f} | Ruido independiente -> mediana |X-Y| = {np.median(diff_indep[:, -1]):.3e}, E[|X-Y|^2] = {np.mean(diff_indep[:, -1]**2):.3e}")

# Gráfica en escala semilogarítmica
fig, axes = plt.subplots(1, 2, figsize=(12, 4.8))

# Panel 1: 15 trayectorias de ejemplo
ax = axes[0]
for i in range(15):
    ax.plot(t, diff_common[i] + 1e-16, color="tab:blue", alpha=0.35, linewidth=1.0,
            label="Ruido común" if i == 0 else None)
    ax.plot(t, diff_indep[i] + 1e-16, color="tab:red", alpha=0.35, linewidth=1.0,
            label="Ruido independiente" if i == 0 else None)

ax.set_yscale("log")
ax.set_xlabel("Tiempo $t$")
ax.set_ylabel(r"$|X_t - Y_t|$ (escala log)")
ax.set_title("Trayectorias individuales")
ax.grid(True, which="both", linestyle="--", alpha=0.4)
ax.legend()

# Panel 2: Mediana empírica y pendiente teórica de Lyapunov
ax = axes[1]
med_common = np.median(diff_common, axis=0)
med_indep = np.median(diff_indep, axis=0)
lyap_curve = np.abs(X0 - Y0) * np.exp(lyap_theory * t)

ax.plot(t, med_common + 1e-16, color="tab:blue", linewidth=2.0, label="Mediana (ruido común)")
ax.plot(t, med_indep + 1e-16, color="tab:red", linewidth=2.0, label="Mediana (ruido independiente)")
ax.plot(t, lyap_curve + 1e-16, color="black", linestyle="--", linewidth=1.6,
        label=rf"$|X_0-Y_0| e^{{({lyap_theory:.2f})t}}$")

ax.set_yscale("log")
ax.set_xlabel("Tiempo $t$")
ax.set_ylabel(r"Mediana de $|X_t - Y_t|$")
ax.set_title("Convergencia casi segura vs. separación")
ax.grid(True, which="both", linestyle="--", alpha=0.4)
ax.legend()

plt.tight_layout()
plt.savefig("sde_common_vs_indep.png", dpi=150)
print("Gráfica guardada en: sde_common_vs_indep.png")
EOF
python3 sim_sde_common_vs_indep.py

mkdir -p ~/.local/bin
cat << 'EOF' > ~/.local/bin/compress_msf_audit_archive.sh
#!/usr/bin/env bash
set -euo pipefail

AUDIT_DIR="${AUDIT_DIR:-/tmp/msf_audit_logs}"
ARCHIVE_DIR="${ARCHIVE_DIR:-${AUDIT_DIR}/archive}"
RETAIN_DAYS="${RETAIN_DAYS:-30}"
COMPRESS_AGE_DAYS="${COMPRESS_AGE_DAYS:-1}"
LOCK_FILE="${LOCK_FILE:-${AUDIT_DIR}/.msf-cidr-audit.lock}"

mkdir -p "$AUDIT_DIR" "$ARCHIVE_DIR"
touch "$LOCK_FILE"
chmod 0600 "$LOCK_FILE"

if command -v gzip >/dev/null 2>&1; then
  COMPRESS_CMD=(gzip -9 -n -f)
  EXT=".gz"
else
  echo "gzip is required" >&2
  exit 1
fi

if command -v sha256sum >/dev/null 2>&1; then
  HASH_CMD=(sha256sum)
elif command -v shasum >/dev/null 2>&1; then
  HASH_CMD=(shasum -a 256)
else
  echo "sha256sum or shasum is required" >&2
  exit 1
fi

today_utc="$(date -u +%Y-%m-%d)"
cutoff_epoch="$(date -u -d "${RETAIN_DAYS} days ago" +%s 2>/dev/null || date -u -v-"${RETAIN_DAYS}d" +%s)"
compress_cutoff_epoch="$(date -u -d "${COMPRESS_AGE_DAYS} days ago" +%s 2>/dev/null || date -u -v-"${COMPRESS_AGE_DAYS}d" +%s)"

partition_epoch() {
  local day="$1"
  date -u -d "${day} 00:00:00" +%s 2>/dev/null || date -u -j -f "%Y-%m-%d %H:%M:%S" "${day} 00:00:00" +%s
}

exec 9>"$LOCK_FILE"
flock -x 9

shopt -s nullglob
for src in "${AUDIT_DIR}"/msf-cidr-audit-*.jsonl; do
  base="$(basename "$src")"
  if [[ "$base" =~ ^msf-cidr-audit-([0-9]{4}-[0-9]{2}-[0-9]{2})\.jsonl$ ]]; then
    day="${BASH_REMATCH[1]}"
    [[ "$day" == "$today_utc" ]] && continue
    p_epoch="$(partition_epoch "$day")"
    if (( p_epoch <= cutoff_epoch )); then
      mv -f -- "$src" "${ARCHIVE_DIR}/${base}"
    fi
  fi
done

for raw in "${ARCHIVE_DIR}"/msf-cidr-audit-*.jsonl; do
  base="$(basename "$raw")"
  if [[ "$base" =~ ^msf-cidr-audit-([0-9]{4}-[0-9]{2}-[0-9]{2})\.jsonl$ ]]; then
    day="${BASH_REMATCH[1]}"
    [[ "$day" == "$today_utc" ]] && continue
    p_epoch="$(partition_epoch "$day")"
    (( p_epoch <= compress_cutoff_epoch )) || continue

    "${COMPRESS_CMD[@]}" "$raw"
    archive_file="${raw}${EXT}"
    tmp_sum="${archive_file}.sha256.tmp"
    final_sum="${archive_file}.sha256"

    (
      cd "$ARCHIVE_DIR"
      "${HASH_CMD[@]}" "$(basename "$archive_file")" > "$(basename "$tmp_sum")"
    )
    mv -f -- "$tmp_sum" "$final_sum"
  fi
done
shopt -u nullglob

flock -u 9
exec 9>&-
EOF
chmod 0755 ~/.local/bin/compress_msf_audit_archive.sh
mkdir -p "$HOME/.config/systemd/user"

mkdir -p "$HOME/.config/systemd/user"

cat << 'EOF' > "$HOME/.config/systemd/user/ha-tv-logger.service"
[Unit]
Description=Home Assistant TV State Logger (rf-link-monitor)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
EnvironmentFile=-%h/.config/rf_link_mcp.env
ExecStart=/bin/bash -lc 'set -a; [ -f "$HOME/.config/rf_link_mcp.env" ] && source "$HOME/.config/rf_link_mcp.env"; set +a; exec "$HOME/mcp_rf/ha_tv_logger.sh" poll --entity "${HA_TV_ENTITY:-media_player.lg_webos_tv}" --interval "${HA_POLL_INTERVAL:-15}"'
Restart=on-failure
RestartSec=10

[Install]
WantedBy=default.target
EOF

systemctl --user daemon-reload
systemctl --user enable --now ha-tv-logger.service

cat << 'EOF' > "$HOME/.config/systemd/user/ha-tv-logger.service"
[Unit]
Description=Home Assistant TV State Logger (rf-link-monitor)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
EnvironmentFile=-%h/.config/rf_link_mcp.env
ExecStart=/bin/bash -lc 'set -a; [ -f "$HOME/.config/rf_link_mcp.env" ] && source "$HOME/.config/rf_link_mcp.env"; set +a; exec "$HOME/mcp_rf/ha_tv_logger.sh" poll --entity "${HA_TV_ENTITY:-media_player.lg_webos_tv}" --interval "${HA_POLL_INTERVAL:-15}"'
Restart=on-failure
RestartSec=10

[Install]
WantedBy=default.target
EOF
python3 pcap_host_summary.py captura.pcap --top 15
python3 pcap_host_summary.py captura.pcap --proto udp --port 53 --json dns_summary.json
systemctl --user daemon-reload
systemctl --user enable --now ha-tv-logger.service
sha256sum gradle/wrapper/gradle-wrapper.jar

python timing_cli.py --synthetic --out-dir report_out --strict-env

taskset -c 2 python timing_cli.py \
  --samples capturas_rsa.npz \
  --pair exp_check:clase_a:clase_b \
  --pair pad_check:pad_ok:pad_err \
  --aa-group clase_a \
  --out-dir report_rsa \
  --max-affinity-cpus 1 \
  --strict-env

