"""C5 死锁防护。

- 高压配置（1 台座/1 存梁位/1 龙门吊/30 梁/不装车）→ 存梁位永不释放，
  断言 watchdog 触发而非挂死/静默；
- 同高压配置但 truck_out=True → 因"load 先释放存梁位再取龙门吊"无环，必须正常完成；
- 正常配置：完成数 == 需求数。
"""
import pytest

from beamyard.config import RunConfig, ScenarioParams
from beamyard.model import ModelTimeoutError, SimulationEngine

from .conftest import const_run, make_demand


def _stressed(truck_out: bool) -> RunConfig:
    return RunConfig(
        scenario=ScenarioParams(
            name="stress", beds=1, form_sets=1, storage_capacity=1,
            gantry_cranes=1, truck_out=truck_out, replications=1,
            collect_detail=False, completion_event="storage",
        ),
        routes=const_run().routes,
        demand=make_demand(30),
    )


def test_c5_watchdog_fires_instead_of_hanging():
    with pytest.raises(ModelTimeoutError):
        SimulationEngine(_stressed(truck_out=False)).run_replication(0)


def test_c5_stressed_but_acyclic_completes():
    """同压力 + 装车：load 先释放存梁位再申请龙门吊 → wait-for 无环 → 正常完成。"""
    out = SimulationEngine(_stressed(truck_out=True)).run_replication(0)
    assert len(out.beam_times) == 30
    assert out.makespan_h > 0


def test_c5_normal_config_completion_count_equals_demand():
    cfg = const_run(10, beds=2, form_sets=2, storage_capacity=4)
    out = SimulationEngine(cfg).run_replication(0)
    assert len(out.beam_times) == 10  # 完成数 == 需求数


def test_c5_model_config_error_on_cyclic_route_design():
    """表驱动路线违反无环约束时，在运行前就被静态检查拦下（而不是死锁）。

    构造：先持有 gantry(锁序6)，下一步不释放就申请 bed(锁序1)——低序在持有高序的情况下
    获取，静态检查应抛 ModelConfigError。
    """
    from beamyard.config import StepDef
    cyclic = {
        "B32": (
            StepDef("rebar", 1, acquire=("rebar_station",)),
            StepDef("hold_gantry", 1, acquire=("gantry",), hold=("gantry",)),
            StepDef("want_bed_unreleased", 1, acquire=("bed",)),
        ),
    }
    from beamyard.model import ModelConfigError
    cfg = RunConfig(
        scenario=ScenarioParams(replications=1, collect_detail=False),
        routes=cyclic,
        demand=make_demand(1),
    )
    with pytest.raises(ModelConfigError):
        SimulationEngine(cfg)