"""move.to 为节点组 + occupy：在候选位里挑一个当前空闲的，到站占用同名资源（存梁位）。

修复的现场问题：卸梁目标写死第一个存梁台座 → 台座比线多时多余的位置永远空着，
同一个位还会被反复使用。
"""
from __future__ import annotations

import pytest

from beamyard.config import RunConfig, ScenarioParams, StepDef, TrackDef, MoverDef
from beamyard.data import BeamItem
from beamyard.model import ModelConfigError, SimulationEngine
from beamyard.trace import build_trace

# 龙门吊环：cure → bed1 → bed2 → bed3 → cure
_POS = ("cure", "bed1", "bed2", "bed3")
_EDGES = {"cure-bed1": 10.0, "bed1-bed2": 10.0, "bed2-bed3": 10.0, "bed3-cure": 10.0}
_BEDS = ("bed1", "bed2", "bed3")


def _slot_cfg(n_beams: int = 3, beds: tuple = _BEDS, caps: dict | None = None,
              to=None, occupy: bool = True, hold_h: float = 5.0) -> RunConfig:
    extra = caps if caps is not None else {b: 1 for b in beds}
    mv = {"mover": "g1", "from": "cure", "to": to if to is not None else list(beds)}
    if occupy:
        mv["occupy"] = True
    route = (
        StepDef("make", 1.0),
        StepDef("to_bed", 0.0, move=dict(mv)),
        StepDef("hold", hold_h),
        StepDef("leave", 0.0, release_bound=True),
    )
    return RunConfig(
        scenario=ScenarioParams(replications=1, collect_detail=True,
                                completion_event="storage", storage_capacity=0,
                                gantry_cranes=0, extra_resources=extra),
        routes={"B32": route},
        tracks={"loop": TrackDef(kind="ring", positions=_POS, edges=_EDGES)},
        movers={"g1": MoverDef(track="loop", start="cure", speed=10.0)},
        demand=tuple(BeamItem(f"B32-{i + 1:03d}", "B32", release_time=0.0)
                     for i in range(n_beams)),
    )


def _bed_records(out, bed: str) -> list:
    return sorted([r for r in out.occupancy if r.resource == bed], key=lambda r: r.start)


def _bed_of(out, beam: str) -> str:
    for r in out.occupancy:
        if r.beam_id == beam and r.resource in _BEDS:
            return r.resource
    return ""


def test_picks_first_free_slot_in_order():
    """3 个空位 + 3 条梁：按候选顺序各占一个，不会全挤第一个。"""
    out = SimulationEngine(_slot_cfg(n_beams=3)).run_replication(0)
    got = [_bed_of(out, f"B32-{i:03d}") for i in (1, 2, 3)]
    assert got == ["bed1", "bed2", "bed3"], f"实际 {got}"


def test_all_busy_waits_for_a_free_slot():
    """4 条梁 + 3 个位：第 4 条要等有位空出来才能卸。"""
    out = SimulationEngine(_slot_cfg(n_beams=4)).run_replication(0)
    occupied = [b for b in _BEDS if _bed_records(out, b)]
    assert occupied == list(_BEDS), f"3 个位都该被用到，实际 {occupied}"
    # 第 4 条梁的占用起点必须晚于最早的释放点（说明它排过队）
    earliest_end = min(_bed_records(out, b)[0].end for b in _BEDS)
    late = [r for b in _BEDS for r in _bed_records(out, b) if r.beam_id == "B32-004"]
    assert late, "第 4 条梁应最终占到一个位"
    assert late[0].start >= earliest_end - 1e-9, (
        f"第 4 条梁应在别人腾出来后进场：start={late[0].start} earliest_end={earliest_end}")


def test_occupy_and_release_bound():
    """occupy 的资源在 release_bound 处释放：占用区间长度 ≈ hold 时长。"""
    out = SimulationEngine(_slot_cfg(n_beams=1, hold_h=5.0)).run_replication(0)
    rs = _bed_records(out, "bed1")
    assert len(rs) == 1, f"应占一段，实际 {len(rs)}"
    assert 4.9 <= rs[0].end - rs[0].start <= 5.2, f"区间应≈5h，实际 {rs[0].end - rs[0].start}"


def test_release_bound_does_not_release_slot():
    """两个释放时机互不干扰：release_bound 只放台座，release_slot 才腾存梁位。"""
    route = (
        StepDef("make", 1.0),
        StepDef("to_bed", 0.0, move={"mover": "g1", "from": "cure",
                                     "to": ["bed1"], "occupy": True}),
        StepDef("unload", 0.0, release_bound=True),   # 放台座（本例没绑台座 → 空操作）
        StepDef("hold", 5.0),
        StepDef("leave", 0.0, release_slot=True),     # 才腾存梁位
    )
    cfg = RunConfig(
        scenario=ScenarioParams(replications=1, collect_detail=True,
                                completion_event="storage", storage_capacity=0,
                                gantry_cranes=0, extra_resources={"bed1": 1}),
        routes={"B32": route},
        tracks={"loop": TrackDef(kind="ring", positions=_POS, edges=_EDGES)},
        movers={"g1": MoverDef(track="loop", start="cure", speed=10.0)},
        demand=(BeamItem("B32-001", "B32", release_time=0.0),),
    )
    out = SimulationEngine(cfg).run_replication(0)
    rs = _bed_records(out, "bed1")
    assert len(rs) == 1
    assert 4.9 <= rs[0].end - rs[0].start <= 5.2, (
        f"存梁位应一直占到 leave 步，实际 {rs[0].end - rs[0].start}h")


def test_single_node_still_works():
    """to 是单点名（不开 occupy）：保持旧语义，不占用任何资源。"""
    cfg = _slot_cfg(n_beams=1, to="bed2", occupy=False)
    out = SimulationEngine(cfg).run_replication(0)
    assert len(out.beam_times) == 1
    assert not any(r.resource in _BEDS for r in out.occupancy)


def test_missing_resource_reported():
    """候选位没有同名资源 → 报清晰错误（提示注册成独立资源）。"""
    cfg = _slot_cfg(n_beams=1, caps={"bed1": 1})   # 缺 bed2/bed3
    with pytest.raises(ModelConfigError, match="要求每个候选位都有同名资源"):
        SimulationEngine(cfg)


def test_cap_not_one_reported():
    """候选位的同名资源不是 cap-1 → 报错（位置概念要求一位一梁）。"""
    cfg = _slot_cfg(n_beams=1, caps={"bed1": 1, "bed2": 2, "bed3": 1})
    with pytest.raises(ModelConfigError, match="要求每个候选位是 cap-1 资源"):
        SimulationEngine(cfg)


def test_occupy_requires_list_to():
    """occupy 只用于 to 为数组的情形。"""
    with pytest.raises(ValueError, match="occupy 只用于 to 为数组"):
        StepDef("x", 0.0, move={"mover": "g1", "to": "bed1", "occupy": True})


def test_to_list_rejects_duplicates():
    with pytest.raises(ValueError, match="不能有重复位置"):
        StepDef("x", 0.0, move={"mover": "g1", "to": ["bed1", "bed1"]})


def test_slot_group_roundtrip_toml(tmp_path):
    """数组 to + occupy 必须能写进 TOML 再读回来。"""
    cfg = _slot_cfg(n_beams=1)
    cfg.to_toml_split(tmp_path)
    text = (tmp_path / "process.toml").read_text(encoding="utf-8")
    assert "to = ['bed1', 'bed2', 'bed3']" in text
    assert "occupy = true" in text
    cfg2 = RunConfig.from_toml_split(tmp_path / "scenario.toml",
                                     tmp_path / "process.toml",
                                     tmp_path / "demand.toml")
    mv = {s.name: s for s in cfg2.routes["B32"]}["to_bed"].move
    assert mv["to"] == ["bed1", "bed2", "bed3"]
    assert mv["occupy"] is True
    # 回读后还能跑
    out = SimulationEngine(cfg2).run_replication(0)
    assert len(out.beam_times) == 1


def test_multi_candidate_cancels_unchosen_waits():
    """候选位组：只服务一个，其余必须发 `wait_cancelled`，不能一直挂着。

    现场问题：同一片梁同时排 cure4/cure5，引擎选 cure5 后撤销 cure4，
    但 trace 里 cure4 只有 wait_queued、没有结束事件 —— 回放会一直显示它在等棚。
    """
    cfg = _slot_cfg(n_beams=1)
    out = SimulationEngine(cfg).run_replication(0)
    # 只看候选位本身；同一步里还有轨道段的等待（loop:cure-bed1…），不在此列。
    waits = [w for w in out.waits
             if w.beam_id == "B32-001" and w.step == "to_bed" and w.resource in _BEDS]
    assert len(waits) == len(_BEDS), f"三个候选都该排过队，实际 {len(waits)}"
    served = [w for w in waits if w.t_acquire is not None]
    canceled = [w for w in waits if w.t_cancel is not None]
    assert len(served) == 1, f"只该有一个候选被服务，实际 {len(served)}"
    assert len(canceled) == len(_BEDS) - 1, \
        f"其余候选都该被撤销，实际 {len(canceled)}"
    assert {w.resource for w in canceled} == set(_BEDS) - {served[0].resource}
    # 每一条排过队的记录都必须收口（要么 served，要么 cancelled）——
    # 留一条开着，回放就会把"撤销"当成"还在等"。
    assert all(w.t_acquire is not None or w.t_cancel is not None for w in waits)

    events = build_trace(cfg, out)["events"]
    cancelled_ev = [e for e in events if e["type"] == "wait_cancelled"]
    assert len(cancelled_ev) == len(_BEDS) - 1
    assert {e["resource"] for e in cancelled_ev} == {w.resource for w in canceled}
    assert all(e.get("step") == "to_bed" for e in cancelled_ev)
