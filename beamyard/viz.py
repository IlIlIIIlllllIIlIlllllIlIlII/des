"""模拟过程动态可视化（GIF 回放）。

画面布局：上下两块、同一时间轴（sharex），一根橙色竖光标随模拟时间扫过——
- 上区：每片梁的工序演进（甘特图）。已完成段全亮、进行中段黑描边高亮、
  未开始段灰色暗底（背景一次画完，每帧只重建高亮 PatchCollection）；
- 下区：每个资源一条横向通道，色块 = 该资源被占用的时段（含被占梁号）；
- 右上状态文本：当前时刻/第几天、已产成/装车梁数、各资源正在排队数。

输出 GIF：matplotlib.animation.FuncAnimation + PillowWriter（无需 ffmpeg）。
性能要点：PillowWriter 全帧驻内存，默认 frames=180、dpi=92 ≈ 数百 MB 峰值，
可通过 CLI 的 --gif-frames/--gif-dpi 调整。
"""
from __future__ import annotations

import math
import sys
from collections import Counter
from typing import Optional

from matplotlib.animation import FuncAnimation, PillowWriter
from matplotlib.collections import PatchCollection
from matplotlib.patches import Patch, Rectangle

from .analyze import _RES_CN, _STEP_CN, _cmap, _setup_plt
from .config import STEP_ORDER, RunConfig
from .model import ReplicationOutput

__all__ = [
    "frame_state",
    "assign_unit_slots",
    "active_occupancy",
    "slot_of",
    "render_animation",
    "render_layout_animation",
]


def _frame_times(steps, occupancy, horizon: float, frames: int) -> list:
    """事件对齐帧：均匀网格 + 插入每次占用/步的开始与结束时刻。

    避免短占用（走行几秒~几分钟）整段掉在采样缝隙里显示为 0。
    事件过多时退化为纯均匀（防帧数爆炸）。
    """
    n = max(2, int(frames))
    uniform = {horizon * i / (n - 1) for i in range(n)}

    def _edge_ok(t):
        return 0.0 < t < horizon

    edges = set()
    for r in steps:
        if _edge_ok(r.start):
            edges.add(r.start)
        if _edge_ok(r.end):
            edges.add(r.end)
    for o in occupancy:
        if _edge_ok(o.start):
            edges.add(o.start)
        e = o.end if o.end is not None else horizon
        if _edge_ok(e):
            edges.add(e)
    merged = uniform | edges
    if len(merged) > 2 * n:  # 事件过多，退化纯均匀
        return sorted(uniform)
    return sorted(merged)


def _fit_dpi(fig, frames: int, dpi: int, budget_mb: int = 350) -> int:
    """PillowWriter 全帧驻内存，峰值≈帧数×单帧像素×4字节（量化时另需副本）。
    估算超预算时自动降 dpi（打印提示），避免 MemoryError 中途崩溃。"""
    w, h = fig.get_size_inches()
    est = frames * (w * dpi) * (h * dpi) * 4.0
    if est <= budget_mb * 1e6:
        return dpi
    new_dpi = max(24, int(math.sqrt(budget_mb * 1e6 / (frames * w * h * 4.0))))
    print(f"  ⚠ 动画预计占用 {est/1e6:.0f}MB > 预算 {budget_mb}MB，"
          f"已自动降 dpi {dpi}→{new_dpi}（可用 --gif-frames/--gif-dpi 手动控制）",
          file=sys.stderr)
    return new_dpi


# --------------------------------------------------------------------------
# 单元编号分配（把"资源键级"的占用区间稳定分配到"第几号"单元）
# --------------------------------------------------------------------------

def assign_unit_slots(occupancy, caps: dict[str, int]) -> dict[str, list]:
    """贪心区间染色：并发占用稳定落到 1..cap 编号，同区间同号、不超容量、确定性。

    返回 {res: [(start, end_eff, beam_id, slot), ...]}（按 start 升序）。
    end=None 视为 +inf（永久占用，如 truck_out=False 的存梁）。
    正确性前提：模型保证任意时刻并发占用 ≤ 容量（monitor 已有断言）。
    """
    by_res: dict[str, list] = {}
    for o in occupancy:
        by_res.setdefault(o.resource, []).append(o)

    out: dict[str, list] = {}
    for res, recs in by_res.items():
        cap = caps.get(res, 0)
        if cap < 1:
            continue
        recs = sorted(
            recs,
            key=lambda o: (o.start,
                           o.end if o.end is not None else float("inf"),
                           o.beam_id),
        )
        last_end = [float("-inf")] * cap  # 每单元上次占用结束时刻
        slots = []
        for o in recs:
            s = o.start
            e = o.end if o.end is not None else float("inf")
            unit = next(i for i in range(cap) if last_end[i] <= s)  # 最小编号空闲
            last_end[unit] = e
            slots.append((s, e, o.beam_id, unit + 1))
        out[res] = slots
    return out


def active_occupancy(assigned, t: float) -> dict[str, list]:
    """t 时刻每资源的占用：{res: [(beam_id, slot), ...]}（半开区间 [s,e)）。"""
    return {
        res: [(b, sl) for (s, e, b, sl) in recs if s <= t < e]
        for res, recs in assigned.items()
        if any(s <= t < e for (s, e, _, _) in recs)
    }


def slot_of(assigned) -> dict:
    """(res, beam_id, start) -> slot；同一梁同一资源同一 start 唯一（区间唯一）。"""
    return {(res, b, s): sl
            for res, recs in assigned.items()
            for (s, _e, b, sl) in recs}


# --------------------------------------------------------------------------
# t 时刻瞬时快照（纯函数，可单测）
# --------------------------------------------------------------------------

def frame_state(
    steps,
    occupancy,
    waits,
    beam_times,
    t: float,
    beam_order: Optional[list] = None,
    max_beams: int = 60,
) -> dict:
    """返回 t 时刻的快照：{t, order, active_steps, occ_active, queues, produced, shipped}。"""
    order: list = []
    if beam_order:
        order = list(beam_order)[:max_beams]
    else:
        for r in steps:
            if r.beam_id not in order:
                order.append(r.beam_id)
            if len(order) >= max_beams:
                break
    allowed = set(order)

    # 每片梁当前所在工序：取首个 start<=t<=end 的步记录（步记录按时间序）
    active: dict = {}
    for r in steps:
        if r.beam_id not in allowed or r.beam_id in active:
            continue
        if r.start <= t <= r.end:
            active[r.beam_id] = (r.step, r.start, r.end)

    # 每资源当前占用列表：(梁号, 起, 止)
    occ_active: dict[str, list] = {}
    for o in occupancy:
        if o.beam_id not in allowed:
            continue
        end = o.end if o.end is not None else t
        if o.start <= t < end:
            occ_active.setdefault(o.resource, []).append((o.beam_id, o.start, o.end))

    # 每资源正在排队数（等待被获取的请求）
    queues: Counter = Counter()
    for w in waits:
        if w.beam_id not in allowed:
            continue
        acq = w.t_acquire if w.t_acquire is not None else float("inf")
        if w.t_request <= t < acq:
            queues[w.resource] += 1

    produced = shipped = 0
    for _bid, pt, sh in beam_times:
        if pt <= t:
            produced += 1
        if sh <= t:
            shipped += 1

    return {"t": t, "order": order, "active_steps": active,
            "occ_active": occ_active, "queues": queues,
            "produced": produced, "shipped": shipped}


# --------------------------------------------------------------------------
# 动画渲染
# --------------------------------------------------------------------------

def _swap(ax, rects: list) -> None:
    """摘旧换新：把一个 PatchCollection 覆盖到轴（避免每帧在 ax 上累积 artist）。"""
    for c in list(ax.collections):
        c.remove()
    if rects:
        ax.add_collection(PatchCollection(rects, match_original=True))


def render_animation(
    cfg: RunConfig,
    out: ReplicationOutput,
    path: str,
    *,
    fps: int = 3,
    frames: int = 180,
    dpi: int = 92,
    max_beams: int = 60,
) -> str:
    _setup_plt()
    if not out.steps:
        raise ValueError("无 step 明细：动画需要 collect_detail=True 再跑一次（去掉 --no-detail）")
    frames = max(2, int(frames))
    horizon = out.makespan_h
    if horizon <= 1e-9:
        raise ValueError(f"makespan 为 {horizon:.3g}h，无过程可回放")
    if not out.occupancy or not out.waits:
        raise ValueError("无占用/等待明细：动画需要完整监控记录")

    steps, occ, waits, bt = out.steps, out.occupancy, out.waits, out.beam_times
    ts = _frame_times(steps, occ, horizon, frames)
    order = [d.beam_id for d in cfg.demand][:max_beams]
    rows = {b: i for i, b in enumerate(order)}

    import matplotlib.pyplot as plt
    res_keys = list(out.resource_stats)
    cmap = _cmap([r.step for r in steps])
    res_colors = plt.get_cmap("tab20").colors
    n_beam, n_res = len(order), len(res_keys)

    fig, (ax_top, ax_bot) = plt.subplots(
        2, 1, sharex=True,
        figsize=(12, 1.0 + 0.30 * n_beam + 0.55 * n_res),
        gridspec_kw={"height_ratios": [n_beam + 1, n_res + 1]},
    )
    fsize = max(5, min(9, 210 // max(n_beam, 1)))

    # ---- 静态背景：一次画完，之后每帧只重建高亮层 ----
    for r in steps:
        row = rows.get(r.beam_id)
        if row is None:
            continue
        dur = r.end - r.start
        if dur <= 1e-9:
            continue
        ax_top.barh(row, dur, left=r.start, height=0.62,
                    color=cmap[r.step], alpha=0.16, edgecolor="none")
    for i, res in enumerate(res_keys):
        ax_bot.axhspan(i - 0.5, i + 0.5, color="lightgray", alpha=0.35)
    ax_top.set_yticks(range(n_beam))
    ax_top.set_yticklabels(order, fontsize=fsize)
    ax_bot.set_yticks(range(n_res))
    ax_bot.set_yticklabels(res_keys, fontsize=7)
    handles = [Patch(color=cmap[n], label=_STEP_CN.get(n, n))
               for n in STEP_ORDER if n in cmap]
    ax_top.legend(handles=handles, ncol=6, loc="upper center",
                  bbox_to_anchor=(0.5, 1.02), fontsize=7)
    ax_bot.set_xlabel("时间（小时）")
    for ax in (ax_top, ax_bot):
        ax.set_xlim(0, horizon)

    curs_top = ax_top.axvline(0, color="orange", lw=1.6, zorder=10)
    curs_bot = ax_bot.axvline(0, color="orange", lw=1.6, zorder=10)
    txt_t = fig.text(0.01, 0.985, "", fontsize=11)
    txt_status = fig.text(0.99, 0.985, "", fontsize=10, ha="right")

    labels = cfg.scenario.resource_labels  # 自定义资源中文名

    def _update(t: float):
        st = frame_state(steps, occ, waits, bt, t, order, max_beams)

        rects = []
        for r in steps:
            row = rows.get(r.beam_id)
            if row is None or r.end - r.start <= 1e-9:
                continue
            if r.end <= t:
                rects.append(Rectangle((r.start, row - 0.31), r.end - r.start, 0.62,
                            facecolor=cmap[r.step], alpha=0.95,
                            edgecolor="white", linewidth=0.3))
            elif r.start <= t < r.end:
                rects.append(Rectangle((r.start, row - 0.31), r.end - r.start, 0.62,
                            facecolor=cmap[r.step], alpha=0.95,
                            edgecolor="black", linewidth=1.8, zorder=6))
        _swap(ax_top, rects)

        tiles = []
        for i, res in enumerate(res_keys):
            for (beam, s, e) in st["occ_active"].get(res, []):
                e_eff = e if e is not None else t
                if e_eff - s > 1e-9:
                    tiles.append(Rectangle((s, i - 0.28), e_eff - s, 0.56,
                                facecolor=res_colors[i % 20], alpha=0.9,
                                edgecolor="white", linewidth=0.3))
        _swap(ax_bot, tiles)

        curs_top.set_xdata([t, t])
        curs_bot.set_xdata([t, t])
        txt_t.set_text(f"时刻 {t:.0f}h ≈ 第 {t / 24:.1f} 天")
        msg = f"产成 {st['produced']}/{len(order)} · 装车 {st['shipped']}/{len(order)}"
        q = "  ·  ".join(f"{labels.get(r, _RES_CN.get(r, r))}排{n}"
                         for r, n in sorted(st["queues"].items()) if n)
        if q:
            msg += "  ·  " + q
        txt_status.set_text(msg)
        return []

    anim = FuncAnimation(fig, _update, frames=ts, blit=False, repeat=False)
    anim.save(path, writer=PillowWriter(fps=fps), dpi=_fit_dpi(fig, frames, dpi))
    plt.close(fig)
    return path


# --------------------------------------------------------------------------
# 工序站位图动画：一个资源一格，被占用时显示占用梁号
# --------------------------------------------------------------------------

# 单位短名（框内文字用）；_RES_CN 全称做行标签
_UNIT_CN = {
    "rebar_station": "钢筋", "bed": "台座", "form": "模板",
    "concrete_placer": "浇筑", "tension_jack": "张拉",
    "grout_machine": "压浆", "gantry": "龙门吊", "storage": "存梁",
    "curing_shed": "养护",
}

_BOX_W, _BOX_H, _GAP, _ROW_H, _LABEL_W, _MAX_BOXES_PER_ROW = 1.35, 0.72, 0.06, 1.0, 1.5, 12


def _beam_colormap(demand) -> callable:
    """每片梁独立颜色：按需求顺序从调色板循环取色（B32-100 红、B32-101 绿…）。

    返回 lambda beam_id -> (facecolor, 文字色)。文字色按底色亮度选黑/白，保证可读。
    """
    import matplotlib.pyplot as plt

    colors = plt.get_cmap("tab20").colors  # 20 种，超过循环复用
    ids = [d.beam_id for d in demand]
    lut: dict = {}
    for i, bid in enumerate(ids):
        c = colors[i % len(colors)]
        lum = 0.299 * c[0] + 0.587 * c[1] + 0.114 * c[2]
        lut[bid] = (c, "black" if lum > 0.5 else "white")
    return lambda beam_id: lut.get(beam_id, ("gray", "white"))


def render_layout_animation(
    cfg: RunConfig,
    out: ReplicationOutput,
    path: str,
    *,
    fps: int = 3,
    frames: int = 180,
    dpi: int = 92,
) -> str:
    """工序站位图动画：每资源一格，占用时显示梁号；行序=工序顺序。

    只用 occupancy/waits/beam_times（不依赖 collect_detail）。
    单元编号用区间染色 assign_unit_slots 稳定分配。
    """
    _setup_plt()
    if not out.occupancy or not out.waits:
        raise ValueError("无占用/等待明细：工序站位图需要监控记录")
    horizon = out.makespan_h
    if horizon <= 1e-9:
        raise ValueError(f"makespan 为 {horizon:.3g}h，无过程可回放")

    import matplotlib.pyplot as plt
    from matplotlib.patches import Rectangle

    caps = cfg.full_capacity_registry()   # 含移动体/轨道段（走行占位也显示为通道）
    # 只显示本复现实际占用过的资源，避免大量空资源把画布/内存撑大
    used = {o.resource for o in out.occupancy}
    res_keys = [k for k in caps if caps[k] >= 1 and k in used] or \
        [k for k in caps if caps[k] >= 1]
    assigned = assign_unit_slots(out.occupancy, caps)
    sl = slot_of(assigned)
    total = len(cfg.demand)
    order = [d.beam_id for d in cfg.demand]
    beam_color = _beam_colormap(cfg.demand)

    # --- 行/列规划：cap>12 折成多子行 ---
    rows: list[tuple[str, list[int]]] = []
    box_pos: dict = {}
    for res in res_keys:
        cap = caps[res]
        for lo in range(1, cap + 1, _MAX_BOXES_PER_ROW):
            slots = list(range(lo, min(cap, lo + _MAX_BOXES_PER_ROW - 1) + 1))
            r = len(rows)
            rows.append((res, slots))
            for c, slot in enumerate(slots):
                box_pos[(res, slot)] = (r, c)
    n_rows = len(rows)

    # 自定义资源中文名：全称（行标签/状态）与简称（方框内）
    labels = cfg.scenario.resource_labels
    short_labels = cfg.scenario.resource_labels_short

    def _res_cn(res: str) -> str:
        return labels.get(res) or _RES_CN.get(res, res)

    def _unit_cn(res: str) -> str:
        return short_labels.get(res) or _UNIT_CN.get(res, res)

    fig_w = _LABEL_W + _MAX_BOXES_PER_ROW * (_BOX_W + _GAP) + 0.4
    fig_h = 0.8 + n_rows * _ROW_H + 0.3
    fig, ax = plt.subplots(figsize=(fig_w, fig_h))
    ax.set_xlim(0, _LABEL_W + _MAX_BOXES_PER_ROW * (_BOX_W + _GAP))
    ax.set_ylim(0, n_rows)
    ax.invert_yaxis()
    ax.axis("off")

    # --- 一次建全部框（Rectangle + Text），记 handle ---
    boxes: dict = {}
    for (res, slot), (r, c) in box_pos.items():
        x = _LABEL_W + c * (_BOX_W + _GAP)
        y = r + (_ROW_H - _BOX_H) / 2
        rect = Rectangle((x, y), _BOX_W, _BOX_H,
                         facecolor="lightgray", edgecolor="#666", lw=0.6)
        txt = ax.text(x + _BOX_W / 2, y + _BOX_H / 2, f"{_unit_cn(res)}{slot}",
                      ha="center", va="center", fontsize=8)
        ax.add_patch(rect)
        boxes[(res, slot)] = (rect, txt)
    # 行标签 + 排队高亮底（默认隐藏）
    row_label: dict = {}
    wait_bg: dict = {}
    for r, (res, _slots) in enumerate(rows):
        row_label[r] = ax.text(0.02, r + _ROW_H / 2, _res_cn(res),
                               fontsize=9, va="center")
        bg = Rectangle((0, r + 0.02), fig_w, _ROW_H - 0.04,
                       facecolor="#ffd27f", alpha=0.45, zorder=0, visible=False)
        ax.add_patch(bg)
        wait_bg[res] = bg

    txt_t = fig.text(0.01, 0.985, "", fontsize=11)
    txt_status = fig.text(0.99, 0.985, "", fontsize=10, ha="right")

    steps, occ, waits, bt = out.steps, out.occupancy, out.waits, out.beam_times
    ts = _frame_times(steps, occ, horizon, frames)

    def _update(t: float):
        st = frame_state(steps, occ, waits, bt, t, order, max_beams=total)
        occ_active = st["occ_active"]

        # ① 全量重置为空框
        for (res, slot), (rect, txt) in boxes.items():
            rect.set_facecolor("lightgray")
            txt.set_text(f"{_unit_cn(res)}{slot}")
            txt.set_color("black")
        # ② 置占用框（每片梁独立色 + 单位号 梁号）
        for res, entries in occ_active.items():
            for beam, s, _e in entries:
                slot = sl.get((res, beam, s))
                if slot is None:
                    continue
                pair = boxes.get((res, slot))
                if pair is None:
                    continue
                rect, txt = pair
                color, text_color = beam_color(beam)
                rect.set_facecolor(color)
                txt.set_text(f"{_unit_cn(res)}{slot} {beam}")
                txt.set_color(text_color)
        # ③ 有排队的资源行亮琥珀底
        for res in wait_bg:
            wait_bg[res].set_visible(st["queues"].get(res, 0) > 0)
        # ④ 状态文本
        txt_t.set_text(f"时刻 {t:.0f}h ≈ 第 {t / 24:.1f} 天")
        msg = f"产成 {st['produced']}/{total} · 装车 {st['shipped']}/{total}"
        q = "  ·  ".join(f"{labels.get(r, _RES_CN.get(r, r))}排{n}"
                         for r, n in sorted(st["queues"].items()) if n)
        if q:
            msg += "  ·  " + q
        txt_status.set_text(msg)
        return []

    anim = FuncAnimation(fig, _update, frames=ts, blit=False, repeat=False)
    anim.save(path, writer=PillowWriter(fps=fps), dpi=_fit_dpi(fig, frames, dpi))
    plt.close(fig)
    return path