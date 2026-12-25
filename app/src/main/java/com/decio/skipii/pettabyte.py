from __future__ import annotations

from dataclasses import dataclass
import math
import random
from typing import Iterable

Gate2Q = tuple[int, int]


@dataclass(frozen=True)
class CutReport:
  order: list[int]
  cut_weights: list[int]  # peso de aristas que cruzan cada enlace k (0..n-2)
  max_cut: int
  total_cut: int
  chi_bound_per_bond: list[int]  # cota superior heurística 2^cut_k


def build_connectivity_graph(
    n_qubits: int, gates: Iterable[Gate2Q]
) -> dict[tuple[int, int], int]:
  """Construye un grafo no dirigido ponderado con el conteo de puertas por par."""
  weights: dict[tuple[int, int], int] = {}
  for q1, q2 in gates:
    if q1 == q2:
      continue
    if not (0 <= q1 < n_qubits and 0 <= q2 < n_qubits):
      raise ValueError(f"Índice de cúbit fuera de rango: ({q1}, {q2})")
    edge = (q1, q2) if q1 < q2 else (q2, q1)
    weights[edge] = weights.get(edge, 0) + 1
  return weights


def evaluate_order_cuts(
    n_qubits: int,
    order: list[int],
    weights: dict[tuple[int, int], int],
    max_chi: int | None = None,
) -> CutReport:
  """Calcula el peso de corte en cada enlace k de la cadena MPS."""
  pos = {q: idx for idx, q in enumerate(order)}
  cuts = [0] * max(0, n_qubits - 1)

  for (u, v), w in weights.items():
    left, right = sorted((pos[u], pos[v]))
    for k in range(left, right):
      cuts[k] += w

  max_possible_chi = 2 ** (n_qubits // 2)
  chi_bounds: list[int] = []
  for c in cuts:
    bound = min(2**c, max_possible_chi)
    if max_chi is not None:
      bound = min(bound, max_chi)
    chi_bounds.append(bound)

  return CutReport(
      order=list(order),
      cut_weights=cuts,
      max_cut=max(cuts, default=0),
      total_cut=sum(cuts),
      chi_bound_per_bond=chi_bounds,
  )


def exact_min_linear_arrangement(
    n_qubits: int, weights: dict[tuple[int, int], int]
) -> list[int]:
  """
    DP exacta sobre subconjuntos (viable para n <= 11) que minimiza la suma
    de cortes en cada prefijo |S|, análogo a reducir la carga acumulada en MPS.
    """
  adj = [[0] * n_qubits for _ in range(n_qubits)]
  for (u, v), w in weights.items():
    adj[u][v] += w
    adj[v][u] += w

  # cut_between(S, V\S) precalculado por máscara
  full_mask = (1 << n_qubits) - 1
  dp = [math.inf] * (1 << n_qubits)
  parent = [-1] * (1 << n_qubits)
  dp[0] = 0

  # Precalcular costo de añadir el cúbit q al conjunto S
  def crossing_weight(mask: int, q: int) -> int:
    cost = 0
    for u in range(n_qubits):
      if u == q or adj[u][q] == 0:
        continue
      in_s = (mask >> u) & 1
      # Si u ya está en S, añadir q reduce corte; si no, lo aumenta.
      # Para minimizar la suma de cortes de todos los prefijos, usamos el
      # corte neto del prefijo S U {q}.
      cost += adj[u][q] if not in_s else -adj[u][q]
    return cost

  # Corte exacto del conjunto S hacia V\S
  def exact_cut(mask: int) -> int:
    total = 0
    for (u, v), w in weights.items():
      if ((mask >> u) & 1) != ((mask >> v) & 1):
        total += w
    return total

  for mask in range(full_mask):
    if dp[mask] == math.inf:
      continue
    for q in range(n_qubits):
      if (mask >> q) & 1:
        continue
      nxt = mask | (1 << q)
      step_cost = exact_cut(nxt)
      cand = dp[mask] + step_cost
      if cand < dp[nxt]:
        dp[nxt] = cand
        parent[nxt] = q

  order: list[int] = []
  cur = full_mask
  while cur:
    q = parent[cur]
    order.append(q)
    cur ^= 1 << q
  order.reverse()
  return order


def greedy_cut_order(
    n_qubits: int, weights: dict[tuple[int, int], int]
) -> list[int]:
  """Construcción voraz eligiendo el siguiente cúbit que minimiza el corte."""
  adj = {i: {} for i in range(n_qubits)}
  for (u, v), w in weights.items():
    adj[u][v] = adj[u].get(v, 0) + w
    adj[v][u] = adj[v].get(u, 0) + w

  start = max(range(n_qubits), key=lambda q: sum(adj[q].values()))
  placed = [start]
  remaining = set(range(n_qubits)) - {start}

  while remaining:
    best_q = None
    best_score = (math.inf, math.inf)
    placed_set = set(placed)

    for q in remaining:
      # Minimizar aristas hacia nodos ya colocados (corte local) y maximizar
      # acoplamiento con el extremo actual para mantener localidad.
      bridge_to_placed = sum(w for u, w in adj[q].items() if u in placed_set)
      bridge_to_rest = sum(
          w for u, w in adj[q].items() if u in remaining and u != q
      )
      score = (bridge_to_rest - bridge_to_placed, -bridge_to_placed)
      if score < best_score:
        best_score = score
        best_q = q

    assert best_q is not None
    placed.append(best_q)
    remaining.remove(best_q)

  return placed


def refine_order_annealing(
    n_qubits: int,
    initial_order: list[int],
    weights: dict[tuple[int, int], int],
    steps: int = 4000,
    seed: int = 42,
) -> list[int]:
  """Refina el orden mediante intercambios 2-opt bajo recocido simulado."""
  rng = random.Random(seed)
  current = list(initial_order)
  current_report = evaluate_order_cuts(n_qubits, current, weights)

  def objective(rep: CutReport) -> tuple[int, int]:
    # Prioriza reducir el cuello de botella (max_cut) y luego el corte total.
    return (rep.max_cut, rep.total_cut)

  best = list(current)
  best_obj = objective(current_report)

  t_start, t_end = 2.5, 0.05
  for step in range(steps):
    i, j = rng.sample(range(n_qubits), 2)
    candidate = current[:]
    candidate[i], candidate[j] = candidate[j], candidate[i]
    cand_report = evaluate_order_cuts(n_qubits, candidate, weights)

    cur_obj = objective(current_report)
    cand_obj = objective(cand_report)
    delta = (cand_obj[0] - cur_obj[0]) * 10.0 + (cand_obj[1] - cur_obj[1])

    temp = t_start * ((t_end / t_start) ** (step / max(1, steps - 1)))
    if delta <= 0 or rng.random() < math.exp(-delta / temp):
      current = candidate
      current_report = cand_report
      if cand_obj < best_obj:
        best = list(candidate)
        best_obj = cand_obj

  return best


def optimize_mps_qubit_order(
    n_qubits: int,
    gates: Iterable[Gate2Q],
    exact_threshold: int = 11,
    max_chi: int | None = None,
) -> tuple[CutReport, CutReport]:
  """Devuelve (reporte_original, reporte_optimizado)."""
  weights = build_connectivity_graph(n_qubits, gates)
  identity_order = list(range(n_qubits))
  baseline = evaluate_order_cuts(n_qubits, identity_order, weights, max_chi)

  if n_qubits <= exact_threshold:
    opt_order = exact_min_linear_arrangement(n_qubits, weights)
  else:
    greedy = greedy_cut_order(n_qubits, weights)
    opt_order = refine_order_annealing(n_qubits, greedy, weights)

  optimized = evaluate_order_cuts(n_qubits, opt_order, weights, max_chi)
  return baseline, optimized


def grid_2d_circuit_gates(rows: int, cols: int, layers: int) -> list[Gate2Q]:
  """Genera puertas de vecinos cercanos en una rejilla 2D (mapeo ingenuo)."""
  gates: list[Gate2Q] = []
  idx = lambda r, c: r * cols + c
  for _ in range(layers):
    for r in range(rows):
      for c in range(cols):
        if c + 1 < cols:
          gates.append((idx(r, c), idx(r, c + 1)))
        if r + 1 < rows:
          gates.append((idx(r, c), idx(r + 1, c)))
  return gates


if __name__ == "__main__":
  # Ejemplo: rejilla 3x3 (9 cúbits) con 2 capas de acoplamiento 2D
  n = 9
  gates = grid_2d_circuit_gates(rows=3, cols=3, layers=2)
  baseline, optimized = optimize_mps_qubit_order(n, gates, max_chi=1024)

  print("=== Orden original (fila-mayor) ===")
  print("Orden      :", baseline.order)
  print("Cortes     :", baseline.cut_weights)
  print(f"Max/Total  : {baseline.max_cut} / {baseline.total_cut}")
  print("Cota chi   :", baseline.chi_bound_per_bond)

  print("\n=== Orden optimizado para MPS ===")
  print("Orden      :", optimized.order)
  print("Cortes     :", optimized.cut_weights)
  print(f"Max/Total  : {optimized.max_cut} / {optimized.total_cut}")
  print("Cota chi   :", optimized.chi_bound_per_bond)
