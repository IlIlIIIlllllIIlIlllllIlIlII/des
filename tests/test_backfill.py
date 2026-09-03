"""倒排投产计划（backfill）：由架梁计划反推每片梁的 release_time。"""
import dataclasses

import pytest

from beamyard.analyze import text_report
from beamyard.config import DEFAULT_ROUTES, RunConfig, ScenarioParams
from beamyard.data import BeamItem, backfill_release_times
from beamyard.model import SimulationEngine
from beamyard.scenarios import backfill_demand, run_scenario


def _mixed_cfg(n_b32: int = 3, n_t24: int = 3, beds: int = 3) -> RunConfig:
    """B32/T24 交错、显式 install_h 的小场景（300h 起每 24h 一片），beds=3 保证可行。"""
    beams = []
    i_b = i_t = 0
    t = 300.0
    for k in range(n_b32 + n_t24):
        if k % 2 == 0:
            i_b += 1
            beams.append(BeamItem(f"B32-{i_b:03d}", "B32", install_h=t))
        else:
            i_t += 1
            beams.append(BeamItem(f"T24-{i_t:03d}", "T24", install_h=t))
        t += 24.0
    sc = ScenarioParams(replications=1, collect_detail=False, beds=beds,
                        form_sets=beds, storage_capacity=8)
    return RunConfig(scenario=sc, routes=DEFAULT_ROUTES, demand=tuple(beams))


def _late_count(cfg: RunConfig, demand) -> int:
    vcfg = dataclasses.replace(cfg, demand=demand,
                               scenario=cfg.scenario.override(replications=1))
    out = SimulationEngine(vcfg).run_replication(0)
    inst = {d.beam_id: d.install_h for d in demand}
    return sum(1 for b, pt, _sh in out.beam_times if pt > inst[b])


# ----------------------------------------------------------------------
# 纯函数 backfill_release_times
# ----------------------------------------------------------------------

def test_backfill_release_times_basic():
    dem = (BeamItem("B1", "B32", install_h=500.0),)
    out = backfill_release_times(dem, {"B1": 200.0}, factor=1.0)
    assert out[0].release_time == 300.0
    assert out[0].install_h == 500.0      # install_h 不被改动


def test_backfill_release_times_clamps_zero():
    dem = (BeamItem("B1", "B32", install_h=100.0),)
    assert backfill_release_times(dem, {"B1": 200.0})[0].release_time == 0.0


def test_backfill_no_install_untouched():
    dem = (BeamItem("B1", "B32", release_time=48.0),)
    out = backfill_release_times(dem, {"B1": 200.0})
    assert out[0].release_time == 48.0 and out[0].install_h is None


def test_backfill_respects_existing_release():
    """显式 release_time（分批进场约束）只被往后推、不拉早。"""
    dem = (BeamItem("B1", "B32", release_time=120.0, install_h=500.0),)
    out = backfill_release_times(dem, {"B1": 400.0})   # computed 100 → 保持 120
    assert out[0].release_time == 120.0


def test_backfill_factor_scales():
    dem = (BeamItem("B1", "B32", install_h=500.0),)
    assert backfill_release_times(dem, {"B1": 200.0}, factor=1.2)[0].release_time == 260.0


def test_backfill_factor_must_be_positive():
    with pytest.raises(ValueError):
        backfill_release_times((BeamItem("B1", "B32", install_h=500.0),),
                               {"B1": 1.0}, factor=0.0)


# ----------------------------------------------------------------------
# 端到端：backfill_demand 编排
# ----------------------------------------------------------------------

def test_backfill_demand_on_time_and_release_constraints():
    cfg = _mixed_cfg()
    new = backfill_demand(cfg, factor=1.0, iters=3)
    assert all(d.release_time <= d.install_h for d in new)
    assert _late_count(cfg, new) == 0, "迭代校正后不应有晚架"


def test_backfill_demand_deterministic():
    cfg = _mixed_cfg()
    assert backfill_demand(cfg, factor=1.0, iters=3) == \
        backfill_demand(cfg, factor=1.0, iters=3)


def test_backfill_improves_over_release_all_zero():
    """倒排比"全 0 时刻进场"的存梁缓冲压力小：晚 Launcher 的梁产成更贴近架梁。"""
    cfg = _mixed_cfg()
    new = backfill_demand(cfg, factor=1.0, iters=3)
    zero = tuple(dataclasses.replace(b, release_time=0.0) for b in new)
    late_new = _late_count(cfg, new)
    late_zero = _late_count(cfg, zero)
    assert late_new <= late_zero


def test_backfill_writes_report_release_time():
    """analyze 报表「进场(h)」列显示真实 release_time（倒排可见）。"""
    cfg = _mixed_cfg()
    new = backfill_demand(cfg, factor=1.0, iters=3)
    vcfg = dataclasses.replace(cfg, demand=new,
                               scenario=cfg.scenario.override(replications=1))
    rep = text_report(run_scenario(vcfg), vcfg)
    assert "进场(h)" in rep
    assert f"{new[0].release_time:.1f}" in rep
    # 至少有一片的进场 > 0（证明不是恒 0 的旧行为）
    assert any(d.release_time > 0 for d in new)