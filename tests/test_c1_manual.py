"""C1 手工对照：常数节拍下手推 makespan 与仿真精确一致。

- 单梁：makespan == 各工序时长之和（111h）；
- 两梁并发（beds=1 串行化）：用手推排程逐段比对（183h）；
- 资源充裕时两梁完全并行 → makespan == 单梁（111h）。
"""
import dataclasses

from beamyard.config import RunConfig
from beamyard.model import SimulationEngine

from .conftest import const_run, make_demand


def _sum_route(cfg) -> float:
    return sum(s.process_time for s in cfg.routes["B32"])


def test_c1_single_beam_equals_sum_of_steps(single_const_run):
    out = SimulationEngine(single_const_run).run_replication(0)
    expect = _sum_route(single_const_run)          # 16+12+5+48+7+12+9+1+1 = 111
    assert out.makespan_h == expect
    assert out.beam_times[0][2] == expect          # ship = 111
    assert out.beam_times[0][1] == expect - 1.0    # produce(移梁完) = 110


def test_c1_two_beams_manual_schedule(two_const_runs):
    out = SimulationEngine(two_const_runs).run_replication(0)
    assert out.makespan_h == 183.0, \
        f"两梁手工排程应为 183h，实际 {out.makespan_h:g}h"
    got = dict((t[0], (t[1], t[2])) for t in out.beam_times)
    # A 全程无等待：产成 110、装车 111
    assert got["B32-001"] == (110.0, 111.0)
    # B 等台座至 88 后启动：产成 182、装车 183
    assert got["B32-002"] == (182.0, 183.0)


def test_c1_two_beams_parallel_with_ample_capacity(single_const_run):
    """关键资源容量放大到 2，两梁无争用 → 完全并行 → makespan == 单梁。"""
    sc = dataclasses.replace(
        single_const_run.scenario,
        beds=2, form_sets=2, concrete_placers=2, tension_jacks=2,
        grout_machines=2, gantry_cranes=2, storage_capacity=2,
    )
    two = RunConfig(scenario=sc, routes=single_const_run.routes,
                    demand=make_demand(2))
    out = SimulationEngine(two).run_replication(0)
    assert out.makespan_h == _sum_route(single_const_run)  # 111
    assert len(out.beam_times) == 2