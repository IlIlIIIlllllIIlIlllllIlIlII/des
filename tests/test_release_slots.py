"""release_slots：台座离开一个工位时，只放**那个**工位。

现场问题（xx 2026-12-09 t=183）：003 拆模后要从 form4 去 cure4，但 cure4 还被
002 占着；旧配置在 pallet_to_cure 之前就 `release_slot`（= 放全部目标位），
form4 提前变空，004 立刻把台座和骨架压到 form4，回放里两片梁叠在一起。

这里用一条最小轨道把同一类顺序摆出来：
  · 台座先占 a、再占 b；离开 a 后只放 a，b 要继续占着；
  · 第二片梁可以马上进 a，但必须等第一片梁真的放掉 b 才能进 b。
"""
from __future__ import annotations

from beamyard.config import MoverDef, RunConfig, ScenarioParams, StepDef, TrackDef
from beamyard.data import BeamItem
from beamyard.model import SimulationEngine


def _cfg() -> RunConfig:
    route = (
        StepDef("to_a", 0.0,
                move={"mover": "pallet_pool", "to": ["a"], "bind": True,
                      "occupy": True}),
        StepDef("to_b", 0.0,
                move={"mover": "pallet_pool", "to": ["b"], "occupy": True}),
        # 台座已经开到 b：只腾出 a，不能把刚占上的 b 一起放掉。
        StepDef("release_a", 0.0, release_slots=("a",)),
        StepDef("hold_b", 5.0),
        StepDef("release_b", 0.0, release_slots=("b",)),
    )
    return RunConfig(
        scenario=ScenarioParams(
            replications=1, collect_detail=True, completion_event="storage",
            storage_capacity=0, gantry_cranes=0,
            extra_resources={"a": 1, "b": 1}),
        routes={"B32": route},
        tracks={"t": TrackDef(kind="path", positions=("start", "a", "b"),
                              edges={"start-a": 1.0, "a-b": 1.0})},
        movers={
            "p1": MoverDef(track="t", start="start", speed=1.0),
            "p2": MoverDef(track="t", start="start", speed=1.0),
        },
        mover_pools={"pallet_pool": ("p1", "p2")},
        demand=(BeamItem("B32-001", "B32", release_time=0.0),
                BeamItem("B32-002", "B32", release_time=0.0)),
    )


def _end(out, res: str, beam: str) -> float:
    ends = [r.end for r in out.occupancy
            if r.resource == res and r.beam_id == beam]
    assert ends, f"{beam} 没有 {res} 的占用记录"
    return max(ends)


def _start(out, res: str, beam: str) -> float:
    starts = [r.start for r in out.occupancy
              if r.resource == res and r.beam_id == beam]
    assert starts, f"{beam} 没有 {res} 的占用记录"
    return min(starts)


def test_release_slots_only_releases_named_slot():
    out = SimulationEngine(_cfg()).run_replication(0)
    # 第一片梁 5h 后才放 b（hold_b 结束）；1m 走行按 1m/s 约 0.00028h。
    assert 5.0 <= _end(out, "b", "B32-001") < 5.01
    # 第二片梁能马上进 a（说明 a 在离开时真的放了）；它会一直停在 a 等 b。
    assert _start(out, "a", "B32-002") < 1.0
    # 但 b 必须等第一片梁放掉，不能被 release_a 提前放走。
    assert _start(out, "b", "B32-002") >= 5.0 - 1e-9


def test_release_slots_toml_roundtrip(tmp_path):
    cfg = _cfg()
    cfg.to_toml_split(tmp_path)
    text = (tmp_path / "process.toml").read_text(encoding="utf-8")
    assert "release_slots = ['a']" in text
    assert "release_slots = ['b']" in text
    back = RunConfig.from_toml_split(tmp_path / "scenario.toml",
                                     tmp_path / "process.toml",
                                     tmp_path / "demand.toml")
    steps = {s.name: s for s in back.routes["B32"]}
    assert steps["release_a"].release_slots == ("a",)
    assert steps["release_b"].release_slots == ("b",)
    assert SimulationEngine(back).run_replication(0).beam_times == \
        SimulationEngine(cfg).run_replication(0).beam_times
