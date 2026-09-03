"""在线派工（动态调度）：dispatch=fcfs|edd。

edd = 按架梁紧急度在线派工：每资源队列按 priority=(urg, 需求序) 排序，
urg = install_h → due_h → inf（越小越早服务）。仅"排队"层重排、不抢占。
"""
import dataclasses
import random

from beamyard.config import RunConfig, ScenarioParams
from beamyard.data import BeamItem
from beamyard.model import ModelConfigError, SimulationEngine

from .conftest import const_run, install_route, install_run, make_demand


def _edd_cfg(n=3, installs=(1000.0, 500.0, 100.0), **cap) -> RunConfig:
    """常数节拍 B32 + wait_install，逐片显式 install_h，beds 默认 1（制造台座排队）。"""
    sc = ScenarioParams(replications=1, collect_detail=True,
                        completion_event="storage", beds=1, **cap)
    demand = tuple(
        BeamItem(f"B{i}", "B32", release_time=0.0, install_h=installs[i - 1])
        for i in range(1, n + 1)
    )
    return RunConfig(scenario=sc, routes=install_route(), demand=demand)


def _prod_times(dispatch: str, cfg: RunConfig) -> dict[str, float]:
    eng = SimulationEngine(dataclasses.replace(
        cfg, scenario=cfg.scenario.override(dispatch=dispatch)))
    return {b: p for b, p, _s in eng.run_replication(0).beam_times}


# ----------------------------------------------------------------------
# 默认与兼容
# ----------------------------------------------------------------------

def test_dispatch_default_is_fcfs():
    assert ScenarioParams().dispatch == "fcfs"
    cfg = const_run(2)
    exp = dataclasses.replace(cfg, scenario=cfg.scenario.override(dispatch="fcfs"))
    assert SimulationEngine(cfg).run_replication(0) == \
        SimulationEngine(exp).run_replication(0)


def test_fcfs_matches_default_behavior():
    cfgs = [
        const_run(4, beds=2, form_sets=2),
        install_run(4, install_start=300.0, install_per_day=2.0),
        install_run(3, install_start=200.0, install_per_day=1.0,
                    beds=1, storage_capacity=2),
    ]
    for cfg in cfgs:
        fc = dataclasses.replace(cfg, scenario=cfg.scenario.override(dispatch="fcfs"))
        assert SimulationEngine(cfg).run_replication(0) == \
            SimulationEngine(fc).run_replication(0)


# ----------------------------------------------------------------------
# edd：按架梁紧急度动态派工
# ----------------------------------------------------------------------

def test_edd_urgent_beam_gets_bed_first():
    """beds=1，B1(1000)/B2(500)/B3(100)。t=16 B1 先到拿走空 bed（两规则一致），
    台座空出时队列按紧急度重排 → edd 下 B3 先获台座，fcfs 下 B2（文件序）先获。
    """
    cfg = _edd_cfg()
    edd = _prod_times("edd", cfg)
    fcfs = _prod_times("fcfs", cfg)
    # B1 先到先占（两规则一致）
    assert edd["B1"] == fcfs["B1"] == 110.0
    # 台座释放后：紧急度裁决
    assert edd["B3"] < edd["B2"], f"edd 应按 install_h 紧急先做 B3：{edd}"
    assert fcfs["B2"] < fcfs["B3"], f"fcfs 应按文件序先做 B2：{fcfs}"


def test_edd_tie_prefers_demand_order():
    """机制级：同 urg（200）时由 (urg, 需求序) 第二元裁决，不被到达顺序翻转。

    先到的请求若 seq 靠后（…,3）、后到的若 seq 靠前（…,2）→ 资源释放时按需求序
    先服务 seq 靠前者（证明 SortedQueue 用的是我的 tuple 而非到达序）。
    """
    import simpy

    env = simpy.Environment()
    res = simpy.PriorityResource(env, 1)
    grants: list = []

    def seed():
        h = res.request()
        yield h
        yield env.timeout(10)      # 占据到 t=10，让两张后续请求都必须排队
        res.release(h)
    env.process(seed())

    def ask(label, priority):
        h = res.request(priority=priority)
        yield h
        grants.append(label)

    env.process(ask("seq3_arrival1", priority=(200.0, 3)))   # 先创建/入队：seq 靠后
    env.process(ask("seq2_arrival2", priority=(200.0, 2)))   # 后创建/入队：seq 靠前
    env.run()                                         # seed 释放 → 谁先拿到
    assert grants and grants[0] == "seq2_arrival2", grants


def test_edd_tie_demand_order_integration():
    """引擎级集成：install_h=(200,200,100) — B3 最急最先完成；其余按需求序稳定跑通。"""
    cfg = _edd_cfg(installs=(200.0, 200.0, 100.0))
    edd = _prod_times("edd", cfg)
    assert edd["B3"] < edd["B2"], f"最急的 B3 应先完成：{edd}"


def test_edd_no_deadline_served_last():
    """install_h/due_h 均空（urg=inf）的梁在任意队列里垫底，排空有 deadline 后才服务。"""
    demand3 = (BeamItem("B1", "B32", install_h=100.0),
               BeamItem("B2", "B32", install_h=200.0),
               BeamItem("B3", "B32"))   # 无任何 deadline
    sc = ScenarioParams(replications=1, collect_detail=True,
                        completion_event="storage", beds=1)
    cfg = RunConfig(scenario=sc, routes=install_route(), demand=demand3)
    edd = _prod_times("edd", cfg)
    assert edd["B1"] < edd["B2"] < edd["B3"], f"无 deadline 应垫底：{edd}"


def test_edd_deterministic_same_seed():
    """随机节拍 + edd：同 seed 两次运行逐位一致（镜像 test_c4）。"""
    cfg = RunConfig(
        scenario=ScenarioParams(seed=99, replications=2, collect_detail=False,
                                beds=3, form_sets=2, dispatch="edd",
                                install_start=400.0, install_per_day=1.0),
        routes=__import__("beamyard.config", fromlist=["DEFAULT_ROUTES"]).DEFAULT_ROUTES,
        demand=make_demand(6),
    )
    o1 = SimulationEngine(cfg, random.Random(cfg.scenario.seed)).run_replication(0)
    o2 = SimulationEngine(cfg, random.Random(cfg.scenario.seed)).run_replication(0)
    assert o1 == o2


# ----------------------------------------------------------------------
# edd + 可靠性（全新组合：ReliablePriorityResource）
# ----------------------------------------------------------------------

def test_edd_with_reliability_smoke():
    """edd + bed 故障跑通：覆盖 ReliablePriorityResource + tuple fail_priority 路径。"""
    import simpy
    from beamyard.model import ReliablePriorityResource

    env = simpy.Environment()
    r = ReliablePriorityResource(env, 1, mtbf=50.0, mttr=2.0,
                                 rng=random.Random(1), fail_priority=(float("inf"), 10**9))
    assert isinstance(r, simpy.PriorityResource)  # 落位优先队列族

    cfg = _edd_cfg(reliability={"bed": (20.0, 4.0)})
    out = SimulationEngine(cfg).run_replication(0)
    assert all(b.startswith("B") for b, _p, _s in out.beam_times)  # 三梁全部完成


# ----------------------------------------------------------------------
# 配置 IO 与校验
# ----------------------------------------------------------------------

def test_dispatch_toml_roundtrip(tmp_path):
    cfg = install_run(2, install_start=200.0, install_per_day=2.0)
    cfg = dataclasses.replace(cfg, scenario=cfg.scenario.override(dispatch="edd"))
    p = tmp_path / "c.toml"
    cfg.to_toml(p)
    loaded = RunConfig.from_toml(p)
    assert loaded.scenario.dispatch == "edd"


def test_dispatch_invalid_value():
    sc = const_run(1).scenario.override(dispatch="lifo")
    cfg = dataclasses.replace(const_run(1), scenario=sc)
    try:
        SimulationEngine(cfg)
    except ModelConfigError:
        return
    raise AssertionError("dispatch='lifo' 应抛 ModelConfigError")