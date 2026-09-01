"""C6 单调性弱断言：容量 ↑，makespan 不得变长（允许相等）。

用常数节拍路线（无随机性）保证可精确复现；扫描 form_sets 与 beds。
"""
import dataclasses

from beamyard.config import RunConfig
from beamyard.model import SimulationEngine

from .conftest import const_run, make_demand


def _makespan(cfg: RunConfig) -> float:
    return SimulationEngine(cfg).run_replication(0).makespan_h


def test_c6_makespan_non_decreasing_as_form_sets_grow():
    base = const_run(12, beds=4, form_sets=2, storage_capacity=6).scenario
    prev = _makespan(RunConfig(scenario=base, routes=const_run().routes,
                               demand=make_demand(12)))
    for n_form in (3, 4, 5):
        sc = dataclasses.replace(base, form_sets=n_form)
        cur = _makespan(RunConfig(scenario=sc, routes=const_run().routes,
                                  demand=make_demand(12)))
        assert cur <= prev + 1e-9, \
            f"form_sets {n_form-1}→{n_form} 时 makespan 变长了：{prev:g}→{cur:g}"
        prev = cur


def test_c6_makespan_non_decreasing_as_beds_grow():
    base = const_run(12, beds=1, form_sets=3, storage_capacity=6).scenario
    prev = _makespan(RunConfig(scenario=base, routes=const_run().routes,
                               demand=make_demand(12)))
    for n_bed in (2, 3, 4):
        sc = dataclasses.replace(base, beds=n_bed)
        cur = _makespan(RunConfig(scenario=sc, routes=const_run().routes,
                                  demand=make_demand(12)))
        assert cur <= prev + 1e-9, \
            f"beds {n_bed-1}→{n_bed} 时 makespan 变长了：{prev:g}→{cur:g}"
        prev = cur