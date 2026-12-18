python3 sweep_5g_nfc_em.py --seeds 1 2 3 4 5 6 7 8 --freq-mhz 3500 --out-csv telcel_nfc_em.csv
import argparse
import csv
from pathlib import Path
import numpy as np


def log_distance_path_loss_db(dist_m: np.ndarray, freq_mhz: float, n_exp: float = 2.7) -> np.ndarray:
    d0 = 1.0
    fspl_d0 = 20.0 * np.log10(d0) + 20.0 * np.log10(freq_mhz) - 27.55
    return fspl_d0 + 10.0 * n_exp * np.log10(np.maximum(dist_m, d0) / d0)


def simulate_seed(
    seed: int,
    n_steps: int = 500,
    freq_mhz: float = 3500.0,
    tx_power_dbm: float = 38.0,
    nfc_coupling_db: float = -85.0,
) -> dict[str, float]:
    rng = np.random.default_rng(seed)
    t = np.arange(n_steps) * 0.01

    # Trayectoria de distancia (m) y desvanecimiento log-normal
    dist_m = 120.0 + 45.0 * np.sin(0.05 * t)
    shadow_db = rng.normal(0.0, 4.5, size=n_steps)
    pl_db = log_distance_path_loss_db(dist_m, freq_mhz=freq_mhz) + shadow_db

    # Potencia recibida 5G y piso de ruido + término EM equivalente en banda de guardas/armónicos
    rx_5g_dbm = tx_power_dbm - pl_db
    em_leak_dbm = nfc_coupling_db + rng.normal(0.0, 1.8, size=n_steps)
    noise_floor_dbm = -98.0 + 10.0 * np.log10(np.maximum(1.0, 10.0 ** ((em_leak_dbm + 98.0) / 10.0)))
    snr_db = rx_5g_dbm - noise_floor_dbm

    # Simulación de latencia de llamadas de kernel NFC (ioctl / NCI IRQ dispatch) en ms
    irq_load = np.clip((90.0 - rx_5g_dbm) / 40.0, 0.0, 1.5)
    base_latency_ms = 1.4 + 0.6 * irq_load
    kernel_latency_ms = np.maximum(0.2, base_latency_ms + rng.gamma(shape=2.0, scale=0.35, size=n_steps))

    # Tasa de reintento sintética ante picos de latencia (> 3.2 ms)
    retry_rate = float(np.mean(kernel_latency_ms > 3.2))
    target_snr_db = 12.0
    snr_err = snr_db - target_snr_db

    return {
        "seed": float(seed),
        "rx_5g_mean_dbm": float(np.mean(rx_5g_dbm)),
        "snr_rmse_db": float(np.sqrt(np.mean(snr_err ** 2))),
        "snr_mae_db": float(np.mean(np.abs(snr_err))),
        "nfc_lat_mean_ms": float(np.mean(kernel_latency_ms)),
        "nfc_lat_p95_ms": float(np.percentile(kernel_latency_ms, 95)),
        "nfc_retry_rate": retry_rate,
    }


def main() -> None:
    parser = argparse.ArgumentParser(description="Barrido multi-semilla 5G Telcel + telemetría NFC/EM.")
    parser.add_argument("--seeds", type=int, nargs="+", default=[101, 202, 303, 404, 505])
    parser.add_argument("--freq-mhz", type=float, default=3500.0, help="Frecuencia de referencia (ej. 2500 o 3500)")
    parser.add_argument("--out-csv", type=Path, default=Path("sweep_5g_nfc_em.csv"))
    args = parser.parse_args()

    rows = [simulate_seed(s, freq_mhz=args.freq_mhz) for s in args.seeds]
    fieldnames = list(rows[0].keys())

    with args.out_csv.open("w", newline="", encoding="utf-8") as f:
        writer = csv.DictWriter(f, fieldnames=fieldnames)
        writer.writeheader()
        writer.writerows(rows)

    metrics = [k for k in fieldnames if k != "seed"]
    print(f"Semillas: {len(rows)} | freq={args.freq_mhz} MHz | CSV: {args.out_csv}")
    for m in metrics:
        vals = np.array([r[m] for r in rows], dtype=float)
        print(f"  {m:18s}: {vals.mean():8.4f} ± {vals.std():7.4f}")


if __name__ == "__main__":
    main()

