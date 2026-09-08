"""共享轨道段：TrackDef.shared=True 时多用「节点对」全局键，使多条前进线
在同一条返回/横移轨的同一段上互斥（多线共用返回/横移的瓶颈建模）。

场景：两条前进线各自一条环（F1-X-Y-H1 / F2-X-Y-H2），都标记 shared=True；
两段路径都经过共享节点对 X-Y → 全局轨道段资源 "X-Y"(cap1) 保证互斥。
"""
from __future__ import annotations

from beamyard.config import RunConfig, ScenarioParams, StepDef, TrackDef, MoverDef
from beamyard.data import BeamItem
from beamyard.model import SimulationEngine


def _shared_cfg() -> RunConfig:
    t1 = TrackDef(kind="ring", positions=("F1", "X", "Y", "H1"),
                  edges={"F1-X": 100.0, "X-Y": 100.0, "Y-H1": 100.0, "H1-F1": 100.0},
                  shared=True)
    t2 = TrackDef(kind="ring", positions=("F2", "X", "Y", "H2"),
                  edges={"F2-X": 100.0, "X-Y": 100.0, "Y-H2": 100.0, "H2-F2": 100.0},
                  shared=True)
    routes = {
        "B1": (StepDef("x", 0.0, move={"mover": "m1", "to": "H1"}),),
        "B2": (StepDef("x", 0.0, move={"mover": "m2", "to": "H2"}),),
    }
    demand = (
        BeamItem("B1-001", "B1", release_time=0.0),
        BeamItem("B2-001", "B2", release_time=0.0),
    )
    return RunConfig(
        scenario=ScenarioParams(replications=1, collect_detail=True,
                                completion_event="storage", truck_out=True),
        routes=routes,
        tracks={"t1": t1, "t2": t2},
        movers={"m1": MoverDef(track="t1", start="F1", speed=1.0),
                "m2": MoverDef(track="t2", start="F2", speed=1.0)},
        demand=demand,
    )


def test_shared_segment_mutual_exclusion():
    """两条线共用节点对 X-Y：该全局轨道段并发峰值 = 1（互斥）。"""
    cfg = _shared_cfg()
    out = SimulationEngine(cfg).run_replication(0)
    assert len(out.beam_times) == 2
    assert out.resource_stats["X-Y"].peak_concurrent == 1  # 共享段互斥
    occ = [o for o in out.occupancy if o.resource == "X-Y"]
    assert len(occ) == 2  # 两梁各占一次，串行


def test_shared_segment_roundtrip(tmp_path):
    cfg = _shared_cfg()
    p = tmp_path / "r.toml"
    cfg.to_toml(p)
    loaded = RunConfig.from_toml(p)
    assert loaded.tracks["t1"].shared is True
    assert loaded.segment_key("t1", "X", "Y") == "X-Y"
    out = SimulationEngine(loaded).run_replication(0)
    assert len(out.beam_times) == 2


def test_non_shared_segment_key_unchanged():
    """默认（非 shared）轨道保持『轨道名:段』键，不破坏 demo 语义。"""
    t = TrackDef(kind="ring", positions=("A", "B"),
                 edges={"A-B": 10.0, "B-A": 10.0}, shared=False)
    cfg = RunConfig(scenario=ScenarioParams(), tracks={"ring": t})
    assert cfg.segment_key("ring", "A", "B") == "ring:A-B"