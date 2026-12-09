"""trace 自检：资源超容 / 同工位叠梁 / 同一载体挂两片梁。

为什么单独做一层：资源占用账本只能回答"谁**声称**占着这个资源"，回答不了
"梁**实际**还在不在这里"。xx 2026-12-09 t=183 的叠位就是典型 —— 003 在
`release_form` 之后已经放掉了 `form4`，但台座载着梁还物理停在 `form4`，004
于是也压了上来；只查 `occ_acquire/occ_release` 的容量会发现不了。

三条规则：
  1. **资源容量**：同一资源同时被几片梁持有 > `meta.resources[key].cap`；
  2. **工位叠梁**：同一轨道节点上同时出现两片**不同梁**的荷载
     （整梁或子骨架都算；同一片梁的整梁+子骨架不算叠）；
  3. **载体叠梁**：同一台台座/龙门吊同时挂着两片不同梁的荷载。

例外：
  · 存梁位等容量 > 1 的节点按 `cap` 放行（例如 `storage3` 配 2 = 能放两层）；
  · 0 时长的占用/落位不算（同一时刻 acquire+release、placed+consumed）；
  · `beam_shipped` 之后该梁的荷载不再占节点（装车/交付即离场）。

节点容量取 `meta.resources[node].cap`；节点没有同名资源时按 1（一个工位一片梁）。
老 trace 没有 `meta.resources` 时跳过容量规则；没有 `load_*` 事件时跳过 2/3 条。
"""
from __future__ import annotations

import json
from collections import Counter, defaultdict
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Iterable, Optional

__all__ = ["TraceIssue", "check_trace", "check_trace_file", "issue_lines"]


@dataclass(frozen=True)
class TraceIssue:
    """一条 trace 违规。start/end 是半开区间 [start, end)。"""

    kind: str          # "resource" | "node" | "carrier"
    start: float
    end: float
    key: str           # 资源键 / 节点名 / 载体名
    beams: tuple[str, ...]
    limit: int

    def describe(self) -> str:
        who = "、".join(_short_beam(b) for b in self.beams)
        span = f"{self.start:.3f}–{self.end:.3f}h"
        if self.kind == "resource":
            return (f"{span}：资源 {self.key} 同时被 {len(self.beams)} 片梁占用"
                    f"（{who}），容量 {self.limit}")
        if self.kind == "node":
            return (f"{span}：工位 {self.key} 上同时有 {len(self.beams)} 片梁"
                    f"（{who}），容量 {self.limit}")
        return (f"{span}：载体 {self.key} 上同时挂着 {len(self.beams)} 片梁"
                f"（{who}），最多 1 片")


def _short_beam(beam: str) -> str:
    """报告里用短号（L01_30m_box-003 → 003）；没有 '-' 就原样。"""
    return beam.rsplit("-", 1)[-1] if "-" in beam else beam


def _beam_set(meta: dict) -> set[str]:
    raw = meta.get("beams")
    if isinstance(raw, dict):
        return {str(k) for k in raw}
    if isinstance(raw, list):
        return {str(b.get("id", "")) for b in raw if isinstance(b, dict)}
    return set()


def _beam_of(load_id: str, beams: set[str]) -> str:
    """load id → 所属梁。子骨架是 `梁号:产出物key`。"""
    if load_id in beams:
        return load_id
    head = load_id.split(":", 1)[0]
    return head if head in beams else load_id


def _sweep(intervals: Iterable[tuple[float, float, str]], limit: int
           ) -> list[tuple[float, float, tuple[str, ...]]]:
    """半开区间 [s,e) 的并发扫描；返回超过 limit 的区段和当时的梁集合。"""
    ev: list[tuple[float, int, str]] = []
    for s, e, beam in intervals:
        if e - s <= 1e-12:
            continue
        ev.append((s, 1, beam))
        ev.append((e, -1, beam))
    ev.sort(key=lambda x: (x[0], x[1]))  # 同一刻先结束后开始：相邻段不算重叠
    active: Counter[str] = Counter()
    start: Optional[float] = None
    at_open: tuple[str, ...] = ()
    out: list[tuple[float, float, tuple[str, ...]]] = []
    for t, delta, beam in ev:
        active[beam] += delta
        if active[beam] <= 0:
            active.pop(beam, None)
        if len(active) > limit and start is None:
            start = t
            at_open = tuple(sorted(active))
        elif len(active) <= limit and start is not None:
            out.append((start, t, at_open))
            start = None
    if start is not None:
        out.append((start, ev[-1][0] if ev else start, at_open))
    return out


def _resource_intervals(events: list[dict], end_t: float
                        ) -> dict[str, list[tuple[float, float, str]]]:
    """按 (资源, 梁) 配对 acquire/release，得到占用区间。

    同一刻 acquire+release = 0 时长，直接丢弃（模型里常见于"到站即释放"）。
    """
    pending: dict[tuple[str, str], list[float]] = defaultdict(list)
    out: dict[str, list[tuple[float, float, str]]] = defaultdict(list)
    for e in events:
        typ = e.get("type")
        res = str(e.get("resource", ""))
        beam = str(e.get("beam", ""))
        if not res:
            continue
        if typ == "occ_acquire":
            pending[(res, beam)].append(float(e["t"]))
        elif typ == "occ_release":
            q = pending.get((res, beam))
            if not q:
                continue
            start = q.pop(0)
            if float(e["t"]) > start:
                out[res].append((start, float(e["t"]), beam))
    for (res, beam), q in pending.items():
        for start in q:
            if end_t > start:
                out[res].append((start, end_t, beam))
    return out


def _load_state_intervals(events: list[dict], beams: set[str], end_t: float,
                          shipped: dict[str, float]
                          ) -> tuple[list[tuple[float, float, str, str]],
                                     list[tuple[float, float, str, str]]]:
    """从 load_* 事件还原每片梁的 [在节点] / [在载体] 区间。

    返回 (node_iv, carrier_iv)，元素是 (start, end, key, beam)。
    `beam_shipped` 之后该梁的荷载不再占节点/载体。
    """
    by_load: dict[str, list[dict]] = defaultdict(list)
    for e in events:
        if str(e.get("type", "")).startswith("load_"):
            lid = str(e.get("load", ""))
            if lid:
                by_load[lid].append(e)
    node_iv: list[tuple[float, float, str, str]] = []
    carrier_iv: list[tuple[float, float, str, str]] = []

    for lid, lev in by_load.items():
        lev = sorted(lev, key=lambda x: float(x["t"]))  # 稳定排序：同刻按事件原序
        beam = _beam_of(lid, beams)
        start: Optional[float] = None
        node = ""
        carrier = ""

        def close(t: float) -> None:
            nonlocal start
            if start is not None and t > start:
                sh = shipped.get(beam)
                end = min(t, sh) if sh is not None else t
                if end > start:
                    if node:
                        node_iv.append((start, end, node, beam))
                    if carrier:
                        carrier_iv.append((start, end, carrier, beam))
            start = None

        for e in lev:
            t = float(e["t"])
            typ = e.get("type")
            if typ == "load_created":
                continue
            if typ == "load_consumed":
                close(t)
                node = carrier = ""
                continue
            n = str(e.get("node", "") or "")
            c = str(e.get("carrier", "") or "")
            if typ == "load_attached":
                close(t)
                node, carrier, start = "", c, t
            elif typ in ("load_detached", "load_placed"):
                close(t)
                node, carrier, start = n, "", t
        close(end_t)
    return node_iv, carrier_iv


def check_trace(trace: dict) -> list[TraceIssue]:
    """校验一份已加载的 trace；返回违规列表（空 = 通过）。"""
    meta = trace.get("meta") or {}
    events = trace.get("events") or []
    if not events:
        return []
    end_t = max(float(e.get("t", 0.0)) for e in events)
    beams = _beam_set(meta)
    if not beams:
        beams = {str(e["beam"]) for e in events if e.get("beam")}
    shipped = {str(e["beam"]): float(e["t"]) for e in events
               if e.get("type") == "beam_shipped" and e.get("beam")}

    caps: dict[str, int] = {}
    for key, raw in (meta.get("resources") or {}).items():
        try:
            cap = int((raw or {}).get("cap", 1))
        except (TypeError, ValueError):
            cap = 1
        if cap >= 1:
            caps[str(key)] = cap

    issues: list[TraceIssue] = []

    # 1) 资源容量
    for res, ivs in _resource_intervals(events, end_t).items():
        cap = caps.get(res)
        if cap is None:
            continue  # 老 trace 没有容量表：宁可不判，也不瞎判
        for s, e, who in _sweep(ivs, cap):
            issues.append(TraceIssue("resource", s, e, res, who, cap))

    # 2/3) 节点叠梁、载体叠梁
    node_iv, carrier_iv = _load_state_intervals(events, beams, end_t, shipped)
    by_node: dict[str, list[tuple[float, float, str]]] = defaultdict(list)
    for s, e, n, b in node_iv:
        by_node[n].append((s, e, b))
    by_carrier: dict[str, list[tuple[float, float, str]]] = defaultdict(list)
    for s, e, c, b in carrier_iv:
        by_carrier[c].append((s, e, b))

    for node, ivs in by_node.items():
        limit = caps.get(node, 1)  # 存梁位两层 = 把该资源 cap 配成 2
        for s, e, who in _sweep(ivs, limit):
            issues.append(TraceIssue("node", s, e, node, who, limit))
    for carrier, ivs in by_carrier.items():
        for s, e, who in _sweep(ivs, 1):
            issues.append(TraceIssue("carrier", s, e, carrier, who, 1))

    issues.sort(key=lambda x: (x.start, x.kind, x.key))
    return issues


def check_trace_file(path: str | Path) -> list[TraceIssue]:
    """读取 trace.json 并校验。"""
    with open(path, encoding="utf-8") as f:
        return check_trace(json.load(f))


def issue_lines(issues: list[TraceIssue], max_n: int = 20) -> list[str]:
    """给 CLI/日志用的中文行；超出 max_n 的部分汇总成一行。"""
    lines = [f"- [{i.kind}] {i.describe()}" for i in issues[:max_n]]
    if len(issues) > max_n:
        lines.append(f"- ……其余 {len(issues) - max_n} 条省略（--max 可调）")
    return lines
