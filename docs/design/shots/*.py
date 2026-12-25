from __future__ import annotations

import csv
import datetime as dt
import json
from dataclasses import asdict
from pathlib import Path


def _format_warning_lines(warnings_list: list[dict], timestamp_utc: str) -> list[str]:
    lines: list[str] = []
    for w in warnings_list:
        severity = str(w.get("severity", "info")).upper()
        code = str(w.get("code", "UNKNOWN"))
        message = str(w.get("message", ""))
        details = w.get("details")
        detail_str = f" | details={json.dumps(details, sort_keys=True)}" if details else ""
        lines.append(f"[{timestamp_utc}] [{severity}] {code}: {message}{detail_str}")
    return lines


def write_csv_and_json(
    out_dir: str | Path,
    aa_rows: list[AAControlRow],
    pair_rows: list[PairReportRow],
    metadata: dict | None = None,
    *,
    print_warnings: bool = True,
) -> Path:
    target = Path(out_dir)
    target.mkdir(parents=True, exist_ok=True)
    meta = metadata or {}

    for filename, rows in [("aa_control.csv", aa_rows), ("pairs_report.csv", pair_rows)]:
        path = target / filename
        fieldnames = list(asdict(rows[0]).keys()) if rows else []
        with path.open("w", newline="", encoding="utf-8") as fh:
            writer = csv.DictWriter(fh, fieldnames=fieldnames)
            writer.writeheader()
            for row in rows:
                writer.writerow(asdict(row))

    payload = {
        "metadata": meta,
        "aa_control": [asdict(r) for r in aa_rows],
        "pairs_report": [asdict(r) for r in pair_rows],
    }
    (target / "timing_report.json").write_text(
        json.dumps(payload, indent=2, sort_keys=True),
        encoding="utf-8",
    )

    warnings_list = meta.get("warnings") or []
    timestamp_utc = dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds")
    warning_lines = _format_warning_lines(warnings_list, timestamp_utc)

    warnings_log_path = target / "warnings.log"
    if warning_lines:
        warnings_log_path.write_text("\n".join(warning_lines) + "\n", encoding="utf-8")
    else:
        warnings_log_path.write_text(
            f"[{timestamp_utc}] [OK] NO_ENV_WARNINGS: Sin advertencias de entorno.\n",
            encoding="utf-8",
        )

    if print_warnings:
        warn_count = sum(1 for w in warnings_list if w.get("severity") == "warn")
        info_count = sum(1 for w in warnings_list if w.get("severity") == "info")
        if warnings_list:
            print(
                f"[timing_report] Advertencias de entorno: {warn_count} warn, "
                f"{info_count} info (ver {warnings_log_path})"
            )
            for line in warning_lines:
                print(f"  {line}")
        else:
            print(f"[timing_report] Entorno sin advertencias (ver {warnings_log_path})")

    return warnings_log_path
(javac gradlew)