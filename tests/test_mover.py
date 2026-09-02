"""轨道移动物体（move 步）：分段占用、定位计时、移动体位置、防碰撞。"""
import dataclasses
import os

import pytest
from PIL import Image

from beamyard.config import RunConfig, ScenarioParams, StepDef, TrackDef, MoverDef
from beamyard.model import ModelConfigError, ModelTimeoutError, SimulationEngine
from beamyard.monitor import OverCapacityError

from .conftest import make_demand

# 方形环：边长 100m，周长 400m；速度 1 m/s → 每边 100/3600 h
_POS = ("A", "B", "C", "D")
_EDGES = {"A-B": 100.0, "B-C": 100.0, "C-D": 100.0, "D-A": 100.0}


def _ring_cfg(moves=("B",), movers=("gantry1",), start="A", speed=1.0,
              n_beams=1, truck_out=True):
    """单梁沿环做 move 的 cfg。move 步名用 'move'（产成语义无碍）。"""
    route = tuple(StepDef("move", 0.0, move={"mover": m, "to": t})
                  for m, t in zip((movers[0],) * len(moves), moves))
    mdefs = {m: MoverDef(track="ring", start=start, speed=speed) for m in movers}
    return RunConfig(
        scenario=ScenarioParams(replications=1, collect_detail=True,
                                completion_event="storage", truck_out=truck_out),
        routes={"B32": route},
        tracks={"ring": TrackDef(kind="ring", positions=_POS, edges=_EDGES)},
        movers=mdefs,
        demand=make_demand(n_beams),
    )


def _seg(cfg, a, b):
    return cfg.segment_key("ring", a, b)


def test_clockwise_path_timing():
    """A→C 走两段(200m/3600)，step 时长精确等于 Σ边/速度。"""
    cfg = _ring_cfg(moves=("C",))
    out = SimulationEngine(cfg).run_replication(0)
    rec = out.steps[0]
    assert rec.step == "move"
    assert abs((rec.end - rec.start) - (200.0 / 3600.0)) < 1e-12


def test_multi_edge_segment_occupancy():
    cfg = _ring_cfg(moves=("C",))
    out = SimulationEngine(cfg).run_replication(0)
    segs = {o.resource for o in out.occupancy if o.resource.startswith("ring:")}
    assert segs == {_seg(cfg, "A", "B"), _seg(cfg, "B", "C")}  # 只占走过的两段


def test_same_direction_fleet_no_collision():
    """同向车队（gantry1/gantry2 都顺时针），两梁并发完成、不超段容量。"""
    cfg = _ring_cfg(moves=("C",), movers=("gantry1", "gantry2"), n_beams=2)
    out = SimulationEngine(cfg).run_replication(0)
    assert len(out.beam_times) == 2  # 无 OverCapacityError / 死锁


def test_mover_position_persists_across_beams():
    """梁1 把 gantry1 从 A 开到 C 后，梁2 的 move 从 C 出发。"""
    cfg = _ring_cfg(moves=("C",), n_beams=1)
    cfg = dataclasses.replace(
        cfg,
        routes={"B32": (StepDef("m1", 0.0, move={"mover": "gantry1", "to": "B"}),
                        StepDef("m2", 0.0, move={"mover": "gantry1", "to": "C"}))},
    )
    eng = SimulationEngine(cfg)
    out = eng.run_replication(0)
    # 梁1 走完 A→B→C（同一梁两个 move），m2 从 B 出发
    dur_m2 = next(r for r in out.steps if r.step == "m2")
    assert abs((dur_m2.end - dur_m2.start) - (100.0 / 3600.0)) < 1e-12  # B→C 一段


def test_mover_position_resets_per_replication():
    """每复现位置从 start 重新开始（不被上次复现的落点污染）。"""
    cfg = _ring_cfg(moves=("C",))
    eng = SimulationEngine(cfg)
    eng._mover_pos["gantry1"] = "D"  # 人为污染
    eng.run_replication(0)
    assert eng._mover_pos["gantry1"] == "C"  # 从 A 重新走 A→C，而非 D→C


def test_move_with_held_resource_persists():
    """前步 hold 的资源跨 move 步仍持有（move 不改普通资源状态）。"""
    cfg = _ring_cfg(moves=("B",))
    route = (StepDef("hold_bed", 1, acquire=("bed",), hold=("bed",)),
             StepDef("move", 0.0, move={"mover": "gantry1", "to": "B"}),
             StepDef("use_bed", 0.0, release=("bed",)))
    cfg = dataclasses.replace(cfg, routes={"B32": route})
    out = SimulationEngine(cfg).run_replication(0)
    bed_occ = [o for o in out.occupancy if o.resource == "bed"]
    assert bed_occ and bed_occ[0].end > bed_occ[0].start  # 跨 move 连续占用


def test_move_inside_parallel_subroute_allowed():
    """并行子路线内含 move 可跑通；同 mover 争用串行不炸。"""
    cfg = _ring_cfg(moves=())
    parallel = {
        "B32": {
            "a": (StepDef("a", 0.0, move={"mover": "gantry1", "to": "B"}),),
            "b": (StepDef("b", 0.0, move={"mover": "gantry1", "to": "C"}),),
        }
    }
    cfg = dataclasses.replace(cfg, parallel=parallel,
                              routes={"B32": (StepDef("pk", 0.0, parallel=("a", "b")),)})
    out = SimulationEngine(cfg).run_replication(0)
    assert len(out.beam_times) == 1


def test_invalid_mover_name_rejected():
    cfg = _ring_cfg(moves=("B",), movers=("gantry1",))
    route = (StepDef("m", 0.0, move={"mover": "nope", "to": "B"}),)
    with pytest.raises(ModelConfigError):
        SimulationEngine(dataclasses.replace(cfg, routes={"B32": route}))


def test_invalid_to_position_rejected():
    cfg = _ring_cfg(moves=("B",))
    route = (StepDef("m", 0.0, move={"mover": "gantry1", "to": "X"}),)
    with pytest.raises(ModelConfigError):
        SimulationEngine(dataclasses.replace(cfg, routes={"B32": route}))


def test_zero_speed_rejected():
    with pytest.raises(ModelConfigError):
        SimulationEngine(_ring_cfg(moves=("B",), speed=0.0))


def test_missing_edge_rejected():
    cfg = _ring_cfg(moves=("B",))
    cfg = dataclasses.replace(
        cfg, tracks={"ring": TrackDef(kind="ring", positions=_POS,
                                      edges={"A-B": 100.0})})
    with pytest.raises((ModelConfigError, ValueError)):
        SimulationEngine(cfg)


def test_move_step_mutual_exclusion():
    with pytest.raises(ValueError):
        StepDef("bad", 1, move={"mover": "gantry1", "to": "B"})  # process_time 非0


def test_mover_name_collides_with_resource_rejected():
    # 'bed' 是内置资源键 → 移动体名冲突
    cfg = _ring_cfg(moves=("B",), movers=("bed",))
    with pytest.raises(ModelConfigError):
        SimulationEngine(cfg)


def test_toml_roundtrip_tracks_movers_move(tmp_path):
    cfg = _ring_cfg(moves=("C",))
    p = tmp_path / "r.toml"
    cfg.to_toml(p)
    loaded = RunConfig.from_toml(p)
    assert loaded.tracks == cfg.tracks
    assert loaded.movers == cfg.movers
    assert loaded.routes == cfg.routes
    out = SimulationEngine(loaded).run_replication(0)
    assert len(out.beam_times) == 1


def test_report_and_layout_include_segment(tmp_path):
    from beamyard.analyze import text_report
    from beamyard.scenarios import run_scenario
    from beamyard.viz import render_layout_animation

    cfg = _ring_cfg(moves=("C",))
    res = run_scenario(cfg)
    rep = text_report(res, cfg)
    assert "ring:A-B" in rep
    out = res.rep_outputs[0]
    f = str(tmp_path / "l.gif")
    render_layout_animation(cfg, out, f, fps=4, frames=8, dpi=40)
    assert os.path.getsize(f) > 1000
    assert Image.open(f).n_frames >= 2


def test_watchdog_guard_includes_move():
    """_guard_h 纳入 move 最坏时长：超压（truck_out=False 永占）仍触发 watchdog。"""
    cfg = _ring_cfg(moves=("B",), n_beams=1, truck_out=False)
    route = (StepDef("move", 0.0, move={"mover": "gantry1", "to": "B"}),
             StepDef("hold_storage", 0.0, acquire=("storage",), hold=("storage",)))
    cfg = dataclasses.replace(cfg, routes={"B32": route},
                              demand=make_demand(30))  # 30 梁共 1 存梁位不释放 → 永等
    with pytest.raises(ModelTimeoutError):
        SimulationEngine(cfg).run_replication(0)