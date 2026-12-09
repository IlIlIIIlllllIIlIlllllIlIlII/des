"""trace v6：多梁型/多产线/多工区元数据（Batch 8）。"""
from __future__ import annotations

import json
from pathlib import Path

from beamyard.trace import build_trace, export_trace

ROOT = Path(__file__).resolve().parents[1]


def test_trace_v6_meta(small_multiline_run) -> None:
    cfg, out = small_multiline_run
    meta = build_trace(cfg, out)["meta"]
    assert meta["version"] == 7

    b = meta["beams"][0]
    assert b["line"] in ("L01", "L02")
    assert b["zone"] == "Z1"
    assert b["type_label"] in ("甲型", "乙型")

    assert meta["type_registry"]["T_L01"]["label"] == "甲型"
    assert meta["type_registry"]["T_L01"]["line"] == "L01"
    assert meta["lines"]["L01"]["pallet_pool"] == "pallet_L01"
    assert meta["lines"]["L01"]["gantry_pool"] == "gantry_Z1"
    assert meta["zones"]["Z1"]["lines"] == ["L01", "L02"]
    assert meta["resource_meta"]["pallet_L01"] == {
        "line": "L01", "zone": "Z1", "kind": "pallet_pool"}
    assert meta["resource_meta"]["s1"]["kind"] == "storage"


def test_export_trace_v6(tmp_path, small_multiline_run) -> None:
    cfg, out = small_multiline_run
    p = tmp_path / "trace.json"
    export_trace(cfg, out, str(p))
    d = json.loads(p.read_text(encoding="utf-8"))
    assert d["meta"]["version"] == 7
    assert d["meta"]["lines"]["L02"]["zone"] == "Z1"
    assert d["meta"]["resource_meta"]["jig_L01"]["line"] == "L01"


def test_trace_resource_meta_marks_crew_global(small_multiline_run) -> None:
    """全梁场共享班组不属于任何线/区：resource_meta 归为全局资源。

    `resource_meta` 是**读 cfg 生成**的（不解析资源名），所以这里只钉住归属口径；
    真正的"带班组跑通无锁序"由 `godot/tests/test_crew_routes.gd` 跑后端验证。
    """
    cfg, out = small_multiline_run
    cfg.scenario.extra_resources["crew_rebar"] = 2
    cfg.scenario.resource_labels["crew_rebar"] = "钢筋班组"
    meta = build_trace(cfg, out)["meta"]
    assert meta["resource_meta"]["crew_rebar"] == {
        "line": "", "zone": "", "kind": "crew"}
    assert meta["resources"]["crew_rebar"] == {"cap": 2, "label": "钢筋班组"}


def test_trace_doc_gate_is_v6() -> None:
    text = (ROOT / "godot" / "scripts" / "trace" / "trace_doc.gd").read_text(
        encoding="utf-8")
    assert "const MIN_VERSION := 7" in text
