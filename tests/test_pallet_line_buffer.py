"""线上为主 + 返回轨缓冲（`pallet_return_mode = "line_buffer"`）。

这一层只测**引擎**：

  · 初始按布局 pallet 站摆放：起始位 `start_idle`、其余 `ahead`；
  · 新梁只认「起始位 → 同区缓冲 FIFO → 等」，不拿前方台座；
  · 台座只能单向向前：到末端进缓冲，缓冲满就在末端等，不倒退；
  · 缓冲容量只约束**缓冲中的**台座，不再要求容纳全部车队。

旧的 `gantry_parking` 语义由 `tests/test_pallet_return.py` 继续兜底；
这里另加一条"同配置下新模式不改变旧模式结果"的对照。
"""
from __future__ import annotations

import dataclasses

import pytest
import simpy

from beamyard.config import (LineDef, MoverDef, RunConfig, ScenarioParams,
                             StepDef, TrackDef)
from beamyard.data import BeamItem
from beamyard.model import ModelConfigError, SimulationEngine


def _ring(positions: tuple[str, ...]) -> dict[str, float]:
    edges: dict[str, float] = {}
    for i, a in enumerate(positions):
        b = positions[(i + 1) % len(positions)]
        edges[f"{a}-{b}"] = 1.0
    return edges


def _line_cfg(
    n_pallets: int = 4,
    buffer_m: float = 10.0,
    lengths: list[float] | None = None,
    n_beams: int = 1,
    work: float = 3.0,
    mode: str = "line_buffer",
    form_first: bool = False,
    extra_resources: dict | None = None,
):
    """一条线：环上 p0..pN 是 pallet 站，form 是模板站。

    默认环序 p0, form, p1..pN；`form_first=True` 时 form 打头，模拟 xx 的 L02
    （环首是模板站，起始位仍应是第一个 pallet 站 p0）。
    """
    lengths = lengths or [2.0] * n_pallets
    tail = [f"p{i}" for i in range(1, n_pallets)]
    positions = (("form", "p0", *tail) if form_first
                 else ("p0", "form", *tail))
    movers = {
        p: MoverDef(track="ring", start=p, speed=1.0, length_m=float(lengths[i]))
        for i, p in enumerate([f"p{i}" for i in range(n_pallets)])
    }
    route = (
        StepDef("pallet_to_form", 0.0,
                move={"mover": "pallet_L1", "to": ["form"], "bind": True,
                      "empty_by_gantry": True}),
        StepDef("work", work),
        StepDef("store", 0.0, release_bound=True),
    )
    sc = ScenarioParams(
        replications=1, collect_detail=True, completion_event="storage",
        pallet_return_mode=mode,
        extra_resources=(extra_resources if extra_resources is not None
                         else {"parking_Z": buffer_m}),
        resource_labels={"parking_Z": "Z 返回缓冲"},
    )
    demand = tuple(BeamItem(f"B{i + 1:03d}", "B32") for i in range(n_beams))
    return RunConfig(
        scenario=sc,
        routes={"B32": route},
        tracks={"ring": TrackDef(kind="ring", positions=positions,
                                 edges=_ring(positions))},
        movers=movers,
        mover_pools={"pallet_L1": tuple(movers)},
        lines={"L1": LineDef(line_id="L1", zone="Z", pallet_pool="pallet_L1",
                             stations=positions)},
        beam_types={},
        demand=demand,
    )


# ---------------------------------------------------------------------------
# 初始化 / 起始位口径
# ---------------------------------------------------------------------------

def test_initial_plan_is_one_start_and_rest_ahead():
    eng = SimulationEngine(_line_cfg(n_pallets=4, buffer_m=10))
    assert eng._line_buffer_mode
    assert eng._line_start_node["L1"] == "p0"
    assert eng._line_end_node["L1"] == "p3"
    assert eng._line_slots["L1"] == ["p0", "p1", "p2", "p3"]
    assert eng._start_pallet_plan["L1"] == "p0"
    assert eng._pallet_initial_state == {
        "p0": "start_idle", "p1": "ahead", "p2": "ahead", "p3": "ahead"}


def test_start_is_first_pallet_station_not_ring_head():
    """环首是模板站（xx L02 的形状）时，起始位仍取第一个 pallet 站。"""
    eng = SimulationEngine(_line_cfg(n_pallets=4, buffer_m=10, form_first=True))
    assert eng._line_start_node["L1"] == "p0"
    assert eng._start_pallet_plan["L1"] == "p0"


# ---------------------------------------------------------------------------
# 单梁跑完 / 末端回收
# ---------------------------------------------------------------------------

def test_single_beam_completes_and_returns_to_buffer():
    eng = SimulationEngine(_line_cfg(n_pallets=4, buffer_m=10, n_beams=1))
    out = eng.run_replication(0)
    assert out.makespan_h == pytest.approx(3.0)
    # 卸梁后向前到末端，再进返回缓冲；位置要真的到末端，不能原地"消失"。
    assert eng._pallet_state["p0"] == "buffered"
    assert eng._mover_pos["p0"] == "p3"


# ---------------------------------------------------------------------------
# 起始位优先、缓冲 FIFO
# ---------------------------------------------------------------------------

def test_start_pallet_is_used_first_then_buffer():
    eng = SimulationEngine(_line_cfg(n_pallets=4, buffer_m=10, n_beams=2))
    out = eng.run_replication(0)
    assert out.makespan_h == pytest.approx(3.0)   # 两台都能在 t=0 开工
    # 移动体占用记录 = 本片梁长期绑定的那台台座（bind 的移动体直到 release_bound）。
    used = {o.beam_id: o.resource for o in out.occupancy
            if o.resource in ("p0", "p1", "p2", "p3")}
    assert used["B001"] == "p0"                   # 第一片用起始位
    assert used["B002"] in ("p1", "p2", "p3")     # 第二片来自返回缓冲
    assert len(set(used.values())) == 2           # 不能重复领同一台


def test_claim_waits_instead_of_taking_an_ahead_pallet():
    """起始位空、缓冲也空时只能等；`ahead` 台座不许被直接领走。"""
    eng = SimulationEngine(_line_cfg(n_pallets=3, buffer_m=2, n_beams=0))
    env = simpy.Environment()
    eng._pallet_changed = env.event()
    eng._pallet_state = {"p1": "ahead", "p2": "ahead"}
    eng._pallet_buffer = {"parking_Z": []}
    eng._pallet_buffer_space = {
        "parking_Z": simpy.Container(env, capacity=2, init=2)}
    eng._pallet_len = {"p1": 2.0, "p2": 2.0}
    eng._pallet_at_start = {"L1": ""}
    eng._pallet_parking = {"p1": "parking_Z", "p2": "parking_Z"}

    gen = eng._claim_line_buffer_pallet(env, "L1", "form")
    pending = next(gen)                 # 没东西可领 → 只能 yield 等待事件
    assert isinstance(pending, simpy.events.Event)
    assert eng._pallet_state["p1"] == "ahead"
    assert eng._pallet_state["p2"] == "ahead"


def test_claim_takes_a_buffered_pallet_in_fifo_order():
    eng = SimulationEngine(_line_cfg(n_pallets=3, buffer_m=4, n_beams=0))
    env = simpy.Environment()
    eng._pallet_changed = env.event()
    eng._pallet_state = {"p1": "buffered", "p2": "buffered"}
    eng._pallet_buffer = {"parking_Z": ["p1", "p2"]}
    eng._pallet_buffer_space = {
        "parking_Z": simpy.Container(env, capacity=4, init=4)}
    eng._pallet_len = {"p1": 2.0, "p2": 2.0}
    eng._pallet_at_start = {"L1": ""}
    eng._pallet_parking = {"p1": "parking_Z", "p2": "parking_Z"}

    gen = eng._claim_line_buffer_pallet(env, "L1", "form")
    with pytest.raises(StopIteration) as exc:
        next(gen)
    assert exc.value.value == "p1"      # 队头先走
    assert eng._pallet_buffer["parking_Z"] == ["p2"]
    assert eng._pallet_state["p1"] == "in_use"
    assert eng._mover_pos["p1"] == "form"


# ---------------------------------------------------------------------------
# 缓冲满：末端等待、不倒退
# ---------------------------------------------------------------------------

def test_full_buffer_waits_at_end_without_reversing():
    eng = SimulationEngine(_line_cfg(n_pallets=4, buffer_m=2, n_beams=1))
    out = eng.run_replication(0)
    assert out.makespan_h == pytest.approx(3.0)
    # 2m 缓冲只放得下一台 2m 台座。
    assert eng._pallet_state["p3"] == "buffered"
    # p2 已走到末端，但缓冲满 → 停在末端等，位置不能往回退。
    assert eng._pallet_state["p2"] == "ending"
    assert eng._mover_pos["p2"] == "p3"
    # p1 只能前进到下一格；前方 p2 占着末端，它不许被梁领走。
    assert eng._pallet_state["p1"] == "ahead"
    assert eng._mover_pos["p1"] == "p2"
    # 卸梁后的 p0 同样卡在末端等位。
    assert eng._pallet_state["p0"] == "ending"
    assert eng._mover_pos["p0"] == "p3"


# ---------------------------------------------------------------------------
# 16 台 + 200m：原始 watchdog 场景
# ---------------------------------------------------------------------------

def test_16_pallets_200m_buffer_no_watchdog():
    """16 台总长 480m、返回线 200m：旧模型单梁就超时，新模型必须跑完。"""
    eng = SimulationEngine(_line_cfg(
        n_pallets=16, buffer_m=200.0, lengths=[30.0] * 16, n_beams=10))
    out = eng.run_replication(0)
    assert len(out.beam_times) == 10
    assert out.makespan_h <= 12.0      # 10 片 × 3h，两波即可
    assert all(st in ("buffered", "ending")
               for st in eng._pallet_state.values())


# ---------------------------------------------------------------------------
# 多线：起始位为空的线从同区缓冲领台座
# ---------------------------------------------------------------------------

def test_empty_start_line_borrows_from_shared_zone_buffer():
    p0 = MoverDef(track="ringA", start="p0", speed=1.0, length_m=2.0)
    p1 = MoverDef(track="ringA", start="p1", speed=1.0, length_m=2.0)
    route_a = (
        StepDef("pallet_to_form", 0.0,
                move={"mover": "pallet_Z", "to": ["formA"], "bind": True,
                      "empty_by_gantry": True}),
        StepDef("work", 3.0),
        StepDef("store", 0.0, release_bound=True),
    )
    route_b = (
        StepDef("pallet_to_form", 0.0,
                move={"mover": "pallet_Z", "to": ["formB"], "bind": True,
                      "empty_by_gantry": True}),
        StepDef("work", 3.0),
        StepDef("store", 0.0, release_bound=True),
    )
    cfg = RunConfig(
        scenario=ScenarioParams(
            replications=1, collect_detail=True,
            pallet_return_mode="line_buffer",
            extra_resources={"parking_Z": 10.0}),
        routes={"A": route_a, "B": route_b},
        tracks={
            "ringA": TrackDef(kind="ring", positions=("p0", "formA", "p1"),
                              edges=_ring(("p0", "formA", "p1"))),
            "ringB": TrackDef(kind="ring", positions=("formB", "cureB"),
                              edges=_ring(("formB", "cureB"))),
        },
        movers={"p0": p0, "p1": p1},
        mover_pools={"pallet_Z": ("p0", "p1")},
        lines={
            "L1": LineDef(line_id="L1", zone="Z", pallet_pool="pallet_Z",
                          stations=("p0", "formA", "p1")),
            # 本线没有 pallet 站：缓冲台座直接进模板位。
            "L2": LineDef(line_id="L2", zone="Z",
                          stations=("formB", "cureB")),
        },
        beam_types={},
        demand=(BeamItem("B-A", "A"), BeamItem("B-B", "B")),
    )
    eng = SimulationEngine(cfg)
    assert eng._pallet_initial_state == {"p0": "start_idle", "p1": "ahead"}
    out = eng.run_replication(0)
    assert out.makespan_h == pytest.approx(3.0)
    used = {o.beam_id: o.resource for o in out.occupancy
            if o.resource in ("p0", "p1")}
    assert used == {"B-A": "p0", "B-B": "p1"}


# ---------------------------------------------------------------------------
# 模式 / 兼容
# ---------------------------------------------------------------------------

def test_unknown_pallet_return_mode_rejected():
    with pytest.raises(ModelConfigError, match="pallet_return_mode"):
        SimulationEngine(_line_cfg(n_pallets=2, mode="line_bufferr"))


def test_line_buffer_requires_parking_resource():
    cfg = _line_cfg(n_pallets=2, buffer_m=4)
    cfg = dataclasses.replace(
        cfg,
        scenario=dataclasses.replace(cfg.scenario, extra_resources={}),
    )
    with pytest.raises(ModelConfigError, match="parking_"):
        SimulationEngine(cfg)


def test_gantry_parking_mode_keeps_old_behavior():
    eng = SimulationEngine(_line_cfg(n_pallets=4, buffer_m=10, n_beams=1,
                                     mode="gantry_parking"))
    assert not eng._line_buffer_mode
    assert eng._line_slots == {}
    out = eng.run_replication(0)
    assert out.makespan_h == pytest.approx(3.0)
    # 旧模型：卸梁后回停车区等领用，而不是线上循环。
    assert eng._pallet_state["p0"] == "parked"
