"""**从序列化后的 trace 重算利用率，必须等于引擎内存里的 `resource_stats`。**

## 为什么单开一个文件

界面上的"资源使用率"图表（`godot/scripts/trace/util_series.gd`）是对
`beamyard/monitor.py::resource_stats()` 的**复刻** —— 它读的不是引擎的内存对象，
而是**导出的 trace.json**。复刻会漂：漂了以后界面上的柱子和 `report.txt` 的数是两个值，
而**两边都"看着对"**（本仓库最忌的那类失败）。

`tests/test_trace.py` 的题目是"事件流结构 / 排序 / 与原始记录一致"；
这条的题目是"**同一事实在两种表示下相等**"（内存对象 ↔ 序列化事件流），
所以单开一个文件 —— 先例是 `test_frontend_field_parity.py`（跨端字段闸门）。

## 口径（逐字来自 `monitor.py:235-307`）

    util = min(1.0, Σ占用时长 / (cap × W))        W = max(horizon, 1.0)

两个**必须踩到**的陷阱，否则这条测试是假绿灯：

  ① `start >= W` 的区间**整条丢掉**；
  ② 跨 W 的区间计**全额、不截断**（靠最后的 `min` 钳住）。

夹具用 `install_run()`（`completion_event="storage"`，装车发生在完工口径之后），
天然同时踩到两条。**不要用 `config/demo_ring`** —— 它是 `ship` 口径，W ≈ max t，
两种陷阱都踩不到。
"""
from __future__ import annotations

import pytest

from beamyard.model import SimulationEngine
from beamyard.trace import build_trace

from .conftest import install_run


def _pair_intervals(events: list[dict]) -> dict[str, list[tuple[float, float]]]:
    """把 `occ_acquire` / `occ_release` 按 `(resource, beam)` **FIFO** 配成区间。

    与 `monitor.py` 的 `_open_occ: dict[(res, beam), deque]` 同口径。
    必须是**队列**：同一根梁可以对同一个键连续取两次（段键来回走最典型），
    单条目映射会在第二次取时覆盖第一次。
    """
    open_: dict[tuple[str, str], list[float]] = {}
    out: dict[str, list[tuple[float, float]]] = {}
    for e in events:
        ty = e["type"]
        if ty not in ("occ_acquire", "occ_release"):
            continue
        key = (e["resource"], e["beam"])
        if ty == "occ_acquire":
            open_.setdefault(key, []).append(e["t"])
        else:
            q = open_.get(key)
            if not q:
                continue            # 孤立的 release：不该发生，忽略而不是瞎配
            t0 = q.pop(0)
            out.setdefault(e["resource"], []).append((t0, e["t"]))
    # trace 里没被放掉的（仿真结束时还占着）：后端 `trace.py` 拿 makespan 收口，
    # 所以这里也补到 W —— 与 `monitor.py::_end_eff` 的 `o.end is None` 分支一致。
    return out


def _util_from_events(events: list[dict], caps: dict[str, int], W: float) -> dict[str, float]:
    """**完全从事件流**重算利用率。这段代码的作用就是"另一边各自独立算"。"""
    window = max(W, 1.0)
    busy: dict[str, float] = {}
    for res, ivs in _pair_intervals(events).items():
        for t0, t1 in ivs:
            if t0 >= window:
                continue                        # ① 起于窗口之外：整条不计
            busy[res] = busy.get(res, 0.0) + (t1 - t0)   # ② 跨窗口：计全额
    out = {}
    for res, cap in caps.items():
        if cap <= 0:
            out[res] = 0.0
            continue
        out[res] = min(1.0, busy.get(res, 0.0) / (cap * window))
    return out


def test_utilization_recomputed_from_trace_matches_engine(install_run_f):
    """★ 主断言：两种表示下同一个数。"""
    cfg = install_run_f
    out = SimulationEngine(cfg).run_replication(0)
    tr = build_trace(cfg, out)
    W = tr["meta"]["horizon_h"]
    caps = {k: int(v["cap"]) for k, v in tr["meta"]["resources"].items()}

    got = _util_from_events(tr["events"], caps, W)
    for key, stat in out.resource_stats.items():
        # 容差来由：trace 的 `t` 是 round(·, 6)、`horizon_h` 是 round(makespan, 4)，
        # 单条 ~1e-6 h、几百条累计 ~3e-4 h，除以 W≈182 → 相对误差 ~2e-6。
        # `abs=1e-5` 有 5 倍余量，又不至于把"差一个 480/960 因子"那种真错放过去。
        assert got.get(key, 0.0) == pytest.approx(stat.utilization, abs=1e-5), (
            f"资源「{key}」：从 trace 重算 {got.get(key, 0.0):.6f}，"
            f"引擎内存里是 {stat.utilization:.6f}")


def test_fixture_actually_exercises_both_traps(install_run_f):
    """★ **证明上面那条断言够得着** —— 少了这一段，一个"分母写错、
    但夹具里恰好没有超窗事件"的实现也能全绿，那就是假绿灯。"""
    cfg = install_run_f
    out = SimulationEngine(cfg).run_replication(0)
    tr = build_trace(cfg, out)
    W = tr["meta"]["horizon_h"]
    tmax = max(e["t"] for e in tr["events"])

    # 时间轴确实伸出了统计窗口（否则"拿哪个当分母"根本测不出来）
    assert tmax > W + 1.0, f"夹具的时间轴 {tmax} 没超出窗口 {W}，这条测试就失去意义了"

    ivs = [iv for lst in _pair_intervals(tr["events"]).values() for iv in lst]
    dropped = [x for x in ivs if x[0] >= W]
    straddle = [x for x in ivs if x[0] < W < x[1]]
    assert dropped, "夹具里没有 `start >= W` 的区间 —— 陷阱①没被踩到"
    assert straddle, "夹具里没有跨 W 的区间 —— 陷阱②没被踩到"

    caps = {k: int(v["cap"]) for k, v in tr["meta"]["resources"].items()}
    raws = []
    for res, lst in _pair_intervals(tr["events"]).items():
        busy = sum(t1 - t0 for t0, t1 in lst if t0 < W)
        raws.append(busy / (caps.get(res, 1) * max(W, 1.0)))
    # ⚠ 如实记：**容量钳位（raw > 1）在本夹具上够不着** —— 这里不假装验过。
    # 那半边由 `godot/tests/test_replay_monitors.gd` 的合成用例覆盖
    #（`c` 资源 raw = 1.10 → 钳到 1.0，而 `mean_utilization_raw` 要报 1.10）。
    assert max(raws) <= 1.0 + 1e-9, (
        "夹具上出现了 raw > 1 —— 说明钳位这半边也能在这里验了，"
        "请把 `test_replay_monitors.gd` 里那条注释改掉（它现在说这里够不着）")


def test_wrong_denominator_would_disagree(install_run_f):
    """★ 反向对照：把分母换成**时间轴**（`max(event t)`）算一遍，
    结果必须与引擎**不一样**。

    少了这一条，一个"随便挑个分母都恰好相等"的夹具会让上面那条主断言变成
    "怎么算都过"。这正是本方案要防的那个静默错误：拿时间轴当分母，
    每根柱子会缩水，而**两边都看着对**。
    """
    cfg = install_run_f
    out = SimulationEngine(cfg).run_replication(0)
    tr = build_trace(cfg, out)
    W_real = tr["meta"]["horizon_h"]
    W_wrong = max(e["t"] for e in tr["events"])
    assert W_wrong > W_real + 1.0, "两个窗口得真不一样，否则这条对照没有意义"

    caps = {k: int(v["cap"]) for k, v in tr["meta"]["resources"].items()}
    wrong = _util_from_events(tr["events"], caps, W_wrong)
    differs = any(
        abs(wrong.get(k, 0.0) - s.utilization) > 1e-3
        for k, s in out.resource_stats.items()
    )
    assert differs, (
        "拿时间轴当分母居然算出了同样的数 —— 这条反向对照没咬住，"
        "说明夹具或口径有问题")
