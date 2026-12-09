"""过程事件日志导出（供游戏引擎渲染整个施工过程）。

把一次复现（首个复现 rep0）序列化为按时间排序的事件流 JSON：
游戏引擎按 meta 建场景、沿时间轴回放 events，用 occ 事件驱动资源/龙门吊
轨道段占用，用 beam_step 事件驱动工序进度，即可还原整个施工过程。

时间单位统一为小时（与仿真一致）。详见 README「过程事件日志」小节。
"""
from __future__ import annotations

import json
import os
from typing import Optional

from .analyze import _res_cn
from .config import RunConfig
from .model import ReplicationOutput

__all__ = ["export_trace", "build_trace"]

# 同刻事件稳定次序（排序用）。**相对次序**才是契约，数值本身不是 ——
# 荷载事件插进来时，其余事件彼此的先后原样保持。
# `load_placed` 与 `load_detached` 同序：两者都写"此刻它在哪个节点"，
# 同刻一起出现时要按 add 的先后原样落定（同 t 的排序是稳定的）。
_EVENT_ORDER = {
    "beam_step_start": 1, "occ_acquire": 2, "load_detached": 3, "load_placed": 3,
    "load_created": 3, "load_consumed": 3,
    "load_attached": 4,
    "wait_queued": 5, "wait_cancelled": 6, "wait_served": 6,
    "occ_release": 7, "beam_step_end": 8,
    "beam_produced": 9, "beam_shipped": 10,
    # 0h 位移的位置快照（见 monitor.MoverPosEvent）。同刻在 occ/load 之后落定，
    # 回放读到的是"动作做完之后"的权威位置。
    "mover_pos": 8,
}


def _beam_meta(cfg: RunConfig, d) -> dict:
    t = cfg.beam_types.get(d.beam_type)
    return {
        "id": d.beam_id, "type": d.beam_type,
        "line": t.line if t is not None else "",
        "zone": t.zone if t is not None else "",
        "type_label": (t.label if t is not None and t.label else d.beam_type),
        "release_time_h": d.release_time,
        "due_h": d.due_h, "install_h": d.install_h,
    }


def _zones_meta(cfg: RunConfig) -> dict:
    zones: dict[str, dict] = {}
    for lid, ln in cfg.lines.items():
        z = ln.zone or "?"
        zz = zones.setdefault(z, {"lines": [], "gantry_pools": [], "storage": [], "truck": []})
        zz["lines"].append(lid)
        if ln.gantry_pool and ln.gantry_pool not in zz["gantry_pools"]:
            zz["gantry_pools"].append(ln.gantry_pool)
        for s in ln.storage:
            if s not in zz["storage"]:
                zz["storage"].append(s)
        for s in ln.truck:
            if s not in zz["truck"]:
                zz["truck"].append(s)
    for zz in zones.values():
        zz["lines"].sort()
    return zones


def _resource_meta(cfg: RunConfig) -> dict:
    """资源键 → 归属（线/区/类别）。回放分组/监视器分组读它，不解析名字。"""
    out: dict[str, dict] = {}

    def put(key: str, lid: str, zone: str, kind: str) -> None:
        if key:
            out.setdefault(key, {"line": lid, "zone": zone, "kind": kind})

    for lid, ln in cfg.lines.items():
        put(ln.pallet_pool, lid, ln.zone, "pallet_pool")
        put(ln.gantry_pool, lid, ln.zone, "gantry_pool")
        put(f"jig_{lid}", lid, ln.zone, "jig")
        put(f"top_jig_{lid}", lid, ln.zone, "jig")
        put(f"bottom_jig_{lid}", lid, ln.zone, "jig")
        put(f"rebar_crew_{lid}", lid, ln.zone, "rebar_crew")
        for s in ln.stations:
            put(s, lid, ln.zone, "station")
        for s in ln.storage:
            put(s, lid, ln.zone, "storage")
        for s in ln.truck:
            put(s, lid, ln.zone, "truck")
    # 全梁场共享班组：不属于任何一条线/区（line/zone 为空）。
    # 回放/监视器据此知道它是全局资源，而不是某条线漏了归属。
    for key, cap in cfg.scenario.extra_resources.items():
        if str(key).startswith("crew_") and int(cap) > 0:
            put(str(key), "", "", "crew")
    return out


def _artifact_meta(cfg: RunConfig) -> dict:
    """产出物类型表；配置没写 [artifacts] 时按 produces_loads 的 key 兜底。"""
    out = dict(getattr(cfg, "artifacts", {}) or {})

    def scan(route) -> None:
        for st in route:
            for k in getattr(st, "produces_loads", ()):
                out.setdefault(str(k), {"label": str(k), "kind": "product"})

    for route in cfg.routes.values():
        scan(route)
    for subs in cfg.parallel.values():
        for route in subs.values():
            scan(route)
    return out


def _meta(cfg: RunConfig, out: ReplicationOutput) -> dict:
    s = cfg.scenario
    caps = cfg.full_capacity_registry()
    labels = s.resource_labels
    meta = {
        # v2：轨道段的 occ_acquire 带上了 step/frm/to（腿名与实际走向），
        #     回放据此直接画，不再靠"这一刻梁处在哪个工序区间"猜腿名、
        #     也不再靠"这一段起点==上一段终点"还原走向。
        # v3：腿名里的 `@空驶` 后缀**退场**，"空不空"改由显式 `dh` 字段说
        #     （段事件与 beam_step 事件都带 true 才写）。回放不再 `contains("@")`
        #     解析字符串 —— 一个物理事实不该编码进显示格式（TODO 第 13 条）。
        #     注意**老回放读 v3 会静默画错**：没有 `@` 时它把**每一条腿**都当载运腿，
        #     空车全被画成载着梁（正是 v2 那条注释说过的老 bug）。所以读到老版本要
        #     报错要求重导，不做静默降级。
        # v4：轨道段的 occ_acquire 再带上 `mover` —— 这一段是**哪台车**走的。
        #     从前回放按"这片梁此刻占着哪台移动体"反推，默认一片梁同时只占一台；
        #     `bind` 的台车长期占着本梁、龙门吊又来吊运一趟之后，这个默认不成立
        #     （龙门吊一释放就把台车那条记录抹了，台车开去养护棚的段整段丢失）。
        #     老回放读 v4 不会不知道 mover 而退回反推 —— 它压根不读这个字段，
        #     仍按老办法反推、仍会丢段，所以同样要求重导，不做静默降级。
        # v5：荷载多了一种事件 `load_placed` —— "此刻它**停在哪个节点**上"
        #     （`StepDef.at`，如"骨架绑在胎架上"）。此前这个事实只存在于引擎的
        #     `Load.node` 里，回放读不到，只好从**资源账本**反推"梁在哪儿"：
        #     台车把骨架运到模板位那一刻账本就已经说它占着 `f1f`（`occupy`），
        #     而骨架那时还压在胎架上 —— 于是回放画成"梁已经在模板上、还同时出现在
        #     胎架上、台车也被涂成梁色"。老回放读 v5 之前**不会报错**：它认不出
        #     `load_placed`，静静按老办法反推，照旧画错（实测 t=16.6119–16.6555）。
        #     所以版本闸门跟着升到 5。
        # v6：多梁型/多产线/多工区。梁带上 line/zone/type_label；
        #     meta 增加 lines / zones / type_registry / resource_meta ——
        #     回放按梁型/产线/工区分组时**读表，不靠梁号前缀或资源名猜**。
        #     老回放读 v6 不认识这些键，会退回按梁号着色（数字没错、分组错），
        #     所以版本闸门跟着升到 6，要求重导。
        # v7：多产出物。新增 `load_created` / `load_consumed` 事件；meta 增加
        #     artifacts（key -> {label,kind}）。一片梁可以同时有底板骨架、顶板骨架
        #     两个 Load，位置各自独立；老回放读 v7 不认识 created/consumed，
        #     会把子产出物永远留在画面上（或根本不画），所以版本闸门升到 7。
        "version": 7,
        "scenario": s.name,
        "time_unit": "hour",
        "horizon_h": round(out.makespan_h, 4),
        "seed": s.seed,
        "completion_event": s.completion_event,
        "beams": [_beam_meta(cfg, d) for d in cfg.demand],
        # 多产出物类型表：key -> {label, kind}。回放按 key 查标签，不解析 load id。
        "artifacts": _artifact_meta(cfg),
        "type_registry": {
            key: {
                "label": t.label, "line": t.line, "zone": t.zone, "kind": t.kind,
                "qty": t.qty, "rate_per_month": t.rate_per_month,
                "months": t.months, "start_month": t.start_month,
                "release_time_h": t.release_time_h, "due_h": t.due_h,
                "length_m": t.length_m, "section": t.section, "mold": t.mold,
            }
            for key, t in cfg.beam_types.items()
        },
        "lines": {
            lid: {
                "zone": ln.zone, "kind": ln.kind, "display_name": ln.display_name,
                "pallets": ln.pallets, "pallet_pool": ln.pallet_pool,
                "gantry_pool": ln.gantry_pool, "template": ln.template,
                "stations": list(ln.stations), "storage": list(ln.storage),
                "truck": list(ln.truck), "length_m": ln.length_m,
                "section": ln.section, "molds": list(ln.molds),
            }
            for lid, ln in cfg.lines.items()
        },
        "zones": _zones_meta(cfg),
        "resource_meta": _resource_meta(cfg),
        "resources": {
            key: {"cap": cap, "label": _res_cn(key, labels)}
            for key, cap in caps.items() if cap >= 1
        },
        "tracks": {
            name: {"kind": td.kind, "positions": list(td.positions),
                   "edges": {k: v for k, v in td.edges.items()}}
            for name, td in cfg.tracks.items()
        },
        "movers": {
            name: {"track": mv.track, "start": mv.start, "speed_mps": mv.speed}
            for name, mv in cfg.movers.items()
        },
        "mover_stats": {
            m: {"moves": v[0], "meters": v[1], "hours": round(v[2], 3)}
            for m, v in out.mover_stats.items()
        },
    }
    if cfg.mover_pools:
        meta["mover_pools"] = {name: list(members)
                               for name, members in cfg.mover_pools.items()}
    return meta


def _events(cfg: RunConfig, out: ReplicationOutput) -> list:
    ev: list = []

    def add(t, type_, **kw):
        kw["t"] = round(t, 6)
        kw["type"] = type_
        ev.append(kw)

    # 梁工序步：进入=step.start（含等待），离开=step.end
    # 空驶腿（move 步里"去取件点"那一段）标 `dh` —— 面板据此显示「装车·空驶」。
    for r in out.steps:
        kw = {"dh": True} if r.dh else {}
        add(r.start, "beam_step_start", beam=r.beam_id, step=r.step, **kw)
        add(r.end, "beam_step_end", beam=r.beam_id, step=r.step, **kw)
    # 资源占用（含移动体、轨道段）
    for o in out.occupancy:
        kw: dict = {"resource": o.resource, "beam": o.beam_id}
        if o.step is not None:
            # 轨道段：腿名 + 实际走行方向 + 是不是空驶腿 + 哪台车在走，一并给出，回放直接读。
            # `mover` 是 v4 加的：回放原先按"这片梁此刻占着哪台移动体"反推，而一片梁
            # 可以同时占着绑定的台车与临时来吊运的龙门吊，反推会错（见 monitor.OccRecord.mover）。
            kw["step"] = o.step
            kw["frm"] = o.frm
            kw["to"] = o.to
            kw["mover"] = o.mover
            if o.dh:
                kw["dh"] = True
        add(o.start, "occ_acquire", **kw)
        end = o.end if o.end is not None else out.makespan_h
        add(end, "occ_release", resource=o.resource, beam=o.beam_id)
    # 排队（等待资源）
    # 带腿名的等待（轨道段的），空不空一并说清 —— 与占用/工序事件同一口径
    for w in out.waits:
        kw = {"dh": True} if w.dh else {}
        add(w.t_request, "wait_queued", resource=w.resource, beam=w.beam_id,
            step=w.step, **kw)
        if w.t_acquire is not None:
            add(w.t_acquire, "wait_served", resource=w.resource, beam=w.beam_id,
                step=w.step, **kw)
        if w.t_cancel is not None:
            # 多候选位里没被选中的那些：明确撤销，回放不能把它当成"还在等"。
            add(w.t_cancel, "wait_cancelled", resource=w.resource, beam=w.beam_id,
                step=w.step, **kw)
    # 荷载三种时刻：挂 / 脱 / 停在某节点（见 godot/TODO.md 第 13 条）。
    # 字段按"有才写"的口径，与轨道段那三个字段一致：attach 带取件点，
    # detach 与 placed 都带所在节点。有 `placed` 之后，回放回答"这片梁此刻在哪个
    # 节点"是**直接读**，不必再去扫资源账本 —— 账本记的是"谁占着哪个工位"，
    # 台车把骨架运到模板位那一刻就已经占着 `f1f` 了，而骨架那时还压在胎架上。
    _LOAD_ACTION = {"attach": "load_attached", "detach": "load_detached",
                    "placed": "load_placed", "created": "load_created",
                    "consumed": "load_consumed"}
    for e in out.loads:
        kw = {"load": e.load_id, "kind": e.kind}
        if e.carrier is not None:
            kw["carrier"] = e.carrier
        if e.node is not None:
            kw["node"] = e.node
        add(e.t, _LOAD_ACTION[e.action], **kw)

    # 移动体瞬时位置（0h 位移）：空台座调度、ahead 前进、回缓冲、跨线重定位。
    # 这是**可选**事件：老 trace 没有它，回放按旧行为走；新 trace 有它，空台座
    # 就不会停在上一段终点（xx 项目实测"移动台座不动"）。带 `track` 是因为
    # line_buffer 会把台座调到别的线，meta.movers.track 的静态 home track 不够用。
    for m in out.mover_positions:
        kw = {"mover": m.mover, "node": m.node, "track": m.track}
        if m.buffer:
            # 返回缓冲的连续位置：回放沿返回轨排开，而不是全叠在线尾节点。
            # `offset_m` 是车头，`length_m` 是车长；回放用它们算车心，
            # 否则第一台会画到轨道外、长短车之间忽缝忽叠。
            kw["buffer"] = m.buffer
            kw["offset_m"] = round(float(m.offset_m), 3)
            kw["length_m"] = round(float(m.length_m), 3)
        add(m.t, "mover_pos", **kw)

    # 产成 / 装车
    for bid, pt, sh in out.beam_times:
        add(pt, "beam_produced", beam=bid)
        add(sh, "beam_shipped", beam=bid)

    ev.sort(key=lambda e: (e["t"], _EVENT_ORDER.get(e["type"], 99), e.get("beam", "")))
    return ev


def build_trace(cfg: RunConfig, out: ReplicationOutput) -> dict:
    return {"meta": _meta(cfg, out), "events": _events(cfg, out)}


def export_trace(cfg: RunConfig, out: ReplicationOutput, path) -> str:
    """原子写：先写 `<path>.tmp`，完成后 `os.replace` 到目标。

    回放端可能在后端还在写的时候就去读 `trace.json`（历史选择器看到目录里有文件
    就列出来了）。直接 `open(path, "w")` 会留下一个**截断的 JSON**，Godot 的
    `JSON.parse_string()` 会在中间报 `Expected value, got 'EOF'`。
    """
    dst = os.fspath(path)
    tmp = dst + ".tmp"
    try:
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(build_trace(cfg, out), f, ensure_ascii=False, indent=2)
        os.replace(tmp, dst)
    finally:
        if os.path.exists(tmp):
            try:
                os.remove(tmp)
            except OSError:
                pass
    return dst