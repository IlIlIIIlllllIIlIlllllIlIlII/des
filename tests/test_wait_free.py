"""wait_free 空闲等待原语：等待资源空闲而不占用（不 acquire、不记占用）。"""
import dataclasses

import pytest

from beamyard.config import RunConfig, ScenarioParams, StepDef
from beamyard.data import BeamItem
from beamyard.model import SimulationEngine


def _cfg():
    """A 梁占床 [0,5] 再释放；B 梁 wait_free bed 等到 5h 才 grab。"""
    routes = {
        "A": (StepDef("hold_bed", 5, acquire=("bed",), hold=("bed",)),
              StepDef("rel_bed", 0.0, release=("bed",))),
        "B": (StepDef("wait_free", 0.0, wait_free="bed"),
              StepDef("grab", 0.0, acquire=("bed",), hold=("bed",))),
    }
    return RunConfig(
        scenario=ScenarioParams(replications=1, collect_detail=True, beds=1),
        routes=routes,
        demand=(BeamItem("A-1", "A"), BeamItem("B-1", "B")),
    )


def test_wait_free_proceeds_when_resource_freed():
    cfg = _cfg()
    out = SimulationEngine(cfg).run_replication(0)
    ws = [r for r in out.steps if r.beam_id == "B-1" and r.step == "wait_free"][0]
    assert (ws.start, ws.end) == (0.0, 5.0)  # 等到 A 释放床(5h) 才通过
    # B 的 grab 恰好在 5h（床空才落位）
    b_bed = [o for o in out.occupancy if o.resource == "bed" and o.beam_id == "B-1"]
    assert b_bed and b_bed[0].start == pytest.approx(5.0, abs=1e-6)


def test_wait_free_does_not_occupy_or_record():
    """wait_free 等待期间 B 不占床：床只有 A 的 [0,5]，没有 B 的探针占用。"""
    cfg = _cfg()
    out = SimulationEngine(cfg).run_replication(0)
    a_bed = [o for o in out.occupancy
             if o.resource == "bed" and o.beam_id == "A-1" and o.end != o.start]
    # B 在 5h 之前没有任何床占用（wait_free 是探针、不 acquire；grab 在 5h 才拿）
    b_before5 = [o for o in out.occupancy
                 if o.resource == "bed" and o.beam_id == "B-1" and o.start < 5.0]
    assert len(a_bed) == 1 and a_bed[0].end == pytest.approx(5.0, abs=1e-6)
    assert not b_before5  # 等待期间 B 没有产生任何占用记录


def test_wait_free_keeps_held_resources():
    """wait_free 等待时已持有的资源（如胎架）保持不变（骨架爬胎架等床的语义）。"""
    cfg = _cfg()
    routeB = (
        StepDef("hold_jig", 0.0, acquire=("jig",), hold=("jig",)),
        StepDef("wait_free", 0.0, wait_free="bed"),
        StepDef("drop_jig", 0.0, release=("jig",)),
    )
    cfg = dataclasses.replace(
        cfg, routes={"A": cfg.routes["A"], "B": routeB},
        scenario=cfg.scenario.override(extra_resources={"jig": 1}),
    )
    out = SimulationEngine(cfg).run_replication(0)
    jig = [o for o in out.occupancy if o.resource == "jig" and o.beam_id == "B-1"]
    # jig 从 hold_jig(0) 一直保持到 drop_jig(5h，wait_free 通过后)才释放
    assert len(jig) == 1
    assert jig[0].start == pytest.approx(0.0, abs=1e-6)
    assert jig[0].end == pytest.approx(5.0, abs=1e-6)


def test_wait_free_invalid_fields_rejected():
    with pytest.raises(ValueError):
        StepDef("bad", 1.0, wait_free="bed")  # 带 process_time
    with pytest.raises(ValueError):
        StepDef("bad", 0.0, wait_free="bed", acquire=("bed",))  # 带 acquire
    with pytest.raises(ValueError):
        StepDef("bad", 0.0, wait_free="bed", move={"mover": "g", "to": "x"})  # 与 move 互斥