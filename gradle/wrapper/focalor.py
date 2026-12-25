from __future__ import annotations

from dataclasses import dataclass
import math
from pathlib import Path
import random
import re
from typing import Iterable

Gate2Q = tuple[int, int]


@dataclass(frozen=True)
class LayerCutReport:
  layer_index: int
  gates_in_layer: list[Gate2Q]
  cut_weights: list[int]  # corte instantáneo de esta capa por enlace k
  cumulative_cuts: list[int]  # corte acumulado hasta esta capa por enlace k
  max_cumulative_cut: int
  chi_bound_per_bond: list[int]


@dataclass(frozen=True)
class CircuitCutReport:
  n_qubits: int
  order: list[int]
  layers: list[LayerCutReport]
  peak_cumulative_cut: int
  total_gate_crossings: int
  chi_bound_per_bond: list[int]


def parse_openqasm_layers(qasm_text: str) -> tuple[int, list[list[Gate2Q]]]:
  """
    Parser ligero para OpenQASM 2.0 / 3.0 (subconjunto de declaraciones de registros
    y puertas de 2 cúbits). Agrupa puertas en capas paralelas (ASAP): una puerta
    pasa a la siguiente capa si alguno de sus cúbits ya fue tocado en la capa actual.
    """
  cleaned_lines: list[str] = []
  for raw_line in qasm_text.splitlines():
    line = raw_line.split("//", 1)[0].strip()
    if line:
      cleaned_lines.append(line)
  program = " ".join(cleaned_lines)

  # Registros OpenQASM 2.0: qreg q[n];  |  OpenQASM 3.0: qubit[n] q;
  reg_offsets: dict[str, int] = {}
  reg_sizes: dict[str, int] = {}
  total_qubits = 0

  for m in re.finditer(r"\bqreg\s+([A-Za-z_]\w*)\s*\[\s*(\d+)\s*\]\s*;", program):
    name, size_s = m.group(1), m.group(2)
    size = int(size_s)
    if name not in reg_offsets:
      reg_offsets[name] = total_qubits
      reg_sizes[name] = size
      total_qubits += size

  for m in re.finditer(r"\bqubit\s*\[\s*(\d+)\s*\]\s+([A-Za-z_]\w*)\s*;", program):
    size_s, name = m.group(1), m.group(2)
    size = int(size_s)
    if name not in reg_offsets:
      reg_offsets[name] = total_qubits
      reg_sizes[name] = size
      total_qubits += size

  def resolve_arg(token: str) -> list[int]:
    token = token.strip()
    m_idx = re.fullmatch(r"([A-Za-z_]\w*)\s*\[\s*(\d+)\s*\]", token)
    if m_idx:
      name, idx = m_idx.group(1), int(m_idx.group(2))
      if name not in reg_offsets or idx >= reg_sizes[name]:
        raise ValueError(f"Referencia de cúbit inválida en OpenQASM: {token}")
      return [reg_offsets[name] + idx]
    m_reg = re.fullmatch(r"([A-Za-z_]\w*)", token)
    if m_reg:
      name = m_reg.group(1)
      if name not in reg_offsets:
        raise ValueError(f"Registro no declarado en OpenQASM: {token}")
      return [reg_offsets[name] + i for i in range(reg_sizes[name])]
    raise ValueError(f"Argumento no soportado en OpenQASM: {token}")

  # Extraer sentencias de puertas (ignora OPENQASM, include, creg, measure, barrier)
  ignored_prefixes = (
      "OPENQASM",
      "include",
      "creg",
      "bit",
      "measure",
      "barrier",
      "gate ",
  )
  gates_seq: list[Gate2Q] = []

  for stmt in program.split(";"):
    stmt = stmt.strip()
    if not stmt or stmt.startswith(ignored_prefixes):
      continue
    # Separar nombre de puerta (con posible parámetro (...) ) y argumentos
    m_gate = re.match(r"^([A-Za-z_]\w*)(?:\s*\([^)]*\))?\s+(.+)$", stmt)
    if not m_gate:
      continue
    gate_name, args_str = m_gate.group(1).lower(), m_gate.group(2)
    if gate_name in {"reset", "u", "u1", "u2", "u3", "x", "y", "z", "h", "s", "t", "sdg", "tdg", "rx", "ry", "rz", "sx"}:
      continue

    raw_args = [a.strip() for a in args_str.split(",") if a.strip()]
    if len(raw_args) != 2:
      continue
    args_a = resolve_arg(raw_args[0])
    args_b = resolve_arg(raw_args[1])
    if len(args_a) == len(args_b):
      for u, v in zip(args_a, args_b):
        if u != v:
          gates_seq.append((u, v))
    elif len(args_a) == 1:
      u = args_a[0]
      for v in args_b:
        if u != v:
          gates_seq.append((u, v))
    elif len(args_b) == 1:
      v = args_b[0]
      for u in args_a:
        if u != v:
          gates_seq.append((u, v))

  # Agrupación en capas paralelas por conflicto de cúbits
  layers: list[list[Gate2Q]] = []
  layer_busy: list[set[int]] = []
  for u, v in gates_seq:
    placed = False
    for idx, busy in enumerate(layer_busy):
      if u not in busy and v not in busy:
        layers[idx].append((u, v))
        busy.update((u, v))
        placed = True
        break
    if not placed:
      layers.append([(u, v)])
      layer_busy.append({u, v})

  return total_qubits, layers


def evaluate_layered_cuts(
    n_qubits: int,
    order: list[int],
    layers: list[list[Gate2Q]],
    max_chi: int | None = None,
) -> CircuitCutReport:
  """Calcula corte por capa y corte acumulado por enlace k (0..n-2)."""
  pos = {q: idx for idx, q in enumerate(order)}
  n_bonds = max(0, n_qubits - 1)
  cumulative = [0] * n_bonds
  max_possible_chi = 2 ** (n_qubits // 2)

  layer_reports: list[LayerCutReport] = []
  peak_cum = 0
  total_crossings = 0

  for l_idx, gates in enumerate(layers):
    inst_cuts = [0] * n_bonds
    for u, v in gates:
      left, right = sorted((pos[u], pos[v]))
      for k in range(left, right):
        inst_cuts[k] += 1
        cumulative[k] += 1
        total_crossings += 1

    layer_chi_bounds: list[int] = []
    for c in cumulative:
      bound = min(2**c, max_possible_chi)
      if max_chi is not None:
        bound = min(bound, max_chi)
      layer_chi_bounds.append(bound)

    layer_peak = max(cumulative, default=0)
    peak_cum = max(peak_cum, layer_peak)
    layer_reports.append(
        LayerCutReport(
            layer_index=l_idx,
            gates_in_layer=list(gates),
            cut_weights=inst_cuts,
            cumulative_cuts=list(cumulative),
            max_cumulative_cut=layer_peak,
            chi_bound_per_bond=layer_chi_bounds,
        )
    )

  final_chi = (
      layer_reports[-1].chi_bound_per_bond if layer_reports else [1] * n_bonds
  )
  return CircuitCutReport(
      n_qubits=n_qubits,
      order=list(order),
      layers=layer_reports,
      peak_cumulative_cut=peak_cum,
      total_gate_crossings=total_crossings,
      chi_bound_per_bond=final_chi,
  )


def build_static_weights_from_layers(
    layers: Iterable[list[Gate2Q]],
) -> dict[tuple[int, int], int]:
  weights: dict[tuple[int, int], int] = {}
  for gates in layers:
    for u, v in gates:
      edge = (u, v) if u < v else (v, u)
      weights[edge] = weights.get(edge, 0) + 1
  return weights


def greedy_order_for_layers(
    n_qubits: int, layers: list[list[Gate2Q]]
) -> list[int]:
  weights = build_static_weights_from_layers(layers)
  adj = {i: {} for i in range(n_qubits)}
  for (u, v), w in weights.items():
    adj[u][v] = adj[u].get(v, 0) + w
    adj[v][u] = adj[v].get(u, 0) + w

  start = max(range(n_qubits), key=lambda q: sum(adj[q].values()))
  placed = [start]
  remaining = set(range(n_qubits)) - {start}

  while remaining:
    placed_set = set(placed)
    best_q = min(
        remaining,
        key=lambda q: (
            sum(w for u, w in adj[q].items() if u in remaining)
            - sum(w for u, w in adj[q].items() if u in placed_set),
            -sum(w for u, w in adj[q].items() if u in placed_set),
        ),
    )
    placed.append(best_q)
    remaining.remove(best_q)
  return placed


def optimize_order_for_layers(
    n_qubits: int,
    layers: list[list[Gate2Q]],
    steps: int = 3000,
    seed: int = 42,
    max_chi: int | None = None,
) -> tuple[CircuitCutReport, CircuitCutReport]:
  """Minimiza pico de corte acumulado y total de cruces por capas."""
  identity = list(range(n_qubits))
  baseline = evaluate_layered_cuts(n_qubits, identity, layers, max_chi)

  rng = random.Random(seed)
  current = greedy_order_for_layers(n_qubits, layers)
  current_rep = evaluate_layered_cuts(n_qubits, current, layers, max_chi)

  def score(rep: CircuitCutReport) -> tuple[int, int]:
    return (rep.peak_cumulative_cut, rep.total_gate_crossings)

  best = list(current)
  best_score = score(current_rep)

  t_start, t_end = 2.5, 0.05
  for step in range(steps):
    i, j = rng.sample(range(n_qubits), 2)
    cand = current[:]
    cand[i], cand[j] = cand[j], cand[i]
    cand_rep = evaluate_layered_cuts(n_qubits, cand, layers, max_chi)

    delta = (score(cand_rep)[0] - score(current_rep)[0]) * 10.0 + (
        score(cand_rep)[1] - score(current_rep)[1]
    )
    temp = t_start * ((t_end / t_start) ** (step / max(1, steps - 1)))
    if delta <= 0 or rng.random() < math.exp(-delta / temp):
      current = cand
      current_rep = cand_rep
      if score(cand_rep) < best_score:
        best = list(cand)
        best_score = score(cand_rep)

  optimized = evaluate_layered_cuts(n_qubits, best, layers, max_chi)
  return baseline, optimized


def print_report(title: str, rep: CircuitCutReport) -> None:
  print(f"=== {title} ===")
  print(f"Orden               : {rep.order}")
  print(f"Pico corte acum.    : {rep.peak_cumulative_cut}")
  print(f"Cruces totales      : {rep.total_gate_crossings}")
  print(f"Cota chi final      : {rep.chi_bound_per_bond}")
  for lr in rep.layers:
    print(
        f"  Capa {lr.layer_index:02d} | puertas={len(lr.gates_in_layer):2d} | "
        f"inst={lr.cut_weights} | acum={lr.cumulative_cuts}"
    )


def analyze_openqasm_file(
    qasm_path: str | Path, max_chi: int | None = 1024
) -> tuple[CircuitCutReport, CircuitCutReport]:
  qasm_text = Path(qasm_path).read_text(encoding="utf-8")
  n_qubits, layers = parse_openqasm_layers(qasm_text)
  return optimize_order_for_layers(n_qubits, layers, max_chi=max_chi)


if __name__ == "__main__":
  sample_qasm = """
    OPENQASM 2.0;
    include "qelib1.inc";
    qreg q[6];
    h q[0];
    cx q[0],q[3];
    cx q[1],q[4];
    cx q[2],q[5];
    cx q[0],q[1];
    cx q[3],q[4];
    cx q[4],q[5];
    """
  n_q, q_layers = parse_openqasm_layers(sample_qasm)
  baseline, optimized = optimize_order_for_layers(n_q, q_layers, max_chi=1024)
  print_report("OpenQASM original", baseline)
  print()
  print_report("OpenQASM optimizado MPS", optimized)
