"""真实梁场 Excel → 项目制梁计划（preview / confirm）。

设计红线（与 `godot/TODO.md` §33 同一条）：

* **不猜**：阶段块的三行行标可能互换（本表第 9–11 行就是），所以角色用
  `数量 / 月产能 ≈ 时长` 反推；反推不出唯一解就报错，不退回默认排产。
* **不静默丢**：未分配到产线的梁型（本表 652 片）写进 `unassigned`；
  原始账 8110 与排产对齐账 7883 都报出来，**不挑一个悄悄用**。
* **不提前落盘**：`--confirm` 之前，`demand.json` 一个字节不动。

入口：

    python -m beamyard.import_xlsx --xlsx <path> --out-preview <preview.json>
    python -m beamyard.import_xlsx --xlsx <path> --confirm --demand-json <demand.json>
"""
from __future__ import annotations

import argparse
import hashlib
import json
import math
import sys
from pathlib import Path
from typing import Any, Optional

SHEET_ALL_LINES = "全部产线"
SHEET_LEDGER = "Sheet1"
SHEET_DETAIL = "Sheet3"

# 「全部产线」的固定坐标。表一旦改版，先红的是 tests/test_excel_fixture.py。
_LINE_COLS = range(2, 14)                 # B..M
_LINE_NAME_ROW = 3
_ZONE_MERGES = {"Z1": (2, 5), "Z2": (6, 9), "Z3": (10, 13)}
_ZONE_LABELS = {"Z1": "一区", "Z2": "二区", "Z3": "三区"}
_KIND_ROW = 20
_KIND_MAP = {"柔性环形产线": "flexible_ring", "外模快拆产线": "external_mold_quick"}
_TEMPLATE_ROW = {1: 21, 2: 24, 3: 27}
_PALLET_ROW = 34
_EQUIP_ROWS = {"production": 32, "storage": 33}

# 阶段块：阶段号 -> 规格行；数量/产量/时长在规格行之后三行。
_PHASE_SPEC_ROW = {1: 4, 2: 9, 3: 14}

# 梁型显示名 -> ASCII 路线前缀。中文不进 TOML 裸键（点号会被当嵌套表）。
_PREFIX = {
    "30米箱梁": "X30",
    "25米箱梁": "X25",
    "20米箱梁": "X20",
    "40米箱梁": "X40",
    "20米双T": "T20D",
    "13米双T": "T13D",
    "16米双T": "T16D",
    "30米T梁": "T30",
}

# 梁型显示名 -> (梁长, 截面)。**显式映射，不从前缀反推**（红线同 §7）。
# 截面：box / t / double_t；与布局模板位的 section 精确相等才算可产。
_SPEC_BY_LABEL = {
    "30米箱梁": (30.0, "box"),
    "25米箱梁": (25.0, "box"),
    "20米箱梁": (20.0, "box"),
    "40米箱梁": (40.0, "box"),
    "20米双T": (20.0, "double_t"),
    "13米双T": (13.0, "double_t"),
    "16米双T": (16.0, "double_t"),
    "30米T梁": (30.0, "t"),
}

# 模板列 -> 型的边/中要求。**“中边共用1套”不锁边/中**：
# 布局里把那套模板设成 both，边/中型都能用同一套（可同时生产）。
_TYPE_MOLD_BY_TEMPLATE = {
    "中梁1套": "mid",
    "边梁1套": "edge",
    "中边共用1套": "",
    "1套": "",
}

# Sheet1 数量列：(语义名, 列字母, 第 3 行表头原文)
_LEDGER_COLS = [
    ("10米板", "F", "10m"),
    ("20米箱", "I", "20m"),
    ("25米箱", "M", "25m"),
    ("30米箱", "Q", "30m"),
    ("40米箱", "U", "40m"),
    ("10米双", "Y", "10m双"),
    ("10米单", "Z", "10m单"),
    ("13米双", "AC", "13m双"),
    ("13米单", "AE", "13m单"),
    ("16米双", "AH", "16m双"),
    ("16米单", "AI", "16m单"),
    ("20米双", "AL", "20m双"),
    ("20米单", "AM", "20m单"),
    ("30米T", "AP", "30m"),
]
_LEDGER_ROW0, _LEDGER_ROW1 = 6, 129
_LEDGER_RAW_TOTAL_ROW = 134
_LEDGER_ALIGNED_TOTAL_ROW = 135

# 生产型 -> Sheet1 的排产对齐口径（第 135 行）
_PLAN_TO_LEDGER = {
    "30米箱梁": "30米箱",
    "25米箱梁": "25米箱",
    "20米箱梁": "20米箱",
    "40米箱梁": "40米箱",
    "20米双T": "20米双",
    "13米双T": "13米双",
    "16米双T": "16米双",
    "30米T梁": "30米T",
}

_MONTH_H = 30.0 * 24.0   # 本表按 30 天/月；仿真时间单位是小时


class ImportError_(ValueError):
    """解析失败（带着能定位到单元格的说明）。"""


# ---------------------------------------------------------------------------
# 小工具
# ---------------------------------------------------------------------------

def _openpyxl():
    try:
        import openpyxl
    except ImportError as e:  # pragma: no cover - 环境问题
        raise ImportError_(
            "读取 .xlsx 需要 openpyxl：pip install openpyxl（或 pip install -e .[excel]）"
        ) from e
    return openpyxl


def _num(v: Any) -> Optional[float]:
    if isinstance(v, bool):
        return None
    if isinstance(v, (int, float)):
        return float(v)
    return None


def _text(v: Any) -> str:
    return "" if v is None else str(v).strip()


def _col_letter(col: int) -> str:
    from openpyxl.utils import get_column_letter
    return get_column_letter(col)


def _merged_value(ws, row: int, col: int) -> Any:
    """合并单元格取左上角的值；非合并格原样返回。"""
    for rng in ws.merged_cells.ranges:
        if rng.min_row <= row <= rng.max_row and rng.min_col <= col <= rng.max_col:
            return ws.cell(rng.min_row, rng.min_col).value
    return ws.cell(row, col).value


def _sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


# ---------------------------------------------------------------------------
# 「全部产线」
# ---------------------------------------------------------------------------

def _zone_of(col: int) -> str:
    for z, (a, b) in _ZONE_MERGES.items():
        if a <= col <= b:
            return z
    raise ImportError_(f"产线列 {_col_letter(col)} 不在任何工区范围内（B:E / F:I / J:M）")


def _line_kind(ws, col: int) -> str:
    raw = _text(_merged_value(ws, _KIND_ROW, col))
    if raw not in _KIND_MAP:
        raise ImportError_(
            f"全部产线!{_col_letter(col)}{_KIND_ROW} 的产线类型 {raw!r} 认不出"
            f"（只认 {sorted(_KIND_MAP)}）")
    return _KIND_MAP[raw]


def infer_block_roles(values: list[float], expected_rate: float,
                      where: str) -> dict[str, float]:
    """从三个数里判定 (qty, rate, months)：使 qty / rate ≈ months。

    **不看行标** —— 本表第 9–11 行的行标就是互换的。
    先用本场约定的月产能筛掉等价解：489/19.56 ≈ 25 也成立，但那个解把
    "月产能"当成了 19.56；约定产能 25 才是唯一真实的解。
    """
    if len(values) != 3 or any(v is None for v in values):
        raise ImportError_(f"{where} 的数量/产量/时长不完整：{values}")
    cands: dict[tuple[float, float, float], dict[str, float]] = {}
    for i in range(3):
        for j in range(3):
            if i == j:
                continue
            k = 3 - i - j
            qty, rate, months = values[i], values[j], values[k]
            if rate <= 0 or months <= 0 or qty < 0:
                continue
            if abs(qty / rate - months) / max(months, 1e-9) > 1e-9:
                continue
            key = (round(qty, 6), round(rate, 6), round(months, 6))
            cands[key] = {"qty": qty, "rate": rate, "months": months}
    if not cands:
        raise ImportError_(
            f"{where} 无法用「数量 / 月产能 ≈ 时长」判定三个数 {values}")
    at_rate = [s for s in cands.values()
               if abs(s["rate"] - expected_rate) <= 1e-9]
    if len(at_rate) == 1:
        return at_rate[0]
    if len(at_rate) > 1:
        raise ImportError_(
            f"{where} 三个数 {values} 在月产能 {expected_rate} 下仍有多个解，拒绝猜："
            f"{sorted((s['qty'], s['months']) for s in at_rate)}")
    raise ImportError_(
        f"{where} 三个数 {values} 的合理解中月产能都不是本场约定的 "
        f"{expected_rate}（候选：{sorted(cands)}）")


def parse_all_lines(ws, expected_rate: float = 25.0) -> dict[str, Any]:
    errors: list[str] = []
    lines: list[dict[str, Any]] = []
    phases: list[dict[str, Any]] = []

    for col in _LINE_COLS:
        line_no = col - 1
        line_id = f"L{line_no:02d}"
        name = _text(ws.cell(_LINE_NAME_ROW, col).value)
        if name != f"{line_no}号产线":
            raise ImportError_(
                f"全部产线!{_col_letter(col)}{_LINE_NAME_ROW} 期望 {line_no}号产线，"
                f"实际 {name!r}")
        zone = _zone_of(col)
        zone_raw = _text(_merged_value(ws, 2, col))
        if zone_raw != _ZONE_LABELS[zone]:
            raise ImportError_(
                f"全部产线!{_col_letter(col)}2 的工区期望 {_ZONE_LABELS[zone]}，"
                f"实际 {zone_raw!r}")
        kind = _line_kind(ws, col)
        pallets = _num(ws.cell(_PALLET_ROW, col).value)
        if pallets is None or int(pallets) < 1:
            raise ImportError_(
                f"全部产线!{_col_letter(col)}{_PALLET_ROW} 行走台座缺失或非正：{pallets!r}")

        line_phases: list[dict[str, Any]] = []
        for p, spec_row in _PHASE_SPEC_ROW.items():
            spec = _text(ws.cell(spec_row, col).value)
            if spec == "":
                continue
            if spec not in _PREFIX:
                raise ImportError_(
                    f"全部产线!{_col_letter(col)}{spec_row} 的梁型 {spec!r} 没有 ASCII 路线前缀"
                    f"（已知：{sorted(_PREFIX)}）")
            values = [_num(ws.cell(spec_row + d, col).value) for d in (1, 2, 3)]
            where = (f"全部产线!{_col_letter(col)}{spec_row + 1}:"
                     f"{_col_letter(col)}{spec_row + 3}")
            if any(v is None for v in values):
                raise ImportError_(f"{where} 的数量/产量/时长有空格：{values}")
            sol = infer_block_roles([float(v) for v in values], expected_rate, where)
            tmpl = _text(ws.cell(_TEMPLATE_ROW[p], col).value)
            spec_len, spec_sec = _SPEC_BY_LABEL.get(spec, (0.0, ""))
            line_phases.append({
                "phase_no": p,
                "label": spec,
                "prefix": _PREFIX[spec],
                "qty_raw": sol["qty"],
                "qty": int(math.floor(sol["qty"])),
                "rate_per_month": sol["rate"],
                "months": sol["months"],
                "template": tmpl,
                "length_m": spec_len,
                "section": spec_sec,
                "mold": _TYPE_MOLD_BY_TEMPLATE.get(tmpl, ""),
                "source": where,
                "col": col,
            })

        if not line_phases:
            raise ImportError_(f"{line_id} 没有任何生产阶段（全部产线第 4/9/14 行都空）")

        multi = len(line_phases) > 1
        start_month = 0.0
        for n, ph in enumerate(line_phases, 1):
            key = f"{ph['prefix']}_{line_id}" + (f"_P{n}" if multi else "")
            ph["key"] = key
            ph["line"] = line_id
            ph["zone"] = zone
            ph["kind"] = kind
            ph["start_month"] = start_month
            ph["release_time_h"] = round(start_month * _MONTH_H, 6)
            ph["due_h"] = round((start_month + ph["months"]) * _MONTH_H, 6)
            ph["route_template"] = kind
            start_month = round(start_month + ph["months"], 6)
            phases.append(ph)

        lines.append({
            "line_id": line_id,
            "display_name": name,
            "zone": zone,
            "zone_label": zone_raw,
            "kind": kind,
            "pallets": int(pallets),
            "template": _text(ws.cell(_TEMPLATE_ROW[1], col).value),
            "phases": [ph["key"] for ph in line_phases],
        })

    equipment = {}
    for bucket, row in _EQUIP_ROWS.items():
        equipment[bucket] = {}
        for z, (a, _b) in _ZONE_MERGES.items():
            equipment[bucket][z] = _text(_merged_value(ws, row, a))
    return {"lines": lines, "phases": phases, "equipment": equipment, "errors": errors}


# ---------------------------------------------------------------------------
# Sheet1：台账与对账
# ---------------------------------------------------------------------------

def parse_sheet1(ws) -> dict[str, Any]:
    from openpyxl.utils import column_index_from_string

    expected_headers = {"F": "10m", "I": "20m", "M": "25m", "Q": "30m", "U": "40m",
                        "Y": "10m双", "Z": "10m单", "AC": "13m双", "AE": "13m单",
                        "AH": "16m双", "AI": "16m单", "AL": "20m双", "AM": "20m单",
                        "AP": "30m"}
    for col, label in expected_headers.items():
        got = _text(ws[f"{col}3"].value)
        if got != label:
            raise ImportError_(
                f"{SHEET_LEDGER}!{col}3 表头期望 {label!r}，实际 {got!r} —— "
                f"列位改了，拒绝按错位读数量")

    ledger: dict[str, dict[str, Any]] = {}
    for name, col, _label in _LEDGER_COLS:
        c = column_index_from_string(col)
        rows_sum = sum(
            v for r in range(_LEDGER_ROW0, _LEDGER_ROW1 + 1)
            if (v := _num(ws.cell(r, c).value)) is not None
        )
        raw_total = _num(ws[f"{col}{_LEDGER_RAW_TOTAL_ROW}"].value)
        aligned = _num(ws[f"{col}{_LEDGER_ALIGNED_TOTAL_ROW}"].value)
        if raw_total is None:
            raise ImportError_(f"{SHEET_LEDGER}!{col}{_LEDGER_RAW_TOTAL_ROW} 缺合计")
        if abs(rows_sum - raw_total) > 1e-6:
            raise ImportError_(
                f"{SHEET_LEDGER}!{col} 行合计 {rows_sum} ≠ 第 "
                f"{_LEDGER_RAW_TOTAL_ROW} 行 {raw_total} —— 可能漏行或列错位")
        ledger[name] = {"rows_sum": rows_sum, "raw_total": raw_total,
                        "aligned_total": aligned if aligned is not None else 0.0}

    raw_total_sum = _num(ws[f"AT{_LEDGER_RAW_TOTAL_ROW}"].value)
    aligned_total_sum = _num(ws[f"AT{_LEDGER_ALIGNED_TOTAL_ROW}"].value)
    if raw_total_sum is None or aligned_total_sum is None:
        raise ImportError_(f"{SHEET_LEDGER}!AT{_LEDGER_RAW_TOTAL_ROW}/"
                           f"{_LEDGER_ALIGNED_TOTAL_ROW} 缺总计")

    # 按桥逐行的台账（仅用于追溯，不进仿真需求）
    bridges = []
    for r in range(_LEDGER_ROW0, _LEDGER_ROW1 + 1):
        cells = {name: _num(ws[f"{col}{r}"].value) or 0.0 for name, col, _ in _LEDGER_COLS}
        if not any(v > 0 for v in cells.values()):
            continue
        bridges.append({
            "row": r,
            "section": _text(ws[f"B{r}"].value),
            "bridge": _text(ws[f"C{r}"].value),
            "work_type": _text(ws[f"D{r}"].value),
            "span": _text(ws[f"E{r}"].value),
            "qty": {k: v for k, v in cells.items() if v > 0},
        })

    return {
        "ledger": ledger,
        "raw_total": raw_total_sum,
        "aligned_total": aligned_total_sum,
        "bridges": bridges,
    }


# ---------------------------------------------------------------------------
# Sheet3：隔板后浇量（元数据，不参与调度）
# ---------------------------------------------------------------------------

def parse_sheet3(ws) -> dict[str, Any]:
    """隔板后浇量（元数据，不参与调度）。

    箱梁的量在 F 列（外隔板），矮 T / T 梁在 E 列（内隔板）；表头在第 3 行。
    """
    out: dict[str, dict[str, float]] = {}
    for r in range(4, 20):
        spec = _text(_merged_value(ws, r, 3))
        pos = _text(ws.cell(r, 4).value)
        if not spec or not pos:
            continue
        vol = _num(ws.cell(r, 5).value)
        if vol is None:
            vol = _num(ws.cell(r, 6).value)
        if vol is not None:
            out.setdefault(spec, {})[pos] = vol
    return out


# ---------------------------------------------------------------------------
# 汇总 / 对账
# ---------------------------------------------------------------------------

def _plan_totals(phases: list[dict[str, Any]]) -> dict[str, int]:
    totals: dict[str, int] = {}
    for ph in phases:
        totals[ph["label"]] = totals.get(ph["label"], 0) + int(ph["qty"])
    return totals


def reconcile(all_lines: dict[str, Any], sheet1: dict[str, Any]) -> dict[str, Any]:
    errors: list[str] = []
    warnings: list[str] = []
    phases = all_lines["phases"]
    plan_totals = _plan_totals(phases)
    plan_total = sum(plan_totals.values())

    raw_plan_total = sum(ph["qty_raw"] for ph in phases)
    if abs(raw_plan_total - round(raw_plan_total)) > 1e-9:
        warnings.append(
            f"产线原始数量合计 {raw_plan_total} 含小数，按每段向下取整后为 {plan_total} 片")

    # 每个可生产型都必须与 Sheet1 第 135 行（排产对齐）一致
    type_diffs: dict[str, float] = {}
    for label, sheet_name in _PLAN_TO_LEDGER.items():
        sheet_total = float(sheet1["ledger"][sheet_name]["aligned_total"])
        plan = float(plan_totals.get(label, 0))
        type_diffs[label] = plan - sheet_total
        if abs(plan - sheet_total) > 1e-6:
            errors.append(
                f"{label}：产线表 {plan:g} 片 ≠ Sheet1 排产对齐 {sheet_total:g} 片"
                f"（{sheet_name}，第 {_LEDGER_ALIGNED_TOTAL_ROW} 行）")

    # 未分配到产线的型：本表是 10米板 496 + 10米（双+单）156 = 652
    by_label = set(plan_totals)
    unassigned: dict[str, float] = {}
    for name, row in sheet1["ledger"].items():
        covered = any(_PLAN_TO_LEDGER.get(label) == name for label in by_label)
        if not covered and row["aligned_total"]:
            unassigned[name] = float(row["aligned_total"])
    unassigned_sum = sum(unassigned.values())
    expected_unassigned = {"10米板": 496.0, "10米双": 156.0}
    if unassigned != expected_unassigned:
        errors.append(
            f"未分配到产线的数量与预期不符：{unassigned} ≠ {expected_unassigned}")

    if abs((plan_total + unassigned_sum) - sheet1["aligned_total"]) > 1e-6:
        errors.append(
            f"对账不平：产线 {plan_total} + 未分配 {unassigned_sum:g} ≠ "
            f"Sheet1 排产对齐 {sheet1['aligned_total']:g}")

    warnings.append(
        f"Sheet1 第 {_LEDGER_RAW_TOTAL_ROW} 行为未修正账 {sheet1['raw_total']:g} 片；"
        f"本计划以第 {_LEDGER_ALIGNED_TOTAL_ROW} 行的 {sheet1['aligned_total']:g} 片为准")
    if unassigned:
        detail = " + ".join(f"{k} {v:g}" for k, v in unassigned.items())
        warnings.append(f"未分配到 12 条产线的梁：{detail} = {unassigned_sum:g} 片（不进入仿真）")

    return {
        "all_lines_raw_total": raw_plan_total,
        "all_lines_int_total": plan_total,
        "sheet1_corrected_total": sheet1["aligned_total"],
        "sheet1_uncorrected_total": sheet1["raw_total"],
        "unassigned": {**unassigned, "sum": unassigned_sum},
        "grand_total": sheet1["aligned_total"],
        "type_diffs": type_diffs,
        "plan_totals": plan_totals,
        "errors": errors,
        "warnings": warnings,
    }


# ---------------------------------------------------------------------------
# preview / confirm
# ---------------------------------------------------------------------------

def build_preview(xlsx_path: str | Path, expected_rate: float = 25.0) -> dict[str, Any]:
    path = Path(xlsx_path)
    if not path.exists():
        raise ImportError_(f"Excel 不存在：{path}")
    openpyxl = _openpyxl()
    wb = openpyxl.load_workbook(path, data_only=True)
    missing = {SHEET_ALL_LINES, SHEET_LEDGER, SHEET_DETAIL} - set(wb.sheetnames)
    if missing:
        raise ImportError_(f"{path.name} 缺少工作表：{sorted(missing)}（实际 {wb.sheetnames}）")

    all_lines = parse_all_lines(wb[SHEET_ALL_LINES], expected_rate)
    sheet1 = parse_sheet1(wb[SHEET_LEDGER])
    sheet3 = parse_sheet3(wb[SHEET_DETAIL])
    rec = reconcile(all_lines, sheet1)

    phases = all_lines["phases"]
    demand_rows = []
    type_registry = {}
    for ph in phases:
        reg = {k: ph[k] for k in (
            "key", "label", "line", "zone", "kind", "qty", "qty_raw",
            "rate_per_month", "months", "start_month", "release_time_h",
            "due_h", "route_template", "template", "source",
            "length_m", "section", "mold")}
        type_registry[ph["key"]] = reg
        demand_rows.append({
            "beam_type": ph["key"],
            "qty": ph["qty"],
            "release_time": ph["release_time_h"],
            "due_h": ph["due_h"],
            "line": ph["line"],
            "zone": ph["zone"],
            "type_label": ph["label"],
        })

    warnings = list(rec["warnings"])
    warnings.extend(all_lines.get("warnings", []))
    errors = list(rec["errors"]) + list(all_lines.get("errors", []))
    if any(ph["qty_raw"] != ph["qty"] for ph in phases):
        for ph in phases:
            if ph["qty_raw"] != ph["qty"]:
                warnings.append(
                    f"{ph['line']} {ph['label']} 数量 {ph['qty_raw']:g} → 取整 {ph['qty']}")

    return {
        "source": {
            "path": str(path.resolve()),
            "sha256": _sha256(path),
            "sheets": list(wb.sheetnames),
        },
        "lines": all_lines["lines"],
        "phases": phases,
        "demand_rows": demand_rows,
        "type_registry": type_registry,
        "equipment": all_lines["equipment"],
        "sheet1": {"ledger": sheet1["ledger"], "bridges": sheet1["bridges"]},
        "sheet3": sheet3,
        "reconciliation": rec,
        "warnings": warnings,
        "errors": errors,
    }


def write_demand_plan(preview: dict[str, Any], out_path: str | Path) -> Path:
    if preview["errors"]:
        raise ImportError_(
            "预览里有错误，拒绝落盘：\n" + "\n".join(preview["errors"]))
    out = Path(out_path)
    out.parent.mkdir(parents=True, exist_ok=True)
    doc = {
        "version": 1,
        "rows": preview["demand_rows"],
        "types": list(preview["type_registry"].values()),
        "source": preview["source"],
        "reconciliation": preview["reconciliation"],
    }
    out.write_text(json.dumps(doc, ensure_ascii=False, indent="\t"), encoding="utf-8")
    return out


def _summary(preview: dict[str, Any]) -> str:
    rec = preview["reconciliation"]
    lines = preview["lines"]
    zones = {}
    for ln in lines:
        zones.setdefault(ln["zone"], []).append(ln["line_id"])
    return (
        f"{len(lines)} 条产线 / {len(zones)} 个工区 / {len(preview['phases'])} 个阶段；"
        f"产线合计 {rec['all_lines_int_total']} 片，未分配 {rec['unassigned']['sum']:g} 片，"
        f"对账 {rec['grand_total']:g} 片（未修正账 {rec['sheet1_uncorrected_total']:g}）；"
        f"errors={len(preview['errors'])} warnings={len(preview['warnings'])}"
    )


def main(argv: Optional[list[str]] = None) -> int:
    ap = argparse.ArgumentParser(
        prog="python -m beamyard.import_xlsx",
        description="真实梁场 Excel → 制梁计划预览；--confirm 才写 demand.json")
    ap.add_argument("--xlsx", required=True, help="现场 Excel 路径")
    ap.add_argument("--out-preview", help="预览 JSON 输出路径（不写就打印到 stdout）")
    ap.add_argument("--confirm", action="store_true",
                    help="确认落盘；必须同时给 --demand-json")
    ap.add_argument("--demand-json", help="要写入的 <项目>/demand.json")
    ap.add_argument("--expected-rate", type=float, default=25.0,
                    help="本场约定的月产能（片/月），默认 25")
    args = ap.parse_args(argv)

    if args.confirm and not args.demand_json:
        print("--confirm 必须同时给 --demand-json", file=sys.stderr)
        return 2

    try:
        preview = build_preview(args.xlsx, args.expected_rate)
    except ImportError_ as e:
        print(f"导入失败：{e}", file=sys.stderr)
        return 2

    if args.out_preview:
        p = Path(args.out_preview)
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(json.dumps(preview, ensure_ascii=False, indent="\t"), encoding="utf-8")
        print(_summary(preview))
        for w in preview["warnings"]:
            print(f"警告：{w}")
        for e in preview["errors"]:
            print(f"错误：{e}", file=sys.stderr)
    else:
        print(json.dumps(preview, ensure_ascii=False, indent=2))

    if preview["errors"]:
        if args.confirm:
            print("有错误，未落盘。", file=sys.stderr)
        return 2

    if args.confirm:
        try:
            out = write_demand_plan(preview, args.demand_json)
        except ImportError_ as e:
            print(str(e), file=sys.stderr)
            return 2
        print(f"已写入 {out}（{len(preview['demand_rows'])} 行）")
    return 0


if __name__ == "__main__":  # pragma: no cover
    raise SystemExit(main())
