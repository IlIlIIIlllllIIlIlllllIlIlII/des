"""移动体池（move 步引用池名）：选空闲台车、全占阻塞(hold 延续)、优先级派工、空驶回位。"""
from __future__ import annotations

import dataclasses

import pytest

from beamyard.config import RunConfig, ScenarioParams, StepDef, TrackDef, MoverDef
from beamyard.data import BeamItem
from beamyard.model import ModelConfigError, SimulationEngine

# 台车流水线环：load(装骨架) → form → cure → back(回环) → load
_POS = ("load", "form", "cure", "back")
_EDGES = {"load-form": 50.0, "form-cure": 60.0, "cure-back": 40.0, "back-load": 30.0}


def _pallet_cfg(n_pallets: int = 2, n_beams: int = 2, beds: int = 2,
                dispatch: str = "fcfs", starts: tuple = ("load", "load"),
                install: tuple | None = None) -> RunConfig:
    movers = {
        f"pallet{i + 1}": MoverDef(track="loop",
                                   start=starts[i] if i < len(starts) else "load",
                                   speed=2.0)
        for i in range(n_pallets)
    }
    route = (
        StepDef("mount", 1.0, acquire=("bed",), hold=("bed",)),
        StepDef("to_cure", 0.0, move={"mover": "pallet", "from": "load", "to": "cure"}),
        StepDef("cure", 10.0),
        StepDef("back", 0.0, move={"mover": "pallet", "from": "cure", "to": "load"}),
        StepDef("fin", 1.0, release=("bed",)),
    )
    sc = ScenarioParams(replications=1, collect_detail=True,
                        completion_event="storage", beds=beds,
                        truck_out=True, dispatch=dispatch)
    demand = tuple(
        BeamItem(f"B32-{i + 1:03d}", "B32", release_time=0.0,
                 install_h=float(install[i]) if install else None)
        for i in range(n_beams)
    )
    return RunConfig(
        scenario=sc,
        routes={"B32": route},
        tracks={"loop": TrackDef(kind="ring", positions=_POS, edges=_EDGES)},
        movers=movers,
        mover_pools={"pallet": tuple(movers)},
        demand=demand,
    )


def test_pool_selects_any_free_mover():
    """2 台车 + 2 梁并发：各上一台车，两车都被用到。"""
    cfg = _pallet_cfg(n_pallets=2, n_beams=2, beds=2)
    out = SimulationEngine(cfg).run_replication(0)
    assert len(out.beam_times) == 2
    assert set(out.mover_stats) == {"pallet1", "pallet2"}
    assert all(v[0] >= 1 for v in out.mover_stats.values())


def test_pool_all_busy_blocks_holding_prev():
    """1 台车 + 2 梁：后到梁在池上排队，期间仍 hold 床（此前资源）。"""
    cfg = _pallet_cfg(n_pallets=1, n_beams=2, beds=2)
    out = SimulationEngine(cfg).run_replication(0)
    # 后到梁在池上发生过排队
    assert any(w.resource == "pallet" and w.beam_id == "B32-002" for w in out.waits)
    # 梁2 的床占用贯穿其排队（hold 延续）
    bed2 = [o for o in out.occupancy if o.resource == "bed" and o.beam_id == "B32-002"]
    assert bed2 and bed2[0].end > bed2[0].start
    assert len(out.beam_times) == 2  # 最终都完成，无死锁


def test_pool_priority_edd():
    """edd：1 台车多个等待者时，架梁越早的梁先上池（simpy 空闲时首请求立即授予，
    故用 3 梁制造排队竞争）。"""
    cfg = _pallet_cfg(n_pallets=1, n_beams=3, beds=3,
                      dispatch="edd", install=(960.0, 100.0, 500.0))
    out = SimulationEngine(cfg).run_replication(0)
    # 腿名已是**裸步名**（trace v3）：同一个 `to_cure` 会同时有空驶腿与载运腿，
    # 只按名字筛会把空驶腿也捞进来（原来靠 `to_cure@空驶` 的 @ 把它排除）。
    steps = [r for r in out.steps if r.step == "to_cure" and not r.dh]
    order = [r.beam_id for r in steps]
    assert order == ["B32-001", "B32-002", "B32-003"]  # 首台即时授予A；随后紧急度100→500→(960已发) 顺序


def test_pool_deadhead_return():
    """车初始在 cure，取件点 load → 先空驶回 load 再载运到 cure。"""
    cfg = _pallet_cfg(n_pallets=1, n_beams=1, beds=1, starts=("cure",))
    out = SimulationEngine(cfg).run_replication(0)
    assert any(r.dh for r in out.steps)
    assert out.mover_stats["pallet1"][0] >= 2  # 空驶腿 + 载运腿


def test_pool_toml_roundtrip(tmp_path):
    cfg = _pallet_cfg(n_pallets=2, n_beams=1, beds=1)
    p = tmp_path / "r.toml"
    cfg.to_toml(p)
    loaded = RunConfig.from_toml(p)
    assert loaded.mover_pools == cfg.mover_pools
    assert loaded.movers == cfg.movers
    out = SimulationEngine(loaded).run_replication(0)
    assert len(out.beam_times) == 1


def test_pool_missing_member_rejected():
    cfg = _pallet_cfg(n_pallets=1, n_beams=1, beds=1)
    cfg = dataclasses.replace(cfg, mover_pools={"pallet": ("pallet1", "ghost")})
    with pytest.raises(ModelConfigError):
        SimulationEngine(cfg)


def test_pool_to_not_on_member_track_rejected():
    cfg = _pallet_cfg(n_pallets=1, n_beams=1, beds=1)
    route = cfg.routes["B32"]
    bad = tuple(StepDef("m", 0.0, move={"mover": "pallet", "from": "load", "to": "X", })
                if s.name == "to_cure" else s for s in route)
    with pytest.raises(ModelConfigError):
        SimulationEngine(dataclasses.replace(cfg, routes={"B32": bad}))


def test_pool_name_collides_resource_rejected():
    # 'bed' 是资源键 → 池名 bed 冲突
    cfg = _pallet_cfg(n_pallets=1, n_beams=1, beds=1)
    cfg = dataclasses.replace(cfg, mover_pools={"bed": ("pallet1",)})
    with pytest.raises(ModelConfigError):
        SimulationEngine(cfg)


def test_pool_fair_dispatch_nearest():
    """多台车池：选距取件点最近的车（空驶回位最短），各车负载均衡。"""
    cfg = _pallet_cfg(n_pallets=3, n_beams=9, beds=9, starts=("load", "load", "load"))
    out = SimulationEngine(cfg).run_replication(0)
    moves = {m: v[0] for m, v in out.mover_stats.items() if str(m).startswith("pallet")}
    assert set(moves) == {"pallet1", "pallet2", "pallet3"}
    vals: list = list(moves.values())
    assert max(vals) - min(vals) <= 2  # 忙闲差 ≤2 → 无"首车垄断"


def test_pool_empty_rejected():
    cfg = _pallet_cfg(n_pallets=1, n_beams=1, beds=1)
    cfg = dataclasses.replace(cfg, mover_pools={"pallet": ()})
    with pytest.raises(ModelConfigError):
        SimulationEngine(cfg)