"""watchdog 上界必须随梁数增长（真实梁场 489 片/线暴露的 bug）。

旧实现 `worst = max(worst, total)` 只取单片最坏值：100 片梁的上界和 1 片一样，
于是 489 片在 ~5755h 就被误判成死锁。这里是牙。
"""
from __future__ import annotations

from beamyard.config import RunConfig, ScenarioParams, StepDef
from beamyard.data import BeamItem
from beamyard.model import SimulationEngine


def _cfg(n: int) -> RunConfig:
    return RunConfig(
        scenario=ScenarioParams(replications=1),
        routes={"B32": (StepDef("a", 10.0),)},
        demand=tuple(BeamItem(f"B32-{i:03d}", "B32") for i in range(1, n + 1)),
    )


def test_guard_scales_with_demand():
    g1 = SimulationEngine(_cfg(1))._guard_h()
    g100 = SimulationEngine(_cfg(100))._guard_h()
    # 增量（去掉固定余量 5000）必须随梁数增长；旧实现两者相等
    inc1 = g1 - 5000.0
    inc100 = g100 - 5000.0
    assert inc100 > inc1 * 50, \
        f"watchdog 不随梁数增长：1 片={g1}, 100 片={g100}"
    # 下界：串行最坏 100×10h，留 5 倍 + 5000 余量
    assert g100 >= 100 * 10.0 * 5.0
