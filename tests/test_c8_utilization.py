"""C8 利用率合理性：单梁、常数节拍下手工重算 bed/form 利用率并核对。

bed 在 formwork 步开始获取，跨 浇筑/养护 持有，strip 步开始时释放：
    占用时长 = formwork + pour + cure + strip = 12+5+48+7 = 72h
W = makespan(单梁, ship) = 111h，cap=1 → U = 72/111。
"""
from beamyard.model import SimulationEngine


def test_c8_single_beam_bed_utilization(single_const_run):
    out = SimulationEngine(single_const_run).run_replication(0)
    stat = out.resource_stats["bed"]
    expect = 72.0 / 111.0  # (formwork+pour+cure+strip) / makespan
    assert stat.utilization == pytest_approx(expect), \
        f"bed 利用率手工计算 {expect:.4f}，实际 {stat.utilization}"


def test_c8_form_utilization_same_as_bed(single_const_run):
    out = SimulationEngine(single_const_run).run_replication(0)
    assert out.resource_stats["form"].utilization == pytest_approx(72.0 / 111.0)


def test_c8_utilization_range_all_resources(single_const_run):
    out = SimulationEngine(single_const_run).run_replication(0)
    for key, stat in out.resource_stats.items():
        assert 0.0 <= stat.utilization <= 1.0, f"{key} 利用率越界 {stat.utilization}"


def pytest_approx(x: float):
    import pytest
    return pytest.approx(x, abs=1e-6)