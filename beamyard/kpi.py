"""按产线 / 工区 / 梁型的 KPI。

数据源只有两样：`RunConfig` 的归属表 + 一次复现的 `ReplicationOutput`。
不重新推导"哪片梁属于哪条线"——那由 `beam_types[type].line` 决定；
也不从梁号前缀猜梁型（老 `analyze.py` 的那个做法在自定义梁号下会错）。
"""
from __future__ import annotations

from statistics import fmean
from typing import Optional

from .config import LineDef, RunConfig
from .model import ReplicationOutput

__all__ = ["all_kpis", "line_kpis", "zone_kpis", "type_kpis"]


def _line_resources(ln: LineDef) -> list[str]:
    """本线自己的资源键（用于瓶颈定位）。"""
    keys = [ln.pallet_pool, ln.gantry_pool,
            f"jig_{ln.line_id}", f"top_jig_{ln.line_id}",
            f"bottom_jig_{ln.line_id}", f"rebar_crew_{ln.line_id}"]
    keys.extend(ln.stations)
    keys.extend(ln.storage)
    keys.extend(ln.truck)
    return [k for k in keys if k]


def _top_bottlenecks(out: ReplicationOutput, keys: list[str], n: int = 3,
                     scale: float = 1.0) -> list[dict]:
    """按**本线活跃窗口**归一化后的利用率排序。

    `resource_stats.utilization` 的分母是全局 makespan。一条 20 个月就干完的线，
    它的台座在报表里只有 52% —— 但在它自己的活跃窗口里是 100%。
    直接按全局利用率会给错瓶颈；这里乘 `makespan / active_h` 归一化，
    并保留原始值供对照。
    """
    rows = []
    for k in keys:
        st = out.resource_stats.get(k)
        if st is None:
            continue
        active_util = min(1.0, st.utilization * scale)
        rows.append({
            "resource": k,
            "utilization": round(st.utilization, 4),
            "active_utilization": round(active_util, 4),
            "avg_wait_h": round(st.avg_wait, 2),
            "peak_concurrent": st.peak_concurrent,
        })
    rows.sort(key=lambda r: (-r["active_utilization"], -r["avg_wait_h"]))
    return rows[:n]


def _rate_per_month(qty: int, span_h: float) -> Optional[float]:
    if qty <= 0 or span_h <= 0:
        return None
    return round(qty / (span_h / 720.0), 2)


def _beam_windows(cfg: RunConfig, out: ReplicationOutput) -> dict[str, list[tuple[float, float]]]:
    """line_id -> [(produce_time, release_time), ...]"""
    by_id = {d.beam_id: d for d in cfg.demand}
    type_line = {k: t.line for k, t in cfg.beam_types.items()}
    per: dict[str, list[tuple[float, float]]] = {}
    for bid, produce, _ship in out.beam_times:
        d = by_id.get(bid)
        if d is None:
            continue
        lid = type_line.get(d.beam_type, "")
        per.setdefault(lid, []).append((produce, d.release_time))
    return per


def line_kpis(cfg: RunConfig, out: ReplicationOutput) -> dict[str, dict]:
    per = _beam_windows(cfg, out)
    planned: dict[str, int] = {}
    for t in cfg.beam_types.values():
        planned[t.line] = planned.get(t.line, 0) + t.qty

    result: dict[str, dict] = {}
    for lid, ln in cfg.lines.items():
        items = per.get(lid, [])
        qty = len(items)
        first = min((p for p, _ in items), default=None)
        last = max((p for p, _ in items), default=None)
        first_release = min((r for _, r in items), default=None)
        span = (last - first_release) if last is not None and first_release is not None else 0.0
        scale = (out.makespan_h / span) if span > 0 else 1.0
        result[lid] = {
            "line_id": lid,
            "display_name": ln.display_name or lid,
            "zone": ln.zone,
            "kind": ln.kind,
            "planned_qty": planned.get(lid, 0),
            "produced_qty": qty,
            "first_produce_h": round(first, 2) if first is not None else None,
            "last_produce_h": round(last, 2) if last is not None else None,
            "active_h": round(span, 2),
            "rate_per_month": _rate_per_month(qty, span),
            "bottlenecks": _top_bottlenecks(out, _line_resources(ln), scale=scale),
        }
    return result


def zone_kpis(cfg: RunConfig, out: ReplicationOutput,
              lines: Optional[dict[str, dict]] = None) -> dict[str, dict]:
    lines = lines if lines is not None else line_kpis(cfg, out)
    by_zone: dict[str, dict] = {}
    for lid, lk in lines.items():
        z = lk["zone"] or "?"
        zz = by_zone.setdefault(z, {
            "zone": z, "lines": [], "planned_qty": 0, "produced_qty": 0,
            "first_produce_h": None, "last_produce_h": None,
            "gantry_pool": f"gantry_{z}",
            "_storage": [], "_trucks": [],
        })
        zz["lines"].append(lid)
        zz["planned_qty"] += lk["planned_qty"]
        zz["produced_qty"] += lk["produced_qty"]
        if lk["first_produce_h"] is not None:
            zz["first_produce_h"] = (lk["first_produce_h"]
                                     if zz["first_produce_h"] is None
                                     else min(zz["first_produce_h"], lk["first_produce_h"]))
        if lk["last_produce_h"] is not None:
            zz["last_produce_h"] = (lk["last_produce_h"]
                                    if zz["last_produce_h"] is None
                                    else max(zz["last_produce_h"], lk["last_produce_h"]))
        ln = cfg.lines[lid]
        zz["_storage"].extend(s for s in ln.storage if s not in zz["_storage"])
        zz["_trucks"].extend(s for s in ln.truck if s not in zz["_trucks"])

    result: dict[str, dict] = {}
    for z, zz in by_zone.items():
        first, last = zz["first_produce_h"], zz["last_produce_h"]
        span = (last - first) if first is not None and last is not None else 0.0
        gp = zz["gantry_pool"]
        gst = out.resource_stats.get(gp)
        storage_keys = zz["_storage"]
        st_stats = [out.resource_stats[k] for k in storage_keys
                    if k in out.resource_stats]
        result[z] = {
            "zone": z,
            "lines": sorted(zz["lines"]),
            "planned_qty": zz["planned_qty"],
            "produced_qty": zz["produced_qty"],
            "first_produce_h": round(first, 2) if first is not None else None,
            "last_produce_h": round(last, 2) if last is not None else None,
            "active_h": round(span, 2),
            "rate_per_month": _rate_per_month(zz["produced_qty"], span),
            "gantry_pool": gp,
            "gantry_utilization": round(gst.utilization, 4) if gst else None,
            "gantry_avg_wait_h": round(gst.avg_wait, 2) if gst else None,
            "storage_slots": len(storage_keys),
            "storage_utilization": round(fmean(s.utilization for s in st_stats), 4)
            if st_stats else None,
            "storage_peak_slot": max((s.peak_concurrent for s in st_stats), default=None),
        }
    return result


def type_kpis(cfg: RunConfig, out: ReplicationOutput) -> dict[str, dict]:
    by_id = {d.beam_id: d for d in cfg.demand}
    windows: dict[str, list[tuple[float, float, Optional[float]]]] = {}
    for bid, produce, _ship in out.beam_times:
        d = by_id.get(bid)
        if d is None:
            continue
        windows.setdefault(d.beam_type, []).append((produce, d.release_time, d.due_h))

    result: dict[str, dict] = {}
    for key, t in cfg.beam_types.items():
        items = windows.get(key, [])
        produced = len(items)
        first = min((p for p, _r, _d in items), default=None)
        last = max((p for p, _r, _d in items), default=None)
        cycles = [p - r for p, r, _d in items]
        late = sum(1 for p, _r, d in items if d is not None and p > d)
        result[key] = {
            "key": key,
            "label": t.label or key,
            "line": t.line,
            "zone": t.zone,
            "kind": t.kind,
            "planned_qty": t.qty,
            "produced_qty": produced,
            "first_produce_h": round(first, 2) if first is not None else None,
            "last_produce_h": round(last, 2) if last is not None else None,
            "avg_cycle_h": round(fmean(cycles), 2) if cycles else None,
            "late_qty": late,
            "rate_per_month": _rate_per_month(produced, (last - t.release_time_h)
                                              if last is not None else 0.0),
        }
    return result


def all_kpis(cfg: RunConfig, out: ReplicationOutput) -> dict:
    lines = line_kpis(cfg, out)
    return {
        "by_line": lines,
        "by_zone": zone_kpis(cfg, out, lines),
        "by_type": type_kpis(cfg, out),
    }
