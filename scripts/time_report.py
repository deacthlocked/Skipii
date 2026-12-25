from __future__ import annotations

import importlib.metadata
import os
import platform
import socket
from pathlib import Path


def _read_sysfs_text(path: Path) -> str | None:
    try:
        if path.is_file():
            return path.read_text(encoding="utf-8", errors="replace").strip()
    except OSError:
        return None
    return None


def _collect_cpu_scaling_info() -> dict:
    cpu_root = Path("/sys/devices/system/cpu")
    governors: dict[str, str] = {}
    cur_freq_khz: dict[str, int] = {}
    max_freq_khz: dict[str, int] = {}

    if cpu_root.is_dir():
        for entry in sorted(cpu_root.glob("cpu[0-9]*")):
            name = entry.name
            gov = _read_sysfs_text(entry / "cpufreq" / "scaling_governor")
            if gov is not None:
                governors[name] = gov

            cur = _read_sysfs_text(entry / "cpufreq" / "scaling_cur_freq")
            if cur and cur.isdigit():
                cur_freq_khz[name] = int(cur)

            mx = _read_sysfs_text(entry / "cpufreq" / "scaling_max_freq")
            if mx and mx.isdigit():
                max_freq_khz[name] = int(mx)

    unique_governors = sorted(set(governors.values()))
    return {
        "cpufreq_available": bool(governors or cur_freq_khz or max_freq_khz),
        "unique_governors": unique_governors,
        "governors_by_cpu": governors,
        "scaling_cur_freq_khz": cur_freq_khz,
        "scaling_max_freq_khz": max_freq_khz,
    }


def _collect_cpu_affinity() -> dict:
    if not hasattr(os, "sched_getaffinity"):
        return {
            "supported": False,
            "allowed_cpus": None,
            "count": os.cpu_count(),
        }
    try:
        cpus = sorted(os.sched_getaffinity(0))
        return {
            "supported": True,
            "allowed_cpus": cpus,
            "count": len(cpus),
        }
    except OSError as exc:
        return {
            "supported": False,
            "allowed_cpus": None,
            "error": str(exc),
        }


def _pkg_version(dist_name: str) -> str | None:
    try:
        return importlib.metadata.version(dist_name)
    except importlib.metadata.PackageNotFoundError:
        return None


def collect_environment_metadata(extra: dict | None = None) -> dict:
    """Recolecta metadatos de CPU, gobernador, afinidad y librerías criptográficas."""
    crypto_versions = {
        "cryptography": _pkg_version("cryptography"),
        "openssl_runtime": None,
        "numpy": _pkg_version("numpy"),
        "scipy": _pkg_version("scipy"),
    }

    try:
        from cryptography.hazmat.bindings._rust import openssl as rust_openssl  # type: ignore

        crypto_versions["openssl_runtime"] = rust_openssl.OPENSSL_VERSION_TEXT
    except Exception:
        try:
            import ssl

            crypto_versions["openssl_runtime"] = ssl.OPENSSL_VERSION
        except Exception:
            crypto_versions["openssl_runtime"] = None

    metadata = {
        "host": {
            "hostname": socket.gethostname(),
            "system": platform.system(),
            "release": platform.release(),
            "version": platform.version(),
            "machine": platform.machine(),
            "processor": platform.processor() or None,
            "python_version": platform.python_version(),
            "cpu_count_logical": os.cpu_count(),
            "pid": os.getpid(),
        },
        "affinity": _collect_cpu_affinity(),
        "cpufreq": _collect_cpu_scaling_info(),
        "libraries": crypto_versions,
    }

    if extra:
        metadata["experiment"] = extra
    return metadata
()