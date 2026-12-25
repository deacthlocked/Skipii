cat <<'EOF' > "${HOME}/atoms_struct_control.py"
#!/usr/bin/env python3
import argparse
import json
import sys
from pathlib import Path

from ase.constraints import FixAtoms
from ase.geometry import get_distances
from ase.io import read, write


def parse_indices(raw: str | None) -> list[int]:
    if not raw:
        return []
    indices: list[int] = []
    for part in raw.split(","):
        token = part.strip()
        if not token:
            continue
        if "-" in token:
            start_s, end_s = token.split("-", 1)
            start, end = int(start_s), int(end_s)
            step = 1 if end >= start else -1
            indices.extend(range(start, end + step, step))
        else:
            indices.append(int(token))
    return indices


def resolve_targets(
    atoms,
    indices_raw: str | None,
    center_index: int | None,
    radius: float | None,
    target_symbol: str | None,
    strict: bool,
) -> tuple[list[int], str | None]:
    n_total = len(atoms)
    selected: set[int] = set()

    for idx in parse_indices(indices_raw):
        norm = idx if idx >= 0 else n_total + idx
        if norm < 0 or norm >= n_total:
            if strict:
                return [], f"index_out_of_range:{idx}"
            continue
        selected.add(norm)

    if center_index is not None:
        norm_center = center_index if center_index >= 0 else n_total + center_index
        if norm_center < 0 or norm_center >= n_total:
            return [], f"center_out_of_range:{center_index}"
        if radius is None or radius < 0.0:
            return [], "missing_or_invalid_radius"
        use_mic = any(bool(x) for x in atoms.pbc) and atoms.cell.rank == 3
        _, dists = get_distances(
            atoms.positions[norm_center],
            atoms.positions,
            cell=atoms.cell if use_mic else None,
            pbc=atoms.pbc if use_mic else False,
        )
        for i, d in enumerate(dists[0]):
            if i != norm_center and d <= radius:
                selected.add(i)

    if target_symbol is not None:
        symbols = atoms.get_chemical_symbols()
        selected = {i for i in selected if symbols[i] == target_symbol}

    return sorted(selected), None


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("input_struct")
    parser.add_argument("output_struct")
    parser.add_argument("--freeze-symbol", default=None, help="Congela átomos de este símbolo")
    parser.add_argument("--shift-z", type=float, default=0.0, help="Desplaza en Z (Å) los átomos no congelados")
    parser.add_argument("--indices", default=None, help="Índices o rangos, ej. 0,2,5-8")
    parser.add_argument("--center-index", type=int, default=None, help="Átomo centro para selección por radio")
    parser.add_argument("--radius", type=float, default=None, help="Radio de corte en Å alrededor de --center-index")
    parser.add_argument("--target-symbol", default=None, help="Filtra objetivos por símbolo químico")
    parser.add_argument("--dopant", default=None, help="Símbolo químico para dopaje en objetivos")
    parser.add_argument("--vacancies", action="store_true", help="Elimina objetivos para crear vacancias")
    parser.add_argument("--strict", action="store_true")
    args = parser.parse_args()

    if args.dopant and args.vacancies:
        out = {"ok": False, "reason": "conflicting_dopant_and_vacancies"}
        print(json.dumps(out, separators=(",", ":"), ensure_ascii=False))
        return 1 if args.strict else 0

    in_path = Path(args.input_struct)
    if not in_path.is_file():
        out = {"ok": False, "reason": "missing_input", "input": str(in_path)}
        print(json.dumps(out, separators=(",", ":"), ensure_ascii=False))
        return 1 if args.strict else 0

    atoms = read(str(in_path))
    n_total = len(atoms)
    if n_total == 0:
        out = {"ok": False, "reason": "empty_structure", "input": str(in_path)}
        print(json.dumps(out, separators=(",", ":"), ensure_ascii=False))
        return 1 if args.strict else 0

    targets, err = resolve_targets(
        atoms=atoms,
        indices_raw=args.indices,
        center_index=args.center_index,
        radius=args.radius,
        target_symbol=args.target_symbol,
        strict=args.strict,
    )
    if err is not None:
        out = {"ok": False, "reason": err, "input": str(in_path)}
        print(json.dumps(out, separators=(",", ":"), ensure_ascii=False))
        return 1 if args.strict else 0

    target_set = set(targets)
    doped_count = 0
    if args.dopant is not None:
        symbols = atoms.get_chemical_symbols()
        for idx in targets:
            symbols[idx] = args.dopant
            doped_count += 1
        atoms.set_chemical_symbols(symbols)

    removed_count = 0
    if args.vacancies and targets:
        keep_mask = [i not in target_set for i in range(n_total)]
        removed_count = n_total - sum(keep_mask)
        atoms = atoms[keep_mask]
        target_set = set()

    frozen_mask = [
        (args.freeze_symbol is not None and sym == args.freeze_symbol)
        for sym in atoms.get_chemical_symbols()
    ]
    if any(frozen_mask):
        atoms.set_constraint(FixAtoms(mask=frozen_mask))

    if args.shift_z != 0.0:
        pos = atoms.get_positions()
        for i, is_frozen in enumerate(frozen_mask):
            if not is_frozen:
                pos[i, 2] += args.shift_z
        atoms.set_positions(pos)

    out_path = Path(args.output_struct)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    write(str(out_path), atoms)

    out = {
        "ok": True,
        "input_atoms": n_total,
        "atoms": len(atoms),
        "targets": targets,
        "doped": doped_count,
        "vacancies_created": removed_count,
        "frozen": sum(frozen_mask),
        "pbc": [bool(x) for x in atoms.pbc],
        "output": str(out_path),
    }
    print(json.dumps(out, separators=(",", ":"), ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
EOF
chmod +x "${HOME}/atoms_struct_control.py"
