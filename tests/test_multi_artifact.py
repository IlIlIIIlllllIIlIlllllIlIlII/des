"""阶段 C1：多产出物（底板骨架 / 顶板骨架各自一个 Load）。

验收：
  · 两个骨架在各自胎架上创建、各自移动；
  · 按输入顺序吊到模板位，每吊走一个就释放它的胎架；
  · assemble 把骨架并入主梁，骨架 Load 被消耗；
  · trace v7 带 load_created/load_consumed 与 artifacts 元数据。
"""
from __future__ import annotations

from pathlib import Path

from beamyard.config import MoverDef, RunConfig, ScenarioParams, StepDef, TrackDef
from beamyard.data import BeamItem
from beamyard.model import SimulationEngine
from beamyard.trace import build_trace

_POS = ("jig_t", "jig_b", "form")
_EDGES = {f"{_POS[i]}-{_POS[i + 1]}": 10.0 for i in range(len(_POS) - 1)}


def _cfg() -> RunConfig:
    top = StepDef("bind_top", 2.0, acquire=("top_jig", "crew"),
                  hold=("top_jig",), at="jig_t",
                  load="flow_top/art_top", produces_loads=("flow_top/art_top",))
    bottom = StepDef("bind_bottom", 2.0, acquire=("bottom_jig", "crew"),
                     hold=("bottom_jig",), at="jig_b",
                     load="flow_top/art_bottom",
                     produces_loads=("flow_top/art_bottom",))
    route = (
        StepDef("fork", 0.0, parallel=("top", "bottom"),
                hand_off=("top_jig", "bottom_jig")),
        StepDef("hoist_bottom", 0.0,
                move={"mover": "g1", "from_bound": True, "to": "form"},
                load="flow_top/art_bottom"),
        StepDef("release_bottom", 0.0, release=("bottom_jig",)),
        StepDef("hoist_top", 0.0,
                move={"mover": "g1", "from_bound": True, "to": "form"},
                load="flow_top/art_top"),
        StepDef("release_top", 0.0, release=("top_jig",)),
        StepDef("assemble", 0.0, at="form",
                consumes_loads=("flow_top/art_bottom", "flow_top/art_top")),
        StepDef("done", 1.0),
    )
    return RunConfig(
        scenario=ScenarioParams(
            replications=1, collect_detail=True, completion_event="storage",
            storage_capacity=0, gantry_cranes=0,
            extra_resources={"top_jig": 1, "bottom_jig": 1, "crew": 2}),
        routes={"B32": route},
        parallel={"B32": {"top": (top,), "bottom": (bottom,)}},
        tracks={"g": TrackDef(kind="path", positions=_POS, edges=_EDGES)},
        movers={"g1": MoverDef(track="g", start="form", speed=10.0)},
        artifacts={
            "flow_top/art_top": {"label": "顶板骨架", "kind": "product"},
            "flow_top/art_bottom": {"label": "底板骨架", "kind": "product"},
        },
        demand=(BeamItem("B32-001", "B32", release_time=0.0),),
    )


def test_multi_artifact_create_move_consume():
    out = SimulationEngine(_cfg()).run_replication(0)
    lid_t = "B32-001:flow_top/art_top"
    lid_b = "B32-001:flow_top/art_bottom"
    ev = [e for e in out.loads if e.load_id in (lid_t, lid_b)]
    acts = {(e.load_id, e.action) for e in ev}
    assert (lid_t, "created") in acts and (lid_b, "created") in acts
    assert (lid_t, "consumed") in acts and (lid_b, "consumed") in acts
    # 骨架先上龙门吊、再落到模板位。
    assert any(e.load_id == lid_t and e.action == "attach" for e in ev)
    assert any(e.load_id == lid_t and e.action == "detach" and e.node == "form"
               for e in ev)
    assert any(e.load_id == lid_b and e.action == "detach" and e.node == "form"
               for e in ev)


def test_trace_v7_artifacts_and_events():
    cfg = _cfg()
    tr = build_trace(cfg, SimulationEngine(cfg).run_replication(0))
    assert tr["meta"]["version"] == 7
    assert tr["meta"]["artifacts"]["flow_top/art_top"]["label"] == "顶板骨架"
    types = {e["type"] for e in tr["events"]}
    assert "load_created" in types and "load_consumed" in types


def test_artifacts_toml_roundtrip(tmp_path):
    cfg = _cfg()
    cfg.to_toml_split(tmp_path)
    text = (tmp_path / "process.toml").read_text(encoding="utf-8")
    assert "[artifacts.'flow_top/art_top']" in text
    back = RunConfig.from_toml_split(tmp_path / "scenario.toml",
                                     tmp_path / "process.toml",
                                     tmp_path / "demand.toml")
    assert back.artifacts["flow_top/art_top"]["label"] == "顶板骨架"
    step = {s.name: s for s in back.routes["B32"]}["assemble"]
    assert step.consumes_loads == ("flow_top/art_bottom", "flow_top/art_top")
    out = SimulationEngine(back).run_replication(0)
    assert out.beam_times == SimulationEngine(cfg).run_replication(0).beam_times
