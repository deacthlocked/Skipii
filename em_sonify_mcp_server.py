#!/usr/bin/env python3
import base64
import json
import logging
import subprocess
import sys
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
