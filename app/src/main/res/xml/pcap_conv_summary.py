#!/usr/bin/env python3
"""Resume hosts activos y tráfico TCP/UDP desde un archivo PCAP usando Scapy."""

import argparse
from collections import defaultdict
import json
from pathlib import Path
from typing import Any

from scapy.layers.inet import IP, TCP, UDP
from scapy.layers.inet6 import IPv6
from scapy.utils import PcapReader


def summarize_pcap(
    pcap_path: Path,
    proto_filter: set[str],
    port_filter: int | None = None,
) -> dict[str, Any]:
    hosts: dict[str, dict[str, Any]] = defaultdict(
        lambda: {
            "pkts_tx": 0,
            "pkts_rx": 0,
            "bytes_tx": 0,
            "bytes_rx": 0,
            "tcp_pkts": 0,
            "udp_pkts": 0,
            "src_ports": set(),
            "dst_ports": set(),
            "peers": set(),
        }
    )

    totals = {"matched_pkts": 0, "tcp_pkts": 0, "udp_pkts": 0, "total_bytes": 0}

    with PcapReader(str(pcap_path)) as reader:
        for pkt in reader:
            if pkt.haslayer(IP):
                src_ip = pkt[IP].src
                dst_ip = pkt[IP].dst
            elif pkt.haslayer(IPv6):
                src_ip = pkt[IPv6].src
                dst_ip = pkt[IPv6].dst
            else:
                continue

            if pkt.haslayer(TCP):
                proto = "TCP"
                sport = int(pkt[TCP].sport)
                dport = int(pkt[TCP].dport)
            elif pkt.haslayer(UDP):
                proto = "UDP"
                sport = int(pkt[UDP].sport)
                dport = int(pkt[UDP].dport)
            else:
                continue

            if proto not in proto_filter:
                continue

            if port_filter is not None and port_filter not in (sport, dport):
                continue

            pkt_len = int(len(pkt))
            totals["matched_pkts"] += 1
            totals["total_bytes"] += pkt_len
            if proto == "TCP":
                totals["tcp_pkts"] += 1
            else:
                totals["udp_pkts"] += 1

            src_entry = hosts[src_ip]
            src_entry["pkts_tx"] += 1
            src_entry["bytes_tx"] += pkt_len
            src_entry["src_ports"].add(sport)
            src_entry["peers"].add(dst_ip)
            if proto == "TCP":
                src_entry["tcp_pkts"] += 1
            else:
                src_entry["udp_pkts"] += 1

            dst_entry = hosts[dst_ip]
            dst_entry["pkts_rx"] += 1
            dst_entry["bytes_rx"] += pkt_len
            dst_entry["dst_ports"].add(dport)
            dst_entry["peers"].add(src_ip)

    ordered_hosts = []
    for ip, data in sorted(
        hosts.items(),
        key=lambda item: item[1]["bytes_tx"] + item[1]["bytes_rx"],
        reverse=True,
    ):
        ordered_hosts.append(
            {
                "ip": ip,
                "pkts_tx": data["pkts_tx"],
                "pkts_rx": data["pkts_rx"],
                "bytes_tx": data["bytes_tx"],
                "bytes_rx": data["bytes_rx"],
                "tcp_pkts": data["tcp_pkts"],
                "udp_pkts": data["udp_pkts"],
                "peers_count": len(data["peers"]),
                "src_ports": sorted(data["src_ports"])[:15],
                "dst_ports": sorted(data["dst_ports"])[:15],
            }
        )

    return {"file": str(pcap_path), "totals": totals, "hosts": ordered_hosts}


def print_report(summary: dict[str, Any], top_n: int) -> None:
    totals = summary["totals"]
    print(f"Archivo: {summary['file']}")
    print(
        f"Paquetes filtrados: {totals['matched_pkts']} "
        f"(TCP: {totals['tcp_pkts']}, UDP: {totals['udp_pkts']}) | "
        f"Bytes: {totals['total_bytes']}"
    )
    print("-" * 92)
    print(
        f"{'HOST':<40} {'TX/RX PKTS':<14} {'BYTES (TX/RX)':<20} {'TCP/UDP':<9} {'PEERS'}"
    )
    print("-" * 92)

    for h in summary["hosts"][:top_n]:
        pkts_str = f"{h['pkts_tx']}/{h['pkts_rx']}"
        bytes_str = f"{h['bytes_tx']}/{h['bytes_rx']}"
        proto_str = f"{h['tcp_pkts']}/{h['udp_pkts']}"
        print(
            f"{h['ip']:<40} {pkts_str:<14} {bytes_str:<20} {proto_str:<9} {h['peers_count']}"
        )


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Filtra TCP/UDP en un PCAP y resume hosts activos."
    )
    parser.add_argument("pcap", type=Path, help="Ruta al archivo .pcap o .pcapng")
    parser.add_argument(
        "--proto",
        choices=["tcp", "udp", "both"],
        default="both",
        help="Protocolo a incluir (por defecto: both)",
    )
    parser.add_argument("--port", type=int, default=None, help="Filtrar por puerto origen o destino")
    parser.add_argument("--top", type=int, default=20, help="Número de hosts a mostrar")
    parser.add_argument("--json", type=Path, default=None, help="Guardar resumen en JSON")
    args = parser.parse_args()

    if args.proto == "both":
        proto_filter = {"TCP", "UDP"}
    else:
        proto_filter = {args.proto.upper()}

    summary = summarize_pcap(args.pcap, proto_filter, args.port)
    print_report(summary, args.top)

    if args.json:
        args.json.write_text(json.dumps(summary, indent=2), encoding="utf-8")
        print(f"\nResumen JSON guardado en: {args.json}")


if __name__ == "__main__":
    main()
