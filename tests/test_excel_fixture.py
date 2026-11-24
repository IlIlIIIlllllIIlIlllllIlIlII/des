"""真实梁场 Excel 的事实基线（Batch 0）。

这些断言**只读单元格**，不经过导入器 —— 后面 `beamyard/import_xlsx.py` 的解析
规则一旦漂开，先红的是这里。表的每一行都不是随手写的，见
`C:\\Users\\Lenovo\\.claude\\plans\\e-workingproject-des-tj2-2026-10-26-1-xl-mossy-llama.md`
「已核实的表格事实」。

xlsx 是未跟踪的现场文件：不在仓库里时**跳过并说明原因**，不假装通过。
"""
from __future__ import annotations

import math
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
XLSX = ROOT / "汕汾改扩建TJ2标预制梁统计2026.10.26(1).xlsx"


@pytest.fixture(scope="module")
def wb():
    openpyxl = pytest.importorskip("openpyxl", reason="Excel 导入需要 openpyxl")
    if not XLSX.exists():
        pytest.skip(f"现场 Excel 不在仓库里：{XLSX}")
    return openpyxl.load_workbook(XLSX, data_only=True)


def _v(ws, ref):
    return ws[ref].value


def _f(v):
    return float(v) if isinstance(v, (int, float)) else 0.0


# ---------------------------------------------------------------------------
# 工作表与结构
# ---------------------------------------------------------------------------

def test_sheet_names(wb):
    assert wb.sheetnames == ["Sheet1", "全部产线", "Sheet3"]


def test_12_lines_3_zones(wb):
    ws = wb["全部产线"]
    # 线号表头：B3..M3
    names = [str(ws.cell(3, c).value).strip() for c in range(2, 14)]
    assert names == [f"{i}号产线" for i in range(1, 13)]
    # 工区是合并单元格的左上角：B2=一区、F2=二区、J2=三区
    assert _v(ws, "B2") == "一区"
    assert _v(ws, "F2") == "二区"
    assert _v(ws, "J2") == "三区"
    # 合并范围本身也要对，否则"哪些列属于哪个区"就会漂
    merged = {str(m) for m in ws.merged_cells.ranges}
    assert {"B2:E2", "F2:I2", "J2:M2"} <= merged


def test_line_kinds_and_pallets(wb):
    ws = wb["全部产线"]
    assert _v(ws, "B20") == "柔性环形产线"
    assert _v(ws, "L20") == "外模快拆产线"
    merged = {str(m) for m in ws.merged_cells.ranges}
    assert {"B20:K20", "L20:M20"} <= merged
    # 每条线 4 个行走台座
    assert [ws.cell(34, c).value for c in range(2, 14)] == [4] * 12


# ---------------------------------------------------------------------------
# 17 个生产阶段与换型
# ---------------------------------------------------------------------------

def _phases(ws, col: int) -> list[tuple[str, float, float, float]]:
    """按阶段块读一条线：[(规格, 数量, 月产能, 时长), ...]。

    块首行是规格，后三行是数量/产量/时长 —— 但**行标可能互换**，
    所以这里按"数量 / 月产能 ≈ 时长"判角色（与导入器同一判据）。
    """
    out = []
    starts = [4, 9, 14]
    for start in starts:
        spec = ws.cell(start, col).value
        if spec is None or str(spec).strip() == "":
            continue
        vals = [_f(ws.cell(r, col).value) for r in (start + 1, start + 2, start + 3)]
        roles = _infer_roles(vals)
        out.append((str(spec).strip(), roles["qty"], roles["rate"], roles["months"]))
    return out


def _infer_roles(vals: list[float]) -> dict[str, float]:
    """三个数里找出 (qty, rate, months) 使 qty / rate ≈ months。"""
    best = None
    for i in range(3):
        for j in range(3):
            if i == j:
                continue
            k = 3 - i - j
            qty, rate, months = vals[i], vals[j], vals[k]
            if rate <= 0 or months <= 0:
                continue
            err = abs(qty / rate - months)
            if best is None or err < best[0]:
                best = (err, {"qty": qty, "rate": rate, "months": months})
    assert best is not None and best[0] < 0.01, f"无法从 {vals} 判定数量/产能/时长"
    return best[1]


def test_17_phases(wb):
    ws = wb["全部产线"]
    n = sum(len(_phases(ws, c)) for c in range(2, 14))
    assert n == 17


def test_switching_lines(wb):
    ws = wb["全部产线"]
    # 8 线：20m双T 200/8 → 13m双T 408/16.32 → 16m双T 120/4.8
    assert _phases(ws, 9) == [
        ("20米双T", 200.0, 25.0, 8.0),
        ("13米双T", 408.0, 25.0, 16.32),
        ("16米双T", 120.0, 25.0, 4.8),
    ]
    # 9 线：20m双T 514/20.56 → 13m双T 500/20
    assert _phases(ws, 10) == [
        ("20米双T", 514.0, 25.0, 20.56),
        ("13米双T", 500.0, 25.0, 20.0),
    ]
    # 10 线：16m双T 503/20.12 → 13m双T 500/20
    assert _phases(ws, 11) == [
        ("16米双T", 503.0, 25.0, 20.12),
        ("13米双T", 500.0, 25.0, 20.0),
    ]
    # 12 线：40m箱 228/9.12 → 30m箱 250/10
    assert _phases(ws, 13) == [
        ("40米箱梁", 228.0, 25.0, 9.12),
        ("30米箱梁", 250.0, 25.0, 10.0),
    ]


def test_phase2_labels_are_swapped(wb):
    """第 9–11 行的行标互换了 —— 这是必须靠算式判角色的硬理由。"""
    ws = wb["全部产线"]
    assert _v(ws, "A10") == "产量（片/月）"
    assert _v(ws, "I10") == 408          # 其实是数量
    assert _v(ws, "A11") == "预制梁数量（片）"
    assert _v(ws, "I11") == 25           # 其实是月产能
    # 这条线按行标硬读会得到 408/25 = 16.32 个月的"数量"；按算式读才是对的
    assert _phases(ws, 9)[1] == ("13米双T", 408.0, 25.0, 16.32)


# ---------------------------------------------------------------------------
# 各型合计 7231
# ---------------------------------------------------------------------------

def test_type_totals_7231(wb):
    ws = wb["全部产线"]
    totals = {
        "30米箱梁": _f(ws["B5"].value) + _f(ws["M10"].value),
        "25米箱梁": sum(_f(ws.cell(5, c).value) for c in range(3, 8)),
        "20米箱梁": _f(ws["H5"].value),
        "20米双T": _f(ws["I5"].value) + _f(ws["J5"].value),
        "16米双T": _f(ws["K5"].value) + _f(ws["I15"].value),
        "13米双T": _f(ws["I10"].value) + _f(ws["J10"].value) + _f(ws["K10"].value),
        "30米T梁": _f(ws["L5"].value),
        "40米箱梁": _f(ws["M5"].value),
    }
    assert totals == {
        "30米箱梁": 739.0,
        "25米箱梁": 2512.4,
        "20米箱梁": 559.0,
        "20米双T": 714.0,
        "16米双T": 623.0,
        "13米双T": 1408.0,
        "30米T梁": 448.0,
        "40米箱梁": 228.0,
    }
    assert math.floor(totals["25米箱梁"]) == 2512       # 2 线的 502.4
    assert sum(math.floor(v) for v in totals.values()) == 7231


# ---------------------------------------------------------------------------
# Sheet1：8110 原始账 / 7883 排产对齐 / 652 未分配
# ---------------------------------------------------------------------------

# (第 3 行表头原文, 列) —— 用列表不用字典：30m 在箱梁和 T 梁各出现一次。
# 类别名在第 2 行的合并格里：预制实心板 / 预制小箱梁 / 预制T梁 / T梁。
SHEET1_QTY_COLS = [
    ("10m", "F"), ("20m", "I"), ("25m", "M"), ("30m", "Q"), ("40m", "U"),
    ("10m双", "Y"), ("10m单", "Z"), ("13m双", "AC"), ("13m单", "AE"),
    ("16m双", "AH"), ("16m单", "AI"), ("20m双", "AL"), ("20m单", "AM"), ("30m", "AP"),
]


def test_sheet1_totals(wb):
    ws = wb["Sheet1"]
    assert _f(ws["AT134"].value) == 8110     # 原始账（单/双都算）
    assert _f(ws["AT135"].value) == 7883     # 排产对齐
    # 数量列的表头必须对得上，否则列会读错位
    for label, col in SHEET1_QTY_COLS:
        assert str(ws[f"{col}3"].value).strip() == label


def test_unassigned_652(wb):
    ws = wb["Sheet1"]
    # 10m 板 496 + 10m（双 150 + 单 6）= 652 未分配到产线
    assert _f(ws["F135"].value) == 496
    assert _f(ws["Y135"].value) == 156
    assert _f(ws["F135"].value) + _f(ws["Y135"].value) == 652
    # 对账恒等式：7231（仿真）+ 652（未分配）= 7883
    assert 7231 + 652 == 7883
