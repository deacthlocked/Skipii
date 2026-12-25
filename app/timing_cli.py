#!/usr/bin/env python3
"""CLI para ejecutar build_timing_report y guardar el reporte completo."""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

import numpy as np

from timing_report import (
    build_timing_report,
    collect_environment_metadata,
    write_csv_and_json,
)


def _load_samples_file(path: Path) -> dict[str, np.ndarray]:
    """Carga muestras en nanosegundos desde un archivo .npz o .json."""
    if not path.is_file():
        raise FileNotFoundError(f"No existe el archivo de muestras: {path}")

    suffix = path.suffix.lower()
    if suffix == ".npz":
        data = np.load(path)
        return {k: np.asarray(data[k], dtype=np.float64) for k in data.files}
    if suffix == ".json":
        raw = json.loads(path.read_text(encoding="utf-8"))
        if not isinstance(raw, dict):
            raise ValueError("El JSON de muestras debe ser un objeto {clase: [ns, ...]}.")
        return {str(k): np.asarray(v, dtype=np.float64) for k, v in raw.items()}

    raise ValueError(f"Formato no soportado para muestras: {suffix} (usa .npz o .json)")


def _parse_pairs(pair_specs: list[str], samples: dict[str, np.ndarray]) -> list[tuple[str, np.ndarray, np.ndarray]]:
    """Convierte especificaciones 'nombre:claseA:claseB' en tuplas para build_timing_report."""
    pairs: list[tuple[str, np.ndarray, np.ndarray]] = []
    for spec in pair_specs:
        parts = spec.split(":")
        if len(parts) != 3:
            raise ValueError(f"Formato de --pair inválido '{spec}'. Usa 'nombre:claseA:claseB'.")
        name, key_a, key_b = parts
        if key_a not in samples or key_b not in samples:
            missing = [k for k in (key_a, key_b) if k not in samples]
            raise KeyError(f"Clases faltantes en muestras para '{name}': {', '.join(missing)}")
        pairs.append((name, samples[key_a], samples[key_b]))
    return pairs


def _generate_synthetic_samples(samples_per_class: int, seed: int) -> tuple[dict[str, np.ndarray], list[tuple[str, np.ndarray, np.ndarray]]]:
    """Genera muestras sintéticas de laboratorio para pruebas rápidas del CLI."""
    rng = np.random.default_rng(seed)
    base_a = rng.lognormal(mean=8.0, sigma=0.15, size=samples_per_class)
    base_b_same = rng.lognormal(mean=8.0, sigma=0.15, size=samples_per_class)
    base_b_shift = rng.lognormal(mean=8.12, sigma=0.15, size=samples_per_class)

    samples = {
        "exp_0": base_a,
        "exp_1": base_b_same,
        "pad_err": base_b_shift,
    }
    pairs = [
        ("exp_0_vs_1", samples["exp_0"], samples["exp_1"]),
        ("exp_0_vs_pad_err", samples["exp_0"], samples["pad_err"]),
    ]
    return samples, pairs


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Ejecuta el análisis estadístico de tiempos y guarda CSV, JSON y warnings.log."
    )
    parser.add_argument(
        "--samples",
        type=Path,
        help="Archivo .npz o .json con vectores de latencia en ns por clase.",
    )
    parser.add_argument(
        "--pair",
        action="append",
        default=[],
        metavar="NOMBRE:A:B",
        help="Par a comparar (repetible), p. ej. pad_check:clase_a:clase_b.",
    )
    parser.add_argument(
        "--aa-group",
        action="append",
        default=[],
        metavar="CLASE",
        help="Clase incluida en el control AA (repetible; por defecto usa las clases de --pair).",
    )
    parser.add_argument(
        "--synthetic",
        action="store_true",
        help="Usa datos sintéticos si no se pasa --samples.",
    )
    parser.add_argument(
        "--samples-per-class",
        type=int,
        default=3000,
        help="Cantidad de muestras por clase en modo --synthetic (default: 3000).",
    )
    parser.add_argument(
        "--out-dir",
        type=Path,
        default=Path("report_out"),
        help="Directorio de salida del reporte (default: report_out).",
    )
    parser.add_argument("--alpha", type=float, default=0.05, help="Nivel alfa para Holm-Bonferroni.")
    parser.add_argument("--n-boot", type=int, default=2000, help="Iteraciones bootstrap (default: 2000).")
    parser.add_argument("--seed", type=int, default=42, help="Semilla determinista (default: 42).")
    parser.add_argument(
        "--max-affinity-cpus",
        type=int,
        default=1,
        help="Máximo de CPUs permitidas en afinidad antes de emitir warn.",
    )
    parser.add_argument(
        "--preferred-governor",
        type=str,
        default="performance",
        help="Gobernador de frecuencia esperado (default: performance).",
    )
    parser.add_argument(
        "--strict-env",
        action="store_true",
        help="Lanza error y sale con código distinto de 0 si hay advertencias warn.",
    )
    parser.add_argument(
        "--quiet",
        action="store_true",
        help="Suprime la impresión de advertencias en consola.",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)

    if args.samples is not None:
        samples = _load_samples_file(args.samples)
        if not args.pair:
            parser.error("Debes especificar al menos un --pair NOMBRE:A:B al usar --samples.")
        pairs = _parse_pairs(args.pair, samples)
        aa_keys = args.aa_group or sorted({k for _, a, b in pairs for k in (
            next(name for name, arr in samples.items() if arr is a),
            next(name for name, arr in samples.items() if arr is b),
        )})
        aa_samples = {k: samples[k] for k in aa_keys}
    elif args.synthetic:
        samples, pairs = _generate_synthetic_samples(args.samples_per_class, args.seed)
        aa_keys = args.aa_group or ["exp_0", "exp_1"]
        aa_samples = {k: samples[k] for k in aa_keys if k in samples}
    else:
        parser.error("Pasa --samples ARCHIVO --pair NOMBRE:A:B o usa --synthetic.")

    metadata = collect_environment_metadata(
        extra={
            "seed": args.seed,
            "alpha": args.alpha,
            "n_boot": args.n_boot,
            "metric": "perf_counter_ns",
            "mode": "synthetic" if args.synthetic else "file",
            "samples_file": str(args.samples) if args.samples else None,
        },
        max_affinity_cpus=args.max_affinity_cpus,
        preferred_governor=args.preferred_governor,
    )

    aa_rows, pair_rows = build_timing_report(
        pairs=pairs,
        aa_samples=aa_samples,
        alpha=args.alpha,
        n_boot=args.n_boot,
        seed=args.seed,
    )

    try:
        warnings_log = write_csv_and_json(
            out_dir=args.out_dir,
            aa_rows=aa_rows,
            pair_rows=pair_rows,
            metadata=metadata,
            print_warnings=not args.quiet,
            strict_env=args.strict_env,
        )
    except RuntimeError as exc:
        print(f"[timing_cli] ERROR: {exc}", file=sys.stderr)
        return 2

    print(f"[timing_cli] Reporte guardado en {args.out_dir} (log: {warnings_log})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
css if tool = [ su "9")