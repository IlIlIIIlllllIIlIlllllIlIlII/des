"""并行子工序（fork/join）：两路并行绑扎、join 后才占台座。"""
import dataclasses
import os

import pytest
from PIL import Image

from beamyard.config import RunConfig, ScenarioParams, StepDef
from beamyard.data import BeamItem
from beamyard.model import ModelConfigError, ModelTimeoutError, SimulationEngine

from .conftest import make_demand


def _parts(bind_bottom=10.0, bind_top=6.0) -> dict:
    """B32 并行路线：bind_top(6) 与 bind_bottom(10) 并行，join 后 cage_to_bed。"""
    route = {
        "B32": (
            StepDef("rebar_parallel", 0.0, parallel=("bind_top", "bind_bottom")),
            StepDef("cage_to_bed", 1, acquire=("bed",), hold=("bed",)),
            StepDef("formwork", 12, acquire=("form",), hold=("form",)),
            StepDef("pour", 5, acquire=("concrete_placer",)),
            StepDef("cure", 48),
            StepDef("strip", 7, release=("bed", "form")),
            StepDef("tension", 12, acquire=("tension_jack",)),
            StepDef("grout", 9, acquire=("grout_machine",)),
            StepDef("move", 1, acquire=("gantry", "storage"), hold=("storage",)),
            StepDef("load", 1, release=("storage",), acquire=("gantry",),
                    release_at="start"),
        ),
    }
    parallel = {
        "B32": {
            "bind_top": (StepDef("bind_top", bind_top,
                                 acquire=("top_jig", "rebar_crew")),),
            "bind_bottom": (StepDef("bind_bottom", bind_bottom,
                                    acquire=("bottom_jig", "rebar_crew")),),
        }
    }
    return route, parallel


def _cfg(n_beams=1, crew=1, beds=1, truck_out=True, collect_detail=True):
    route, parallel = _parts()
    return RunConfig(
        scenario=ScenarioParams(
            beds=beds, form_sets=2, replications=1, collect_detail=collect_detail,
            completion_event="ship", truck_out=truck_out,
            extra_resources={"rebar_crew": crew, "bottom_jig": 1, "top_jig": 1},
        ),
        routes=route,
        parallel=parallel,
        demand=make_demand(n_beams),
    )


def _step(out, beam, name):
    hits = [r for r in out.steps if r.beam_id == beam and r.step == name]
    assert hits, f"{beam} 没有 {name} 步记录"
    return hits[0]


def test_parallel_join_before_bed_acquire():
    """crew=2：两路真并行，join=max(6,10)=10，台座在 join 后才被占。"""
    out = SimulationEngine(_cfg(crew=2)).run_replication(0)
    ctb = _step(out, "B32-001", "cage_to_bed")
    assert ctb.start == 10.0, f"join 应=10（max(6,10)），实际 cage_to_bed 起点 {ctb.start}"
    bed_occ = [o for o in out.occupancy if o.resource == "bed" and o.beam_id == "B32-001"]
    assert bed_occ and bed_occ[0].start == 10.0, "台座应在两部分都完成(10)后才被占"


def test_parallel_crew_contention_serializes_when_cap1():
    """crew=1：两路在班组上串行（top 先拿班组[0,6]，bottom 等[6,16]），join=16。"""
    out1 = SimulationEngine(_cfg(crew=1)).run_replication(0)
    assert _step(out1, "B32-001", "cage_to_bed").start == 16.0
    out2 = SimulationEngine(_cfg(crew=2)).run_replication(0)
    assert _step(out2, "B32-001", "cage_to_bed").start == 10.0


def test_parallel_two_beams_overlap_and_complete():
    """crew=1、bed=1、两梁：全部完成、无死锁。"""
    out = SimulationEngine(_cfg(n_beams=2, crew=1, beds=1)).run_replication(0)
    assert len(out.beam_times) == 2


def test_parallel_subroute_release_not_held_rejected():
    route, parallel = _parts()
    parallel["B32"]["bind_top"] = (
        StepDef("bind_top", 6, acquire=("top_jig",), release=("bed",)),  # bed 未持有
    )
    cfg = _cfg(); cfg = dataclasses.replace(cfg, parallel=parallel)
    with pytest.raises(ModelConfigError):
        SimulationEngine(cfg)


def test_parallel_subroute_leaks_held_rejected():
    route, parallel = _parts()
    parallel["B32"]["bind_top"] = (StepDef("bind_top", 6,
                                           acquire=("gantry",), hold=("gantry",)),)
    cfg = _cfg(); cfg = dataclasses.replace(cfg, parallel=parallel)
    with pytest.raises(ModelConfigError):
        SimulationEngine(cfg)


def test_parallel_subroute_cyclic_order_rejected():
    route, parallel = _parts()
    # 先 hold gantry(高锁序)，再 acquire bed(低锁序) → 无环检查拦截
    parallel["B32"]["bind_top"] = (
        StepDef("a", 1, acquire=("gantry",), hold=("gantry",)),
        StepDef("b", 1, acquire=("bed",)),
    )
    cfg = _cfg(); cfg = dataclasses.replace(cfg, parallel=parallel)
    with pytest.raises(ModelConfigError):
        SimulationEngine(cfg)


def test_parallel_step_resource_fields_rejected():
    with pytest.raises(ValueError):
        StepDef("bad", 0.0, parallel=("x",), acquire=("bed",))


def test_parallel_unknown_subroute_rejected():
    route, parallel = _parts()
    route["B32"] = tuple(
        StepDef("rebar_parallel", 0.0, parallel=("nope",)) if s.name == "rebar_parallel" else s
        for s in route["B32"])
    cfg = _cfg(); cfg = dataclasses.replace(cfg, routes=route)
    with pytest.raises(ModelConfigError):
        SimulationEngine(cfg)


def test_parallel_nested_subroute_rejected():
    route, parallel = _parts()
    parallel["B32"]["bind_top"] = (StepDef("nested", 0.0, parallel=("bind_bottom",)),)
    cfg = _cfg(); cfg = dataclasses.replace(cfg, parallel=parallel)
    with pytest.raises(ModelConfigError):
        SimulationEngine(cfg)


def test_parallel_main_held_into_parallel_rejected():
    route, parallel = _parts()
    route["B32"] = (StepDef("hold_bed", 1, acquire=("bed",), hold=("bed",)),
                    *route["B32"])
    cfg = _cfg(); cfg = dataclasses.replace(cfg, routes=route)
    with pytest.raises(ModelConfigError):
        SimulationEngine(cfg)


def test_parallel_toml_roundtrip(tmp_path):
    cfg = _cfg(crew=2)
    p = tmp_path / "p.toml"
    cfg.to_toml(p)
    loaded = RunConfig.from_toml(p)
    assert loaded.parallel == cfg.parallel
    assert loaded.routes == cfg.routes
    out = SimulationEngine(loaded).run_replication(0)
    assert len(out.beam_times) == 1


def test_parallel_gantt_and_layout_render(tmp_path):
    from beamyard.analyze import plot_gantt
    from beamyard.viz import render_layout_animation

    out = SimulationEngine(_cfg(crew=2)).run_replication(0)
    g = str(tmp_path / "g.png")
    plot_gantt(out.steps, g, order=["B32-001"])
    assert os.path.getsize(g) > 1000
    f = str(tmp_path / "l.gif")
    render_layout_animation(_cfg(crew=2), out, f, fps=4, frames=8, dpi=40)
    assert os.path.getsize(f) > 1000
    assert Image.open(f).n_frames >= 2


def test_parallel_watchdog_still_fires():
    """_guard_h 并行块修正后，超压配置仍触发 watchdog。"""
    cfg = _cfg(n_beams=30, truck_out=False, beds=1, crew=1)
    with pytest.raises(ModelTimeoutError):
        SimulationEngine(cfg).run_replication(0)