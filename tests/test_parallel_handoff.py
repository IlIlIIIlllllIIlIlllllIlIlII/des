"""并行分支的资源交接（hand_off）。

骨架还在胎架上时，胎架不能被下一片梁拿走；班组在绑扎步末释放，
下一片梁在等胎架期间也不该占着班组。
"""
from __future__ import annotations

import pytest

from beamyard.config import RunConfig, ScenarioParams, StepDef
from beamyard.data import BeamItem
from beamyard.model import ModelConfigError, SimulationEngine


def _cfg(hand_off: tuple[str, ...] = ("top_jig", "bottom_jig")) -> RunConfig:
    top = StepDef("bind_top", 5.0, acquire=("top_jig", "crew"),
                  hold=("top_jig",))
    bottom = StepDef("bind_bottom", 5.0, acquire=("bottom_jig", "crew"),
                     hold=("bottom_jig",))
    route = (
        StepDef("fork", 0.0, parallel=("top", "bottom"), hand_off=hand_off),
        StepDef("wait_form", 0.0),
        StepDef("release_jigs", 0.0, release=("top_jig", "bottom_jig")),
        StepDef("done", 1.0),
    )
    return RunConfig(
        scenario=ScenarioParams(
            replications=1, collect_detail=True, completion_event="storage",
            storage_capacity=0, gantry_cranes=0,
            extra_resources={"top_jig": 1, "bottom_jig": 1, "crew": 2}),
        routes={"B32": route},
        parallel={"B32": {"top": (top,), "bottom": (bottom,)}},
        demand=(BeamItem("B32-001", "B32", release_time=0.0),
                BeamItem("B32-002", "B32", release_time=0.0)),
    )


def _ivs(out, res: str, beam: str) -> list[tuple[float, float]]:
    return sorted((r.start, r.end) for r in out.occupancy
                  if r.resource == res and r.beam_id == beam)


def test_jig_held_until_output_leaves_and_crew_released_early():
    out = SimulationEngine(_cfg()).run_replication(0)
    # 第一片梁：胎架占 0..5（release_jigs 才放），班组也 0..5。
    assert _ivs(out, "top_jig", "B32-001") == [(0.0, 5.0)]
    assert _ivs(out, "bottom_jig", "B32-001") == [(0.0, 5.0)]
    # 第二片梁：胎架在 5 之后才拿到；等胎架期间没有占班组。
    got = _ivs(out, "top_jig", "B32-002")
    assert got and got[0][0] >= 5.0 - 1e-9, f"第二片梁提前拿了胎架：{got}"
    crew2 = _ivs(out, "crew", "B32-002")
    assert all(a >= 5.0 - 1e-9 for a, _b in crew2), (
        f"第二片梁在等胎架时占了班组：{crew2}")


def test_hand_off_must_match_branch_holds():
    cfg = _cfg(hand_off=("top_jig",))     # 少了 bottom_jig
    with pytest.raises(ModelConfigError, match="hand_off"):
        SimulationEngine(cfg)


def test_hand_off_roundtrip_toml(tmp_path):
    cfg = _cfg()
    cfg.to_toml_split(tmp_path)
    text = (tmp_path / "process.toml").read_text(encoding="utf-8")
    assert "hand_off = ['top_jig', 'bottom_jig']" in text
    back = RunConfig.from_toml_split(tmp_path / "scenario.toml",
                                     tmp_path / "process.toml",
                                     tmp_path / "demand.toml")
    step = {s.name: s for s in back.routes["B32"]}["fork"]
    assert step.hand_off == ("top_jig", "bottom_jig")
    assert SimulationEngine(back).run_replication(0).beam_times == \
        SimulationEngine(cfg).run_replication(0).beam_times
