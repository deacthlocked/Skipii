#!/usr/bin/env bash
set -euo pipefail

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

