"""产线/梁型的 TOML 管线（Batch 2）：解析、往返、旧配置兼容。

前端不读 TOML，所以这里只验后端；前端字段对等在 test_frontend_field_parity.py。
"""
from __future__ import annotations

import pytest

from beamyard.config import (
    BeamTypeDef,
    LineDef,
    RunConfig,
    _parse_beam_types,
    _parse_lines,
)


def test_parse_lines():
    raw = {"lines": {"L08": {
        "zone": "Z2", "kind": "flexible_ring", "display_name": "8号产线",
        "pallets": 4, "template": "1套", "pallet_pool": "pallet_L08",
        "gantry_pool": "gantry_Z2", "stations": ["f08", "c08a"],
        "storage": ["s08a"], "truck": ["t8"],
    }}}
    got = _parse_lines(raw)
    assert got["L08"] == LineDef(
        line_id="L08", zone="Z2", kind="flexible_ring", display_name="8号产线",
        pallets=4, template="1套", pallet_pool="pallet_L08", gantry_pool="gantry_Z2",
        stations=("f08", "c08a"), storage=("s08a",), truck=("t8",))


def test_parse_beam_types():
    raw = {"beam_types": [{
        "key": "T20D_L08_P1", "label": "20米双T", "line": "L08", "zone": "Z2",
        "kind": "flexible_ring", "qty": 200, "qty_raw": 200.0,
        "rate_per_month": 25.0, "months": 8.0, "start_month": 0.0,
        "release_time_h": 0.0, "due_h": 5760.0,
        "route_template": "flexible_ring", "template": "1套", "source": "全部产线!I4:I7",
    }]}
    got = _parse_beam_types(raw)
    t = got["T20D_L08_P1"]
    assert t.label == "20米双T" and t.line == "L08" and t.qty == 200
    assert t.due_h == 5760.0 and t.source.endswith("I4:I7")


def test_unknown_kind_rejected():
    with pytest.raises(ValueError):
        LineDef(line_id="L01", zone="Z1", kind="mystery")
    with pytest.raises(ValueError):
        BeamTypeDef(key="X", line="L01", kind="mystery")


def test_beam_type_requires_line():
    with pytest.raises(ValueError):
        BeamTypeDef(key="X30_L01")


def test_duplicate_beam_type_key_rejected():
    raw = {"beam_types": [
        {"key": "X", "line": "L01"},
        {"key": "X", "line": "L02"},
    ]}
    with pytest.raises(ValueError):
        _parse_beam_types(raw)


def test_legacy_config_has_no_lines(tmp_path):
    """旧配置没有 [lines]/[[beam_types]] → 空表，所有旧路径不变。"""
    process = tmp_path / "process.toml"
    process.write_text(
        "[[routes.B32]]\n"
        "name = 'formwork'\n"
        "process_time = 10.0\n"
        "acquire = ['form']\n"
        "hold = ['form']\n"
        "release = []\n",
        encoding="utf-8")
    demand = tmp_path / "demand.toml"
    demand.write_text(
        "[[demand]]\nbeam_type = 'B32'\nqty = 2\nrelease_time = 0.0\n",
        encoding="utf-8")
    cfg = RunConfig.from_toml_split(process_path=str(process), demand_path=str(demand))
    assert cfg.lines == {}
    assert cfg.beam_types == {}
    assert len(cfg.demand) == 2


def test_roundtrip_lines_and_beam_types(tmp_path):
    """从配置写出三件套，再读回来，归属表逐字段一致。"""
    from beamyard.data import BeamItem
    from beamyard.config import ScenarioParams, StepDef, TrackDef

    cfg = RunConfig(
        scenario=ScenarioParams(replications=1),
        routes={"X30_L01": (
            StepDef("formwork", 10.0, acquire=("form",), hold=("form",)),
        )},
        demand=(BeamItem("X30_L01-001", "X30_L01"), BeamItem("X30_L01-002", "X30_L01")),
        tracks={"ring": TrackDef(kind="ring", positions=("f01", "c01"),
                                 edges={"f01-c01": 10.0, "c01-f01": 10.0})},
        lines={"L01": LineDef(
            line_id="L01", zone="Z1", kind="flexible_ring", display_name="1号产线",
            pallets=4, template="中梁1套", pallet_pool="pallet_L01",
            gantry_pool="gantry_Z1", stations=("f01",), storage=("s01",), truck=("t1",))},
        beam_types={"X30_L01": BeamTypeDef(
            key="X30_L01", label="30米箱梁", line="L01", zone="Z1",
            qty=2, qty_raw=2.0, rate_per_month=25.0, months=0.08,
            release_time_h=0.0, due_h=57.6, route_template="flexible_ring",
            template="中梁1套", source="test")},
    )
    paths = cfg.to_toml_split(tmp_path)
    assert len(paths) == 3
    back = RunConfig.from_toml_split(
        scenario_path=paths[0], process_path=paths[1], demand_path=paths[2])
    assert back.lines["L01"] == cfg.lines["L01"]
    assert back.beam_types["X30_L01"] == cfg.beam_types["X30_L01"]
