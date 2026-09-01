"""C4 确定性：同 seed 两次运行输出逐位一致（随机节拍下也成立）。"""
import random

from beamyard.analyze import text_report
from beamyard.config import RunConfig, ScenarioParams
from beamyard.model import SimulationEngine
from beamyard.scenarios import run_scenario

from .conftest import const_run, make_demand


def _stochastic_cfg(seed: int = 99, n: int = 6) -> RunConfig:
    """改用内置分布节拍路线 + 小规模随机需求，覆盖 rng 全链路。"""
    from beamyard.config import DEFAULT_ROUTES
    return RunConfig(
        scenario=ScenarioParams(seed=seed, replications=2, collect_detail=False,
                                beds=3, form_sets=2),
        routes=DEFAULT_ROUTES,
        demand=make_demand(n),
    )


def test_c4_replication_identical_twice():
    cfg = _stochastic_cfg()
    o1 = SimulationEngine(cfg, random.Random(cfg.scenario.seed)).run_replication(0)
    o2 = SimulationEngine(cfg, random.Random(cfg.scenario.seed)).run_replication(0)
    assert o1 == o2


def test_c4_scenario_report_identical_twice():
    r1 = run_scenario(_stochastic_cfg())
    r2 = run_scenario(_stochastic_cfg())
    assert r1.stats == r2.stats
    assert text_report(r1, _stochastic_cfg()) == text_report(r2, _stochastic_cfg())


def test_c4_const_route_replication_identical_twice():
    cfg = const_run(4, beds=2, form_sets=2)
    o1 = SimulationEngine(cfg).run_replication(0)
    o2 = SimulationEngine(cfg).run_replication(0)
    assert o1.makespan_h == o2.makespan_h
    assert o1.beam_times == o2.beam_times