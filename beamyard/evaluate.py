"""方案总评：把一次运行的指标压成"能不能交、卡在哪、有什么风险、先改什么"。

**只做解释，不改模型。** 数据全部来自 `ScenarioResult`（`completion` 统计、
`resource_stats`、首轮 `waits/occupancy`、`kpi` 归属表），不重新跑仿真。

三条卡点口径（缺一不可）：

  · 产能卡点：活跃窗口利用率 / 峰值容量 / 队列 —— 谁限制节拍；
  · 等待热点：`avg_wait × job_count` —— 梁最常堵在哪；
  · 被堵卡点：等待 S 时仍占着 R 的时长（`S → R` 阻塞链）—— 谁占着资源空等。

只按"利用率最高"排会误判：xx 实测顶/底板胎架等待 17,853h，但其中
27,664h 是等 `form4` 时仍占着胎架 —— 根因在模板/养护，不在胎架本身。

等级是**解释性**的，不是精确评分：A 优 / B 良 / C 关注 / D 风险。
"""
from __future__ import annotations

from collections import defaultdict
from statistics import fmean
from typing import Optional

from .config import RunConfig
from .kpi import all_kpis
from .scenarios import ScenarioResult

__all__ = ["evaluate_scenario", "resource_display_name", "evaluation_lines"]

# 默认中文名；cfg.scenario.resource_labels 优先。
_DEFAULT_LABELS = {
    "bed": "移动台座",
    "pallet": "移动台座",
    "form": "模板",
    "cure": "养护棚",
    "storage": "存梁台座",
    "concrete_placer": "浇筑工位",
    "tension_jack": "张拉设备",
    "grout_machine": "压浆设备",
    "gantry": "龙门吊",
    "rebar_station": "钢筋加工区",
}

# 这些不是"工位/设备"资源，不进卡点榜；但可以出现在未使用风险里。
_SUPPORT_PREFIXES = ("parking_",)


def _is_support(key: str) -> bool:
    return key.startswith(_SUPPORT_PREFIXES)


def _is_segment(key: str) -> bool:
    return ":" in key


def _trailing_digits(key: str) -> str:
    out = ""
    for ch in reversed(key):
        if ch.isdigit():
            out = ch + out
        else:
            break
    return out


def resource_display_name(cfg: Optional[RunConfig], key: str) -> str:
    """资源给人看的中文名：线名 + 工位/池，不再把内部 key 拼在名字后面。

    与回放端 `TraceDoc.res_display_name()` 同一口径；后端报表/总评先算好，
    前端直接显示，避免两边各写一份命名规则。
    """
    labels = cfg.scenario.resource_labels if cfg is not None else {}
    label = labels.get(key, "")
    if not label:
        if key.startswith("storage"):
            label = "存梁台座"
        elif key.startswith("pallet_"):
            label = "台座池"
        elif key.startswith("gantry_"):
            label = "龙门吊"
        elif key.startswith(("top_jig_", "bottom_jig_")):
            label = "胎架"
        else:
            label = _DEFAULT_LABELS.get(key, key)
    if cfg is None:
        return label
    # 1) 工位：线名 + 类型；同线多个“移动台座”用键尾号区分。
    for ln in cfg.lines.values():
        if key not in ln.stations:
            continue
        line_name = ln.display_name or ln.line_id
        if label == "移动台座":
            digits = _trailing_digits(key)
            return f"{line_name} · 移动台座 {digits}" if digits else f"{line_name} · 移动台座"
        return f"{line_name} · {label}"
    # 2) 存梁位：存梁台座 2 / 3 / 4；无尾号的叫“存梁台座”。
    if key.startswith("storage") and key != "storage":
        suf = key[len("storage"):]
        if suf.isdigit():
            return f"{label} {suf}"
    # 3) 台座池：线名 + 台座池。
    for ln in cfg.lines.values():
        if key == ln.pallet_pool:
            line_name = ln.display_name or ln.line_id
            return f"{line_name} · 台座池"
    # 4) 龙门吊池：gantry_Z1 → 龙门吊（Z1）。
    if key.startswith("gantry_"):
        return f"龙门吊（{key[len('gantry_'):]}）"
    # 5) 抽象台座槽位与 bed 池。
    if key == "bed":
        return "移动台座（槽位）"
    return label


def _line_of(cfg: RunConfig, key: str) -> tuple[str, str]:
    """资源 → (line_id, zone)；找不到返回 ("","")。"""
    for ln in cfg.lines.values():
        if key in ln.stations or key in ln.storage or key == ln.pallet_pool \
                or key == ln.gantry_pool:
            return ln.line_id, ln.zone
    return "", ""


def _aggregate_resources(sr: ScenarioResult):
    """跨复现聚合资源指标；返回 {key: dict}（只含 job_count>0 的非段资源）。"""
    reps = [o for o in sr.rep_outputs if o.resource_stats]
    if not reps:
        return {}
    ref = reps[0].resource_stats
    out: dict[str, dict] = {}
    for key, first in ref.items():
        if _is_segment(key) or _is_support(key) or first.cap < 1 or first.job_count <= 0:
            continue
        vals = [o.resource_stats[key] for o in reps if key in o.resource_stats]
        if not vals:
            continue
        out[key] = {
            "cap": first.cap,
            "job_count": first.job_count,
            "utilization": fmean(v.utilization for v in vals),
            "avg_wait_h": fmean(v.avg_wait for v in vals),
            "p95_wait_h": fmean(v.p95_wait for v in vals),
            "queue_avg": fmean(v.queue_avg for v in vals),
            "queue_max": max(v.queue_max for v in vals),
            "peak_concurrent": max(v.peak_concurrent for v in vals),
            "wait_total_h": fmean(v.avg_wait for v in vals) * first.job_count,
        }
    return out


def _active_utilization(sr: ScenarioResult, cfg: RunConfig) -> dict[str, float]:
    """资源在**本线活跃窗口**里的利用率；没有归属的资源退回全局利用率。"""
    if not sr.rep_outputs:
        return {}
    k = all_kpis(cfg, sr.rep_outputs[0])
    out: dict[str, float] = {}
    for _lid, line in (k.get("by_line") or {}).items():
        for b in (line.get("bottlenecks") or []):
            key = str(b.get("resource", ""))
            if key:
                out[key] = float(b.get("active_utilization", b.get("utilization", 0.0)))
    return out


def _blocking(sr: ScenarioResult):
    """从首轮 waits/occupancy 算 `等待 S 时仍占着 R` 的时长。

    返回 (blocked_h, arcs, blocked_by)：arcs 是 `(S,R) -> 小时`。
    只统计非段资源；等待被取消（t_acquire=None）不计。
    """
    if not sr.rep_outputs:
        return {}, {}, {}
    out = sr.rep_outputs[0]
    occ: dict[str, list[tuple[float, float, str]]] = defaultdict(list)
    for o in out.occupancy:
        if _is_segment(o.resource) or _is_support(o.resource):
            continue
        end = o.end if o.end is not None else out.makespan_h
        if end > o.start:
            occ[o.beam_id].append((o.start, end, o.resource))
    blocked: dict[str, float] = defaultdict(float)
    arcs: dict[tuple[str, str], float] = defaultdict(float)
    for w in out.waits:
        if w.t_acquire is None or w.t_acquire <= w.t_request:
            continue
        s = w.resource
        if _is_segment(s) or _is_support(s):
            continue
        a, b = w.t_request, w.t_acquire
        for os, oe, r in occ.get(w.beam_id, ()):
            if r == s or os >= b or oe <= a:
                continue
            d = min(oe, b) - max(os, a)
            if d <= 0:
                continue
            blocked[r] += d
            arcs[(s, r)] += d
    best: dict[str, tuple[float, str]] = {}
    for (s, r), h in arcs.items():
        if h > best.get(r, (-1.0, ""))[0]:
            best[r] = (h, s)
    blocked_by = {r: s for r, (_h, s) in best.items()}
    return dict(blocked), dict(arcs), blocked_by


def _late_qty(cfg: RunConfig, sr: ScenarioResult) -> int:
    """按 due 统计逾期梁数；没有 due 返回 0。"""
    if not sr.rep_outputs or not cfg.demand:
        return 0
    by_id = {bt[0]: bt for bt in sr.rep_outputs[0].beam_times}
    pick = 2 if cfg.scenario.completion_event == "ship" else 1
    n = 0
    for item in cfg.demand:
        if item.due_h is None:
            continue
        bt = by_id.get(item.beam_id)
        if bt is not None and bt[pick] > item.due_h:
            n += 1
    return n


def _storage_peak(cfg: RunConfig, sr: ScenarioResult) -> tuple[int, int]:
    """(峰值占用, 总存梁位)；没有归属表返回 (0,0)。"""
    if not sr.rep_outputs:
        return 0, 0
    k = all_kpis(cfg, sr.rep_outputs[0])
    peak = 0
    slots = 0
    for _z, z in (k.get("by_zone") or {}).items():
        peak = max(peak, int(z.get("storage_peak_slot") or 0))
        slots = max(slots, int(z.get("storage_slots") or 0))
    return peak, slots


def _bottleneck_rows(sr: ScenarioResult, cfg: RunConfig) -> tuple[list[dict], list[dict]]:
    """返回 (bottlenecks, blocking_links)。"""
    res = _aggregate_resources(sr)
    if not res:
        return [], []
    active = _active_utilization(sr, cfg)
    blocked, arcs, blocked_by = _blocking(sr)
    names = {k: resource_display_name(cfg, k) for k in res}
    # 阻塞链里的资源也可能是没进 res 的（如 bed），补名字。
    for k in blocked:
        names.setdefault(k, resource_display_name(cfg, k))

    rows: list[dict] = []
    for key, d in res.items():
        au = min(1.0, active.get(key, d["utilization"]))
        rows.append({
            "resource": key,
            "display_name": names.get(key, key),
            **{k: (round(v, 4) if isinstance(v, float) else v)
               for k, v in d.items()},
            "active_utilization": round(au, 4),
            "blocked_h": round(blocked.get(key, 0.0), 1),
            "blocked_by": blocked_by.get(key, ""),
            "blocked_by_name": names.get(blocked_by.get(key, ""), ""),
        })

    # 产能卡点：活跃窗口利用率高且确有排队/等待；同档按总等待降序。
    cap_rows = sorted(
        [r for r in rows if r["active_utilization"] >= 0.90
         and (r["avg_wait_h"] > 0.5 or r["queue_avg"] > 0.05)],
        key=lambda r: (-r["active_utilization"], -r["wait_total_h"]))
    # 等待热点：总等待最长；已被产能卡点收录的也保留（前端按 resource 去重）。
    wait_rows = sorted(rows, key=lambda r: -r["wait_total_h"])
    # 被堵卡点：被下游堵住的时长最长。
    blocked_rows = sorted([r for r in rows if r["blocked_h"] > 0.0],
                          key=lambda r: -r["blocked_h"])

    out: list[dict] = []
    seen: set[str] = set()

    def is_capacity(r: dict) -> bool:
        return (r["active_utilization"] >= 0.90
                and (r["avg_wait_h"] > 0.5 or r["queue_avg"] > 0.05))

    def cap_reason(r: dict) -> str:
        return (f"利用率 {r['active_utilization']:.0%}，平均等待 {r['avg_wait_h']:.1f}h，"
                f"均队长 {r['queue_avg']:.2f}")

    def add(r: dict, kind: str, reason: str) -> None:
        if r["resource"] in seen:
            for old in out:
                if old["resource"] == r["resource"]:
                    if kind not in old["kinds"]:
                        old["kinds"].append(kind)
                    old["reasons"].append(reason)
                    if is_capacity(r) and "capacity" not in old["kinds"]:
                        old["kinds"].insert(0, "capacity")
                        old["reasons"].insert(0, cap_reason(r))
                    return
            return
        seen.add(r["resource"])
        item = dict(r)
        item["kinds"] = [kind]
        item["reasons"] = [reason]
        if is_capacity(r) and "capacity" not in item["kinds"]:
            item["kinds"].insert(0, "capacity")
            item["reasons"].insert(0, cap_reason(r))
        out.append(item)

    for r in cap_rows[:3]:
        add(r, "capacity",
            f"利用率 {r['active_utilization']:.0%}，平均等待 {r['avg_wait_h']:.1f}h，"
            f"均队长 {r['queue_avg']:.2f}")
    for r in wait_rows[:3]:
        add(r, "wait",
            f"总等待 {r['wait_total_h']:,.0f}h（{r['job_count']} 次作业，"
            f"均 {r['avg_wait_h']:.1f}h）")
    for r in blocked_rows[:3]:
        by = r["blocked_by_name"] or r["blocked_by"]
        add(r, "blocked",
            f"被堵 {r['blocked_h']:,.0f}h" + (f"，主要等 {by}" if by else ""))
    # 只留前 5 条，且保证产能卡点优先（add 的顺序已经保证）。
    out = out[:5]

    links = []
    for (s, r), h in sorted(arcs.items(), key=lambda kv: -kv[1])[:5]:
        links.append({
            "wait_for": s,
            "wait_for_name": names.get(s, s),
            "blocked": r,
            "blocked_name": names.get(r, r),
            "hours": round(h, 1),
        })
    return out, links


def _line_rows(sr: ScenarioResult, cfg: RunConfig, names: dict[str, str]) -> list[dict]:
    if not sr.rep_outputs:
        return []
    k = all_kpis(cfg, sr.rep_outputs[0])
    out: list[dict] = []
    for lid, line in (k.get("by_line") or {}).items():
        tops = line.get("bottlenecks") or []
        b = tops[0] if tops else {}
        key = str(b.get("resource", ""))
        out.append({
            "line": str(lid),
            "display_name": str(line.get("display_name", lid)),
            "planned_qty": int(line.get("planned_qty") or 0),
            "produced_qty": int(line.get("produced_qty") or 0),
            "rate_per_month": line.get("rate_per_month"),
            "active_h": round(float(line.get("active_h") or 0.0), 1),
            "bottleneck": key,
            "bottleneck_name": names.get(key) or resource_display_name(cfg, key),
        })
    out.sort(key=lambda x: str(x["line"]))
    return out


def _risks(sr: ScenarioResult, cfg: RunConfig, res: dict[str, dict],
           bottlenecks: list[dict], storage: tuple[int, int]) -> list[dict]:
    risks: list[dict] = []
    st = sr.stats
    if st.n < 2:
        risks.append({"level": "warn", "code": "LOW_REPS",
                      "text": "复现次数 n=1，无法判断结果波动；建议 -r 10~30 复核"})
    # 没用过的资源：容量>0、作业数=0；只列非段/非支持资源。
    # **移动体池不算**：line_buffer 领台座走 `_claim_line_buffer_pallet`，根本不占
    # 池槽，于是 `pallet_Z1_30_box` 这类池的 job_count 恒为 0 —— 把它列成
    # "从未使用"是账本口径错位，不是真的闲置（台座明明在跑）。
    unused = [k for k, v in res.items() if v["job_count"] <= 0]
    # `_aggregate_resources` 已滤掉 job_count=0；从原始 stats 补一遍，用于风险提示。
    if sr.rep_outputs:
        for k, v in sr.rep_outputs[0].resource_stats.items():
            if (_is_segment(k) or _is_support(k)
                    or k in cfg.mover_pools or v.cap < 1 or v.job_count > 0):
                continue
            if k not in unused:
                unused.append(k)
    if unused:
        names = [resource_display_name(cfg, k) for k in sorted(unused)[:3]]
        more = f" 等 {len(unused)} 个" if len(unused) > 3 else ""
        risks.append({"level": "warn", "code": "UNUSED_RESOURCES",
                      "text": "从未使用的资源：" + "、".join(names) + more})
    idle_lines = []
    if cfg.beam_types:  # 老配置没有归属表：不能把"没有梁型表"当成"全线无需求"
        idle_lines = [
            str(ln.display_name or ln.line_id)
            for ln in sorted(cfg.lines.values(), key=lambda x: x.line_id)
            if not any(t.line == ln.line_id and t.qty > 0
                       for t in cfg.beam_types.values())
            and (ln.stations or ln.storage or ln.pallet_pool)
        ]
    if idle_lines:
        risks.append({"level": "warn", "code": "IDLE_LINES",
                      "text": "无需求但仍配置了资源/工位的产线：" + "、".join(idle_lines)})
    late = _late_qty(cfg, sr)
    if late > 0:
        risks.append({"level": "critical", "code": "LATE",
                      "text": f"{late} 片梁超过 due；当前交付计划有缺口"})
    elif sr.stats.meet_install_pct is not None and sr.stats.meet_install_pct < 0.999:
        risks.append({"level": "critical", "code": "LATE",
                      "text": f"架梁满足率 {sr.stats.meet_install_pct:.0%}，存在晚架"})
    peak, slots = storage
    if slots > 0 and peak >= slots:
        risks.append({"level": "critical", "code": "STORAGE_FULL",
                      "text": f"存梁峰值 {peak}/{slots}，存梁区已满，会反向堵产线"})
    elif slots > 0 and peak >= max(1, int(slots * 0.9)):
        risks.append({"level": "warn", "code": "STORAGE_HIGH",
                      "text": f"存梁峰值 {peak}/{slots}，接近容量上限"})
    # 高等待 + 被下游堵住：解释性风险（和卡点榜不重复刷屏，只点最重的一条）。
    hot = next((b for b in bottlenecks if b["avg_wait_h"] >= 24.0
                and b["blocked_by"]), None)
    if hot is not None:
        risks.append({"level": "warn", "code": "BLOCKED_WAIT",
                      "text": f"{hot['display_name']} 平均等待 {hot['avg_wait_h']:.1f}h，"
                              f"主要被 {hot['blocked_by_name'] or hot['blocked_by']} 堵住"})
    if not sr.rep_outputs or not sr.rep_outputs[0].beam_times:
        risks.append({"level": "critical", "code": "NO_OUTPUT",
                      "text": "首轮没有任何梁产成，方案不可交付"})
    return risks


def _grade(sr: ScenarioResult, bottlenecks: list[dict], risks: list[dict]) -> tuple[str, str]:
    codes = {str(r.get("code", "")) for r in risks}
    if "NO_OUTPUT" in codes or "STORAGE_FULL" in codes:
        return "D", "风险"
    if "LATE" in codes:
        return "C", "关注"
    severe = any("capacity" in b.get("kinds", ())
                 and b["active_utilization"] >= 0.99
                 and b["avg_wait_h"] >= 24.0 for b in bottlenecks)
    if severe:
        return "C", "关注"
    if any("capacity" in b.get("kinds", ())
           and b["active_utilization"] >= 0.90
           and b["avg_wait_h"] >= 4.0 for b in bottlenecks):
        return "B", "良"
    if "IDLE_LINES" in codes or "UNUSED_RESOURCES" in codes or "BLOCKED_WAIT" in codes:
        return "B", "良"
    return "A", "优"


def _headline(sr: ScenarioResult, cfg: RunConfig, bottlenecks: list[dict]) -> str:
    produced = len(sr.rep_outputs[0].beam_times) if sr.rep_outputs else 0
    planned = len(cfg.demand)
    rate = produced / (sr.stats.mean / 720.0) if sr.stats.mean > 0 else 0.0
    top = next((b for b in bottlenecks if "capacity" in b.get("kinds", ())),
               bottlenecks[0] if bottlenecks else None)
    if top is None:
        return (f"{produced}/{planned} 片完成，月产 {rate:.1f} 片；"
                f"资源上没有明显卡点。")
    if "blocked" in top.get("kinds", ()) and top.get("blocked_by_name"):
        cause = f"{top['display_name']} 等待主要被 {top['blocked_by_name']} 堵住"
    else:
        cause = (f"{top['display_name']} 是主要卡点"
                 f"（利用率 {top['active_utilization']:.0%}，"
                 f"平均等待 {top['avg_wait_h']:.1f}h）")
    return f"{produced}/{planned} 片完成，月产 {rate:.1f} 片；{cause}。"


def _suggestions(sr: ScenarioResult, cfg: RunConfig, bottlenecks: list[dict],
                 risks: list[dict], storage: tuple[int, int]) -> list[dict]:
    out: list[dict] = []
    codes = {str(r.get("code", "")) for r in risks}
    for b in bottlenecks:
        if len(out) >= 3:
            break
        if "capacity" not in b.get("kinds", ()):
            continue
        nm = b["display_name"]
        if "养护" in nm:
            text = f"优先扩养护能力/缩短养护时间：{nm} 利用率 {b['active_utilization']:.0%}，平均等 {b['avg_wait_h']:.1f}h。"
        elif "模板" in nm:
            text = f"优先扩模板位或缩短占模时间：{nm} 已满负荷，会把胎架一起堵住。"
        elif "胎架" in nm:
            if b.get("blocked_by_name"):
                text = (f"先解下游 {b['blocked_by_name']}；{nm} 的等待主要是被堵住，"
                        f"单独加胎架只会增加在制量。")
            else:
                text = f"增加胎架或缩短绑扎节拍：{nm} 平均等 {b['avg_wait_h']:.1f}h。"
        elif "台座" in nm:
            text = f"检查台座周转/返回线；{nm} 被占着等下游会推高在制量。"
        else:
            text = f"评估增加 {nm} 容量或缩短该工序节拍（利用率 {b['active_utilization']:.0%}）。"
        out.append({"priority": len(out) + 1, "text": text})
    if "IDLE_LINES" in codes:
        out.append({"priority": len(out) + 1,
                    "text": "关停/合并无需求产线，释放模板、养护棚和台座；空转线只会抬高资源账面占用。"})
    if "LOW_REPS" in codes:
        out.append({"priority": len(out) + 1,
                    "text": "用 -r 10~30 复核；当前 n=1，无法判断随机波动和置信区间。"})
    peak, slots = storage
    if slots > 0 and peak >= max(1, int(slots * 0.9)):
        out.append({"priority": len(out) + 1,
                    "text": f"增加存梁位或提高装车能力：当前峰值 {peak}/{slots}。"})
    return out[:4]


def evaluate_scenario(sr: ScenarioResult,
                      cfg: Optional[RunConfig] = None) -> dict:
    """生成方案总评（JSON-ready）。没有 cfg/复现明细时返回最小结构。"""
    cfg = cfg or sr.cfg
    if cfg is None:
        return {"grade": "—", "grade_label": "无法评价", "headline": "缺少完整配置",
                "metrics": {}, "bottlenecks": [], "blocking_links": [],
                "lines": [], "risks": [], "suggestions": []}
    bottlenecks, links = _bottleneck_rows(sr, cfg)
    names = {b["resource"]: b["display_name"] for b in bottlenecks}
    for ln in links:
        names.setdefault(str(ln["wait_for"]), str(ln["wait_for_name"]))
        names.setdefault(str(ln["blocked"]), str(ln["blocked_name"]))
    storage = _storage_peak(cfg, sr)
    risks = _risks(sr, cfg, _aggregate_resources(sr), bottlenecks, storage)
    grade, grade_label = _grade(sr, bottlenecks, risks)
    st = sr.stats
    produced = len(sr.rep_outputs[0].beam_times) if sr.rep_outputs else 0
    planned = len(cfg.demand)
    late = _late_qty(cfg, sr)
    peak, slots = storage
    metrics = {
        "makespan_h": round(st.mean, 2),
        "makespan_days": round(st.mean / 24.0, 2),
        "planned_qty": planned,
        "produced_qty": produced,
        "rate_per_month": round(produced / (st.mean / 720.0), 2) if st.mean > 0 else None,
        "rate_per_day": round(produced / (st.mean / 24.0), 2) if st.mean > 0 else None,
        "late_qty": late,
        "meet_due_pct": st.meet_due_pct,
        "meet_install_pct": st.meet_install_pct,
        "replications": st.n,
        "sd_days": round(st.sd / 24.0, 2),
        "ci95_days": [round(st.ci_lo / 24.0, 2), round(st.ci_hi / 24.0, 2)]
        if st.n > 1 else None,
        "storage_peak": peak,
        "storage_slots": slots,
        "storage_peak_ratio": round(peak / slots, 3) if slots > 0 else None,
    }
    return {
        "grade": grade,
        "grade_label": grade_label,
        "headline": _headline(sr, cfg, bottlenecks),
        "metrics": metrics,
        "bottlenecks": bottlenecks,
        "blocking_links": links,
        "lines": _line_rows(sr, cfg, names),
        "risks": risks,
        "suggestions": _suggestions(sr, cfg, bottlenecks, risks, storage),
    }


def evaluation_lines(ev: dict) -> list[str]:
    """`report.txt` 用的总评段落。"""
    L = ["-- 方案总评 --", f"等级：{ev.get('grade', '—')} {ev.get('grade_label', '')}",
         f"结论：{ev.get('headline', '')}"]
    m = ev.get("metrics") or {}
    if m:
        bits = []
        if m.get("makespan_days") is not None:
            bits.append(f"完工 {m['makespan_days']:.1f} 天")
        if m.get("rate_per_month") is not None:
            bits.append(f"月产 {m['rate_per_month']:.1f} 片")
        if m.get("meet_install_pct") is not None:
            bits.append(f"架梁满足率 {m['meet_install_pct']:.0%}")
        if m.get("meet_due_pct") is not None:
            bits.append(f"按期率 {m['meet_due_pct']:.0%}")
        if m.get("late_qty"):
            bits.append(f"逾期 {m['late_qty']} 片")
        if m.get("storage_slots"):
            bits.append(f"存梁峰值 {m['storage_peak']}/{m['storage_slots']}")
        if bits:
            L.append("关键指标：" + "｜".join(bits))
    if ev.get("bottlenecks"):
        L.append("卡点：")
        for i, b in enumerate(ev["bottlenecks"], 1):
            kinds = "/".join(b.get("kinds") or [])
            L.append(f"  {i}. [{kinds}] {b['display_name']}（{b['resource']}）"
                     f"利用率 {b['active_utilization']:.0%}，均等 {b['avg_wait_h']:.1f}h，"
                     f"均队长 {b['queue_avg']:.2f}，作业 {b['job_count']}")
            for reason in (b.get("reasons") or [])[1:]:
                L.append(f"     · {reason}")
    if ev.get("blocking_links"):
        L.append("阻塞链（等待 → 仍占着；" +
                 ("以首轮复现为代表）" if int((m or {}).get("replications") or 1) > 1
                  else "首轮）"))
        for lk in ev["blocking_links"]:
            L.append(f"  等 {lk['wait_for_name']} 时仍占着 {lk['blocked_name']}："
                     f"{lk['hours']:,.0f}h")
    if ev.get("risks"):
        L.append("风险：")
        for r in ev["risks"]:
            L.append(f"  - [{r.get('level', 'warn')}] {r.get('text', '')}")
    if ev.get("suggestions"):
        L.append("建议：")
        for s in ev["suggestions"]:
            L.append(f"  {s.get('priority', '·')}. {s.get('text', '')}")
    return L
