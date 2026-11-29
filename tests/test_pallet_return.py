"""台座返回简化模型：停车区容量、空台座 0h 龙门吊搬运、台座守恒。

这一层只测**引擎**：配置里出现 `resources.parking_<zone>` 就启用简化模型；
没有这些资源 = 旧模型（所有旧测试必须零变化）。
"""
from __future__ import annotations

import dataclasses

import pytest

from beamyard.config import (LineDef, MoverDef, RunConfig, ScenarioParams,
                             StepDef, TrackDef)
from beamyard.data import BeamItem
from beamyard.model import ModelConfigError, SimulationEngine

_POS = ("start", "form")
_EDGES = {"start-form": 40.0, "form-start": 40.0}


def _cfg(n_beams: int = 3, n_pallets: int = 2, parking: float = 6.0,
         lengths: tuple = ()) -> RunConfig:
    lens = lengths or (3.0,) * n_pallets
    movers = {f"p{i + 1}": MoverDef(track="loop", start="start", speed=1.0,
                                    length_m=float(lens[i]))
              for i in range(n_pallets)}
    route = (
        StepDef("pallet_to_form", 0.0,
                move={"mover": "pallet_L1", "to": ["form"], "bind": True,
                      "empty_by_gantry": True}),
        StepDef("work", 3.0),
        StepDef("unload", 0.0, release_bound=True),
    )
    sc = ScenarioParams(
        replications=1, collect_detail=True, completion_event="storage",
        extra_resources={"parking_Z": parking},
        resource_labels={"parking_Z": "Z 停车区"},
    )
    demand = tuple(BeamItem(f"B32-{i + 1:03d}", "B32")
                   for i in range(n_beams))
    return RunConfig(
        scenario=sc,
        routes={"B32": route},
        tracks={"loop": TrackDef(kind="ring", positions=_POS, edges=_EDGES)},
        movers=movers,
        mover_pools={"pallet_L1": tuple(movers)},
        lines={"L1": LineDef(line_id="L1", zone="Z", pallet_pool="pallet_L1")},
        beam_types={},
        demand=demand,
    )


def test_empty_pallet_move_is_zero_time_and_no_segments():
    """空台座由龙门吊搬到模板位：0h、不占轨道段、不计走行。"""
    out = SimulationEngine(_cfg(n_beams=1, n_pallets=1, parking=3)).run_replication(0)
    assert out.makespan_h == pytest.approx(3.0)
    assert out.mover_stats.get("p1", (0, 0.0, 0.0))[0] == 0   # 没有"趟"
    assert not any(o.resource == "loop:start-form" for o in out.occupancy)


def test_parking_space_is_dynamic_per_pallet_length():
    """7m 车位 + 3m/4m 两台车：两台都停得下 → 两片梁同时开工（静态按最长 4m 只会算 1 位）。"""
    out = SimulationEngine(
        _cfg(n_beams=2, n_pallets=2, parking=7.0, lengths=(3.0, 4.0))
    ).run_replication(0)
    assert out.makespan_h == pytest.approx(3.0)


def test_third_beam_waits_until_a_pallet_returns():
    """2 台 3m 台座 + 6m 车位 + 3 片梁：第三片必须等前两片卸梁后才能开工。"""
    out = SimulationEngine(
        _cfg(n_beams=3, n_pallets=2, parking=6.0, lengths=(3.0, 3.0))
    ).run_replication(0)
    assert out.makespan_h == pytest.approx(6.0)
    assert any(w.resource == "pallet_L1" for w in out.waits)


def test_parking_capacity_zero_rejected():
    cfg = _cfg(n_beams=1, n_pallets=1, parking=0)
    with pytest.raises(ModelConfigError, match="长度"):
        SimulationEngine(cfg)


def test_pallet_longer_than_parking_rejected():
    cfg = _cfg(n_beams=1, n_pallets=1, parking=2.0, lengths=(3.0,))
    with pytest.raises(ModelConfigError, match="超过停车区"):
        SimulationEngine(cfg)


def test_pallet_without_length_rejected():
    cfg = _cfg(n_beams=1, n_pallets=1, parking=10.0, lengths=(3.0,))
    cfg = dataclasses.replace(
        cfg, movers={"p1": dataclasses.replace(cfg.movers["p1"], length_m=0.0)})
    with pytest.raises(ModelConfigError, match="length_m"):
        SimulationEngine(cfg)


def test_multiple_parking_zones_require_a_zone():
    """两个停车区、台座却没有产线归属 → 不能猜一个，必须报出来。"""
    cfg = _cfg(n_beams=1, n_pallets=1, parking=10.0)
    cfg = dataclasses.replace(
        cfg,
        scenario=dataclasses.replace(
            cfg.scenario,
            extra_resources={"parking_Z1": 10, "parking_Z2": 10}),
        lines={},   # 去掉产线归属，台座池只剩 pallet_L1
    )
    with pytest.raises(ModelConfigError, match="停车区"):
        SimulationEngine(cfg)


def test_shared_pool_relocates_pallet_to_target_line():
    """同规格共享池：台座 home track 在 B 线，也能被 A 线的梁领走。
    空台座由龙门吊 0h 搬到 A 线，运行时轨道跟着改；不改 cfg。"""
    route = (
        StepDef("pallet_to_form", 0.0,
                move={"mover": "pallet_shared", "to": ["formA"], "bind": True,
                      "empty_by_gantry": True}),
        StepDef("work", 2.0),
        StepDef("unload", 0.0, release_bound=True),
    )
    cfg = RunConfig(
        scenario=ScenarioParams(replications=1, collect_detail=True),
        routes={"B32": route},
        tracks={
            "ringA": TrackDef(kind="ring", positions=("startA", "formA"),
                              edges={"startA-formA": 10.0, "formA-startA": 10.0}),
            "ringB": TrackDef(kind="ring", positions=("startB", "formB"),
                              edges={"startB-formB": 10.0, "formB-startB": 10.0}),
        },
        movers={"p1": MoverDef(track="ringB", start="startB", speed=1.0)},
        mover_pools={"pallet_shared": ("p1",)},
        demand=(BeamItem("B32-001", "B32"),),
    )
    eng = SimulationEngine(cfg)
    out = eng.run_replication(0)
    assert out.makespan_h == pytest.approx(2.0)
    assert eng._mover_track["p1"] == "ringA"
    assert eng._mover_pos["p1"] == "formA"
    # home track 没变 —— 配置是静态输入，回放不读这份运行时状态。
    assert cfg.movers["p1"].track == "ringB"


def test_empty_by_gantry_toml_roundtrip(tmp_path):
    """新 move 键要能写出去、又能读回来（前后端字段闸门之外的运行时兜底）。"""
    cfg = _cfg(n_beams=1, n_pallets=1, parking=3.0)
    p = tmp_path / "parking.toml"
    cfg.to_toml(p)
    loaded = RunConfig.from_toml(p)
    step = next(s for s in loaded.routes["B32"] if s.name == "pallet_to_form")
    assert step.move.get("empty_by_gantry") is True
    out = SimulationEngine(loaded).run_replication(0)
    assert out.makespan_h == pytest.approx(3.0)


def test_no_parking_resources_keeps_old_model():
    """没有 parking_* → 不建代理、不改变旧行为（老测试的兜底）。"""
    cfg = _cfg(n_beams=1, n_pallets=1, parking=3.0)
    cfg = dataclasses.replace(
        cfg,
        scenario=dataclasses.replace(cfg.scenario, extra_resources={}),
    )
    eng = SimulationEngine(cfg)
    assert eng._pallet_parking == {}
    out = eng.run_replication(0)
    assert out.makespan_h == pytest.approx(3.0)
