"""文本报表 + 可视化（利用率柱状 / 甘特图 / 方案对比箱线图）。

绘图语言默认中文（Windows 下走 Microsoft YaHei），异常时回退英文标签。
"""
from __future__ import annotations

import os
from typing import Iterable, Optional, Sequence

from .config import RunConfig, STEP_ORDER
from .evaluate import evaluate_scenario, evaluation_lines
from .monitor import StepRecord
from .scenarios import ScenarioResult

__all__ = [
    "text_report",
    "bottleneck_top",
    "plot_utilization",
    "plot_utilization_curve",
    "plot_gantt",
    "plot_comparison",
]

_STEP_CN = {
    "rebar": "钢筋笼", "cage_to_bed": "吊装上台", "formwork": "模板",
    "pour": "浇筑", "cure": "养护", "strip": "拆模", "tension": "张拉",
    "grout": "压浆", "move": "移梁", "wait_install": "待架梁", "load": "装车",
    "bind_top": "顶板绑扎", "bind_bottom": "底腹板绑扎",
}

_RES_CN = {
    "rebar_station": "钢筋加工区", "bed": "制梁台座", "form": "模板",
    "concrete_placer": "浇筑工位", "tension_jack": "张拉设备", "grout_machine": "压浆设备",
    "gantry": "龙门吊", "storage": "存梁台位", "curing_shed": "蒸汽养护棚",
}


def _res_cn(res: str, labels=None) -> str:
    """资源显示名：优先用配置里 resource_labels 的中文名，其次内置表，最后回退键名。"""
    if labels and res in labels:
        return labels[res]
    return _RES_CN.get(res, res)


# --------------------------------------------------------------------------
# 文本报表
# --------------------------------------------------------------------------

def _fmt_hours(x: float) -> str:
    return f"{x:,.1f}" if x >= 1000 else f"{x:.1f}"


def bottleneck_top(rs: dict, top: int = 3, labels=None) -> list[str]:
    stats = sorted(
        rs.values(),
        key=lambda s: (-s.utilization, -s.avg_wait, -s.queue_avg),
    )
    tips = []
    for s in stats[:top]:
        if s.utilization >= 0.95:
            phenom = "满负荷"
        elif s.utilization >= 0.80:
            phenom = "高负荷"
        elif s.avg_wait > 0:
            phenom = "有排队"
        else:
            phenom = "空闲"
        tips.append(f"{_res_cn(s.resource, labels)}[{s.resource}]"
                    f"(利用率{s.utilization:.0%}，均等{s.avg_wait:.1f}h，"
                    f"均队长{s.queue_avg:.2f})={phenom}")
    return tips


def text_report(sr: ScenarioResult, cfg: RunConfig) -> str:
    s = cfg.scenario
    st = sr.stats
    L: list[str] = []
    W = ["=" * 78]
    L.append(f"方案：{s.name}")
    L.append("参数：" + "，".join(
        f"{k}={getattr(s, k)}"
        for k in ("rebar_stations", "beds", "form_sets", "concrete_placers",
                  "tension_jacks", "grout_machines", "gantry_cranes", "storage_capacity")
    ))
    rel = ", ".join(f"{k} MTBF/MTTR={v[0]:g}/{v[1]:g}h" for k, v in s.reliability.items()) or "无"
    L.append(f"可靠性故障：{rel}")
    L.append(f"完工口径：{s.completion_event}  |  装车运出(truck_out)={s.truck_out}  "
             f"|  需求梁数={len(cfg.demand)}")
    if s.install_start is not None:
        L.append(f"架梁计划：{s.install_per_day:g} 片/天，自 {s.install_start:g}h 起放行")

    labels = cfg.scenario.resource_labels  # 自定义资源中文名

    # ----- 方案总评（先给结论，再看明细表） -----
    L.append("")
    try:
        L.extend(evaluation_lines(evaluate_scenario(sr, cfg)))
    except Exception as exc:  # 总评只是解释层，不能把主报表带崩
        L.append("-- 方案总评 --")
        L.append(f"  ⚠ 总评生成失败：{type(exc).__name__}: {exc}")

    # ----- 完工时间聚合 -----
    L.append("")
    L.append("-- 完工时间（小时/天）--")
    due = st.meet_due_pct
    L.append(f"复现次数 n={st.n}：makespan(天) = {st.mean/24:.2f} ± {st.sd/24:.2f}"
             f"（95%CI [{st.ci_lo/24:.2f}, {st.ci_hi/24:.2f}] 天，"
             f"p10/p50/p90 = {st.p10/24:.2f}/{st.p50/24:.2f}/{st.p90/24:.2f}，"
             f"极差 {st.min_/24:.2f}~{st.max_/24:.2f}）")
    if st.n < 2:
        L.append("  ⚠ 复现次数 < 2，无有效置信区间；建议 -r 至少 10。")
    if due is not None:
        L.append(f"按期完成率（各自 due 内）：{due:.0%}"
                 f"（{st.n - round(due * st.n):.0f}/{st.n} 次复现出现逾期）")
    if st.meet_install_pct is not None:
        L.append(f"架梁满足率（产成 ≤ 架梁时刻）：{st.meet_install_pct:.0%}"
                 f"（{st.n - round(st.meet_install_pct * st.n):.0f}/{st.n} 次复现出现晚于架梁）")
    if due is not None or st.meet_install_pct is not None:
        L.append(f"等效平均产能：{len(cfg.demand) / (st.mean/24):.2f} 片梁/天")

    # ----- 资源表 -----
    L.append("")
    L.append(f"-- 资源利用率（跨 {st.n} 次复现逐次聚合，窗口=各复现 makespan）--")
    if not sr.rep_outputs:
        L.append("（无资源数据）")
        return "\n".join(L + W)
    ref = sr.rep_outputs[0].resource_stats
    header = f"{'资源':<12}{'容量':>4}{'利用率':>8}{'峰占':>5}{'队长均/峰':>12}{'等待均/峰':>14}{'p95等':>8}{'作业数':>7}"
    L.append(header)
    L.append("-" * len(header))
    rows = []
    for key in sorted(ref, key=lambda k: -ref[k].utilization):
        if ref[key].cap < 1:  # 容量为 0 的未用资源不展示
            continue
        vals = [o.resource_stats[key] for o in sr.rep_outputs]
        util = sum(v.utilization for v in vals) / len(vals)
        peak = max(v.peak_concurrent for v in vals)
        qavg = sum(v.queue_avg for v in vals) / len(vals)
        qmax = max(v.queue_max for v in vals)
        wavg = sum(v.avg_wait for v in vals) / len(vals)
        wmax = max(v.max_wait for v in vals)
        p95 = sum(v.p95_wait for v in vals) / len(vals)
        jobs = vals[0].job_count
        rows.append((_res_cn(key, labels), ref[key].cap, util, peak, qavg, qmax,
                     wavg, wmax, p95, jobs, key))
    for name, cap, util, peak, qavg, qmax, wavg, wmax, p95, jobs, key in rows:
        L.append(f"{name:<12}{cap:>6}{util:>8.0%}{peak:>5}{qavg:>8.2f}/{qmax:<3}"
                 f"{wavg:>9.2f}/{wmax:<7.1f}{p95:>8.2f}{jobs:>7d}")
    L.append("")
    L.append("-- 瓶颈 Top3（利用率降序，同利用率按平均等待）--")
    for tip in bottleneck_top(ref, labels=labels):
        L.append("  " + tip)

    # ----- 按线 / 区 / 型（多梁型配置才有） -----
    if sr.cfg is not None and sr.cfg.beam_types:
        from .kpi import all_kpis
        k = all_kpis(sr.cfg, sr.rep_outputs[0])
        L.append("")
        L.append("-- 按产线（首个复现；速率=本线首放行→末产成）--")
        L.append(f"{'产线':<6}{'工区':<5}{'类型':<13}{'计划':>6}{'产出':>6}"
                 f"{'速率(片/月)':>12}   首要瓶颈")
        for lid in sorted(k["by_line"]):
            x = k["by_line"][lid]
            rate = "" if x["rate_per_month"] is None else f"{x['rate_per_month']:.1f}"
            b = x["bottlenecks"][0] if x["bottlenecks"] else {}
            bu = b.get("active_utilization", b.get("utilization", 0.0))
            L.append(f"{lid:<6}{x['zone']:<5}{x['kind']:<13}{x['planned_qty']:>6}"
                     f"{x['produced_qty']:>6}{rate:>12}   "
                     f"{b.get('resource','')}({bu:.0%},"
                     f"均等{b.get('avg_wait_h',0):.0f}h)")
        L.append("")
        L.append("-- 按工区（首个复现）--")
        L.append(f"{'工区':<6}{'产线数':>6}{'计划':>7}{'产出':>7}{'速率(片/月)':>12}"
                 f"{'龙门吊利用率':>14}{'龙门吊均等(h)':>14}")
        for z in sorted(k["by_zone"]):
            x = k["by_zone"][z]
            rate = "" if x["rate_per_month"] is None else f"{x['rate_per_month']:.1f}"
            gu = "" if x["gantry_utilization"] is None else f"{x['gantry_utilization']:.0%}"
            gw = "" if x["gantry_avg_wait_h"] is None else f"{x['gantry_avg_wait_h']:.1f}"
            L.append(f"{z:<6}{len(x['lines']):>6}{x['planned_qty']:>7}{x['produced_qty']:>7}"
                     f"{rate:>12}{gu:>14}{gw:>14}")
        L.append("")
        L.append("-- 按梁型（首个复现）--")
        L.append(f"{'梁型':<12}{'中文':<10}{'线/区':<9}{'计划':>6}{'产出':>6}"
                 f"{'平均交付(h)':>12}{'逾期':>6}")
        for key in sorted(k["by_type"]):
            x = k["by_type"][key]
            cyc = "" if x["avg_cycle_h"] is None else f"{x['avg_cycle_h']:.1f}"
            L.append(f"{x['key']:<12}{x['label']:<10}{x['line'] + '/' + x['zone']:<9}"
                     f"{x['planned_qty']:>6}{x['produced_qty']:>6}{cyc:>12}{x['late_qty']:>6}")

    # ----- 走行统计（移动体） -----
    L.append("")
    L.append("-- 走行统计（龙门吊/轨道小车，首个复现）--")
    if not cfg.used_movers():
        L.append("  （无轨道移动体）")
    else:
        ms = sr.rep_outputs[0].mover_stats
        for m in cfg.used_movers():
            n, meters, hours = ms.get(m, (0, 0.0, 0.0))
            L.append(f"  {_res_cn(m, labels)}[{m}]: 走行 {n} 次 · "
                     f"累计 {meters:,.0f} m · {hours:.1f} h")

    # ----- 梁级明细 -----
    L.append("")
    L.append("-- 梁级完工明细（首个复现，最多 25 行；完整数据见 --export-json）--")
    bt = sr.rep_outputs[0].beam_times
    pick = 1 if s.completion_event == "ship" else 0
    due_map = {d.beam_id: d.due_h for d in cfg.demand}
    install_map = {d.beam_id: d.install_h for d in cfg.demand}
    release_map = {d.beam_id: d.release_time for d in cfg.demand}  # 进攻场/流水基准
    type_by_id = {d.beam_id: d.beam_type for d in cfg.demand}
    L.append(f"{'梁号':<12}{'梁型':<10}{'线/区':<9}{'进场(h)':>9}{'产成(h)':>10}"
             f"{'装车(h)':>10}{'流水(天)':>10}{'due(h)':>9}{'架梁(h)':>10}{'状态':>8}")
    n_late_inst = 0
    for i, (bid, pt, sh) in enumerate(bt):
        if i == 25:
            L.append(f"  …… 其余 {len(bt) - i} 片省略（完整数据见 --export-json）")
            break
        due = due_map.get(bid)
        inst = install_map.get(bid)
        t_fin = pt if pick == 0 else sh
        late = due is not None and t_fin > due
        late_inst = inst is not None and pt > inst
        if late_inst:
            n_late_inst += 1
            status = "晚架"
        elif late:
            status = "逾期"
        elif inst is not None:
            status = "架梁"
        elif due is not None:
            status = "按期"
        else:
            status = "—"
        col_inst = "" if inst is None else f"{inst:.1f}"
        rel = release_map.get(bid, 0.0)
        tkey = type_by_id.get(bid, "")
        tinfo = cfg.beam_types.get(tkey)
        tlabel = (tinfo.label if tinfo is not None and tinfo.label else tkey)
        line_zone = (f"{tinfo.line}/{tinfo.zone}" if tinfo is not None else "")
        L.append(f"{bid:<12}{tlabel:<10}{line_zone:<9}{rel:>9.1f}{pt:>10.1f}{sh:>10.1f}"
                 f"{(sh - rel)/24:>10.2f}{(str(due) if due is not None else ''):>9}"
                 f"{col_inst:>10}{status:>8}")
    if n_late_inst:
        L.append(f"  ⚠ {n_late_inst} 片梁产成晚于架梁时刻（需加快生产或调整架梁节奏）")
    L.extend(W)
    return "\n".join(L)


# --------------------------------------------------------------------------
# 绘图
# --------------------------------------------------------------------------

def _cmap(steps=()) -> dict:
    """工序名→颜色。内置 STEP_ORDER 先分配，自定义/未知工序名自动补色（不崩溃）。"""
    import matplotlib.pyplot as plt
    cols = plt.get_cmap("tab20").colors
    m = {name: cols[i % 20] for i, name in enumerate(STEP_ORDER)}
    for i, name in enumerate(dict.fromkeys(steps)):  # 保持首次出现顺序去重
        if name not in m:
            m[name] = cols[(len(STEP_ORDER) + i) % 20]
    return m


def _setup_plt() -> None:
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    try:
        plt.rcParams["font.sans-serif"] = ["Microsoft YaHei", "SimHei", "Arial"]
        plt.rcParams["axes.unicode_minus"] = False
        # 触发一次字体解析以验证可用性
        fig = plt.figure()
        fig.text(0, 0, "测", fontsize=1)
        fig.canvas.draw()
        plt.close(fig)
    except Exception:
        plt.rcParams["font.sans-serif"] = ["Arial"]


def plot_utilization(results: Sequence[ScenarioResult], path: str, labels=None) -> str:
    """各方案 × 各资源的平均利用率（跨复现均值 + 区间）。"""
    _setup_plt()
    import matplotlib.pyplot as plt
    import numpy as np

    keys = list(results[0].rep_outputs[0].resource_stats)
    x = np.arange(len(keys))
    width = 0.8 / len(results)
    fig, ax = plt.subplots(figsize=(max(9, 1.6 * len(keys) * len(results)), 5.5))
    for i, res in enumerate(results):
        means, lows, highs = [], [], []
        for key in keys:
            vals = [o.resource_stats[key].utilization for o in res.rep_outputs]
            means.append(np.mean(vals))
            lows.append(np.min(vals))
            highs.append(np.max(vals))
        ax.bar(x + i * width, means, width, label=res.scenario.name,
               yerr=[np.array(means) - np.array(lows), np.array(highs) - np.array(means)],
               capsize=3)
    ax.set_xticks(x + width * (len(results) - 1) / 2)
    ax.set_xticklabels([_res_cn(k, labels) for k in keys], rotation=20, ha="right")
    ax.set_ylabel("利用率")
    ax.set_ylim(0, 1.05)
    ax.axhline(1.0, color="gray", ls="--", lw=0.8)
    ax.legend(title="方案")
    ax.set_title("各资源利用率（跨复现均值±区间）")
    fig.tight_layout()
    fig.savefig(path, dpi=130)
    plt.close(fig)
    return path


def plot_utilization_curve(
    out,
    path: str,
    caps: dict[str, int],
    n_points: int = 240,
    dpi: int = 130,
    mode: str = "grid",
    labels=None,
) -> str:
    """各资源利用率随时间的变化曲线（首个复现）。

    每个资源一条线 = 瞬时占用数/容量（0~100%，已按容量归一化，cap=2 的资源是
    一条线而非两条）。mode="grid"（默认）：每个资源一个子图；mode="overlay"：
    全部叠在一张图。灰色虚线 = 全程平均利用率（与报表一致）。
    """
    _setup_plt()
    import math

    import matplotlib.pyplot as plt
    import numpy as np

    horizon = out.makespan_h
    if horizon <= 1e-9:
        raise ValueError(f"makespan 为 {horizon:.3g}h，无法画曲线")
    # 事件对齐采样：均匀点 + 每次占用起止时刻（短占用不会整段掉进采样缝隙）
    uniform = np.linspace(0.0, horizon, n_points)
    extra: set = set()
    for o in out.occupancy:
        if 0.0 < o.start < horizon:
            extra.add(float(o.start))
        e = o.end if o.end is not None else horizon
        if 0.0 < e < horizon:
            extra.add(float(e))
    ts = np.array(sorted(set(uniform.tolist()) | extra))

    occ_by_res: dict[str, list] = {}
    for o in out.occupancy:
        occ_by_res.setdefault(o.resource, []).append(o)
    res_keys = [k for k in caps if caps[k] >= 1]
    colors = plt.get_cmap("tab20").colors

    def _series(res: str, cap: int) -> list[float]:
        recs = occ_by_res.get(res, [])
        return [sum(1 for o in recs
                    if o.start <= t < (o.end if o.end is not None else float("inf"))) / cap
                for t in ts]

    if mode == "overlay":
        fig, ax = plt.subplots(figsize=(11, 6))
        for i, res in enumerate(res_keys):
            ax.plot(ts, _series(res, caps[res]), lw=1.6, color=colors[i % 20],
                    drawstyle="steps-post",
                    label=f"{_res_cn(res, labels)} ({caps[res]})")
            ax.axhline(out.resource_stats[res].utilization, color=colors[i % 20],
                       ls=":", lw=0.8, alpha=0.5)
        ax.set_ylim(0, 1.05)
        ax.set_xlabel("时间（小时）")
        ax.set_ylabel("利用率（占用数/容量）")
        ax.legend(ncol=4, fontsize=8, loc="upper center", bbox_to_anchor=(0.5, 1.0))
        ax.grid(alpha=0.3)
        fig.suptitle("各资源利用率随时间变化（占用数/容量，虚线=全程平均）")
        fig.tight_layout()
        fig.savefig(path, dpi=dpi)
        plt.close(fig)
        return path

    # mode="grid"：每个资源一个子图
    cols = 3
    rows = math.ceil(len(res_keys) / cols)
    fig, axes = plt.subplots(rows, cols, figsize=(3.4 * cols, 2.5 * rows),
                             sharex=True, sharey=True, squeeze=False)
    for ax in axes.ravel():
        ax.set_ylim(0, 1.05)
        ax.grid(alpha=0.3)
    for i, res in enumerate(res_keys):
        ax = axes.ravel()[i]
        cap = caps[res]
        ax.plot(ts, _series(res, cap), color=colors[i % 20], lw=1.5,
                drawstyle="steps-post")
        avg = out.resource_stats[res].utilization
        ax.axhline(avg, color="gray", ls=":", lw=0.9)
        ax.set_title(f"{_res_cn(res, labels)} · 容量{cap}\n平均{avg:.0%}", fontsize=9)
    for j in range(len(res_keys), rows * cols):  # 隐藏空白子图
        axes.ravel()[j].set_visible(False)
    for ax in axes.ravel()[:-cols]:  # 非最下行隐藏 x 刻度
        ax.tick_params(labelbottom=False)
    fig.text(0.5, 0.005, "时间（小时）", ha="center")
    fig.text(0.005, 0.5, "利用率（占用数/容量）", va="center", rotation=90)
    fig.suptitle("各资源利用率随时间变化（虚线=全程平均，可与报表核对）", fontsize=12)
    fig.tight_layout(rect=[0.02, 0.03, 1, 0.95])
    fig.savefig(path, dpi=dpi)
    plt.close(fig)
    return path


def plot_gantt(
    steps: Sequence[StepRecord],
    path: str,
    order: Optional[Sequence[str]] = None,
    max_beams: int = 60,
) -> str:
    """梁×时间的工序甘特图（y=梁，x=小时，色块=工序）。"""
    _setup_plt()
    import matplotlib.pyplot as plt
    from matplotlib.patches import Patch

    if not steps:
        raise ValueError("无 step 明细（collect_detail=False 时无法画甘特图）")
    order = list(order) if order is not None else []
    order_lookup = {b: i for i, b in enumerate(order)}
    beam_rows: dict[str, int] = {}
    rows: dict[int, tuple[str, float, float]] = {}  # row -> (beam, first, last)
    for rec in steps:
        if rec.beam_id not in beam_rows:
            if len(beam_rows) >= max_beams:
                continue
            beam_rows[rec.beam_id] = len(beam_rows)
        rows[beam_rows[rec.beam_id]] = (
            rec.beam_id, min(rows.get(beam_rows[rec.beam_id], (rec.beam_id, rec.start, rec.end))[1], rec.start),
            max(rows.get(beam_rows[rec.beam_id], (rec.beam_id, rec.start, rec.end))[2], rec.end),
        )

    cmap = _cmap([r.step for r in steps])
    fig, ax = plt.subplots(figsize=(13, max(4, 0.35 * len(rows))))
    for rec in steps:
        row = beam_rows.get(rec.beam_id)
        if row is None:
            continue
        dur = rec.end - rec.start
        if dur <= 1e-9:  # 零宽步（如等待架梁为 0）不画
            continue
        ax.barh(row, dur, left=rec.start, height=0.72,
                color=cmap[rec.step], edgecolor="white", linewidth=0.3)

    ys = sorted(rows)
    ax.set_yticks(ys)
    labels = []
    for row in ys:
        beam_id = rows[row][0]
        labels.append(beam_id)
    ax.set_yticklabels(labels)
    # order beams by demand order if provided
    if order_lookup:
        order_beam = sorted(rows.keys(), key=lambda row: order_lookup.get(rows[row][0], 1e9))
        ax.set_ylim(-0.6, len(rows) - 0.4)
        ax.invert_yaxis()

    handles = [Patch(color=cmap[n], label=_STEP_CN.get(n, n)) for n in cmap]
    ax.legend(handles=handles, ncol=6, loc="upper center", bbox_to_anchor=(0.5, 1.02), fontsize=8)
    ax.set_xlabel("时间（小时）")
    ax.set_title(f"梁场工序甘特图（前 {min(max_beams, len(rows))} 片梁）")
    ax.grid(axis="x", alpha=0.3)
    fig.tight_layout()
    fig.savefig(path, dpi=130)
    plt.close(fig)
    return path


def plot_comparison(results: Sequence[ScenarioResult], path: str) -> str:
    """方案对比：各方案 makespan 样本箱线图 + 均值标注（天）。"""
    _setup_plt()
    import matplotlib.pyplot as plt

    fig, ax = plt.subplots(figsize=(max(7, 1.2 * len(results)), 5.5))
    data = [[o.makespan_h / 24.0 for o in r.rep_outputs] for r in results]
    bp = ax.boxplot(data, labels=[r.scenario.name for r in results], showmeans=True,
                    meanprops={"marker": "D", "markerfacecolor": "red", "markersize": 5})
    for i, r in enumerate(results, start=1):
        ax.text(i, max(data[i - 1]) + 0.4, f"均{r.stats.mean/24:.1f}d",
                ha="center", fontsize=9, color="darkred")
        due = r.stats.meet_due_pct
        if due is not None:
            ax.text(i, min(data[i - 1]) - 1.2, f"按期{due:.0%}", ha="center", fontsize=8, color="green")
    ax.set_ylabel("完工时间（天）")
    ax.set_title("多方案 makespan 对比（跨复现）")
    fig.subplots_adjust(left=0.08, right=0.97, bottom=0.16, top=0.90)
    fig.savefig(path, dpi=130)
    plt.close(fig)
    return path