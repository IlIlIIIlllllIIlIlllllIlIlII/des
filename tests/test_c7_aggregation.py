"""C7 聚合健全性。

- 合成样本：min ≤ p10 ≤ p50 ≤ p90 ≤ max；CI 半宽随 n 增大而收窄；
- 真实运行双挂钩：CompletionStats 各字段落在合理区间。
"""
import statistics

from beamyard.config import ScenarioParams
from beamyard.scenarios import completion_stats, run_scenario

from .conftest import const_run, make_demand


def _gauss_sample(seed: int, n: int, mean: float = 100.0, sd: float = 8.0) -> list[float]:
    rng = __import__("random").Random(seed)
    return [rng.gauss(mean, sd) for _ in range(n)]


def test_c7_order_statistics_with_sample():
    s = completion_stats(_gauss_sample(1, 200))
    assert s.min_ <= s.p10 <= s.p50 <= s.p90 <= s.max_
    assert s.n == 200
    assert 0.0 < s.sd < 10.0
    assert s.ci_lo < s.mean < s.ci_hi
    assert s.min_ <= s.mean <= s.max_


def test_c7_ci_half_width_narrows_with_n():
    small = completion_stats(_gauss_sample(2, 8))
    large = completion_stats(_gauss_sample(3, 64))
    hw_small = small.ci_hi - small.mean
    hw_large = large.ci_hi - large.mean
    assert hw_large < hw_small, "CI 半宽应随 n 增大而收窄"


def test_c7_real_scenario_stats_sane():
    from beamyard.config import RunConfig

    cfg = RunConfig(
        scenario=ScenarioParams(
            name="c7", beds=2, form_sets=2, storage_capacity=4,
            replications=6, collect_detail=False, completion_event="storage",
        ),
        routes=const_run().routes,
        demand=make_demand(10),
    )
    res = run_scenario(cfg)
    s = res.stats
    samples = [o.makespan_h for o in res.rep_outputs]
    assert s.n == 6
    assert s.min_ == min(samples) and s.max_ == max(samples)
    assert s.min_ <= s.p10 <= s.p50 <= s.p90 <= s.max_
    assert abs(s.mean - statistics.mean(samples)) < 1e-9
    assert s.ci_lo <= s.mean <= s.ci_hi