import math


def estimar_mps_vs_sv(
    n: int,
    depth: int,
    topologia: str = "1d",
    grid_width: int | None = None,
    chi_trunc: int | None = None,
    bytes_per_amp: int = 16,  # 16 = complex128, 8 = complex64
):
  # 1. Memoria Statevector
  sv_bytes = bytes_per_amp * (2**n)

  # 2. Cota superior de chi según bipartición central y topología
  max_possible_chi = 2 ** (n // 2)
  if topologia == "1d":
    # 1 puerta de 2 cúbits cruza el corte central por capa (factor 2 por CNOT/CZ)
    chi_exacto = min(2**depth, max_possible_chi)
  elif topologia == "2d":
    lx = grid_width or math.isqrt(n)
    # Lx enlaces cruzan el corte central en cada capa
    chi_exacto = min(2 ** (lx * depth), max_possible_chi)
  elif topologia == "all-to-all":
    # Crecimiento agresivo: múltiples enlaces cruzan el corte por capa
    enlaces_corte = max(1, n // 2)
    chi_exacto = min(2 ** (enlaces_corte * depth), max_possible_chi)
  else:
    raise ValueError("Topología no soportada: usa '1d', '2d' o 'all-to-all'")

  chi_eff = min(chi_exacto, chi_trunc) if chi_trunc else chi_exacto

  # 3. Memoria MPS (2 * n * chi^2 * bytes_per_amp) + factor 1.5x por buffers SVD
  mps_bytes = bytes_per_amp * 2 * n * (chi_eff**2)
  mps_peak_bytes = int(mps_bytes * 1.5)

  # 4. Break-even teórico de chi
  chi_be = math.sqrt((2 ** (n - 1)) / n)

  def fmt(b):
    for unit in ["B", "KiB", "MiB", "GiB", "TiB"]:
      if b < 1024:
        return f"{b:.2f} {unit}"
      b /= 1024
    return f"{b:.2f} PiB"

  print(
      f"Circuito: n={n}, D={depth}, topología={topologia}, "
      f"precisión={bytes_per_amp*8} bits"
  )
  print(f"  Statevector RAM       : {fmt(sv_bytes)}")
  print(f"  chi teórico (exacto)  : {chi_exacto:,}")
  print(f"  chi efectivo (usado)  : {chi_eff:,}")
  print(f"  chi break-even        : {int(chi_be):,}")
  print(
      f"  MPS RAM (est. / pico) : {fmt(mps_bytes)} / {fmt(mps_peak_bytes)}"
  )
  recomendacion = (
      "MPS" if mps_peak_bytes < sv_bytes else "Statevector"
  )
  print(f"  Recomendación memoria : {recomendacion}")


# Ejemplos comparativos
estimar_mps_vs_sv(n=30, depth=6, topologia="1d")
print()
estimar_mps_vs_sv(n=30, depth=3, topologia="2d", grid_width=5)
print()
estimar_mps_vs_sv(n=30, depth=2, topologia="all-to-all", chi_trunc=256)
