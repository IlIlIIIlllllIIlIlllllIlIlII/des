"""M02：产成口径显式化。

`produces` 标在入存梁/交付那一步；makespan 不再靠 `step.name == "move"`。
老路线没有该字段时继续按步名兜底（兼容）。
"""
from __future__ import annotations

import pytest

from beamyard.config import MoverDef, RunConfig, ScenarioParams, StepDef, TrackDef
from beamyard.data import BeamItem
from beamyard.model import SimulationEngine

_POS = ("cure", "bed1")
_EDGES = {"cure-bed1": 10.0, "bed1-cure": 10.0}


def _cfg(produce_name: str, produces: bool) -> RunConfig:
    route = (
        StepDef("make", 1.0),
        StepDef(produce_name, 0.0,
                move={"mover": "g1", "from": "cure", "to": "bed1"},
                produces=produces),
        StepDef("hold", 5.0),
    )
    return RunConfig(
        scenario=ScenarioParams(replications=1, collect_detail=True,
                                completion_event="storage", storage_capacity=0,
                                gantry_cranes=0),
        routes={"B32": route},
        tracks={"loop": TrackDef(kind="ring", positions=_POS, edges=_EDGES)},
        movers={"g1": MoverDef(track="loop", start="cure", speed=10.0)},
        demand=(BeamItem("B32-001", "B32", release_time=0.0),),
    )


def test_produces_replaces_move_name_for_makespan():
    """改名 to_storage + produces=true，产成时刻与叫 move 的旧路线一致。"""
    legacy = SimulationEngine(_cfg("move", False)).run_replication(0)
    explicit = SimulationEngine(_cfg("to_storage", True)).run_replication(0)
    assert explicit.beam_times == legacy.beam_times
    assert explicit.makespan_h == legacy.makespan_h


def test_produces_roundtrip_toml(tmp_path):
    cfg = _cfg("to_storage", True)
    cfg.to_toml_split(tmp_path)
    text = (tmp_path / "process.toml").read_text(encoding="utf-8")
    assert "produces = true" in text
    back = RunConfig.from_toml_split(tmp_path / "scenario.toml",
                                     tmp_path / "process.toml",
                                     tmp_path / "demand.toml")
    step = {s.name: s for s in back.routes["B32"]}["to_storage"]
    assert step.produces is True
    out = SimulationEngine(back).run_replication(0)
    assert out.beam_times == SimulationEngine(cfg).run_replication(0).beam_times


def test_produces_rejected_on_parallel_and_wait_free():
    with pytest.raises(ValueError, match="produces"):
        StepDef("fork", 0.0, parallel=("a", "b"), produces=True)
    with pytest.raises(ValueError, match="produces"):
        StepDef("wait", 0.0, wait_free="bed", produces=True)
