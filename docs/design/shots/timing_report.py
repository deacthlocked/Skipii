from __future__ import annotations

from dataclasses import asdict, dataclass


@dataclass
class EnvironmentWarning:
    code: str
    severity: str  # "warn" | "info"
    message: str
    details: dict


def validate_environment_metadata(
    metadata: dict,
    *,
    max_affinity_cpus: int = 1,
    preferred_governor: str = "performance",
) -> list[EnvironmentWarning]:
    """Evalúa metadatos de entorno y devuelve advertencias de reproducibilidad."""
    warnings_list: list[EnvironmentWarning] = []

    affinity = metadata.get("affinity", {})
    cpufreq = metadata.get("cpufreq", {})
    host = metadata.get("host", {})

    # 1. Afinidad de CPU amplia o no restringida
    if affinity.get("supported"):
        allowed = affinity.get("allowed_cpus") or []
        cpu_count = len(allowed)
        if cpu_count > max_affinity_cpus:
            warnings_list.append(
                EnvironmentWarning(
                    code="BROAD_CPU_AFFINITY",
                    severity="warn",
                    message=(
                        f"Afinidad amplia: proceso permitido en {cpu_count} núcleos "
                        f"(límite recomendado: {max_affinity_cpus})."
                    ),
                    details={
                        "allowed_cpus": allowed,
                        "count": cpu_count,
                        "max_affinity_cpus": max_affinity_cpus,
                    },
                )
            )
    else:
        warnings_list.append(
            EnvironmentWarning(
                code="AFFINITY_UNAVAILABLE",
                severity="info",
                message="No se pudo verificar la afinidad de CPU en este entorno.",
                details={
                    "cpu_count_logical": host.get("cpu_count_logical"),
                    "error": affinity.get("error"),
                },
            )
        )

    # 2. Múltiples gobernadores activos o gobernador no fijado a performance
    if cpufreq.get("cpufreq_available"):
        governors = cpufreq.get("unique_governors") or []
        if len(governors) > 1:
            warnings_list.append(
                EnvironmentWarning(
                    code="MULTIPLE_CPU_GOVERNORS",
                    severity="warn",
                    message=(
                        f"Se detectaron {len(governors)} gobernadores activos "
                        f"({', '.join(governors)}); posible heterogeneidad o deriva."
                    ),
                    details={
                        "unique_governors": governors,
                        "governors_by_cpu": cpufreq.get("governors_by_cpu", {}),
                    },
                )
            )
        elif governors and governors[0] != preferred_governor:
            warnings_list.append(
                EnvironmentWarning(
                    code="NON_PERFORMANCE_GOVERNOR",
                    severity="warn",
                    message=(
                        f"Gobernador activo '{governors[0]}' distinto de "
                        f"'{preferred_governor}'."
                    ),
                    details={"unique_governors": governors},
                )
            )
    else:
        warnings_list.append(
            EnvironmentWarning(
                code="CPUFREQ_UNAVAILABLE",
                severity="info",
                message="cpufreq no disponible en sysfs (habitual en contenedores, PRoot o VMs).",
                details={},
            )
        )

    return warnings_list
if su"whoami