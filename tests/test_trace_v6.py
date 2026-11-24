"""trace v6：多梁型/多产线/多工区元数据（Batch 8）。"""
from __future__ import annotations

import json
from pathlib import Path

from beamyard.trace import build_trace, export_trace

ROOT = Path(__file__).resolve().parents[1]


def test_trace_v6_meta(small_multiline_run) -> None:
    cfg, out = small_multiline_run
    meta = build_trace(cfg, out)["meta"]
    assert meta["version"] == 6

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
    assert d["meta"]["version"] == 6
    assert d["meta"]["lines"]["L02"]["zone"] == "Z1"
    assert d["meta"]["resource_meta"]["jig_L01"]["line"] == "L01"


def test_trace_doc_gate_is_v6() -> None:
    text = (ROOT / "godot" / "scripts" / "trace" / "trace_doc.gd").read_text(
        encoding="utf-8")
    assert "const MIN_VERSION := 6" in text
