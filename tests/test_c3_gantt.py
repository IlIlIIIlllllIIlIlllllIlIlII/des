"""C3 甘特图（自动化的部分；"目测"靠最终渲染的 PNG 人工复核）。

程序化断言：
- 每片梁的 step 区间严格有序不重叠（同梁不会同时做两件事）；
- "资源通道无重叠"：所有 occ 区间经并发峰值 ≤ 容量 的机器断言检验（C2 兜底）；
- 甘特图 PNG 渲染成功且非空。
"""
import os

from beamyard.analyze import plot_gantt
from beamyard.model import SimulationEngine

from .conftest import const_run, make_demand


def _steps_of(out):
    return out.steps


def test_c3_per_beam_step_intervals_ordered_no_overlap():
    cfg = const_run(6, beds=2, form_sets=2, storage_capacity=4)
    out = SimulationEngine(cfg).run_replication(0)
    from collections import defaultdict

    by_beam: dict[str, list] = defaultdict(list)
    for rec in out.steps:
        by_beam[rec.beam_id].append(rec)
    assert by_beam, "应有 step 明细"
    for beam, recs in by_beam.items():
        recs.sort(key=lambda r: r.start)
        for prev, cur in zip(recs, recs[1:]):
            assert prev.end <= cur.start + 1e-9, \
                f"{beam}: step {prev.step}([{prev.start},{prev.end}]) 与 {cur.step}" \
                f"(start={cur.start}) 发生重叠"


def test_c3_per_beam_no_concurrent_step():
    """同一梁任意时刻只在一个工序中（含等待）。"""
    cfg = const_run(6, beds=2, form_sets=2, storage_capacity=4)
    out = SimulationEngine(cfg).run_replication(0)
    intervals = [(r.beam_id, r.start, r.end) for r in out.steps]
    import bisect
    for i, (beam, s, e) in enumerate(intervals):
        for j, (beam2, s2, e2) in enumerate(intervals):
            if i == j or beam != beam2:
                continue
            if s < e2 and s2 < e:  # 真重叠
                # 同一梁两个 step 只在端点相接是允许的，不得内部交叠
                assert sorted([(s2, e2), (s, e)])[0][1] <= sorted([(s2, e2), (s, e)])[1][0] + 1e-9, \
                    f"{beam}: 同梁并发 step 区间 {[s, e]} vs {[s2, e2]}"


def test_c3_gantt_png_renders(tmp_path):
    cfg = const_run(10, beds=2, form_sets=2, storage_capacity=4)
    out = SimulationEngine(cfg).run_replication(0)
    order = [d.beam_id for d in cfg.demand]
    png = str(tmp_path / "gantt.png")
    plot_gantt(out.steps, png, order=order, max_beams=10)
    assert os.path.exists(png)
    assert os.path.getsize(png) > 5000, "甘特图 PNG 过小，疑似渲染失败"


def test_c3_all_steps_progress_within_makespan(cfg_use=None):
    """任何 step 的 end 都不超过 makespan（细节与整体口径一致）。"""
    from beamyard.config import RunConfig, ScenarioParams
    cfg = RunConfig(
        scenario=ScenarioParams(name="c3", beds=2, form_sets=2,
                                storage_capacity=4, replications=1,
                                collect_detail=True, completion_event="ship"),
        routes=const_run().routes,
        demand=make_demand(10),
    )
    out = SimulationEngine(cfg).run_replication(0)
    for rec in out.steps:
        assert rec.end <= out.makespan_h + 1e-9, \
            f"step {rec.step} 结束 {rec.end} 超过 makespan {out.makespan_h}"