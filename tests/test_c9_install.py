"""C9 架梁计划与存梁缓冲（install_h / wait_until / 架梁考核）。"""
import dataclasses

import pytest

from beamyard.analyze import text_report
from beamyard.config import RunConfig, ScenarioParams
from beamyard.data import attach_install_plan, load_demand_csv, save_demand_csv
from beamyard.model import ModelConfigError, ModelTimeoutError, SimulationEngine
from beamyard.scenarios import run_scenario

from .conftest import install_run, make_demand


# ----------------------------------------------------------------------
# 节奏生成 attach_install_plan
# ----------------------------------------------------------------------

def test_c9_attach_rhythm_gap():
    dem = make_demand(3)  # 全 None
    out = attach_install_plan(dem, start_h=100.0, per_day=2.0)  # 间隔 12h
    assert [d.install_h for d in out] == [100.0, 112.0, 124.0]


def test_c9_attach_preserves_explicit_and_is_idempotent():
    dem = dataclasses.replace(make_demand(3)[0], install_h=50.0),
    ex = attach_install_plan(dem, start_h=100.0, per_day=1.0)
    assert ex[0].install_h == 50.0  # 已有值不被覆盖
    again = attach_install_plan(ex, start_h=100.0, per_day=1.0)
    assert again[0].install_h == 50.0


def test_c9_attach_validation():
    dem = make_demand(2)
    with pytest.raises(ValueError):
        attach_install_plan(dem, start_h=10.0, per_day=0.0)
    with pytest.raises(ValueError):
        attach_install_plan(dem, start_h=10.0)          # 只给一半
    with pytest.raises(ValueError):
        attach_install_plan(dem, per_day=2.0)


# ----------------------------------------------------------------------
# 等待架梁机制
# ----------------------------------------------------------------------

def test_c9_engine_normalizes_install_from_scenario(install_run_f):
    eng = SimulationEngine(install_run_f)
    inst = [d.install_h for d in eng.cfg.demand]
    assert all(i is not None for i in inst)
    assert inst[1] - inst[0] == pytest.approx(12.0)  # 2 片/天 -> 12h 间隔


def test_c9_wait_until_blocks_storage_until_install():
    """install_h 远在未来 → 存梁位一直占着，等架梁步结束于 install_h。"""
    cfg = install_run(1, install_start=500.0, install_per_day=1.0)
    out = SimulationEngine(cfg).run_replication(0)
    steps = [r for r in out.steps if r.step == "wait_install"]
    assert steps, "应存在 wait_install 步骤记录"
    assert steps[0].end == 500.0, f"wait_install 应结束于 install_h=500，实际 {steps[0].end}"
    # storage 口径 makespan 只看产成（移梁完），不受等待影响
    assert out.beam_times[0][1] == 110.0  # produce = rebar..move = 110
    assert out.beam_times[0][2] == 501.0  # ship = 500 + load1


def test_c9_no_install_plan_is_noop():
    """install_h 全部为 None → wait_install 零延时，行为同无架梁版本。"""
    cfg = install_run(1, install_start=None, install_per_day=None)
    out = SimulationEngine(cfg).run_replication(0)
    assert out.beam_times[0][1] == 110.0
    assert out.beam_times[0][2] == 111.0


def test_c9_storage_busy_when_waiting():
    """move 本身占存梁位 1h；有等架梁等待时占用显著更长。"""
    busy = SimulationEngine(
        install_run(1, install_start=500.0, install_per_day=1.0),
    ).run_replication(0).resource_stats["storage"].total_busy
    assert busy > 1.0  # 1(move) + (500-110)
    noop = SimulationEngine(
        install_run(1, install_start=None, install_per_day=None),
    ).run_replication(0).resource_stats["storage"].total_busy
    assert noop == pytest.approx(1.0)  # 仅 move 的 1h


def test_c9_truck_out_false_still_watchdogs_with_install_plan():
    """不装车时 wait_install/load 都被过滤，存梁位永不释放 → watchdog（含架梁计划）。"""
    cfg = install_run(10, install_start=100.0, install_per_day=1.0,
                      beds=1, storage_capacity=1, gantry_cranes=1)
    cfg = dataclasses.replace(cfg, scenario=cfg.scenario.override(truck_out=False))
    with pytest.raises(ModelTimeoutError):
        SimulationEngine(cfg).run_replication(0)


def test_c9_install_params_must_pair():
    from .conftest import const_run
    cfg = const_run(1)
    bad = dataclasses.replace(cfg, scenario=cfg.scenario.override(install_start=100.0))
    with pytest.raises(ModelConfigError):
        SimulationEngine(bad)


# ----------------------------------------------------------------------
# 架梁考核
# ----------------------------------------------------------------------

def test_c9_meet_install_all_ok():
    res = run_scenario(install_run(4, install_start=300.0, install_per_day=2.0))
    assert res.stats.meet_install_pct == 1.0


def test_c9_meet_install_none_when_no_install():
    res = run_scenario(install_run(2, install_start=None, install_per_day=None))
    assert res.stats.meet_install_pct is None


def test_c9_meet_install_zero_when_late():
    """架梁时刻已过去（install_h=0 < 产成 110）→ 0%。"""
    res = run_scenario(install_run(1, install_start=0.0, install_per_day=1.0))
    assert res.stats.meet_install_pct == 0.0


def test_c9_report_contains_install_lines():
    res = run_scenario(install_run(4, install_start=300.0, install_per_day=2.0))
    rep = text_report(res, install_run(4, install_start=300.0, install_per_day=2.0))
    assert "架梁满足率" in rep and "架梁计划" in rep and "架梁(h)" in rep


# ----------------------------------------------------------------------
# 数据 IO：CSV / TOML 透传 install_h
# ----------------------------------------------------------------------

def test_c9_csv_install_h_roundtrip(tmp_path):
    dem = attach_install_plan(make_demand(3), start_h=100.0, per_day=1.0)
    p = tmp_path / "d.csv"
    save_demand_csv(dem, p)
    loaded = load_demand_csv(p)
    assert [d.install_h for d in loaded] == [100.0, 124.0, 148.0]


def test_c9_csv_without_install_column_still_reads(tmp_path):
    p = tmp_path / "old.csv"
    p.write_text("beam_id,beam_type,qty,release_time,due_h\nB32-001,B32,,0,700\n",
                 encoding="utf-8")
    loaded = load_demand_csv(p)
    assert loaded[0].install_h is None  # 旧文件缺列仍可读


def test_c9_toml_install_h_roundtrip(tmp_path):
    cfg = install_run(3, install_start=200.0, install_per_day=2.0)
    p = tmp_path / "c.toml"
    cfg.to_toml(p)
    loaded = RunConfig.from_toml(p)
    assert loaded.routes == cfg.routes                       # wait_until 序列化保真
    assert [d.install_h for d in loaded.demand] == [d.install_h for d in cfg.demand]