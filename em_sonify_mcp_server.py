#!/usr/bin/env python3
#!/usr/bin/env python3
"""Emulador simple de panel de enrutamiento y control de tráfico (QoS)."""

from dataclasses import dataclass
import ipaddress
import time


@dataclass
class RouteEntry:
    prefix: ipaddress.IPv4Network
    next_hop: str
    iface: str
    metric: int = 10


class TrafficControlPanel:
    def __init__(self, rate_kbps: int = 1000, burst_kb: int = 64) -> None:
        self.routes: list[RouteEntry] = []
        self.rate_bytes_per_sec = rate_kbps * 1000 / 8
        self.capacity = burst_kb * 1024
        self.tokens = self.capacity
        self.last_ts = time.monotonic()
        self.forwarded = 0
        self.dropped = 0

    def add_route(self, cidr: str, next_hop: str, iface: str, metric: int = 10) -> None:
        net = ipaddress.ip_network(cidr, strict=False)
        self.routes.append(RouteEntry(net, next_hop, iface, metric))
        self.routes.sort(key=lambda r: (-r.prefix.prefixlen, r.metric))

    def lookup(self, dst_ip: str) -> RouteEntry | None:
        addr = ipaddress.ip_address(dst_ip)
        for route in self.routes:
            if addr in route.prefix:
                return route
        return None

    def ingest_packet(self, dst_ip: str, size_bytes: int) -> str:
        now = time.monotonic()
        elapsed = max(0.0, now - self.last_ts)
        self.last_ts = now
        self.tokens = min(self.capacity, self.tokens + elapsed * self.rate_bytes_per_sec)

        route = self.lookup(dst_ip)
        if route is None:
            self.dropped += 1
            return f"DROP (no route) dst={dst_ip}"

        if size_bytes > self.tokens:
            self.dropped += 1
            return f"DROP (policer) dst={dst_ip} via {route.next_hop} ({route.iface})"

        self.tokens -= size_bytes
        self.forwarded += 1
        return f"FWD dst={dst_ip} via {route.next_hop} ({route.iface}) bytes={size_bytes}"

    def render_panel(self) -> str:
        lines = [
            "=== PANEL DE ENRUTAMIENTO Y CONTROL DE TRÁFICO ===",
            f"FWD: {self.forwarded} | DROP: {self.dropped} | Tokens: {int(self.tokens)} B",
            "Rutas (LPM):",
        ]
        for r in self.routes:
            lines.append(f"  {str(r.prefix):<18} -> {r.next_hop:<15} dev {r.iface} metric {r.metric}")
        return "\n".join(lines)


if __name__ == "__main__":
    panel = TrafficControlPanel(rate_kbps=512, burst_kb=4)
    panel.add_route("0.0.0.0/0", "192.168.100.1", "eth0", metric=100)
    panel.add_route("10.20.0.0/16", "10.20.0.1", "tun0", metric=20)

    for dst, sz in [("10.20.5.10", 1200), ("192.168.100.1", 1500), ("172.16.0.1", 5000)]:
        print(panel.ingest_packet(dst, sz))
    print()
    print(panel.render_panel())

import base64
import json
import logging
import subprocess
import sys
import math
from dataclasses import dataclass

@dataclass
class CapaAtmosferica:
    nombre: str
    z_base_m: float       # Altitud base de la capa (m)
    z_top_m: float        # Altitud superior de la capa (m)
    gradiente_k_m: float  # dT/dz en K/m (negativo si T baja con la altura)

def simular_atmosfera_por_capas(
    capas: list[CapaAtmosferica],
    dz_m: float = 100.0,
    p0_pa: float = 101325.0,
    t0_k: float = 288.15,
    masa_molar_kg_mol: float = 0.0289644,  # Aire seco (~28.96 g/mol)
    g_m_s2: float = 9.80665,
) -> list[dict[str, float | str]]:
    """
    Integra numéricamente el perfil vertical de presión, densidad y temperatura
    mediante Euler explícito / paso pequeño dz_m usando:
      - Ecuación hidrostática: dp/dz = -rho * g
      - Ley del gas ideal: rho = p / (R_s * T)
    """
    r_universal = 8.314462618  # J / (mol * K)
    r_especifica = r_universal / masa_molar_kg_mol  # J / (kg * K)

    p = p0_pa
    t = t0_k
    rho = p / (r_especifica * t)

    resultados: list[dict[str, float | str]] = [
        {
            "capa": capas[0].nombre if capas else "Superficie",
            "z_m": 0.0,
            "t_k": t,
            "p_pa": p,
            "rho_kg_m3": rho,
        }
    ]

    z_actual = 0.0

    for capa in capas:
        if z_actual < capa.z_base_m:
            z_actual = capa.z_base_m

        while z_actual < capa.z_top_m - 1e-9:
            paso = min(dz_m, capa.z_top_m - z_actual)

            # Actualización de temperatura según gradiente de la capa
            t_siguiente = t + capa.gradiente_k_m * paso
            t_media = 0.5 * (t + t_siguiente)

            # Densidad actual (ley del gas ideal)
            rho_actual = p / (r_especifica * t)

            # Ecuación hidrostática: dp = -rho * g * dz
            dp = -rho_actual * g_m_s2 * paso
            p_siguiente = max(0.0, p + dp)

            z_siguiente = z_actual + paso
            t = t_siguiente
            p = p_siguiente
            rho = p / (r_especifica * t) if t > 0 else 0.0
            z_actual = z_siguiente

            resultados.append(
                {
                    "capa": capa.nombre,
                    "z_m": z_actual,
                    "t_k": t,
                    "p_pa": p,
                    "rho_kg_m3": rho,
                }
            )

    return resultados


def imprimir_resumen(perfil: list[dict[str, float | str]], cada_km: float = 2.0) -> None:
    print(f"{'Altitud (km)':>12} | {'Capa':<14} | {'Temp (K)':>10} | {'Presión (hPa)':>14} | {'Densidad (kg/m³)':>17}")
    print("-" * 82)

    ultimo_km_impreso = -cada_km
    for fila in perfil:
        z_km = float(fila["z_m"]) / 1000.0
        if z_km - ultimo_km_impreso >= cada_km - 1e-9 or abs(z_km) < 1e-9:
            print(
                f"{z_km:12.2f} | "
                f"{str(fila['capa']):<14} | "
                f"{float(fila['t_k']):10.2f} | "
                f"{float(fila['p_pa']) / 100.0:14.3f} | "
                f"{float(fila['rho_kg_m3']):17.6f}"
            )
            ultimo_km_impreso = z_km

if __name__ == "__main__":
    # Ejemplo inspirado en la atmósfera estándar terrestre (0 a 32 km)
    capas_ejemplo = [
        CapaAtmosferica("Troposfera", 0.0, 11000.0, -0.0065),
        CapaAtmosferica("Tropopausa/Est.", 11000.0, 20000.0, 0.0),
        CapaAtmosferica("Estratosfera", 20000.0, 32000.0, 0.0010),
    ]

    perfil_atm = simular_atmosfera_por_capas(
        capas=capas_ejemplo,
        dz_m=100.0,
        p0_pa=101325.0,
        t0_k=288.15,
        masa_molar_kg_mol=0.0289644,
        g_m_s2=9.80665,
    )

    imprimir_resumen(perfil_atm, cada_km=2.0)
from pathlib import Path
logging.basicConfig(
    level=logging.INFO,
    format="[em_sonify_mcp] %(levelname)s: %(message)s",
    stream=sys.stderr,
)
log = logging.getLogger("em_sonify_mcp")

def send_rpc(payload: dict) -> None:
    raw = json.dumps(payload, ensure_ascii=False)
    sys.stdout.write(raw + "\n")
    sys.stdout.flush()

def run_scan_and_sonify(max_items: int = 4, play: bool = False) -> dict:
    script_path = Path.home() / "em_sonify_mcp.sh"
    cmd = [str(script_path), "--max-items", str(max_items)]
    if play:
        cmd.append("--play")

    proc = subprocess.run(
        cmd,
        capture_output=True,
        text=True,
        check=False,
    )
    if proc.stderr:
        for err_line in proc.stderr.splitlines():
            log.warning("sh stderr: %s", err_line)

    if proc.returncode != 0:
        return {
            "isError": True,
            "content": [
                {
                    "type": "text",
                    "text": f"Fallo al ejecutar em_sonify_mcp.sh (rc={proc.returncode})",
                }
            ],
        }

    # Espera, por ejemplo, la ruta del WAV generado en stdout del script auxiliar
    wav_path = Path(proc.stdout.strip().splitlines()[-1]) if proc.stdout.strip() else None
    content = [{"type": "text", "text": f"Escaneo completado (max_items={max_items}, play={play})."}]

    if wav_path and wav_path.is_file():
        wav_b64 = base64.b64encode(wav_path.read_bytes()).decode("ascii")
        content.append(
            {
                "type": "audio",
                "data": wav_b64,
                "mimeType": "audio/wav",
            }
        )

    return {"isError": False, "content": content}


def handle_request(msg: dict) -> dict | None:
    msg_id = msg.get("id")
    method = msg.get("method", "")
    params = msg.get("params") or {}

    # Notificaciones: no requieren respuesta JSON-RPC
    if msg_id is None:
        log.debug("Notificación recibida: %s", method)
        return None

    if method == "initialize":
        proto = params.get("protocolVersion", "2024-11-05")
        return {
            "jsonrpc": "2.0",
            "id": msg_id,
            "result": {
                "protocolVersion": proto,
                "capabilities": {"tools": {}},
                "serverInfo": {"name": "em-sonify-mcp", "version": "1.0.0"},
            },
        }

    if method == "ping":
        return {"jsonrpc": "2.0", "id": msg_id, "result": {}}

    if method == "tools/list":
        return {
            "jsonrpc": "2.0",
            "id": msg_id,
            "result": {
                "tools": [
                    {
                        "name": "scan_and_sonify_rf",
                        "description": "Escanea señales RF y genera audio WAV sonificado.",
                        "inputSchema": {
                            "type": "object",
                            "properties": {
                                "max_items": {"type": "integer", "minimum": 1, "default": 4},
                                "play": {"type": "boolean", "default": False},
                            },
                        },
                    }
                ]
            },
        }

    if method == "tools/call":
        name = params.get("name")
        args = params.get("arguments") or {}
        if name == "scan_and_sonify_rf":
            result = run_scan_and_sonify(
                max_items=int(args.get("max_items", 4)),
                play=bool(args.get("play", False)),
            )
            return {"jsonrpc": "2.0", "id": msg_id, "result": result}

        return {
            "jsonrpc": "2.0",
            "id": msg_id,
            "error": {"code": -32601, "message": f"Herramienta desconocida: {name}"},
        }

    return {
        "jsonrpc": "2.0",
        "id": msg_id,
        "error": {"code": -32601, "message": f"Método no soportado: {method}"},
    }

def main() -> None:
    log.info("Servidor MCP iniciado en stdio.")
    for raw_line in sys.stdin:
        line = raw_line.strip()
        if not line:
            continue
        try:
            msg = json.loads(line)
        except json.JSONDecodeError as exc:
            log.error("JSON inválido en stdin: %s", exc)
            send_rpc(
                {
                    "jsonrpc": "2.0",
                    "id": None,
                    "error": {"code": -32700, "message": "Parse error"},
                }
            )
            continue

        if not isinstance(msg, dict):
            continue

        response = handle_request(msg)
        if response is not None:
            send_rpc(response)

if __name__ == "__main__":
    main()
