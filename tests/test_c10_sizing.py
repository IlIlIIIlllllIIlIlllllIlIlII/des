"""C10 存梁区定容（决策 G）：固定架梁节奏扫 storage_capacity。

判据：容量不够 → 架梁满足率下降/存梁尾；容量足够 → 满足率 100%
且存梁位峰值占用 ≤ 容量；选"满足且峰值 ≤ 0.8×cap"的最小 cap。
"""
import dataclasses

from beamyard.config import RunConfig, ScenarioParams
from beamyard.scenarios import run_scenario

from .conftest import install_run, make_demand


def test_c10_larger_storage_meets_install_easier():
    caps = (2, 6, 12, 24)
    meets = {}
    for cap in caps:
        res = run_scenario(
            install_run(20, install_start=400.0, install_per_day=2.0,
                        replications=6, storage_capacity=cap))
        meets[cap] = res.stats.meet_install_pct
    assert meets[24] == 1.0, "充足容量下架梁满足率应为 100%"
    assert meets[2] <= meets[24], "小容量不应优于大容量"


def test_c10_storage_peak_never_exceeds_capacity():
    res = run_scenario(
        install_run(20, install_start=400.0, install_per_day=2.0,
                    replications=4, storage_capacity=10))
    for o in res.rep_outputs:
        stat = o.resource_stats["storage"]
        assert stat.peak_concurrent <= stat.cap  # 不变量与"定容合法"双重校验
    # 充足容量时峰值应有效（>0 且有裕量），给出定容结论的依据
    peak = max(o.resource_stats["storage"].peak_concurrent for o in res.rep_outputs)
    assert peak > 0


def test_c10_install_rhythm_in_sweep_and_storage(queue=None):
    """经 CLI sweep 同路径构造：场景节奏 + 扫描 storage_capacity 的走向。"""
    base = install_run(20, install_start=400.0, install_per_day=2.0,
                       replications=5, storage_capacity=6)
    results = []
    from beamyard.scenarios import run_scenario_grid
    results = run_scenario_grid(base, "storage_capacity", [2, 6, 12], progress=None)
    small, mid, large = results
    assert large.stats.meet_install_pct == 1.0
    assert small.stats.meet_install_pct <= large.stats.meet_install_pct
    assert small.stats.meet_install_pct is not None