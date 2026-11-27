"""Excel 导入器（Batch 1）：确定性解析 + 预览/确认。

现场 xlsx 不在仓库里时**跳过**（同 test_excel_fixture.py），不假装通过。
"""
from __future__ import annotations

import json
from pathlib import Path

import pytest

from beamyard.import_xlsx import (
    ImportError_,
    build_preview,
    infer_block_roles,
    main,
    write_demand_plan,
)

ROOT = Path(__file__).resolve().parents[1]
XLSX = ROOT / "汕汾改扩建TJ2标预制梁统计2026.10.26(1).xlsx"


@pytest.fixture(scope="module")
def openpyxl_mod():
    return pytest.importorskip("openpyxl", reason="Excel 导入需要 openpyxl")


@pytest.fixture(scope="module")
def preview(openpyxl_mod):
    if not XLSX.exists():
        pytest.skip(f"现场 Excel 不在仓库里：{XLSX}")
    return build_preview(XLSX)


def _copy_xlsx(openpyxl_mod, tmp_path: Path) -> Path:
    # **必须 data_only**：本表的数量/时长有些是公式。以公式模式保存会丢掉缓存值，
    # 副本里 B5/B7 会变 None —— 那是测试自己造出来的假故障。
    wb = openpyxl_mod.load_workbook(XLSX, data_only=True)
    out = tmp_path / "modified.xlsx"
    wb.save(out)
    return out


def _reload(openpyxl_mod, path: Path):
    return openpyxl_mod.load_workbook(path, data_only=True)


# ---------------------------------------------------------------------------
# 正向：结构与数字
# ---------------------------------------------------------------------------

def test_preview_structure(preview):
    assert preview["errors"] == []
    assert len(preview["lines"]) == 12
    assert {ln["zone"] for ln in preview["lines"]} == {"Z1", "Z2", "Z3"}
    assert len(preview["phases"]) == 17
    assert len(preview["type_registry"]) == 17
    assert len(preview["demand_rows"]) == 17
    assert sum(r["qty"] for r in preview["demand_rows"]) == 7231


def test_switching_lines(preview):
    by_line = {}
    for ph in preview["phases"]:
        by_line.setdefault(ph["line"], []).append(ph)
    assert [(p["key"], p["qty"], p["months"]) for p in by_line["L08"]] == [
        ("T20D_L08_P1", 200, 8.0),
        ("T13D_L08_P2", 408, 16.32),
        ("T16D_L08_P3", 120, 4.8),
    ]
    # 阶段起点按同线累加，而不是第 19 行那个"总时长"
    assert [p["start_month"] for p in by_line["L08"]] == [0.0, 8.0, 24.32]
    assert by_line["L09"][1]["release_time_h"] == pytest.approx(20.56 * 720)
    assert by_line["L12"][1]["key"] == "X30_L12_P2"


def test_spec_fields_from_label_and_template(preview):
    """梁长/截面来自**显式标签映射**；边/中来自模板列。
    “中边共用1套”不锁边/中（布局把模板位设成 both 即可同时接两种型）。"""
    reg = preview["type_registry"]
    x40 = reg["X40_L12_P1"]
    assert (x40["length_m"], x40["section"], x40["mold"]) == (40.0, "box", "")
    x30 = reg["X30_L01"]
    assert (x30["length_m"], x30["section"], x30["mold"]) == (30.0, "box", "mid")
    t20 = reg["T20D_L08_P1"]
    assert (t20["length_m"], t20["section"], t20["mold"]) == (20.0, "double_t", "")
    t30 = reg["T30_L11"]
    assert (t30["length_m"], t30["section"], t30["mold"]) == (30.0, "t", "")


def test_line_kinds(preview):
    kinds = {ln["line_id"]: ln["kind"] for ln in preview["lines"]}
    assert all(kinds[f"L{i:02d}"] == "flexible_ring" for i in range(1, 11))
    assert kinds["L11"] == "external_mold_quick"
    assert kinds["L12"] == "external_mold_quick"
    assert all(ln["pallets"] == 4 for ln in preview["lines"])


def test_fractional_qty_floored(preview):
    l02 = next(p for p in preview["phases"] if p["key"] == "X25_L02")
    assert l02["qty_raw"] == pytest.approx(502.4)
    assert l02["qty"] == 502
    assert any("502.4" in w and "取整 502" in w for w in preview["warnings"])


def test_reconciliation(preview):
    rec = preview["reconciliation"]
    assert rec["all_lines_int_total"] == 7231
    assert rec["all_lines_raw_total"] == pytest.approx(7231.4)
    assert rec["sheet1_uncorrected_total"] == 8110
    assert rec["sheet1_corrected_total"] == 7883
    assert rec["unassigned"]["sum"] == 652
    assert rec["unassigned"]["10米板"] == 496
    assert rec["unassigned"]["10米双"] == 156
    assert rec["all_lines_int_total"] + rec["unassigned"]["sum"] == rec["grand_total"]
    assert all(v == 0 for v in rec["type_diffs"].values())
    assert any("8110" in w for w in preview["warnings"])


def test_sheet3_volumes(preview):
    s3 = preview["sheet3"]
    assert s3["20米箱"]["中梁"] == pytest.approx(0.3810678)
    assert s3["30米T"]["中梁"] == pytest.approx(2.008675)
    # 矮 T 的量在内隔板列（E），不是外隔板列（F）
    assert s3["13米矮T"]["中梁"] == pytest.approx(0.3123)


def test_equipment(preview):
    eq = preview["equipment"]
    assert "80T龙门吊2台" in eq["production"]["Z1"]
    assert "100T龙门吊2台" in eq["production"]["Z3"]
    assert "60T龙门吊14台" in eq["storage"]["Z1"]


# ---------------------------------------------------------------------------
# 反向：歧义/错位/合计不符必须报错
# ---------------------------------------------------------------------------

def test_inconsistent_block_fails(openpyxl_mod, tmp_path):
    p = _copy_xlsx(openpyxl_mod, tmp_path)
    wb = _reload(openpyxl_mod, p)
    ws = wb["全部产线"]
    ws["B5"], ws["B6"], ws["B7"] = 100, 3, 7
    wb.save(p)
    with pytest.raises(ImportError_) as e:
        build_preview(p)
    assert "月产能" in str(e.value)


def test_unknown_spec_fails(openpyxl_mod, tmp_path):
    p = _copy_xlsx(openpyxl_mod, tmp_path)
    wb = _reload(openpyxl_mod, p)
    wb["全部产线"]["B4"] = "99米箱梁"
    wb.save(p)
    with pytest.raises(ImportError_) as e:
        build_preview(p)
    assert "ASCII 路线前缀" in str(e.value)


def test_unknown_header_fails(openpyxl_mod, tmp_path):
    p = _copy_xlsx(openpyxl_mod, tmp_path)
    wb = _reload(openpyxl_mod, p)
    wb["Sheet1"]["F3"] = "10米板"       # 列位/表头改了
    wb.save(p)
    with pytest.raises(ImportError_) as e:
        build_preview(p)
    assert "表头" in str(e.value)


def test_total_mismatch_is_error(openpyxl_mod, tmp_path):
    p = _copy_xlsx(openpyxl_mod, tmp_path)
    wb = _reload(openpyxl_mod, p)
    wb["Sheet1"]["M135"] = 9999         # 与产线表的 2512 不符
    wb.save(p)
    pv = build_preview(p)
    assert pv["errors"]
    assert any("25米箱梁" in e for e in pv["errors"])


def test_infer_roles_uses_expected_rate():
    # 489/19.56 也等于 25，但把月产能当成了 19.56；约定 25 才是唯一解
    sol = infer_block_roles([489, 25, 19.56], 25.0, "x")
    assert sol == {"qty": 489.0, "rate": 25.0, "months": 19.56}


# ---------------------------------------------------------------------------
# 预览/确认：不确认不落盘
# ---------------------------------------------------------------------------

def test_no_write_without_confirm(preview, tmp_path, capsys):
    out = tmp_path / "sub" / "demand.json"
    pv_path = tmp_path / "preview.json"
    rc = main(["--xlsx", str(XLSX), "--out-preview", str(pv_path)])
    capsys.readouterr()
    assert rc == 0
    assert pv_path.exists()
    assert not out.exists(), "没确认就写了 demand.json"

    rc = main(["--xlsx", str(XLSX), "--confirm", "--demand-json", str(out)])
    capsys.readouterr()
    assert rc == 0
    assert out.exists()
    doc = json.loads(out.read_text(encoding="utf-8"))
    assert doc["version"] == 1
    assert len(doc["rows"]) == 17
    assert len(doc["types"]) == 17
    assert sum(r["qty"] for r in doc["rows"]) == 7231
    assert doc["source"]["sha256"] == preview["source"]["sha256"]


def test_confirm_refuses_when_errors(openpyxl_mod, tmp_path, capsys):
    p = _copy_xlsx(openpyxl_mod, tmp_path)
    wb = _reload(openpyxl_mod, p)
    wb["Sheet1"]["M135"] = 9999
    wb.save(p)
    out = tmp_path / "demand.json"
    rc = main(["--xlsx", str(p), "--confirm", "--demand-json", str(out)])
    capsys.readouterr()
    assert rc == 2
    assert not out.exists()


def test_write_demand_plan_rejects_errors(tmp_path):
    with pytest.raises(ImportError_):
        write_demand_plan({"errors": ["boom"]}, tmp_path / "demand.json")
