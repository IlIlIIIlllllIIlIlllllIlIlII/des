"""方案总评：指标、卡点、阻塞链、风险、建议，以及 report.txt/json 接入。"""
from __future__ import annotations

import json

from beamyard.config import BeamTypeDef, LineDef, RunConfig, ScenarioParams
from beamyard.data import BeamItem
from beamyard.evaluate import evaluate_scenario, evaluation_lines, resource_display_name
from beamyard.model import ReplicationOutput
from beamyard.monitor import OccRecord, ResourceStats, WaitRecord
from beamyard.scenarios import CompletionStats, ScenarioResult, save_results


def _cfg() -> RunConfig:
    return RunConfig(
        scenario=ScenarioParams(
            name="t", replications=1,
            resource_labels={"form4": "模板", "cure4": "养护棚",
                             "top_jig_30_box": "30m小箱梁 顶板胎架",
                             "bed": "移动台座"}),
        demand=(BeamItem("B1", "T"),),
        lines={"L01": LineDef(
            line_id="L01", display_name="1号产线", zone="Z1",
            stations=("form4", "cure4"), storage=("storage3",),
            pallet_pool="pallet_Z1_30_box")},
        # line_buffer 领取台座不占池槽；池的 job_count=0 不代表闲置。
        mover_pools={"pallet_Z1_30_box": ("p1",)},
        beam_types={"T": BeamTypeDef(key="T", label="30m小箱梁", line="L01", qty=1)},
    )


def _rs(res: str, cap: int, util: float, jobs: int, wait: float,
        qavg: float = 0.0, qmax: int = 0, peak: int = 1) -> ResourceStats:
    return ResourceStats(
        resource=res, cap=cap, utilization=util, job_count=jobs,
        total_busy=util * 100.0, avg_wait=wait, max_wait=wait,
        p95_wait=wait, queue_avg=qavg, queue_max=qmax, peak_concurrent=peak)


def _result() -> ScenarioResult:
    cfg = _cfg()
    out = ReplicationOutput(
        rep_index=0, makespan_h=100.0,
        beam_times=(("B1", 100.0, 100.0),),
        resource_stats={
            "form4": _rs("form4", 1, 0.99, 1, 55.0, 0.7, 1),
            "cure4": _rs("cure4", 1, 1.0, 1, 44.0, 0.6, 1),
            "top_jig_30_box": _rs("top_jig_30_box", 1, 0.99, 1, 17800.0, 247.0, 499),
            "bed": _rs("bed", 16, 0.14, 1, 0.0, 0.0, 0, 3),
            # 容量>0 但一次都没用过：应进 UNUSED_RESOURCES 风险。
            "idle_resource": _rs("idle_resource", 1, 0.0, 0, 0.0),
            # 移动体池：job_count=0 是正常口径，不进"从未使用"。
            "pallet_Z1_30_box": _rs("pallet_Z1_30_box", 4, 0.0, 0, 0.0),
        },
        steps=(),
        occupancy=(OccRecord("top_jig_30_box", "B1", 0.0, 10.0),
                   OccRecord("form4", "B1", 0.0, 10.0)),
        waits=(WaitRecord("form4", "B1", "bind_top", 0.0, 10.0),),
    )
    stats = CompletionStats(
        n=1, mean=100.0, sd=0.0, ci_lo=0.0, ci_hi=0.0,
        min_=100.0, max_=100.0, p10=100.0, p50=100.0, p90=100.0)
    return ScenarioResult(scenario=cfg.scenario, rep_outputs=(out,), stats=stats, cfg=cfg)


def test_resource_display_name():
    cfg = _cfg()
    assert resource_display_name(cfg, "form4") == "1号产线 · 模板"
    assert resource_display_name(cfg, "cure4") == "1号产线 · 养护棚"
    assert resource_display_name(cfg, "storage3") == "存梁台座 3"
    assert resource_display_name(cfg, "pallet_Z1_30_box") == "1号产线 · 台座池"
    assert resource_display_name(cfg, "top_jig_30_box") == "30m小箱梁 顶板胎架"
    assert resource_display_name(cfg, "bed") == "移动台座（槽位）"


def test_evaluation_has_bottleneck_and_blocking_chain():
    ev = evaluate_scenario(_result())
    assert ev["grade"] == "C"
    assert ev["metrics"]["planned_qty"] == 1
    assert ev["metrics"]["produced_qty"] == 1
    # 卡点里既要有产能卡点，也要标出"被 form4 堵住的胎架"。
    by_key = {b["resource"]: b for b in ev["bottlenecks"]}
    assert "form4" in by_key and "capacity" in by_key["form4"]["kinds"]
    top = by_key["top_jig_30_box"]
    assert "blocked" in top["kinds"]
    assert top["blocked_by"] == "form4"
    assert top["blocked_h"] == 10.0
    # 阻塞链直接可读。
    link = ev["blocking_links"][0]
    assert link["wait_for"] == "form4"
    assert link["blocked"] == "top_jig_30_box"
    assert link["hours"] == 10.0
    assert link["blocked_name"] == "30m小箱梁 顶板胎架"


def test_evaluation_risks_and_text():
    ev = evaluate_scenario(_result())
    codes = {r["code"] for r in ev["risks"]}
    assert "LOW_REPS" in codes
    assert "UNUSED_RESOURCES" in codes
    unused_text = next(r["text"] for r in ev["risks"]
                       if r["code"] == "UNUSED_RESOURCES")
    assert "台座池" not in unused_text, unused_text
    lines = evaluation_lines(ev)
    text = "\n".join(lines)
    assert "-- 方案总评 --" in text
    assert "卡点：" in text
    assert "阻塞链" in text
    assert "1号产线 · 模板" in text
    # 结论行不重复“关注：关注：”
    assert "关注：" not in ev["headline"]


def test_report_txt_and_json_include_evaluation(tmp_path):
    from beamyard.analyze import text_report
    sr = _result()
    txt = text_report(sr, sr.cfg)
    assert "-- 方案总评 --" in txt
    assert "卡点：" in txt
    p = tmp_path / "report.json"
    save_results([sr], str(p))
    data = json.loads(p.read_text(encoding="utf-8"))
    one = data["results"][0]
    assert one["evaluation"]["grade"] == "C"
    assert one["evaluation"]["bottlenecks"]
    # 严格 JSON：NaN 不能写出去
    raw = p.read_text(encoding="utf-8")
    assert "NaN" not in raw
