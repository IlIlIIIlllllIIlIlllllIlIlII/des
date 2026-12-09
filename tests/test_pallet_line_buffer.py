"""线上为主 + 返回轨缓冲（`pallet_return_mode = "line_buffer"`）。

这一层只测**引擎**：

  · 初始按布局 pallet 站摆放：起始位 `start_idle`、其余 `ahead`；t=0 不移动；
  · 新梁只认「起始位 → 同区缓冲 FIFO → 线尾 ending / 末端空闲 ahead 送缓冲 → 等」；
    **中段 ahead 不直接拿**；
  · 前方台座只在“后面有人要腾位置”时整块前移（0h），不自己跑；
    末端空闲 ahead 在有梁等台座时会按需进返回缓冲（仍沿向前方向，不倒退）；
  · 台座只能单向向前：到末端进缓冲，缓冲满就在末端叠着等，不倒退；
  · 缓冲容量只约束**缓冲中的**台座，不再要求容纳全部车队。

旧的 `gantry_parking` 语义由 `tests/test_pallet_return.py` 继续兜底；
这里另加一条"同配置下新模式不改变旧模式结果"的对照。
"""
from __future__ import annotations

import dataclasses

import pytest
import simpy

from beamyard.config import (BeamTypeDef, LineDef, MoverDef, RunConfig,
                             ScenarioParams, StepDef, TrackDef)
from beamyard.data import BeamItem
from beamyard.model import ModelConfigError, SimulationEngine, StatsCollector
from beamyard.trace import build_trace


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
    # 模板位与起始台座是同一个物理位置（真实布局里这条边是 0.01m）。
    # 否则把“所有停靠站都算槽位”以后，form 会多出一个槽位。
    edges = _ring(positions)
    edges["p0-form"] = 0.01
    edges["form-p0"] = 0.01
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
                                 edges=edges)},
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


def test_no_ahead_movement_at_start():
    """开局没有任何“需求”时，前方台座保持布局位置，一台都不许自己跑。"""
    eng = SimulationEngine(_line_cfg(n_pallets=4, buffer_m=10, n_beams=0))
    out = eng.run_replication(0)
    assert out.makespan_h == pytest.approx(0.0)
    assert eng._mover_pos == {"p0": "p0", "p1": "p1", "p2": "p2", "p3": "p3"}
    assert eng._pallet_state == {
        "p0": "start_idle", "p1": "ahead", "p2": "ahead", "p3": "ahead"}
    assert out.mover_positions == ()   # 连一条 0h 位移事件都不该有


def test_slot_is_physical_position_not_node_name():
    """cure 与 pallet 站同位（边 0.01m）时必须并成一个槽位。"""
    positions = ("p0", "form", "cure", "p1", "cure2", "p2")
    edges = {
        "p0-form": 0.01, "form-cure": 30.0, "cure-p1": 0.01,
        "p1-cure2": 30.0, "cure2-p2": 0.01, "p2-p0": 60.0,
    }
    movers = {p: MoverDef(track="ring", start=p, speed=1.0, length_m=30.0)
              for p in ("p0", "p1", "p2")}
    route = (
        StepDef("pallet_to_form", 0.0,
                move={"mover": "pallet_L1", "to": ["form"], "bind": True,
                      "empty_by_gantry": True}),
        StepDef("pallet_to_cure", 0.0,
                move={"mover": "pallet_L1", "from": ["form"], "to": ["cure"]}),
        StepDef("work", 3.0),
        StepDef("store", 0.0, release_bound=True),
    )
    cfg = RunConfig(
        scenario=ScenarioParams(
            replications=1, collect_detail=True, completion_event="storage",
            pallet_return_mode="line_buffer",
            extra_resources={"parking_Z": 200.0}),
        routes={"B32": route},
        tracks={"ring": TrackDef(kind="ring", positions=positions,
                                 edges=edges)},
        movers=movers,
        mover_pools={"pallet_L1": tuple(movers)},
        lines={"L1": LineDef(line_id="L1", zone="Z", pallet_pool="pallet_L1",
                             stations=positions, length_m=30.0)},
        beam_types={}, demand=(BeamItem("B001", "B32"),),
    )
    eng = SimulationEngine(cfg)
    assert eng._line_slots["L1"] == ["p0", "p1", "p2"]
    assert eng._line_slot_aliases["L1"][0] == ["p0", "form"]
    assert eng._line_slot_aliases["L1"][1] == ["cure", "p1"]
    assert eng._slot_index("L1", "form") == 0     # 模板与起始台座同位
    assert eng._slot_index("L1", "cure") == 1     # 养护与第二台台座同位
    out = eng.run_replication(0)
    # 3h 作业 + 30m 走行（1 m/s）。
    assert out.makespan_h == pytest.approx(3.0 + 30.0 / 3600.0)
    # 载梁台座去 cure 时，只把这条链上的空台座往前推：
    # p2 进缓冲 → p1 挪到 p2 的位置 → cure(p1 的位置) 腾出来。
    assert all(eng._pallet_state[p] == "buffered" for p in ("p0", "p1", "p2"))
    offs = sorted(e.offset_m for e in out.mover_positions if e.buffer)
    assert offs == pytest.approx([0.0, 30.0, 60.0])
    evs = [e for e in out.mover_positions if e.reason in ("push", "buffer")]
    assert evs, "载梁台座去 cure 时没有腾位置"


def test_loaded_move_clear_only_needed_range():
    """载梁台座只清自己这条腿要经过的槽位，不把整条线的空台座都赶走。"""
    positions = ("p0", "form", "cure", "p1", "p2", "p3")
    edges = {
        "p0-form": 0.01, "form-cure": 30.0, "cure-p1": 0.01,
        "p1-p2": 30.0, "p2-p3": 30.0, "p3-p0": 90.0,
    }
    movers = {p: MoverDef(track="ring", start=p, speed=1.0, length_m=30.0)
              for p in ("p0", "p1", "p2", "p3")}
    route = (
        StepDef("pallet_to_form", 0.0,
                move={"mover": "pallet_L1", "to": ["form"], "bind": True,
                      "empty_by_gantry": True}),
        StepDef("pallet_to_cure", 0.0,
                move={"mover": "pallet_L1", "from": ["form"], "to": ["cure"]}),
        StepDef("work", 3.0),
        StepDef("store", 0.0, release_bound=True),
    )
    cfg = RunConfig(
        scenario=ScenarioParams(
            replications=1, collect_detail=True, completion_event="storage",
            pallet_return_mode="line_buffer",
            extra_resources={"parking_Z": 200.0}),
        routes={"B32": route},
        tracks={"ring": TrackDef(kind="ring", positions=positions,
                                 edges=edges)},
        movers=movers,
        mover_pools={"pallet_L1": tuple(movers)},
        lines={"L1": LineDef(line_id="L1", zone="Z", pallet_pool="pallet_L1",
                             stations=positions, length_m=30.0)},
        beam_types={}, demand=(BeamItem("B001", "B32"),),
    )
    eng = SimulationEngine(cfg)
    out = eng.run_replication(0)
    # cure 在 p1 所在位置：只需把 p1/p2/p3 这条链往前推一格，
    # p3 进缓冲；p0 之后才开始往 cure 走。
    pushes = [e for e in out.mover_positions if e.reason == "push"]
    assert pushes, "载梁台座去 cure 时没有推走占位的空台座"
    assert eng._pallet_state["p3"] == "buffered"


# ---------------------------------------------------------------------------
# 单梁跑完 / 末端回收
# ---------------------------------------------------------------------------

def test_single_beam_completes_and_returns_to_buffer():
    eng = SimulationEngine(_line_cfg(n_pallets=4, buffer_m=10, n_beams=1))
    out = eng.run_replication(0)
    assert out.makespan_h == pytest.approx(3.0)
    # 卸梁后的 p0 沿线上向前走，不再瞬移到末端；前方空台座被逐格推走/进缓冲。
    assert eng._pallet_state["p0"] in ("ending", "buffered")
    assert eng._mover_pos["p0"] in ("p1", "p2", "p3")
    assert any(st == "buffered" for st in eng._pallet_state.values())


# ---------------------------------------------------------------------------
# 起始位优先、缓冲 FIFO
# ---------------------------------------------------------------------------

def test_tail_ahead_pallet_used_instead_of_waiting():
    """有梁等台座时，末端空闲 ahead 台座进返回缓冲再回线头；
    第二片不再等第一片台座回程。"""
    eng = SimulationEngine(_line_cfg(n_pallets=4, buffer_m=10, n_beams=2))
    out = eng.run_replication(0)
    assert out.makespan_h == pytest.approx(3.0)   # 两片都能在 3h 内开工/完成
    # 移动体占用记录 = 本片梁长期绑定的那台台座（bind 的移动体直到 release_bound）。
    used = {o.beam_id: o.resource for o in out.occupancy
            if o.resource in ("p0", "p1", "p2", "p3")}
    assert used["B001"] == "p0"                   # 第一片用起始位
    assert used["B002"] in ("p1", "p2", "p3")     # 第二片用末端空闲台座，不再等 p0
    assert any(st == "buffered" for st in eng._pallet_state.values())


def test_claim_waits_instead_of_taking_a_midline_ahead_pallet():
    """起始位空、缓冲也空、只剩**中段** ahead 时只能等；中段台座不许被直接领走。"""
    eng = SimulationEngine(_line_cfg(n_pallets=4, buffer_m=2, n_beams=0))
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
    # 领走后先停在原位置；等 form 资源拿到后由 0h 腿再落位。
    assert eng._mover_pos["p1"] == "p1"


# ---------------------------------------------------------------------------
# 缓冲满：末端等待、不倒退
# ---------------------------------------------------------------------------

def test_full_buffer_waits_at_end_without_reversing():
    eng = SimulationEngine(_line_cfg(n_pallets=4, buffer_m=2, n_beams=1))
    out = eng.run_replication(0)
    assert out.makespan_h == pytest.approx(3.0)
    # 2m 缓冲只放得下一台 2m 台座：缓冲已满，线尾/在途台座只能 ending 等，
    # 位置不得往回退（谁先到末端由事件顺序决定，不在测试里钉死）。
    assert eng._pallet_buffer_space["parking_Z"].level == pytest.approx(0.0)
    assert eng._pallet_state["p2"] == "ending"
    assert eng._mover_pos["p2"] == "p3"
    assert eng._pallet_state["p0"] == "ending"
    assert eng._mover_pos["p0"] in ("p2", "p3")


# ---------------------------------------------------------------------------
# 16 台 + 200m：原始 watchdog 场景
# ---------------------------------------------------------------------------

def test_16_pallets_200m_buffer_no_watchdog():
    """16 台总长 480m、返回线 200m：旧模型单梁就超时，新模型必须跑完。

    按需移动后，t=0 不再把 14 台 ahead 全塞进缓冲；只有被卸梁台座推出去的
    那几台会进缓冲，所以 200m 容量不再被开局洪峰挤爆。
    """
    eng = SimulationEngine(_line_cfg(
        n_pallets=16, buffer_m=200.0, lengths=[30.0] * 16, n_beams=10))
    out = eng.run_replication(0)
    assert len(out.beam_times) == 10
    assert out.makespan_h <= 24.0      # 起始位一次只接一片，串行为主
    # 200m 缓冲不能被挤爆；台座都在缓冲/线尾等或在线上。
    assert eng._pallet_buffer_space["parking_Z"].level <= 200.0 + 1e-9
    assert all(st in ("buffered", "ahead", "ending")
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
    # B 线没有本地台座，要等 A 线的台座卸梁回程后才拿得到。
    assert out.makespan_h == pytest.approx(6.0)
    used = {o.beam_id: o.resource for o in out.occupancy
            if o.resource in ("p0", "p1")}
    assert used == {"B-A": "p0", "B-B": "p0"}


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


# ---------------------------------------------------------------------------
# 0h 位移：位置事件（mover_pos）
# ---------------------------------------------------------------------------

def test_zero_time_pallet_moves_emit_position_events():
    """空台座调度/前进/回缓冲在引擎里是 0h，不占轨道段 —— 必须发位置快照。

    没有它，回放只能看着台座停在上一段终点（xx 项目实测"移动台座不动"）。
    """
    cfg = _line_cfg(n_pallets=4, buffer_m=10, n_beams=1)
    eng = SimulationEngine(cfg)
    out = eng.run_replication(0)
    # 0h 位移不能改变仿真时长。
    assert out.makespan_h == pytest.approx(3.0)
    pos = out.mover_positions
    assert pos, "line_buffer 的 0h 位移没有位置事件"
    nodes = {(e.mover, e.node) for e in pos}
    assert ("p0", "form") in nodes, "空台座领用/重定位到模板位没有记录"
    assert ("p0", "p1") in nodes, "卸梁后沿线向前挪一格没有记录"
    # 事件要带生效轨道；跨线重定位时别让回放读静态 home track。
    assert all(e.track == "ring" for e in pos)

    tr = build_trace(eng.cfg, out)
    types = {e["type"] for e in tr["events"]}
    assert "mover_pos" in types
    got = [e for e in tr["events"] if e["type"] == "mover_pos"]
    assert got and all(e.get("track") for e in got)


def test_position_events_do_not_turn_into_motion_legs():
    """快照不是运动：`mover_pos` 不应让回放把空台座画成"正在走"。"""
    cfg = _line_cfg(n_pallets=4, buffer_m=10, n_beams=1)
    eng = SimulationEngine(cfg)
    out = eng.run_replication(0)
    # 位置事件只出现在没有段事件的时刻；不属于任何段。
    assert all(e.reason for e in out.mover_positions)


def test_buffer_pallet_must_match_line_length():
    """同区缓冲是多规格共用的：不能把 40m 台座派给 30m 线。"""
    cfg = _line_cfg(n_pallets=3, buffer_m=100, lengths=[40.0, 25.0, 30.0])
    cfg = dataclasses.replace(
        cfg, lines={"L1": dataclasses.replace(cfg.lines["L1"], length_m=30.0)})
    eng = SimulationEngine(cfg)
    assert not eng._buffered_pallet_ok("L1", "p0")   # 40m
    assert not eng._buffered_pallet_ok("L1", "p1")   # 25m
    assert eng._buffered_pallet_ok("L1", "p2")       # 30m
    # 线没写长度 → 宽松（老布局）。
    cfg2 = dataclasses.replace(
        cfg, lines={"L1": dataclasses.replace(cfg.lines["L1"], length_m=0.0)})
    eng2 = SimulationEngine(cfg2)
    assert eng2._buffered_pallet_ok("L1", "p0")


def test_cure_move_reuses_bound_pallet_even_from_another_pool():
    """line_buffer 领到的台座可能不在后续 move 的池名单里。

    `pallet_to_form` 从本线/缓冲领台座并绑定；`pallet_to_cure` 的 mover 池
    写的可能不是那台台的 home 池（跨线/规格键不同）。这时必须复用已绑定的
    那台，不能再派一台 —— 否则梁留在旧台座上、新台座空跑，20 片梁时直接
    watchdog（xx 项目实测）。
    """
    positions = ("p0", "form", "cure", "q0")
    edges = {}
    for i, a in enumerate(positions):
        b = positions[(i + 1) % len(positions)]
        edges[f"{a}-{b}"] = 1.0
    route = (
        StepDef("at_form", 0.0, at="form"),
        StepDef("pallet_to_form", 0.0,
                move={"mover": "pallet_A", "to": ["form"], "bind": True,
                      "occupy": True, "empty_by_gantry": True}),
        StepDef("work", 1.0),
        StepDef("pallet_to_cure", 0.0,
                move={"mover": "pallet_B", "from": ["form"], "to": ["cure"],
                      "occupy": True}),
        StepDef("cure", 1.0),
        StepDef("leave_cure", 0.0, release_slot=True),
        StepDef("store", 0.0, release_bound=True),
    )
    movers = {
        "p0": MoverDef(track="ring", start="p0", speed=1.0, length_m=2.0),
        "q0": MoverDef(track="ring", start="q0", speed=1.0, length_m=2.0),
    }
    sc = ScenarioParams(
        replications=1, collect_detail=True, completion_event="storage",
        pallet_return_mode="line_buffer",
        extra_resources={"parking_Z": 100.0, "form": 1, "cure": 1},
    )
    cfg = RunConfig(
        scenario=sc, routes={"B32": route},
        tracks={"ring": TrackDef(kind="ring", positions=positions, edges=edges)},
        movers=movers,
        mover_pools={"pallet_A": ("p0",), "pallet_B": ("q0",)},
        lines={"L1": LineDef(line_id="L1", zone="Z", pallet_pool="pallet_A",
                             stations=positions, length_m=2.0)},
        beam_types={}, demand=(BeamItem("B001", "B32"),),
    )
    out = SimulationEngine(cfg).run_replication(0)
    segs = [o for o in out.occupancy if o.step == "pallet_to_cure"]
    assert segs, "pallet_to_cure 没有产生轨道段"
    assert {o.mover for o in segs} == {"p0"}, \
        f"应复用已绑定的 p0，实际走了 {sorted({o.mover for o in segs})}"


def test_tension_station_is_a_line_slot():
    """张拉压浆工位没有台座起始点，但载梁台座要开过去，必须进槽位。"""
    positions = ("p0", "form", "cure", "tension")
    edges = {
        "p0-form": 0.01, "form-cure": 30.0,
        "cure-tension": 30.0, "tension-p0": 90.0,
    }
    movers = {"p0": MoverDef(track="ring", start="p0", speed=1.0, length_m=30.0)}
    route = (
        StepDef("pallet_to_form", 0.0,
                move={"mover": "pallet_L1", "to": ["form"], "bind": True,
                      "empty_by_gantry": True}),
        StepDef("pallet_to_cure", 0.0,
                move={"mover": "pallet_L1", "from": ["form"], "to": ["cure"]}),
        StepDef("work", 3.0),
        StepDef("pallet_to_tension", 0.0,
                move={"mover": "pallet_L1", "to": ["tension"]}),
        StepDef("tension", 1.0),
        StepDef("store", 0.0, release_bound=True),
    )
    cfg = RunConfig(
        scenario=ScenarioParams(
            replications=1, collect_detail=True, completion_event="storage",
            pallet_return_mode="line_buffer",
            extra_resources={"parking_Z": 100.0}),
        routes={"B32": route},
        tracks={"ring": TrackDef(kind="ring", positions=positions, edges=edges)},
        movers=movers,
        mover_pools={"pallet_L1": ("p0",)},
        lines={"L1": LineDef(line_id="L1", zone="Z", pallet_pool="pallet_L1",
                             stations=positions, length_m=30.0)},
        beam_types={}, demand=(BeamItem("B001", "B32"),),
    )
    eng = SimulationEngine(cfg)
    assert "tension" in eng._line_slots["L1"]
    assert eng._slot_index("L1", "tension") >= 0
    out = eng.run_replication(0)
    assert out.makespan_h == pytest.approx(4.0 + 60.0 / 3600.0)
    # 台座在张拉位卸梁后往前回收；张拉位就是末端。
    assert eng._pallet_state["p0"] == "buffered"
    assert eng._mover_pos["p0"] == "tension"


def test_surplus_pallets_stage_head_first_and_free_buffer():
    """剩余梁数 < 本线台座数后：空台座回线头，缓冲让出来。"""
    cfg = _line_cfg(n_pallets=4, buffer_m=10, n_beams=1)
    cfg = dataclasses.replace(
        cfg, beam_types={"B32": BeamTypeDef(key="B32", line="L1")})
    eng = SimulationEngine(cfg)
    out = eng.run_replication(0)
    assert out.makespan_h == pytest.approx(3.0)
    assert eng._line_staging.get("L1") is True
    # 没有梁要产了：台座全在线上，缓冲必须空出来。
    assert "buffered" not in set(eng._pallet_state.values())
    assert eng._pallet_buffer_space["parking_Z"].level == pytest.approx(10.0)
    # 具体谁在线头由“后到的往前排”决定；p0 至少应该回到线上。
    assert eng._mover_pos["p0"] in eng._line_slots["L1"]


def test_new_surplus_pallet_pushes_old_one_toward_tail():
    """再来一台 → 新的放线头，旧的往线尾让一格。"""
    cfg = _line_cfg(n_pallets=4, buffer_m=10, n_beams=0)
    eng = SimulationEngine(cfg)
    env = simpy.Environment()
    eng._line_staging = {"L1": True}
    eng._line_remaining = {"L1": 1}
    eng._pallet_at_start = {"L1": ""}
    eng._pallet_state = {"p1": "buffered", "p2": "buffered"}
    eng._pallet_line = {"p1": "L1", "p2": "L1"}
    eng._pallet_parking = {"p1": "parking_Z", "p2": "parking_Z"}
    eng._pallet_len = {"p1": 2.0, "p2": 2.0}
    eng._pallet_buffer = {"parking_Z": ["p1", "p2"]}
    eng._pallet_buffer_space = {
        "parking_Z": simpy.Container(env, capacity=10, init=6)}
    eng._pallet_buffer_intervals = {"parking_Z": [
        {"start": 0.0, "end": 2.0, "pallet": "p1"},
        {"start": 2.0, "end": 4.0, "pallet": "p2"}]}
    eng._pallet_offset = {
        "p1": {"key": "parking_Z", "start": 0.0, "end": 2.0},
        "p2": {"key": "parking_Z", "start": 2.0, "end": 4.0}}
    eng._pallet_changed = env.event()
    eng._stage_line_head("L1", env, StatsCollector())
    # FIFO：p1 先到线头，p2 后到 → p2 在线头，p1 被推到下一格。
    assert eng._pallet_state["p2"] == "start_idle"
    assert eng._mover_pos["p2"] == "p0"
    assert eng._mover_pos["p1"] == "p1"
    assert eng._pallet_buffer["parking_Z"] == []
    assert eng._pallet_buffer_space["parking_Z"].level == pytest.approx(10.0)
    assert eng._pallet_at_start["L1"] == "p2"


def test_staging_leaves_last_work_slot_free_while_producing():
    """还有梁要产时，线尾工作位（张拉位）不能被空台座占住。"""
    cfg = _line_cfg(n_pallets=4, buffer_m=10, n_beams=0)
    eng = SimulationEngine(cfg)
    # 夹具槽位 [p0,p1,p2,p3]，剩下 1 片梁 → 最后 p3 必须留空。
    assert eng._staging_limit("L1") >= 0
    eng._line_remaining = {"L1": 1}
    assert eng._staging_limit("L1") == 2
    eng._line_remaining = {"L1": 0}
    assert eng._staging_limit("L1") == 3


def test_full_buffer_stacks_empty_pallets_at_line_end():
    """返回缓冲被别的规格占满时，空台座要能在线尾叠着等，不能把 cure 位堵死。

    这是 xx 项目 900 片的真实死锁形状：缓冲里全是另一条线（已经没梁）的
    台座，末尾的空台座进不去；如果末端只允许停一台，载梁台座永远到不了 cure。
    """
    positions = ("p0", "form", "cure", "p1", "p2", "p3")
    edges = {
        "p0-form": 0.01, "form-cure": 30.0, "cure-p1": 0.01,
        "p1-p2": 30.0, "p2-p3": 30.0, "p3-p0": 90.0,
    }
    movers = {p: MoverDef(track="ring", start=p, speed=1.0, length_m=30.0)
              for p in ("p0", "p1", "p2", "p3")}
    route = (
        StepDef("pallet_to_form", 0.0,
                move={"mover": "pallet_L1", "to": ["form"], "bind": True,
                      "empty_by_gantry": True}),
        StepDef("pallet_to_cure", 0.0,
                move={"mover": "pallet_L1", "from": ["form"], "to": ["cure"]}),
        StepDef("work", 3.0),
        StepDef("store", 0.0, release_bound=True),
    )
    cfg = RunConfig(
        scenario=ScenarioParams(
            replications=1, collect_detail=True, completion_event="storage",
            pallet_return_mode="line_buffer",
            # 只放得下一台 30m 台座
            extra_resources={"parking_Z": 30.0}),
        routes={"B32": route},
        tracks={"ring": TrackDef(kind="ring", positions=positions,
                                 edges=edges)},
        movers=movers,
        mover_pools={"pallet_L1": tuple(movers)},
        lines={"L1": LineDef(line_id="L1", zone="Z", pallet_pool="pallet_L1",
                             stations=positions, length_m=30.0)},
        beam_types={},
        demand=(BeamItem("B001", "B32"), BeamItem("B002", "B32"),
                BeamItem("B003", "B32")),
    )
    eng = SimulationEngine(cfg)
    out = eng.run_replication(0)   # 不能触发 watchdog
    assert len(out.beam_times) == 3
    assert out.makespan_h == pytest.approx(9.0 + 3 * 30.0 / 3600.0)
    assert eng._pallet_state["p2"] == "buffered"
    assert eng._pallet_buffer_space["parking_Z"].level == pytest.approx(0.0)
    # 末端允许叠着等：至少有一台空台座在最后一个槽位上。
    assert sum(1 for q, pos in eng._mover_pos.items()
               if q != "p2" and pos == "p3"
               and eng._pallet_state[q] in ("ahead", "ending")) >= 1


def test_buffer_pallets_get_continuous_non_overlapping_offsets():
    """buffered 台座要沿返回轨排开，不能都记在线尾节点。"""
    cfg = _line_cfg(n_pallets=4, buffer_m=200.0, lengths=[30.0] * 4)
    out = SimulationEngine(cfg).run_replication(0)
    evs = [e for e in out.mover_positions if e.buffer]
    # 按需移动：卸梁台座回末端时会把线尾那台推进缓冲，所以至少两台。
    assert len(evs) >= 2, "缓冲位置事件缺失"
    by_buf = {}
    for e in evs:
        assert e.offset_m >= 0.0
        # 车长必须随事件带出去：回放要拿它把车头 offset 换算成车心。
        assert e.length_m == pytest.approx(30.0)
        by_buf.setdefault(e.buffer, []).append(e)
    for buf, lst in by_buf.items():
        intervals = sorted(
            (float(e.offset_m), float(e.offset_m) + float(cfg.movers[e.mover].length_m))
            for e in lst)
        for (s0, e0), (s1, e1) in zip(intervals, intervals[1:]):
            assert s1 + 1e-9 >= e0, f"{buf}: 缓冲位置重叠 {s0}-{e0} / {s1}-{e1}"
        assert intervals[-1][1] <= 200.0 + 1e-9

    tr = build_trace(cfg, out)
    got = [e for e in tr["events"] if e["type"] == "mover_pos" and e.get("buffer")]
    assert got and all("offset_m" in e and "length_m" in e for e in got)
