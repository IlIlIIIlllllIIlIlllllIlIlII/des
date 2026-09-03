"""需求计划：每片梁的数据结构、随机生成、CSV 读写、校验。

CSV 格式（两用）：
    带 qty 压缩行： beam_type, qty, release_time, due_h   （qty>1 展开为多片梁）
    逐片展开行：    beam_id, beam_type, release_time, due_h
两种行可混用；列名需与以下常量一致。默认读写 UTF-8。
"""
from __future__ import annotations

import csv
import random
import re
from dataclasses import asdict, dataclass
from pathlib import Path
from typing import Sequence, TextIO, Union

from dataclasses import replace as _dc_replace

from .config import DEFAULT_ROUTES

__all__ = [
    "BeamItem",
    "BeamDemand",
    "expand_demand",
    "demand_random",
    "attach_install_plan",
    "backfill_release_times",
    "load_demand_csv",
    "save_demand_csv",
    "validate_demand",
    "CSV_FIELDS",
]

CSV_FIELDS = ("beam_id", "beam_type", "qty", "release_time", "due_h", "install_h")

# install_h 为可选列：旧文件缺该列仍可读
_CSV_REQUIRED = ("beam_id", "beam_type", "qty", "release_time", "due_h")


@dataclass(frozen=True)
class BeamItem:
    """需求展开后的"每片梁"。"""

    beam_id: str
    beam_type: str            # routes 的键，如 "B32"
    release_time: float = 0.0 # 仿真 0 时刻起的可开工时间(小时)
    due_h: float | None = None    # 自定工期截止(小时)，None = 不考核
    install_h: float | None = None  # 架梁/放行时刻(小时)，None = 无架梁计划


@dataclass(frozen=True)
class BeamDemand:
    """压缩的需求行（一张表"多少片"）。"""

    beam_type: str
    qty: int = 1
    release_time: float = 0.0
    due_h: float | None = None
    install_h: float | None = None


def expand_demand(plan: Sequence[BeamDemand]) -> tuple[BeamItem, ...]:
    """把压缩需求展开成逐片列表（ID 按 类型-序号 自动编号）。"""
    items: list[BeamItem] = []
    counters: dict[str, int] = {}
    for d in plan:
        if d.qty < 1:
            raise ValueError(f"BeamDemand qty={d.qty} 必须 >= 1")
        for _ in range(d.qty):
            counters[d.beam_type] = counters.get(d.beam_type, 0) + 1
            n = counters[d.beam_type]
            items.append(BeamItem(
                beam_id=f"{d.beam_type}-{n:03d}",
                beam_type=d.beam_type,
                release_time=d.release_time,
                due_h=d.due_h,
                install_h=d.install_h,
            ))
    return tuple(items)


def demand_random(
    types: dict[str, int],
    seed: int = 1,
    release_span: tuple[float, float] = (0.0, 48.0),
    due_span: tuple[float, float] = (480.0, 720.0),
) -> tuple[BeamItem, ...]:
    """随机合成一份需求计划：每型梁数量由 types 给出，
    各梁的进场时间在 release_span 内、截止在 due_span 内随机（三角分布中值）。"""
    rng = random.Random(seed)
    items: list[BeamItem] = []
    n = 0
    for typ, cnt in types.items():
        for _ in range(cnt):
            n += 1
            r = rng.uniform(*release_span)
            due = rng.triangular(*due_span)
            if due <= r:  # 保证 due 至少有 1 天富余
                due = r + 24.0
            items.append(BeamItem(
                beam_id=f"{typ}-{n:03d}",
                beam_type=typ,
                release_time=round(r, 2),
                due_h=round(due, 2),
            ))
    return tuple(sorted(items, key=lambda it: it.release_time))


def attach_install_plan(
    items: tuple[BeamItem, ...],
    start_h: float | None = None,
    per_day: float | None = None,
) -> tuple[BeamItem, ...]:
    """按架梁节奏给**未指定** install_h 的梁自动补架梁/放行时刻。

    从 start_h 起，每隔 24/per_day 小时排下一片。已指定 install_h 的梁不受影响
    （幂等）。start_h 与 per_day 必须同时给出。
    """
    if start_h is None and per_day is None:
        return items
    if start_h is None or per_day is None:
        raise ValueError("attach_install_plan: start_h 与 per_day 必须同时给出")
    if per_day <= 0:
        raise ValueError(f"attach_install_plan: per_day={per_day} 必须 > 0")
    gap = 24.0 / float(per_day)
    t = float(start_h)
    out: list[BeamItem] = []
    for it in items:
        if it.install_h is None:
            out.append(_dc_replace(it, install_h=round(t, 2)))
            t += gap
        else:
            out.append(it)
    return tuple(out)


def backfill_release_times(
    items: tuple[BeamItem, ...],
    spans: dict[str, float],
    factor: float = 1.0,
) -> tuple[BeamItem, ...]:
    """倒排投产：由架梁时刻反推每片梁的投产时刻。

    release_time = max(现有 release_time, max(0, install_h − spans[beam_id] × factor))。
    spans = {beam_id: 基线产成耗时(小时，含资源排队)}，来自一次基线仿真（release 全 0：
    满负荷"同期进场"的最强竞争画面）→ span 是产成的保守上界，倒排后梁只会更早产成
    （安全方向）；如需收紧/放宽用 factor 调。

    注意用 is not None 判断（install_h=0.0 合法）；install_h 为 None 的梁原样保留。
    现有 release_time（比如人为分批进场约束）只被往后推、不会被拉早（取 max）。
    """
    if factor <= 0:
        raise ValueError(f"backfill_release_times: factor={factor} 必须 > 0")
    out: list[BeamItem] = []
    for it in items:
        if it.install_h is None:
            out.append(it)
            continue
        lead = spans.get(it.beam_id, 0.0) * factor
        r = max(0.0, it.install_h - lead)
        out.append(_dc_replace(
            it, release_time=round(max(it.release_time or 0.0, r), 2)))
    return tuple(out)


# --------------------------------------------------------------------------
# CSV
# --------------------------------------------------------------------------

_BEAM_ID_RE = re.compile(r"^[\w\-]+$")


def _write_row(w: csv.DictWriter, it: BeamItem | BeamDemand) -> None:
    d = asdict(it)
    d.setdefault("qty", None)
    w.writerow({k: ("" if v is None else v) for k, v in d.items()})


def save_demand_csv(items: Sequence[BeamItem], path: Union[str, Path]) -> None:
    """把逐片需求写成 CSV（beam_id, beam_type, qty, release_time, due_h；qty 留空）。"""
    with open(path, "w", encoding="utf-8", newline="") as f:
        w = csv.DictWriter(f, fieldnames=CSV_FIELDS)
        w.writeheader()
        for it in items:
            _write_row(w, it)


def load_demand_csv(path: Union[str, Path]) -> tuple[BeamItem, ...]:
    """读 CSV：有 beam_id 的行直接作为单梁；只有 beam_type+qty 的行展开。install_h 列为可选。"""
    rows: list[BeamItem] = []
    with open(path, "r", encoding="utf-8", newline="") as f:
        r = csv.DictReader(f)
        missing = [c for c in _CSV_REQUIRED if c not in (r.fieldnames or [])]
        if missing:
            raise ValueError(
                f"CSV 缺少列 {missing}；应包含：{', '.join(CSV_FIELDS)}（install_h 可选）"
            )
        held: list[BeamDemand] = []

        def _opt(row: dict, key: str) -> float | None:
            v = row.get(key, "") if row else ""
            return None if v in (None, "") else float(v)

        for row in r:
            if not row["beam_type"].strip():
                continue
            if row["beam_id"].strip():
                rows.append(BeamItem(
                    beam_id=row["beam_id"].strip(),
                    beam_type=row["beam_type"].strip(),
                    release_time=float(row["release_time"] or 0.0),
                    due_h=_opt(row, "due_h"),
                    install_h=_opt(row, "install_h"),
                ))
            else:
                held.append(BeamDemand(
                    beam_type=row["beam_type"].strip(),
                    qty=int(row["qty"] or 1),
                    release_time=float(row["release_time"] or 0.0),
                    due_h=_opt(row, "due_h"),
                    install_h=_opt(row, "install_h"),
                ))
    rows.extend(expand_demand(held))
    return tuple(rows)


# --------------------------------------------------------------------------
# 校验
# --------------------------------------------------------------------------

def validate_demand(items: Sequence[BeamItem], routes=None) -> None:
    """beam_type 必须存在于 routes；beam_id 唯一且无非法字符；release_time >= 0。"""
    routes = routes if routes is not None else DEFAULT_ROUTES
    seen: set[str] = set()
    for it in items:
        if it.beam_type not in routes:
            raise ValueError(
                f"需求中的梁型 {it.beam_type!r} 未在工序链 routes 中定义 "
                f"(可用: {sorted(routes)})"
            )
        if not _BEAM_ID_RE.match(it.beam_id):
            raise ValueError(f"beam_id={it.beam_id!r} 含非法字符（仅允许字母数字_-）")
        if it.beam_id in seen:
            raise ValueError(f"beam_id 重复：{it.beam_id}")
        seen.add(it.beam_id)
        if it.release_time < 0:
            raise ValueError(f"{it.beam_id} release_time 必须 >= 0")
        if it.install_h is not None and it.install_h < 0:
            raise ValueError(f"{it.beam_id} install_h 必须 >= 0")