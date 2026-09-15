"""move 取件点（from）：空驶自动按实际位置计算，多梁并发无需写死调度。"""
import dataclasses
import os

import pytest
from PIL import Image

from beamyard.config import RunConfig, ScenarioParams, StepDef, TrackDef, MoverDef
from beamyard.model import ModelConfigError, SimulationEngine

from .conftest import make_demand
from .test_mover import _EDGES, _POS, _ring_cfg


def _pickup_cfg(move_from="C", start="A", n_beams=1, **kw):
    """单/多梁带取件点的 move 配置（方形环 A-B-C-D，边长 100m，1m/s）。"""
    cfg = _ring_cfg(moves=("B",))
    route = (StepDef("move", 0.0, move={"mover": "gantry1", "to": "B", "from": move_from}),)
    return dataclasses.replace(cfg, routes={"B32": route}, demand=make_demand(n_beams))


def _steps(out):
    """(步名, 起, 止, 是否空驶腿)。

    步名从 trace v3 起是**裸步名**（`@空驶` 后缀退场）——"空不空"看第 4 位。
    """
    return [(r.step, r.start, r.end, r.dh) for r in out.steps]


def test_empty_leg_then_loaded_timing():
    """from='C', start A：空驶 A→C（200m），载运 C→B 顺时针 C→D→A→B（300m）。"""
    out = SimulationEngine(_pickup_cfg()).run_replication(0)
    steps = _steps(out)
    assert steps[0][0] == "move" and steps[0][3], "第一腿应是空驶（车先开去取件点）"
    assert steps[1][0] == "move" and not steps[1][3], "第二腿应是载运"
    assert abs((steps[0][2] - steps[0][1]) - 200.0 / 3600.0) < 1e-12
    assert abs((steps[1][2] - steps[1][1]) - 300.0 / 3600.0) < 1e-12


def test_already_at_pickup_no_empty_leg():
    """start == from：无空驶腿，只有单条 move 记录。"""
    cfg = _pickup_cfg(move_from="A", start="A")
    out = SimulationEngine(cfg).run_replication(0)
    assert [(s[0]) for s in _steps(out)] == ["move"]


def test_no_from_backward_compat():
    """无 from：单条 move（当前位置→to），与旧语义等价（回归锚）。"""
    out = SimulationEngine(_ring_cfg(moves=("B",))).run_replication(0)
    steps = _steps(out)
    assert [s[0] for s in steps] == ["move"]
    assert abs((steps[0][2] - steps[0][1]) - 100.0 / 3600.0) < 1e-12


def test_two_beams_auto_reposition():
    """梁1 move 到 B（无 from）→ 梁2 带 from='A'：空驶起点=梁1 落点时刻。

    梁1: A→B（100/3600h）。梁2 想从 A 取件，但龙门吊在 B：
        空驶 B→C→D→A（300/3600h），再 A→B。空驶开始不早于梁1 结束。
    """
    cfg = _pickup_cfg(move_from="A", n_beams=2)
    out = SimulationEngine(cfg).run_replication(0)
    # 梁2 的空驶腿：`dh` 标记（不是名字后缀）
    l2_empty = next(r for r in out.steps if r.beam_id == "B32-002" and r.dh)
    l1 = [r for r in out.steps if r.beam_id == "B32-001"]
    assert l2_empty.step == "move"
    assert l2_empty.start >= l1[0].end - 1e-9  # 龙门吊被梁1 占用完才空驶


def test_mover_stats_counts_legs_meters():
    """from='C', start A：空驶 200m + 载运 300m = 500m，2 趟；时长 round 3 位。"""
    out = SimulationEngine(_pickup_cfg()).run_replication(0)
    assert out.mover_stats["gantry1"] == (2, 500.0, round(500.0 / 3600.0, 3))


def test_from_not_on_track_rejected():
    cfg = _pickup_cfg(move_from="X")
    with pytest.raises(ModelConfigError):
        SimulationEngine(cfg)


def test_move_key_validation():
    with pytest.raises(ValueError):
        StepDef("m", 0, move={"mover": "gantry1", "to": "", "from": "A"})  # 空 to
    with pytest.raises(ValueError):
        StepDef("m", 0, move={"mover": "gantry1", "to": "A", "from": ""})  # 空 from
    with pytest.raises(ValueError):
        StepDef("m", 0, move={"mover": "gantry1", "to": "A", "junk": 1})  # 未知键
    # 旧式 {"mover","to"} 合法
    StepDef("m", 0, move={"mover": "gantry1", "to": "A"})


def test_toml_roundtrip_with_from(tmp_path):
    cfg = _pickup_cfg()
    p = tmp_path / "p.toml"
    cfg.to_toml(p)
    loaded = RunConfig.from_toml(p)
    assert loaded.routes == cfg.routes  # 含 from，dict 相等
    out = SimulationEngine(loaded).run_replication(0)
    assert len(out.beam_times) == 1


def test_empty_leg_segments_recorded():
    """二空驶 A→C 记录段占用 {A-B,B-C,C-D,D-A} 中走过边。"""
    out = SimulationEngine(_pickup_cfg()).run_replication(0)
    segs = {o.resource for o in out.occupancy if o.resource.startswith("ring:")}
    assert segs == {"ring:A-B", "ring:B-C", "ring:C-D", "ring:D-A"}


def test_gantt_has_empty_leg_step(tmp_path):
    from beamyard.analyze import plot_gantt

    out = SimulationEngine(_pickup_cfg()).run_replication(0)
    assert any(r.dh for r in out.steps)
    p = str(tmp_path / "g.png")
    plot_gantt(out.steps, p, order=["B32-001"])
    assert os.path.getsize(p) > 1000


def test_guard_h_doubles_with_from():
    base = SimulationEngine(_ring_cfg(moves=("B",)))
    with_from = SimulationEngine(_pickup_cfg())
    ring_h = base._track_worst_move("gantry1")  # 400m / 1m/s = 400/3600h
    extra = with_from._guard_h() - base._guard_h()  # guard = worst*5+5000
    assert extra == pytest.approx(5 * ring_h, rel=1e-9)  # 多 1 环（空驶）×5


def test_mover_stats_reset_per_replication():
    eng = SimulationEngine(_pickup_cfg())
    eng._mover_stats = {"gantry1": [99, 999.0, 99.0]}  # 污染
    eng.run_replication(0)
    assert eng._mover_stats["gantry1"][0] == 2  # 每复现重置


def test_from_move_watchdog_still_fires():
    """重空驶 + 永占存梁（truck_out=False）仍触发 watchdog。"""
    cfg = _pickup_cfg(n_beams=30)
    route = (StepDef("move", 0.0, move={"mover": "gantry1", "to": "B", "from": "C"}),
             StepDef("hold_storage", 0.0, acquire=("storage",), hold=("storage",)))
    cfg = dataclasses.replace(cfg, routes={"B32": route},
                              scenario=cfg.scenario.override(truck_out=False))
    with pytest.raises(Exception):  # ModelTimeoutError（含 from 时 guard×2 仍应触发）
        SimulationEngine(cfg).run_replication(0)


def test_layout_animation_with_pickup(tmp_path):
    from beamyard.viz import render_layout_animation

    cfg = _pickup_cfg()
    out = SimulationEngine(cfg).run_replication(0)
    p = str(tmp_path / "l.gif")
    render_layout_animation(cfg, out, p, fps=4, frames=8, dpi=40)
    assert os.path.getsize(p) > 1000
    assert Image.open(p).n_frames >= 2