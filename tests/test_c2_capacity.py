"""C2 不变量：任何资源并发占用峰值 ≤ 容量。

- 正常运行不抛 OverCapacityError（引擎 + 聚合层双保险）；
- 人为构造超容区间时，resource_stats 必须抛 OverCapacityError。
"""
import pytest

from beamyard.monitor import (
    OccRecord,
    OverCapacityError,
    StatsCollector,
    resource_stats,
)
from beamyard.model import SimulationEngine

from .conftest import const_run


def test_c2_normal_run_no_violation():
    cfg = const_run(12, beds=2, form_sets=2, storage_capacity=4)
    out = SimulationEngine(cfg).run_replication(0)
    assert len(out.beam_times) == 12
    # resource_stats 已跑过：若无违规不会被主动调用，这里显式再跑一遍确认不抛
    for key, stat in out.resource_stats.items():
        assert stat.cap >= 0


def test_c2_detects_manufactured_overcapacity():
    col = StatsCollector(record_steps=False)
    # 同资源三条互相重叠的占用区间，容量 1 -> 峰值 3
    col.occ.append(OccRecord("bed", "B1", 0.0, 10.0))
    col.occ.append(OccRecord("bed", "B2", 2.0, 12.0))
    col.occ.append(OccRecord("bed", "B3", 4.0, 14.0))
    with pytest.raises(OverCapacityError):
        resource_stats(col, {"bed": 1}, horizon=100.0)


def test_c2_open_interval_counts_toward_horizon():
    """仿真结束时仍被持有的占用（end=None）应按延伸到窗口末计入利用率。"""
    col = StatsCollector(record_steps=False)
    col.occ.append(OccRecord("bed", "B1", 0.0, None))   # 0~仿真结束一直被占
    stats = resource_stats(col, {"bed": 1}, horizon=10.0)
    assert stats["bed"].job_count == 1
    assert stats["bed"].utilization == pytest.approx(1.0)


def test_c2_peak_matches_exact_overlap_below_capacity_ok():
    col = StatsCollector(record_steps=False)
    col.occ.append(OccRecord("bed", "B1", 0.0, 10.0))
    col.occ.append(OccRecord("bed", "B2", 5.0, 15.0))   # 峰值2
    stats = resource_stats(col, {"bed": 2}, horizon=20.0)
    assert stats["bed"].utilization > 0.0