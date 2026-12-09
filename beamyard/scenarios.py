"""多复现 + 参数扫描 + 结果聚合。

每个"方案"（ScenarioResult）= 同一 ScenarioParams 下 n 次复现（蒙特卡洛）的聚合。
聚合指标（CompletionStats）：
    mean / sd / 95% 置信区间（n<30 用 t 分布 / n>=30 用 z≈1.96）
    p10 / p50 / p90 / min / max + 按期完成率 meet_due_pct
"""
from __future__ import annotations

import dataclasses
import math
import random
from dataclasses import dataclass, field
from typing import Callable, Optional, Sequence

from .config import RunConfig, ScenarioParams
from .model import ReplicationOutput, SimulationEngine

__all__ = [
    "CompletionStats",
    "ScenarioResult",
    "run_scenario",
    "run_scenario_grid",
    "backfill_demand",
    "completion_stats",
    "recommend",
    "save_results",
]

# t_{df,0.975} 表（df=1..29）；df>=30 用 z=1.96
_T95 = {
    1: 12.706, 2: 4.303, 3: 3.182, 4: 2.776, 5: 2.571,
    6: 2.447, 7: 2.365, 8: 2.306, 9: 2.262, 10: 2.228,
    11: 2.201, 12: 2.179, 13: 2.160, 14: 2.145, 15: 2.131,
    16: 2.120, 17: 2.110, 18: 2.101, 19: 2.093, 20: 2.086,
    21: 2.080, 22: 2.074, 23: 2.069, 24: 2.064, 25: 2.060,
    26: 2.056, 27: 2.052, 28: 2.048, 29: 2.045,
}
_Z95 = 1.96


def completion_stats(
    samples: Sequence[float],
    meet_due_pct: Optional[float] = None,
    meet_install_pct: Optional[float] = None,
) -> "CompletionStats":
    n = len(samples)
    if n == 0:
        raise ValueError("样本为空")
    s = sorted(samples)
    mean = sum(s) / n
    sd = math.sqrt(sum((x - mean) ** 2 for x in s) / max(1, n - 1)) if n > 1 else 0.0
    crit = (_T95[n - 1] if n < 30 else _Z95) if n > 1 else float("nan")
    half = crit * sd / math.sqrt(n) if n > 1 else float("nan")
    q = lambda f: s[min(n - 1, max(0, int(f * (n - 1))))]
    return CompletionStats(
        n=n,
        mean=mean,
        sd=sd,
        ci_lo=mean - half,
        ci_hi=mean + half,
        min_=s[0],
        max_=s[-1],
        p10=q(0.10),
        p50=q(0.50),
        p90=q(0.90),
        meet_due_pct=meet_due_pct,
        meet_install_pct=meet_install_pct,
    )


@dataclass(frozen=True)
class CompletionStats:
    n: int
    mean: float
    sd: float
    ci_lo: float
    ci_hi: float
    min_: float
    max_: float
    p10: float
    p50: float
    p90: float
    meet_due_pct: Optional[float] = None      # 自定工期考核：produce/ship ≤ due_h
    meet_install_pct: Optional[float] = None  # 架梁考核：produce(移梁完) ≤ install_h


@dataclass(frozen=True)
class ScenarioResult:
    scenario: ScenarioParams
    rep_outputs: tuple[ReplicationOutput, ...]
    stats: CompletionStats
    # 完整配置（含 lines/beam_types/demand）：KPI 聚合需要归属表。
    # 老调用方手工构造 ScenarioResult 时可以不传，`save_results` 会跳过 kpis。
    cfg: Optional[RunConfig] = None


# --------------------------------------------------------------------------

def _due_of(cfg: RunConfig) -> Optional[float]:
    """全体梁的考核截止口径：最大 due_h；无则 None。"""
    dues = [d.due_h for d in cfg.demand if d.due_h is not None]
    return max(dues) if dues else None


def _beam_in_due(cfg: RunConfig, out: ReplicationOutput) -> bool:
    """本复现是否所有梁都在各自 due 内完成（按 completion_event 口径）。"""
    by_id = {bt[0]: bt for bt in out.beam_times}  # bt = (beam_id, produce, ship)
    pick = 2 if cfg.scenario.completion_event == "ship" else 1
    for item in cfg.demand:
        if item.due_h is None:
            continue
        if by_id[item.beam_id][pick] > item.due_h:
            return False
    return True


def _beam_on_install(cfg: RunConfig, out: ReplicationOutput) -> bool:
    """本复现是否所有梁都在各自架梁时刻前产成（produce ≤ install_h）。"""
    by_id = {bt[0]: bt for bt in out.beam_times}  # produce = bt[1]
    for item in cfg.demand:
        if item.install_h is None:
            continue
        if by_id[item.beam_id][1] > item.install_h:
            return False
    return True


def run_scenario(
    cfg: RunConfig,
    progress: Optional[Callable[[int, int], None]] = None,
) -> ScenarioResult:
    """在给定 RunConfig 下跑 scenario.replications 次独立复现并聚合。"""
    # 入口归一化：把场景级架梁节奏并进 demand（与引擎一致，保证考核口径统一）
    if cfg.scenario.install_start is not None or cfg.scenario.install_per_day is not None:
        from .data import attach_install_plan
        demand = attach_install_plan(
            cfg.demand, cfg.scenario.install_start, cfg.scenario.install_per_day)
        cfg = dataclasses.replace(cfg, demand=demand)

    n = cfg.scenario.replications
    outputs: list[ReplicationOutput] = []
    due = _due_of(cfg)
    ok = 0
    has_install = any(d.install_h is not None for d in cfg.demand)
    ok_install = 0
    for r in range(n):
        engine = SimulationEngine(cfg, random.Random(cfg.scenario.seed + r))
        out = engine.run_replication(r)
        outputs.append(out)
        if due is not None and _beam_in_due(cfg, out):
            ok += 1
        if has_install and _beam_on_install(cfg, out):
            ok_install += 1
        if progress:
            progress(r + 1, n)
    samples = [o.makespan_h for o in outputs]
    stats = completion_stats(
        samples,
        meet_due_pct=(ok / n if due is not None else None),
        meet_install_pct=(ok_install / n if has_install else None),
    )
    return ScenarioResult(scenario=cfg.scenario, rep_outputs=tuple(outputs),
                          stats=stats, cfg=cfg)


def backfill_demand(
    cfg: RunConfig,
    factor: float = 1.0,
    iters: int = 3,
    margin: float = 0.2,
) -> tuple:
    """倒排投产计划：由架梁计划反推每片梁的 release_time（含排队校准 + 迭代修正）。

    流程：
      1) 基线：用当前 dispatch 跑 1 次"release 全 0"满负荷仿真 → 各梁实测产成耗时 span
         （含资源排队）；倒排 release = max(现有, max(0, install_h − span×factor))；
      2) 迭代修正：错峰投放会重排资源竞争（晚放行的急件可能被早放行的缓件堵住），
         每轮跑当前计划，把迟到梁的 release 提前 超期量×(1+margin) 小时——release
         只许更早、有下界 0 → 单调收敛到不再晚架（默认 3 轮即收敛；margin 是加速超调）。
    返回倒排后的 demand（install_h 已补齐、release_time 已设置）。基线同 seed 可复现。
    提示：与 dispatch='edd'（资源按紧急度派工）搭配，急件可少依赖这种提前量补偿。
    """
    from .data import attach_install_plan, backfill_release_times

    zero = dataclasses.replace(
        cfg, scenario=cfg.scenario.override(replications=1, collect_detail=False),
        demand=tuple(dataclasses.replace(b, release_time=0.0) for b in cfg.demand))
    base = run_scenario(zero)
    spans = {bid: pt for bid, pt, _ship in base.rep_outputs[0].beam_times}
    dem = attach_install_plan(
        cfg.demand, cfg.scenario.install_start, cfg.scenario.install_per_day)
    plan = backfill_release_times(dem, spans, factor)
    if iters <= 0:
        return plan

    # 迭代修正（pass 数 = iters）：迟到的梁把 release 往前挪一个超期量（含 margin 超调）
    for _ in range(iters):
        vcfg = dataclasses.replace(
            cfg, demand=plan,
            scenario=cfg.scenario.override(replications=1, collect_detail=False))
        res = run_scenario(vcfg)
        produce = {b: pt for b, pt, _ship in res.rep_outputs[0].beam_times}
        changed = False
        newdem = []
        for d in plan:
            if d.install_h is not None:
                over = produce[d.beam_id] - d.install_h
                if over > 1e-9:                       # 迟到 → release 提前 over×(1+margin)
                    d = dataclasses.replace(
                        d, release_time=round(max(0.0, d.release_time - over * (1.0 + margin)), 2))
                    changed = True
            newdem.append(d)
        plan = tuple(newdem)
        if not changed:
            break
    return plan


def run_scenario_grid(
    base: RunConfig,
    vary_key: str,
    values: Sequence[object],
    progress: Optional[Callable[[object, int, int], None]] = None,
) -> list[ScenarioResult]:
    """参数扫描：对 vary_key 的每个取值生成一个方案（其余参数不变）。"""
    results: list[ScenarioResult] = []
    for v in values:
        params = base.scenario.override(**{vary_key: v})
        cfg = dataclasses.replace(base, scenario=params)
        res = run_scenario(cfg, progress=(lambda done, total, _v=v: progress(_v, done, total)) if progress else None)
        results.append(res)
    return results


def recommend(results: list[ScenarioResult], due_h: Optional[float] = None) -> ScenarioResult:
    """推荐一个方案：满足截止（默认每梁各自 due）前提下取 p90 最小。"""
    if not results:
        raise ValueError("方案列表为空")
    winners = results
    if due_h is not None:
        winners = [r for r in results if r.stats.p90 <= due_h]
        if not winners:
            winners = sorted(results, key=lambda r: r.stats.p90)[:1]
    return min(winners, key=lambda r: r.stats.p90)


def _json_safe(obj):
    """把**非有限数**（NaN / ±Inf）换成 `None`。

    严格 JSON 里**没有 `NaN` 这个字面量** —— `json.dump` 的 `allow_nan` 默认是 `True`，
    于是它会照样把裸 `NaN` 写出去，而**读的人不一定认得**（Python 的 `json.load` 认，
    `jq` / JS / **Godot 的 `JSON`** 都不认，直接解析失败）。

    这件事会踩到，是因为**缺省路径就产 NaN**：`completion_stats()` 在 `n < 2` 时
    把 `ci_lo/ci_hi` 设成 `float("nan")`（那是有意的 —— "样本太少，没有有效区间"），
    而前端的试运行**写死 `-r 1`**。所以只要导出一次 `report.json` 就撞上。
    """
    if isinstance(obj, dict):
        return {k: _json_safe(v) for k, v in obj.items()}
    if isinstance(obj, (list, tuple)):
        return [_json_safe(v) for v in obj]
    if isinstance(obj, float) and not math.isfinite(obj):
        return None
    return obj


def _kpis_of(r: ScenarioResult) -> dict:
    """按线/区/型的 KPI；没有 cfg 或没有复现结果时返回空 dict（旧结果兼容）。"""
    if r.cfg is None or not r.rep_outputs:
        return {}
    from .kpi import all_kpis
    return {"kpis": all_kpis(r.cfg, r.rep_outputs[0])}


def save_results(results: list[ScenarioResult], path: str, extra_keys: Optional[dict] = None) -> None:
    """把多方案结果导出为 JSON（含每方案聚合与骨架性的资源指标均值）。"""
    import json

    data: dict = {}
    if extra_keys:
        data["meta"] = extra_keys
    data["results"] = []
    for r in results:
        s = r.stats
        util = {}
        if r.rep_outputs and r.rep_outputs[0].resource_stats:
            keys = list(r.rep_outputs[0].resource_stats)
            for k in keys:
                vals = [o.resource_stats[k].utilization for o in r.rep_outputs]
                util[k] = round(sum(vals) / len(vals), 4)
        row = {
            "scenario": r.scenario.as_dict(),
            "completion": {
                "n": s.n, "mean_h": round(s.mean, 2), "sd_h": round(s.sd, 2),
                "ci95": [round(s.ci_lo, 2), round(s.ci_hi, 2)],
                "p10_h": round(s.p10, 2), "p50_h": round(s.p50, 2), "p90_h": round(s.p90, 2),
                "meet_due_pct": s.meet_due_pct,
                "meet_install_pct": s.meet_install_pct,
            },
            "mean_utilization": util,
            **_kpis_of(r),
        }
        # 方案总评：有完整配置和复现明细才算；老调用方手工构造的结果跳过。
        if r.cfg is not None and r.rep_outputs:
            from .evaluate import evaluate_scenario
            row["evaluation"] = evaluate_scenario(r, r.cfg)
        data["results"].append(row)
    with open(path, "w", encoding="utf-8") as f:
        # ⚠ **必须过 `_json_safe`** —— 理由见那个函数的注释：`allow_nan` 默认为 True，
        # 裸 `NaN` 会让严格 JSON 的读方（`jq` / JS / Godot）**整个文件读不出来**。
        json.dump(_json_safe(data), f, ensure_ascii=False, indent=2)