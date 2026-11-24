"""多梁型/多产线/多工区归属校验（Batch 5）。

每条负例都必须**点名**到梁型/产线/资源；归属错不能只给一句"配置无效"。
"""
from __future__ import annotations

import dataclasses

import pytest

from beamyard.config import (
    BeamTypeDef,
    LineDef,
    MoverDef,
    RunConfig,
    ScenarioParams,
    StepDef,
    TrackDef,
)
from beamyard.data import BeamItem
from beamyard.ownership import OwnershipError, validate_ownership


def _base() -> RunConfig:
    tracks = {
        "ring_L01": TrackDef(kind="ring", positions=("f01", "c01"),
                             edges={"f01-c01": 10.0, "c01-f01": 10.0}),
        "ring_L02": TrackDef(kind="ring", positions=("f02", "c02"),
                             edges={"f02-c02": 10.0, "c02-f02": 10.0}),
        "gantry": TrackDef(kind="path", positions=("s1", "s2"),
                           edges={"s1-s2": 10.0}),
    }
    movers = {
        "p1": MoverDef(track="ring_L01", start="f01", speed=1.0),
        "p2": MoverDef(track="ring_L02", start="f02", speed=1.0),
        "g1": MoverDef(track="gantry", start="s1", speed=0.5),
    }
    pools = {"pallet_L01": ("p1",), "pallet_L02": ("p2",), "gantry_Z1": ("g1",)}
    lines = {
        "L01": LineDef(line_id="L01", zone="Z1", pallet_pool="pallet_L01",
                       gantry_pool="gantry_Z1", stations=("f01", "c01"),
                       storage=("s1", "s2"), truck=("s2",)),
        "L02": LineDef(line_id="L02", zone="Z1", pallet_pool="pallet_L02",
                       gantry_pool="gantry_Z1", stations=("f02", "c02"),
                       storage=("s1", "s2"), truck=("s2",)),
    }
    routes = {
        "T_L01": (StepDef("go", 0.0, move={"mover": "pallet_L01", "to": "f01"}),),
        "T_L02": (StepDef("go", 0.0, move={"mover": "pallet_L02", "to": "f02"}),),
    }
    types = {
        "T_L01": BeamTypeDef(key="T_L01", label="甲", line="L01", zone="Z1", qty=1),
        "T_L02": BeamTypeDef(key="T_L02", label="乙", line="L02", zone="Z1", qty=1),
    }
    demand = (BeamItem("T_L01-001", "T_L01"), BeamItem("T_L02-001", "T_L02"))
    return RunConfig(
        scenario=ScenarioParams(replications=1, debug=True, collect_detail=False,
                                truck_out=False),
        routes=routes, demand=demand, tracks=tracks, movers=movers,
        mover_pools=pools, lines=lines, beam_types=types,
    )


def test_base_passes():
    validate_ownership(_base())


def test_type_line_missing():
    cfg = _base()
    cfg.beam_types["T_L02"] = BeamTypeDef(key="T_L02", label="乙", line="L99", qty=1)
    with pytest.raises(OwnershipError) as e:
        validate_ownership(cfg)
    assert "L99" in str(e.value)


def test_route_uses_other_line_pool():
    cfg = _base()
    cfg.routes["T_L02"] = (
        StepDef("go", 0.0, move={"mover": "pallet_L01", "to": "f02"}),)
    with pytest.raises(OwnershipError) as e:
        validate_ownership(cfg)
    assert "pallet_L01" in str(e.value) and "L02" in str(e.value)


def test_route_target_from_other_line():
    cfg = _base()
    cfg.routes["T_L02"] = (
        StepDef("go", 0.0, move={"mover": "pallet_L02", "to": "f01"}),)
    with pytest.raises(OwnershipError) as e:
        validate_ownership(cfg)
    assert "f01" in str(e.value)


def test_overlapping_pools_rejected():
    cfg = _base()
    cfg.mover_pools["pallet_EXTRA"] = ("p1",)
    with pytest.raises(OwnershipError) as e:
        validate_ownership(cfg)
    assert "p1" in str(e.value)


def test_zone_mismatch_rejected():
    cfg = _base()
    cfg.beam_types["T_L02"] = BeamTypeDef(key="T_L02", label="乙", line="L02",
                                          zone="Z2", qty=1)
    with pytest.raises(OwnershipError) as e:
        validate_ownership(cfg)
    assert "Z2" in str(e.value) and "Z1" in str(e.value)


def test_global_jig_in_multi_line_rejected():
    cfg = _base()
    cfg.routes["T_L01"] = (
        StepDef("bind", 1.0, acquire=("jig",)),)
    with pytest.raises(OwnershipError) as e:
        validate_ownership(cfg)
    assert "jig" in str(e.value)


def test_unregistered_demand_type_rejected():
    cfg = _base()
    cfg.routes["X"] = (StepDef("go", 1.0),)   # 有链但没登记类型
    cfg = dataclasses.replace(cfg, demand=cfg.demand + (BeamItem("X-001", "X"),))
    with pytest.raises(OwnershipError) as e:
        validate_ownership(cfg)
    assert "X" in str(e.value) and "beam_types" in str(e.value)


def test_unknown_line_kind_rejected():
    with pytest.raises(ValueError):
        LineDef(line_id="L01", kind="mystery")


def test_empty_demand_file_raises(tmp_path):
    process = tmp_path / "process.toml"
    process.write_text(
        "[[routes.B32]]\n"
        "name = 'go'\n"
        "process_time = 1.0\n"
        "acquire = []\nhold = []\nrelease = []\n",
        encoding="utf-8")
    demand = tmp_path / "demand.toml"
    demand.write_text("# 只有注释，没有 [[demand]]\n", encoding="utf-8")
    with pytest.raises(ValueError) as e:
        RunConfig.from_toml_split(process_path=str(process),
                                  demand_path=str(demand))
    assert "[[demand]]" in str(e.value)


def test_legacy_without_lines_still_works():
    """旧配置没有 lines/beam_types → 归属校验不插手，保持旧行为。"""
    cfg = RunConfig(
        scenario=ScenarioParams(replications=1),
        routes={"B32": (StepDef("go", 1.0),)},
        demand=(BeamItem("B32-001", "B32"),),
    )
    validate_ownership(cfg)   # 不抛
